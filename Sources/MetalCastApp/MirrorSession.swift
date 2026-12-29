import AppKit
import CoreMedia
import MetalCastCore
import MetalCastMedia
import OSLog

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

final class StreamTelemetryAccumulator: @unchecked Sendable {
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
    private(set) var telemetryHistory = StreamHistory()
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
    private var desktopVideo: MirrorVideoStream?
    private var visibleVideo: MirrorVideoStream?
    private var switchingDisplay = false
    private var displayFollower: MuMuDisplayFollower?
    private(set) var displayID = 0
    var frameProgress: FrameProgress {
        visibleVideo?.telemetry.progress(presented: workspace?.lastPresentation)
            ?? FrameProgress(video: nil, decoded: nil, presented: nil)
    }
    private var startupLog = ServerStartupLog()
    let retryReason: VideoEncoderFailure?
    let wirelessFallback: Bool
    /// Nil on normal launches. Recovery keeps the live physical display state.
    let recoveryScreenOff: Bool?
    private static let networkLog = Logger(subsystem: "com.justonetree.MetalCast", category: "MirrorTransport")
    private(set) var feedback = ScrcpyConnection.Feedback.none
    var usesWirelessPacing: Bool { feedback == .wireless }
    private(set) var codecNotice: String?
    private let adb: ADBManager
    private var audioStatus = "关闭"
    private var launchTask: Task<Void, Never>?
    private(set) var cleanupTask: Task<Void, Never>?
    private var startupTimeout: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var activeProcess: Process?
    private(set) var currentSocketName: String?
    private var clipboardNoticeState: ADBManager.ClipboardNoticeState?
    private var didAttemptPush = false
    private var desktopCopyID: UUID?
    private var presentWindow = true
    private var audioPlayer: AudioPlayer?
    private(set) var connection: ScrcpyConnection?
    weak var workspace: DeviceWorkspaceWindowController?
    private var offscreenWorkspace: DeviceWorkspaceWindowController?

    var activeMTKView: MirrorMTKView? { workspace?.mtkView }
    var activeHostWindow: NSWindow? { workspace?.window }
    func setAutoClickActive(_ active: Bool) {
        guard isCurrent, autoClickActive != active else { return }
        if active { owner?.endGroupGesture(for: self) }
        autoClickActive = active
    }

    var isStreaming: Bool { phase == .streaming }
    var restartPending: Bool { phase == .stopping && owner?.hasPendingRestart(self) == true }
    var canStop: Bool { phase != .stopping || restartPending }
    var isCurrent: Bool { phase != .stopping && owner?.isBound(self) == true }
    var canControl: Bool { isStreaming && isCurrent && !switchingDisplay && !options.readOnlyMode }
    var usesMuMuPacing: Bool { displayFollower != nil }
    var isAudioAvailable: Bool { options.isAudioEnabled && audioPlayer != nil }
    var isAlwaysOnTopActive: Bool { workspace?.state.isAlwaysOnTop ?? liveOptions.alwaysOnTop }
    var activeKeyMapName: String? {
        guard liveOptions.keyMapEnabled, !options.readOnlyMode else { return nil }
        return KeyMapManager.shared.preset(for: liveOptions.presetID)?.shortTitle
    }

    init(device: ADBDevice, generation: UInt64?, options: MirrorLaunchOptions,
         initiallyMuted: Bool, owner: SessionManager,
         retryReason: VideoEncoderFailure? = nil, wirelessFallback: Bool = false, recoveryScreenOff: Bool? = nil) {
        self.recoveryScreenOff = recoveryScreenOff
        self.wirelessFallback = wirelessFallback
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

    func stopAutoClick() { workspace?.stopAutoClick() }

    func applyLiveOptions(_ settings: MirrorLaunchOptions) {
        let previous = liveOptions
        // Never let a settings refresh replace the launch snapshot or current window state.
        liveOptions.rightClickAction = settings.rightClickAction
        liveOptions.invertScroll = settings.invertScroll
        liveOptions.keyMapEnabled = settings.keyMapEnabled
        liveOptions.presetID = settings.presetID
        workspace?.applyLiveInputPreferences(rightClickAction: settings.rightClickAction, invertScroll: settings.invertScroll)
        if previous.presetID != settings.presetID || previous.keyMapEnabled != settings.keyMapEnabled {
            updateKeyMapProfile()
        }
    }

    func updateKeyMapProfile() {
        guard !options.readOnlyMode else { return }
        let library = KeyMapManager.shared
        let preset = liveOptions.keyMapEnabled ? library.preset(for: liveOptions.presetID) : nil
        let profile = preset.flatMap { library.loadProfile(from: $0.filePath) }
        workspace?.setKeyMapProfile(profile, name: preset?.displayName ?? "")
    }

    func focusChanged(isKey: Bool) { owner?.focusChanged(self, isKey: isKey) }

    static func resolveServerPath(muMu: Bool = false) -> String? {
        resolveServerPath(feedback: muMu ? .muMu : .none)
    }

    static func resolveServerPath(feedback: ScrcpyConnection.Feedback) -> String? {
        let resource = feedback.serverResource
        let candidates: [String?] = [
            Bundle.main.resourcePath.map { "\($0)/\(resource)" },
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(resource)").path,
            URL(fileURLWithPath: #file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/\(resource)").path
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
        workspace?.syncAudioMutedUI(isMuted)
        updateStreamingStatus()
        owner?.objectWillChange.send()
    }

    func toggleLocalAudioMute() {
        guard isAudioAvailable else { return }
        setAudioMuted(!isAudioMuted)
    }

    private var recordingFinish: Task<Void, Never>?

    private func finishRecording() {
        guard isRecordingVideo else { return }
        isRecordingVideo = false
        guard let recorder = visibleVideo?.recorder else { return }
        let finish = Task { @MainActor [weak self, weak owner] in
            let result: Result<URL, Error> = await withCheckedContinuation { continuation in
                recorder.stop { continuation.resume(returning: $0) }
            }
            let message: String
            switch result {
            case .success(let url): message = "录屏已保存：\(url.lastPathComponent)"
            case .failure(let error): message = "录屏结束：\(error.localizedDescription)"
            }
            self?.recordingFinish = nil
            self?.activeMTKView?.showFeedback(message, symbolName: "record.circle")
            owner?.statusMessage = message
            owner?.objectWillChange.send()
        }
        recordingFinish = finish
        owner?.trackRecording(finish)
    }

    func toggleVideoRecording() {
        if isRecordingVideo {
            finishRecording()
            return
        }
        guard recordingFinish == nil else {
            activeMTKView?.showFeedback("正在保存上一段录屏，请稍后再试")
            return
        }
        guard isStreaming, let visibleVideo, let formatDesc = visibleVideo.format else {
            activeMTKView?.showFeedback("视频流尚未就绪，暂无法录屏")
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
            try visibleVideo.recorder.start(outputURL: fileURL, formatDescription: formatDesc)
            isRecordingVideo = true
            activeMTKView?.showFeedback("开始录屏（等待关键帧…）", symbolName: "record.circle.fill")
            owner?.objectWillChange.send()
        } catch {
            activeMTKView?.showFeedback("录屏启动失败：\(error.localizedDescription)")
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
        workspace?.setScreenPower(isOff: nextOff)
    }

    func toggleLiveAlwaysOnTop() {
        guard isStreaming, let workspace else { return }
        workspace.toggleAlwaysOnTop()
        objectWillChange.send()
        owner?.objectWillChange.send()
    }

    func openLiveAutoClickPanel() {
        guard isStreaming, let workspace else { return }
        guard workspace.switchTab(.control, expandIfCollapsed: true) else { return }
        workspace.state.showingAutoClickEditor = true
    }

    /// Probe in parallel, but choose the device's profile before negotiating its codec.
    func prepareVideoCodec() async -> Bool {
        guard isCurrent, let owner else { return false }
        async let mode = detectFeedback()
        statusMessage = recoveryScreenOff == nil ? "正在检测设备视频编码器…" : "投屏连接已中断，正在重新连接…"
        let encoders = retryReason == nil ? await owner.detectVideoEncoders(for: device) : nil
        let selectedMode = await mode
        guard isCurrent, !Task.isCancelled else { return false }
        guard let selectedMode else {
            stop(failure: "无线 ADB 未响应，自动重连失败，请检查网络")
            return false
        }
        feedback = selectedMode
        if selectedMode == .muMu {
            owner.recognizeMuMu(device)
            if retryReason == nil && recoveryScreenOff == nil {
                options = owner.preferences.load(for: device)
                liveOptions = options
                playbackVolume = options.audioVolume
                workspace?.mtkView.isReadOnly = options.readOnlyMode
                workspace?.taskModel.syncPermissions()
            }
            displayFollower = MuMuDisplayFollower(session: self, adb: adb)
            desktopCopyID = UUID()
            options = options.muMuBudget
        } else if usesWirelessPacing {
            options = options.wirelessBudget
        }
        if recoveryScreenOff != nil {
            // Reconnect at a conservative rate, without editing the saved profile.
            options.selectedBitrate = min(options.selectedBitrate, 2_000_000)
            options.selectedFps = min(options.selectedFps == 0 ? 30 : options.selectedFps, 30)
        }
        if let retryReason {
            codecNotice = retryReason.fallbackNotice
        } else if let encoders {
            guard let resolved = encoders.resolved(options.selectedCodec) else {
                stop(failure: VideoEncoders.noCompatibleCodec)
                return false
            }
            codecNotice = encoders.notice(for: options.selectedCodec)
            options.selectedCodec = resolved
        }
        if options.selectedCodec == "auto" { options.selectedCodec = "h264" }
        if wirelessFallback {
            codecNotice = [codecNotice, "无线自适应服务启动失败，已切换到兼容模式。"].compactMap { $0 }.joined(separator: " ")
        }
        if recoveryScreenOff != nil {
            codecNotice = ["投屏连接曾中断，已临时降低传输上限。", codecNotice].compactMap { $0 }.joined(separator: " ")
        }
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

    private func streamInterrupted(_ detail: String, recoverable: Bool = true) {
        guard isCurrent else { return }
        guard isStreaming else { serverFailed(detail); return }
        let age = liveTelemetry.elapsedSeconds
        let fps = Int(liveTelemetry.fps.rounded())
        let peak = connection?.wirelessReport?.peakAckMs ?? -1
        let mode = String(describing: feedback)
        // Only transport metadata. Do not log device IDs, screen data or input.
        Self.networkLog.error("Stream ended mode=\(mode, privacy: .public) age=\(age) fps=\(fps) peakAckMs=\(peak) reason=\(detail, privacy: .public)")
        if recoverable, owner?.recoverStream(self) == true { return }
        let suffix = recoveryScreenOff == nil ? "" : "，自动重连后再次中断"
        stop(failure: detail + suffix)
    }

    func serverFailed(_ detail: String) {
        guard isCurrent else { return }
        let failure = hasReceivedFirstFrame ? nil : startupLog.videoFailure
        if let failure, owner?.retryWithH264(self, reason: failure) == true { return }
        if owner?.retryWithStockServer(self) == true { return }
        let prefix = hasReceivedFirstFrame ? "" : (retryReason?.fallbackNotice ?? "")
        stop(failure: prefix + (failure?.message(codec: options.selectedCodec) ?? detail))
    }

    private func detectFeedback() async -> ScrcpyConnection.Feedback? {
        guard device.transportId != nil else { return ScrcpyConnection.Feedback.none }
        if wirelessFallback && recoveryScreenOff == nil { return ScrcpyConnection.Feedback.none }
        let scoped = adb.scoped { [weak self] device in
            self?.isCurrent == true && self?.device.id == device.id
        }
        // After a broken stream require a round trip to Android. A device may
        // still appear online in adb while Wi-Fi has stopped passing packets.
        let delays = recoveryScreenOff == nil ? [0] : [300, 900, 1800]
        for delay in delays {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard isCurrent, !Task.isCancelled else { return nil }
            guard let muMu = try? await scoped.hasMuMuCloner(device, timeout: 3) else { continue }
            if muMu { return .muMu }
            guard !wirelessFallback, (try? await scoped.supportsWirelessVideo(device)) == true,
                  Self.resolveServerPath(feedback: .wireless) != nil else { return ScrcpyConnection.Feedback.none }
            return .wireless
        }
        return recoveryScreenOff == nil ? ScrcpyConnection.Feedback.none : nil
    }

    func launch(presentWindow: Bool = true, powerOn: Bool = true, pushTimeout: TimeInterval = 15,
                allowHeadless: Bool = false) async {
        self.presentWindow = presentWindow
        guard isCurrent, let clipboard = owner?.clipboard else { return }
        startupTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(40))
            guard !Task.isCancelled, let self, self.isCurrent, !self.isStreaming else { return }
            self.stop(failure: "准备投屏超时，请检查设备连接后重试")
        }
        // Resolve the protocol before uploading. Never send feedback to stock scrcpy.
        guard await prepareVideoCodec() else { return }
        let launchControl = !options.readOnlyMode
        let launchClipboard = options.clipboardAllowed
        audioStatus = options.isAudioEnabled ? (initiallyMuted ? "静音" : "开启") : "关闭"

        do {
            // 1. 推送 scrcpy-server.jar
            guard let serverLocalPath = Self.resolveServerPath(feedback: feedback) else {
                stop(failure: "未找到 scrcpy-server 资源文件")
                return
            }

            let serverRemotePath = ADBManager.mirrorServerPath(id: id)
            didAttemptPush = true
            try await adb.pushServer(serial: device.serial, transportId: device.transportId,
                                     localPath: serverLocalPath, remotePath: serverRemotePath, timeout: pushTimeout)
            guard isCurrent else { return }

            if launchControl {
                clipboardNoticeState = await adb.silenceClipboardNotices(on: device)
                guard isCurrent else { return }
            }

            let scid = UInt32.random(in: 0x10000000...0x7FFFFFFF)
            let socketName = String(format: "scrcpy_%08x", scid)

            // 2. 构建解码流水线与音频输出
            let opus = usesWirelessPacing && options.isAudioEnabled ? OpusDecoder() : nil
            var localAudioPlayer: AudioPlayer?
            if options.isAudioEnabled {
                let player = AudioPlayer(lowLatency: usesWirelessPacing)
                player.volume = playbackVolume
                player.isMuted = initiallyMuted
                localAudioPlayer = player
            }

            // 3. 建立 TCP 服务
            let connection = ScrcpyConnection(
                port: 0,
                audioEnabled: options.isAudioEnabled,
                controlEnabled: launchControl,
                feedback: feedback
            )
            if let audioP = localAudioPlayer {
                if let opus {
                    connection.onOpusData = { chunk in
                        opus.enqueue(chunk) { pcm in audioP.enqueue(data: pcm) }
                    }
                }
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
                    let reason = self.connection?.disconnectReason
                    self.streamInterrupted(reason?.rawValue ?? "连接已中断", recoverable: reason != .malformedVideo)
                }
            }

            self.audioPlayer = localAudioPlayer
            self.connection = connection

            guard let owner, isCurrent,
                  let ws = owner.workspaces.ensureWorkspace(for: device, session: owner, presentWindow: presentWindow) else {
                stop(failure: "设备未处于可投屏状态")
                return
            }
            if !presentWindow { offscreenWorkspace = ws }
            if workspace !== ws { ws.bind(session: self) }
            ws.setAlwaysOnTop(options.alwaysOnTop)
            applyLiveOptions(liveOptions)
            updateKeyMapProfile()
            // Offscreen protocol tests can exercise decoding without a GPU.
            // A visible session must always have a working Metal renderer.
            guard ws.rendererReady || (!presentWindow && allowHeadless) else {
                stop(failure: "无法初始化 Metal 渲染器")
                return
            }
            let desktop = MirrorVideoStream(session: self, workspace: ws, connection: connection) { [weak self] in
                self?.receiveFirstFrame()
            }
            desktopVideo = desktop
            visibleVideo = desktop
            desktop.setVisible(true)
            ws.attachConnection(connection)

            connection.onDeviceName = { [weak self] name, codec, w, h in
                print("🎉 [Session] 成功握手设备: \(name) (\(codec), \(w)x\(h))")
                desktop.telemetry.recordResolution(width: w, height: h)
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent, w > 0, h > 0 else { return }
                    if self.visibleVideo === desktop && desktop.format == nil { self.workspace?.updateResolution(width: w, height: h) }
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
                    self.workspace?.setAudioUnavailable()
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
            startupTimeout?.cancel()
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
                powerOn: powerOn && recoveryScreenOff == nil,
                audio: options.isAudioEnabled,
                audioCodec: opus == nil ? "raw" : "opus",
                audioSource: options.audioSource.rawValue,
                audioDup: options.audioDuplicate && options.audioSource == .output,
                videoCodec: options.selectedCodec,
                stayAwake: options.stayAwake,
                powerOffOnClose: options.powerOffOnClose,
                showTouches: options.showTouches,
                clipboardAutosync: launchClipboard,
                captureOrientation: options.captureOrientation.serverArg,
                serverCopy: desktopCopyID.map { (id, $0) },
                scid: scid,
                onExit: { [weak self] code in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isCurrent else { return }
                        let reason = self.isStreaming ? "投屏服务已退出" : "投屏服务启动失败"
                        self.streamInterrupted("\(reason)（退出码 \(code)）")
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
                    guard self.isStreaming, let video = self.visibleVideo else { continue }
                    let snap = video.telemetry.snapshotAndResetWindow()
                    var next = self.liveTelemetry
                    next.fps = snap.fps
                    next.bitrateMbps = snap.bitrateMbps
                    next.decodeLatencyMs = snap.latencyMs
                    if snap.width > 0 && snap.height > 0 {
                        next.width = snap.width
                        next.height = snap.height
                    }
                    next.elapsedSeconds += 1
                    if !self.switchingDisplay { self.telemetryHistory.add(next) }
                    self.liveTelemetry = next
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
        displayFollower?.desktopReady()
        updateStreamingStatus()
        if presentWindow, let owner {
            if owner.mayTakeFocus(self) {
                focus()
            } else {
                activeHostWindow?.orderFront(nil)
            }
        }
        guard canControl, let connection else { return }
        if recoveryScreenOff ?? options.screenOffOnStart {
            connection.sendControlMessage(.setScreenPower(on: false)) { [weak self] sent in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent else { return }
                    if sent { self.workspace?.setScreenPowerVisual(isOff: true) }
                    else { self.statusMessage = "发送熄屏指令失败" }
                }
            }
        }
    }

    /// Hold the last frame during app-to-app handoff. Do not flash the launcher
    /// or route input to it while the new encoder is still starting.
    func beginMuMuSwitch() {
        guard isCurrent, isStreaming, !switchingDisplay, let workspace else { return }
        owner?.endGroupGesture(for: self)
        switchingDisplay = true
        // A script or partial gesture must never continue on another display.
        workspace.state.autoClickModel?.endPicking(commit: false)
        workspace.state.autoClickModel?.stop("MuMu 屏幕已切换", promptName: false)
        workspace.mtkView.releaseInputFocus()
        finishRecording()
        visibleVideo?.setVisible(false)
        workspace.mtkView.inputController.setConnection(nil)
        statusMessage = "正在切换 MuMu 画面…"
    }

    func showMuMuDisplay(_ video: MirrorVideoStream?, connection appConnection: ScrcpyConnection?, displayID: Int) {
        guard isCurrent, isStreaming, let workspace, let desktopVideo, let connection else { return }
        let next = video ?? desktopVideo
        guard switchingDisplay || next !== visibleVideo else { return }
        if switchingDisplay { workspace.mtkView.releaseInputFocus() }
        else { beginMuMuSwitch() }
        switchingDisplay = false
        visibleVideo = next
        self.displayID = displayID
        telemetryHistory = StreamHistory()
        _ = next.telemetry.snapshotAndResetWindow()
        if !options.readOnlyMode {
            let input = workspace.mtkView.inputController
            if let appConnection, let displayFollower {
                input.setConnection(appConnection) { [weak displayFollower] in
                    Task { @MainActor in displayFollower?.returnHome(from: displayID) }
                }
            } else {
                input.setConnection(connection)
            }
        }
        next.setVisible(true)
        updateStreamingStatus()
    }

    private func updateStreamingStatus() {
        let display = displayID == 0 ? "" : " · MuMu 应用屏 \(displayID)"
        statusMessage = "投屏运行中\(display) (音频: \(audioStatus), 编码: \(liveTelemetry.codecName)\(options.readOnlyMode ? ", 只读" : ""))"
    }

    func focus() {
        guard let workspace else { return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        workspace.showAndFocus()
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

    func stop(failure: String? = nil, recoverWireless: Bool = false) {
        owner?.cancelRestart(self)
        guard phase != .stopping else {
            if failure == nil { owner?.wirelessKeepAlive.cancelWindow(device) }
            return
        }
        let retryStartup = phase == .starting && recoveryScreenOff != nil && failure != nil
        owner?.wirelessKeepAlive.stopping(self, reconnect: recoverWireless || retryStartup)
        owner?.endGroupGesture(for: self)
        phase = .stopping
        let ws = workspace
        finishRecording()
        hasControlChannel = false
        let launch = launchTask
        launchTask = nil
        launch?.cancel()
        startupTimeout?.cancel()
        telemetryTask?.cancel()
        let follower = displayFollower?.stop()
        displayFollower = nil

        audioPlayer?.stopAsync()
        audioPlayer = nil
        workspace = nil
        offscreenWorkspace = nil
        ws?.unbind(session: self, failure: failure)
        closeStream()
        let process = activeProcess
        if let process, process.isRunning { process.terminate() }
        activeProcess = nil

        // Keep the device slot until startup has unwound, including any late process handle.
        cleanupTask = Task { [self] in
            await launch?.value
            await follower?.value
            if let clipboardNoticeState, owner?.isBound(self) == true {
                await adb.restoreClipboardNotices(clipboardNoticeState, on: device)
            }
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
            if let desktopCopyID, owner?.isBound(self) == true {
                try? await adb.removeMirrorServer(from: device, id: desktopCopyID)
            }
            if didAttemptPush, owner?.isBound(self) == true {
                do { try await adb.removeMirrorServer(from: device, id: id) }
                catch { print("[Mirror] 清理服务文件失败: \(error.localizedDescription)") }
            }
            await recordingFinish?.value
            owner?.didFinish(self, failure: failure)
            cleanupTask = nil
        }
    }

    private func closeStream() {
        connection?.stop()
        connection = nil
        desktopVideo?.stop()
        desktopVideo = nil
        visibleVideo = nil
    }
}
