import AppKit
import CoreMedia
import MetalCastCore
import MetalCastMedia

public struct LiveStreamTelemetry: Equatable, Sendable {
    public var fps: Double = 0
    public var bitrateMbps: Double = 0
    public var decodeLatencyMs: Double = 0
    public var width: Int = 0
    public var height: Int = 0
    public var elapsedSeconds: Int = 0
    public var codecName: String = "H.264"

    public init(
        fps: Double = 0,
        bitrateMbps: Double = 0,
        decodeLatencyMs: Double = 0,
        width: Int = 0,
        height: Int = 0,
        elapsedSeconds: Int = 0,
        codecName: String = "H.264"
    ) {
        self.fps = fps
        self.bitrateMbps = bitrateMbps
        self.decodeLatencyMs = decodeLatencyMs
        self.width = width
        self.height = height
        self.elapsedSeconds = elapsedSeconds
        self.codecName = codecName
    }
}

private final class StreamTelemetryAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var windowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var videoBytes: Int = 0
    private var decodedFrames: Int = 0
    private var lastVideo: ContinuousClock.Instant?
    private var lastDecode: ContinuousClock.Instant?

    func progress(presented: ContinuousClock.Instant?) -> FrameProgress {
        lock.lock()
        defer { lock.unlock() }
        return FrameProgress(video: lastVideo, decoded: lastDecode, presented: presented)
    }
    private var latencySumMs: Double = 0
    private var width: Int = 0
    private var height: Int = 0

    func recordVideoBytes(_ count: Int) {
        lock.lock()
        if count > 0 { lastVideo = .now }
        videoBytes += count
        lock.unlock()
    }

    func recordDecodedFrame(latencyMs: Double) -> Bool {
        lock.lock()
        decodedFrames += 1
        latencySumMs += latencyMs
        let first = lastDecode == nil
        lastDecode = .now
        lock.unlock()
        return first
    }

    func recordResolution(width: Int, height: Int) {
        guard width > 0 && height > 0 else { return }
        lock.lock()
        self.width = width
        self.height = height
        lock.unlock()
    }

    func snapshotAndResetWindow() -> (fps: Double, bitrateMbps: Double, latencyMs: Double, width: Int, height: Int) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let dt = max(0.25, now - windowStart)
        let frames = decodedFrames
        let bytes = videoBytes
        let latencySum = latencySumMs
        let w = width
        let h = height

        windowStart = now
        decodedFrames = 0
        videoBytes = 0
        latencySumMs = 0
        lock.unlock()

        let fps = Double(frames) / dt
        let bitrateMbps = (Double(bytes) * 8.0) / (dt * 1_000_000.0)
        let avgLatencyMs = frames > 0 ? latencySum / Double(frames) : 0
        return (fps, bitrateMbps, avgLatencyMs, w, h)
    }
}

@MainActor
final class MirrorSession: ObservableObject, Identifiable {
    enum Phase: String {
        case starting = "连接中"
        case streaming = "投屏中"
        case stopping = "停止中"
    }

    let id = UUID()
    let device: ADBDevice
    var key: ADBDevice.ID { device.id }
    var title: String { device.mirrorTitle }
    let generation: UInt64?
    private(set) var options: MirrorLaunchOptions
    let initiallyMuted: Bool
    private(set) weak var owner: SessionManager?
    private var liveOptions: MirrorLaunchOptions
    @Published private(set) var phase: Phase = .starting {
        didSet { owner?.sessionChanged(self) }
    }
    @Published private(set) var statusMessage = "正在初始化投屏服务…"
    @Published private(set) var liveTelemetry = LiveStreamTelemetry()
    @Published private(set) var autoClickActive = false
    @Published private(set) var isAudioMuted: Bool = false
    @Published var playbackVolume: Float {
        didSet { audioPlayer?.volume = playbackVolume }
    }
    var ownsClipboard: Bool { owner?.clipboardOwnerID == id }
    @Published private(set) var hasReceivedFirstFrame = false
    @Published private(set) var hasControlChannel = false
    @Published private(set) var isScreenOffState = false
    @Published private(set) var isRecordingVideo = false
    let videoRecorder = MP4Recorder()
    private var latestFormatDesc: CMVideoFormatDescription?
    private let telemetryAccumulator = StreamTelemetryAccumulator()
    var frameProgress: FrameProgress {
        telemetryAccumulator.progress(presented: mirrorWindowController?.lastPresentation)
    }
    private var startupLog = ServerStartupLog()
    let retryReason: VideoEncoderFailure?
    private(set) var codecNotice: String?
    private let adb: ADBManager
    private var audioStatus = "关闭"
    private var launchTask: Task<Void, Never>?
    private(set) var cleanupTask: Task<Void, Never>?
    private var startupTimeout: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var activeProcess: Process?
    private(set) var currentSocketName: String?
    private var didAttemptPush = false
    private var presentWindow = true
    private var currentDecoder: VTDecoder?
    private var audioPlayer: AudioPlayer?
    private(set) var connection: ScrcpyConnection?
    private(set) var mirrorWindowController: MirrorWindowController?

    var isStreaming: Bool { phase == .streaming }
    var restartPending: Bool { phase == .stopping && owner?.hasPendingRestart(self) == true }
    var canStop: Bool { phase != .stopping || restartPending }
    var isCurrent: Bool { phase != .stopping && owner?.isBound(self) == true }
    var canControl: Bool { isStreaming && isCurrent && !options.readOnlyMode }
    var isAudioAvailable: Bool { options.isAudioEnabled && audioPlayer != nil }
    var isAlwaysOnTopActive: Bool { mirrorWindowController?.isAlwaysOnTop ?? liveOptions.alwaysOnTop }
    var activeKeyMapName: String? {
        guard liveOptions.keyMapEnabled, !options.readOnlyMode else { return nil }
        return KeyMapManager.shared.preset(for: liveOptions.presetID)?.shortTitle
    }

    init(device: ADBDevice, generation: UInt64?, options: MirrorLaunchOptions,
         initiallyMuted: Bool, owner: SessionManager,
         retryReason: VideoEncoderFailure? = nil) {
        self.adb = owner.appService
        self.retryReason = retryReason
        self.device = device
        self.generation = generation
        self.options = options
        self.liveOptions = options
        self.liveTelemetry = LiveStreamTelemetry(codecName: VideoEncoders.name(options.selectedCodec))
        self.initiallyMuted = initiallyMuted
        self.isAudioMuted = initiallyMuted
        self.playbackVolume = options.audioVolume
        self.owner = owner
    }

    func start(using launcher: @escaping @MainActor (MirrorSession) async -> Void) {
        guard launchTask == nil, isCurrent else { return }
        launchTask = Task { [weak self] in
            guard let self, self.isCurrent else { return }
            await launcher(self)
        }
    }

    func stopAutoClick() { mirrorWindowController?.stopAutoClick() }

    func applyLiveOptions(_ settings: MirrorLaunchOptions) {
        let previous = liveOptions
        // Never let a settings refresh replace the launch snapshot or current window state.
        liveOptions.rightClickAction = settings.rightClickAction
        liveOptions.invertScroll = settings.invertScroll
        liveOptions.keyMapEnabled = settings.keyMapEnabled
        liveOptions.presetID = settings.presetID
        mirrorWindowController?.applyLiveInputPreferences(rightClickAction: settings.rightClickAction, invertScroll: settings.invertScroll)
        if previous.presetID != settings.presetID || previous.keyMapEnabled != settings.keyMapEnabled {
            updateKeyMapProfile()
        }
    }

    func updateKeyMapProfile() {
        guard !options.readOnlyMode, let window = mirrorWindowController else { return }
        let library = KeyMapManager.shared
        let preset = liveOptions.keyMapEnabled ? library.preset(for: liveOptions.presetID) : nil
        let profile = preset.flatMap { library.loadProfile(from: $0.filePath) }
        window.setKeyMapProfile(profile, name: preset?.displayName ?? "")
    }

    func focusChanged(isKey: Bool) { owner?.focusChanged(self, isKey: isKey) }

    static func resolveServerPath() -> String? {
        let candidates: [String?] = [
            Bundle.main.resourcePath.map { "\($0)/scrcpy-server" },
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/scrcpy-server").path,
            URL(fileURLWithPath: #file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/scrcpy-server").path
        ]

        for path in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    func setAudioMuted(_ isMuted: Bool) {
        self.isAudioMuted = isMuted
        guard let audioPlayer else { return }
        audioPlayer.isMuted = isMuted
        audioStatus = isMuted ? "静音" : "开启"
        mirrorWindowController?.syncAudioMutedUI(isMuted)
        updateStreamingStatus()
        owner?.objectWillChange.send()
    }

    func toggleLocalAudioMute() {
        guard isAudioAvailable else { return }
        setAudioMuted(!isAudioMuted)
    }

    func toggleVideoRecording() {
        if isRecordingVideo {
            isRecordingVideo = false
            videoRecorder.stop { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch result {
                    case .success(let url):
                        self.mirrorWindowController?.mtkView.showFeedback("录屏已保存：\(url.lastPathComponent)", symbolName: "record.circle")
                    case .failure(let error):
                        self.mirrorWindowController?.mtkView.showFeedback("录屏结束：\(error.localizedDescription)")
                    }
                    self.owner?.objectWillChange.send()
                }
            }
            return
        }
        guard isStreaming, let formatDesc = latestFormatDesc else {
            mirrorWindowController?.mtkView.showFeedback("视频流尚未就绪，暂无法录屏")
            return
        }
        let dir = owner?.resolvedScreenshotDirectoryURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let safeModel = (device.model ?? "Android")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fileURL = dir.appendingPathComponent("MetalCast_\(safeModel)_\(formatter.string(from: Date())).mp4")
        do {
            try videoRecorder.start(outputURL: fileURL, formatDescription: formatDesc)
            isRecordingVideo = true
            mirrorWindowController?.mtkView.showFeedback("开始录屏（等待关键帧…）", symbolName: "record.circle.fill")
            owner?.objectWillChange.send()
        } catch {
            mirrorWindowController?.mtkView.showFeedback("录屏启动失败：\(error.localizedDescription)")
        }
    }

    func updateScreenOffState(_ isOff: Bool) {
        guard isScreenOffState != isOff else { return }
        isScreenOffState = isOff
        owner?.objectWillChange.send()
    }

    func toggleLiveScreenPower() {
        guard canControl else { return }
        let nextOff = !isScreenOffState
        mirrorWindowController?.setScreenPowerVisual(isOff: nextOff)
        mirrorWindowController?.toolbarDidToggleScreenPower(nextOff)
    }

    func toggleLiveAlwaysOnTop() {
        guard isStreaming, let controller = mirrorWindowController else { return }
        let nextPin = !controller.isAlwaysOnTop
        controller.setAlwaysOnTop(nextPin)
        controller.mtkView.showFeedback(nextPin ? "窗口已置顶" : "已取消窗口置顶", symbolName: "pin.fill")
        objectWillChange.send()
        owner?.objectWillChange.send()
    }

    func openLiveAutoClickPanel() {
        guard isStreaming else { return }
        mirrorWindowController?.toolbarDidToggleAutoClicker()
    }

    /// Resolve the codec before constructing the parser, decoder or scrcpy arguments.
    /// Saved preferences and video dimensions remain untouched.
    func prepareVideoCodec() async -> Bool {
        guard isCurrent, let owner else { return false }
        if let retryReason {
            codecNotice = retryReason.fallbackNotice
        } else {
            statusMessage = "正在检测设备视频编码器…"
            let encoders = await owner.detectVideoEncoders(for: device)
            guard isCurrent, !Task.isCancelled else { return false }
            if let encoders {
                guard let resolved = encoders.resolved(options.selectedCodec) else {
                    stop(failure: VideoEncoders.noCompatibleCodec)
                    return false
                }
                codecNotice = encoders.notice(for: options.selectedCodec)
                options.selectedCodec = resolved
            }
        }
        if options.selectedCodec == "auto" { options.selectedCodec = "h264" }
        liveOptions.selectedCodec = options.selectedCodec
        liveTelemetry = LiveStreamTelemetry(codecName: VideoEncoders.name(options.selectedCodec))
        statusMessage = codecNotice ?? "正在初始化投屏服务…"
        return true
    }

    func receiveServerLog(_ fragment: String) {
        guard isCurrent else { return }
        if !hasReceivedFirstFrame {
            startupLog.append(fragment)
        }
    }

    func receiveFirstFrame() {
        guard isCurrent, !hasReceivedFirstFrame else { return }
        hasReceivedFirstFrame = true
        // Discard any warnings from configurations scrcpy has already recovered from.
        startupLog = ServerStartupLog()
        finishStartupIfReady()
    }

    func serverFailed(_ detail: String) {
        guard isCurrent else { return }
        let failure = hasReceivedFirstFrame ? nil : startupLog.videoFailure
        if let failure, owner?.retryWithH264(self, reason: failure) == true { return }
        let prefix = hasReceivedFirstFrame ? "" : (retryReason?.fallbackNotice ?? "")
        stop(failure: prefix + (failure?.message(codec: options.selectedCodec) ?? detail))
    }

    func launch(presentWindow: Bool = true, powerOn: Bool = true) async {
        self.presentWindow = presentWindow
        guard isCurrent, let clipboard = owner?.clipboard else { return }
        let launchControl = !options.readOnlyMode
        let launchClipboard = options.clipboardAllowed
        audioStatus = options.isAudioEnabled ? (initiallyMuted ? "静音" : "开启") : "关闭"
        guard await prepareVideoCodec() else { return }
        let telemetryAccumulator = self.telemetryAccumulator

        do {
            // 1. 推送 scrcpy-server.jar
            guard let serverLocalPath = Self.resolveServerPath() else {
                stop(failure: "未找到 scrcpy-server 资源文件")
                return
            }

            let serverRemotePath = ADBManager.mirrorServerPath(id: id)
            didAttemptPush = true
            try await adb.pushServer(serial: device.serial, transportId: device.transportId,
                                     localPath: serverLocalPath, remotePath: serverRemotePath)
            guard isCurrent else { return }

            let scid = UInt32.random(in: 0x10000000...0x7FFFFFFF)
            let socketName = String(format: "scrcpy_%08x", scid)

            // 2. 构建解码流水线与音频输出
            let targetVideoCodec: VideoCodec = (options.selectedCodec == "h265") ? .h265 : .h264
            let parser = AnnexBParser(codec: targetVideoCodec)
            let decoder = VTDecoder()
            var localAudioPlayer: AudioPlayer?
            if options.isAudioEnabled {
                let player = AudioPlayer()
                player.volume = playbackVolume
                player.isMuted = initiallyMuted
                localAudioPlayer = player
            }

            // 3. 建立 TCP 服务
            let connection = ScrcpyConnection(
                port: 0,
                audioEnabled: options.isAudioEnabled,
                controlEnabled: launchControl
            )
            connection.onVideoData = { chunk in
                telemetryAccumulator.recordVideoBytes(chunk.count)
                parser.parsePacket(chunk)
            }

            if let audioP = localAudioPlayer {
                connection.onAudioData = { chunk in
                    audioP.enqueue(data: chunk)
                }
            }

            connection.onDeviceMessage = { [weak self] msg in
                if launchClipboard, case .clipboard(let text) = msg {
                    let version = clipboard.lease.current
                    Task { @MainActor [weak self] in
                        guard let self, self.canControl else { return }
                        clipboard.handleDeviceClipboard(text, from: self.id, version: version)
                    }
                }
            }

            connection.onDisconnected = { [weak self] in
                print("🛑 [Session] 收到设备连接中断通知")
                Task { @MainActor in
                    guard let self, self.isCurrent else { return }
                    // Android can close the socket just before adb delivers the fatal log.
                    // Give the ordered process-exit callback a chance to report that reason.
                    if !self.hasReceivedFirstFrame {
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    self.serverFailed("连接已中断")
                }
            }

            parser.onSampleBuffer = { [weak decoder, videoRecorder] sample in
                videoRecorder.append(sampleBuffer: sample)
                decoder?.decode(sampleBuffer: sample)
            }

            self.currentDecoder = decoder
            self.audioPlayer = localAudioPlayer
            self.connection = connection

            let winController = MirrorWindowController(
                serial: device.serial,
                deviceName: title,
                isReadOnly: options.readOnlyMode,
                isAudioEnabled: options.isAudioEnabled,
                layout: options.layout ?? .init()
            )
            self.mirrorWindowController = winController
            winController.bind(to: self)
            winController.setAlwaysOnTop(options.alwaysOnTop)
            applyLiveOptions(liveOptions)
            updateKeyMapProfile()
            guard winController.rendererReady else {
                stop(failure: "无法初始化 Metal 渲染器")
                return
            }
            winController.onAutoClickActivity = { [weak self] active in
                guard let self, self.isCurrent, self.autoClickActive != active else { return }
                self.autoClickActive = active
            }

            winController.onClose = { [weak self] in
                Task { @MainActor in
                    guard let self, self.isCurrent else { return }
                    self.stop()
                }
            }

            decoder.onPixelBuffer = { [weak winController] pixelBuffer in
                winController?.renderFrame(pixelBuffer)
            }

            decoder.onFrameDecoded = { [weak self] latencyMs in
                guard telemetryAccumulator.recordDecodedFrame(latencyMs: latencyMs) else { return }
                Task { @MainActor [weak self] in
                    self?.receiveFirstFrame()
                }
            }

            parser.onFormatDescription = { [weak self, weak winController, weak decoder] formatDesc in
                let dim = CMVideoFormatDescriptionGetDimensions(formatDesc)
                print("📐 [Session] 提取到视频格式描述: \(dim.width)x\(dim.height)")
                telemetryAccumulator.recordResolution(width: Int(dim.width), height: Int(dim.height))
                decoder?.updateFormatDescription(formatDesc)
                DispatchQueue.main.async {
                    self?.latestFormatDesc = formatDesc
                    winController?.updateResolution(width: Int(dim.width), height: Int(dim.height))
                }
            }

            winController.attachConnection(connection)

            connection.onDeviceName = { [weak self] name, codec, w, h in
                print("🎉 [Session] 成功握手设备: \(name) (\(codec), \(w)x\(h))")
                telemetryAccumulator.recordResolution(width: w, height: h)
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent, w > 0, h > 0 else { return }
                    self.mirrorWindowController?.updateResolution(width: w, height: h)
                    self.finishStartupIfReady()
                }
            }

            connection.onControlReady = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent else { return }
                    self.hasControlChannel = true
                    self.finishStartupIfReady()
                }
            }
            connection.onAudioUnavailable = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent else { return }
                    self.audioStatus = "不可用"
                    self.audioPlayer?.stopAsync()
                    self.audioPlayer = nil
                    self.mirrorWindowController?.setAudioUnavailable()
                    if self.isStreaming { self.updateStreamingStatus() }
                }
            }

            // Install all handlers before a device can send its first configuration packet.
            let port = try await connection.startListening(deferChannelTimeout: true)
            guard isCurrent else { return }
            // Record the socket before awaiting adb. Even a cancelled process can leave a mapping.
            currentSocketName = socketName
            try await adb.reverse(serial: device.serial, transportId: device.transportId,
                                  remoteSocket: socketName, localPort: port)
            guard isCurrent else { return }
            connection.armChannelTimeout()
            statusMessage = "正在等待视频首帧和设备连接…"
            startupTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self, self.isCurrent, !self.isStreaming else { return }
                self.serverFailed(self.hasReceivedFirstFrame ? "控制通道连接超时" : "等待视频首帧超时")
            }

            let proc = try await adb.executeServer(
                serial: device.serial,
                transportId: device.transportId,
                serverRemotePath: serverRemotePath,
                maxSize: options.selectedResolution,
                bitRate: options.selectedBitrate,
                maxFps: options.selectedFps,
                control: launchControl,
                powerOn: powerOn,
                audio: options.isAudioEnabled,
                audioCodec: "raw",
                audioSource: options.audioSource.rawValue,
                audioDup: options.audioDuplicate && options.audioSource == .output,
                videoCodec: options.selectedCodec,
                stayAwake: options.stayAwake,
                powerOffOnClose: options.powerOffOnClose,
                showTouches: options.showTouches,
                clipboardAutosync: launchClipboard,
                captureOrientation: options.captureOrientation.serverArg,
                scid: scid,
                onExit: { [weak self] code in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isCurrent else { return }
                        let reason = self.isStreaming ? "投屏服务已退出" : "投屏服务启动失败"
                        self.serverFailed("\(reason)（退出码 \(code)）")
                    }
                },
                onLog: { [weak self] log in
                    DispatchQueue.main.async { [weak self] in self?.receiveServerLog(log) }
                    let clean = log.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { print("📱 [Server Log] \(clean)") }
                }
            )

            guard isCurrent else {
                if proc.isRunning { proc.terminate() }
                return
            }
            activeProcess = proc
            finishStartupIfReady()

            telemetryTask?.cancel()
            telemetryTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled,
                          let self,
                          self.isCurrent else { break }
                    guard self.isStreaming else { continue }
                    let snap = telemetryAccumulator.snapshotAndResetWindow()
                    var next = self.liveTelemetry
                    next.fps = snap.fps
                    next.bitrateMbps = snap.bitrateMbps
                    next.decodeLatencyMs = snap.latencyMs
                    if snap.width > 0 && snap.height > 0 {
                        next.width = snap.width
                        next.height = snap.height
                    }
                    next.elapsedSeconds += 1
                    self.liveTelemetry = next
                    if next.fps > 0 || next.bitrateMbps > 0 {
                        let summary = String(format: "%.0ffps · %.1fMbps · %@", next.fps, next.bitrateMbps, next.codecName)
                        self.mirrorWindowController?.updateTelemetrySummary(summary)
                    }
                }
            }

        } catch {
            guard isCurrent else { return }
            stop(failure: "启动失败，\(error.localizedDescription)")
        }
    }

    private func finishStartupIfReady() {
        guard isCurrent, !isStreaming, activeProcess?.isRunning == true else { return }
        guard hasReceivedFirstFrame, options.readOnlyMode || hasControlChannel else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        phase = .streaming
        updateStreamingStatus()
        if presentWindow, let owner {
            let frames = owner.sessions.values.compactMap { other in
                other !== self && other.isStreaming ? other.mirrorWindowController?.window?.frame : nil
            }
            mirrorWindowController?.avoidOverlap(with: frames)
            if owner.mayTakeFocus(self) {
                focus()
            } else {
                mirrorWindowController?.window?.orderFront(nil)
            }
        }
        guard canControl, let connection else { return }
        if options.screenOffOnStart {
            connection.sendControlMessage(.setScreenPower(on: false)) { [weak self] sent in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent else { return }
                    if sent { self.mirrorWindowController?.setScreenPowerVisual(isOff: true) }
                    else { self.statusMessage = "发送熄屏指令失败" }
                }
            }
        }
    }

    private func updateStreamingStatus() {
        statusMessage = "投屏运行中 (音频: \(audioStatus), 编码: \(liveTelemetry.codecName)\(options.readOnlyMode ? ", 只读" : ""))"
    }

    func focus() {
        guard isStreaming, let window = mirrorWindowController?.window else { return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        mirrorWindowController?.showWindow(nil)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    var userStopTitle: String {
        if restartPending { return "取消重启" }
        if phase == .starting { return "取消连接" }
        if phase == .stopping { return "停止中" }
        return "停止投屏"
    }

    func requestUserStop() {
        guard canStop else { return }
        stop()
    }

    func stop(failure: String? = nil) {
        owner?.cancelRestart(self)
        guard phase != .stopping else { return }
        phase = .stopping
        if isRecordingVideo {
            isRecordingVideo = false
            videoRecorder.stop { _ in }
        }
        hasControlChannel = false
        let launch = launchTask
        launchTask = nil
        launch?.cancel()
        startupTimeout?.cancel()
        telemetryTask?.cancel()

        audioPlayer?.stopAsync()
        audioPlayer = nil
        let controller = mirrorWindowController
        mirrorWindowController = nil
        controller?.teardown()
        if let window = controller?.window, window.isVisible || window.isMiniaturized {
            controller?.close()
        }
        closeStream()
        let process = activeProcess
        if let process, process.isRunning { process.terminate() }
        activeProcess = nil

        // Keep the device slot until startup has unwound, including any late process handle.
        cleanupTask = Task { [self] in
            await launch?.value
            if let socket = currentSocketName {
                if owner?.isBound(self) == true {
                    do {
                        try await adb.removeReverse(serial: device.serial, transportId: device.transportId,
                                                    remoteSocket: socket)
                    } catch {
                        print("[Mirror] 清理 \(socket) 失败: \(error.localizedDescription)")
                    }
                } else {
                    print("[Mirror] 设备绑定已失效，跳过清理 \(socket)")
                }
            }
            if didAttemptPush, owner?.isBound(self) == true {
                do { try await adb.removeMirrorServer(from: device, id: id) }
                catch { print("[Mirror] 清理服务文件失败: \(error.localizedDescription)") }
            }
            owner?.didFinish(self, failure: failure)
            cleanupTask = nil
        }
    }

    private func closeStream() {
        connection?.stop()
        connection = nil
        currentDecoder?.invalidateAsync()
        currentDecoder = nil
    }
}
