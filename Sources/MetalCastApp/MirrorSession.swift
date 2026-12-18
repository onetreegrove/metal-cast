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

    #if DEBUG
    // Live tests must measure packets before the Mac decoder drops hidden frames.
    private var incoming = (frames: 0, bytes: 0)
    var receivedVideo: (frames: Int, bytes: Int) { lock.withLock { incoming } }
    #endif

    func recordVideoBytes(_ count: Int, config: Bool = false) {
        lock.lock()
        #if DEBUG
        incoming.bytes += count
        if !config && count > 0 { incoming.frames += 1 }
        #endif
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

/// scrcpy publishes session dimensions after attaching the virtual display.
/// Control can connect earlier. A display without a launcher may have no frames yet.
struct AppStartGate {
    var hasDisplay = false
    var hasControl = false
    private(set) var requested = false

    mutating func claim() -> Bool {
        guard hasDisplay && hasControl && !requested else { return false }
        requested = true
        return true
    }
}

/// One launch, including one window, transport, timeout and cleanup task.
/// Sessions are never recycled. Late callbacks can only reference the original instance.
@MainActor
final class MirrorSession: ObservableObject, Identifiable {
    enum Phase: String {
        case starting = "连接中"
        case streaming = "投屏中"
        case stopping = "停止中"
    }

    let id = UUID()
    let device: ADBDevice
    @Published private(set) var projection: AppProjection?
    let desktopHost: DesktopConfiguration?
    private var hostUser: Int?
    private(set) var desktopBootID: UUID?
    private var bootCheck: Task<Void, Never>?
    var returningDesktop: DesktopReturn?
    var returnRetry = DesktopRetry()

    private func rememberDesktopBoot() {
        guard bootCheck == nil, desktopBootID == nil else { return }
        returnRetry.connected()
        bootCheck = Task { [weak self, adb, device] in
            let id = try? await adb.desktopBootID(on: device)
            guard let self, isCurrent, !Task.isCancelled else { return }
            desktopBootID = id
        }
    }
    var desktopUser: Int? { isDesktop ? hostUser ?? projection?.app.space.user : nil }
    var key: MirrorSessionKey { MirrorSessionKey(device, projection: projection, desktopHost: desktopHost != nil) }
    var isDesktop: Bool { desktopHost != nil || projection?.desktop != nil }
    var isFullDevice: Bool { projection == nil && desktopHost == nil }
    var desktopModel: AppManagerModel? { isDesktop ? owner?.appManager(for: device) : nil }
    var appTitle: String? {
        if desktopHost != nil { return "远程桌面" }
        guard let app = projection?.app else { return nil }
        if isDesktop { return "远程桌面 · \(app.name)" }
        guard let badge = app.space.badge, let alias = owner?.copyAlias(for: app, on: device) else { return app.title }
        return "\(alias) · \(badge)"
    }
    @Published private(set) var muMuApps: MuMuAppStack?
    @Published private(set) var desktopActivities: DesktopActivities?
    private(set) var desktopLaunchOrientation: DesktopOrientation?
    private var desktopLaunchInfo: DesktopLaunchInfo?
    // Only the root reserves the device in SessionManager. Pane streams are owned and drained by it.
    weak var desktopParent: MirrorSession?
    @Published var desktopChildren: [MirrorSession] = [] {
        didSet {
            if desktopHost != nil && desktopChildren.isEmpty {
                cancelDisplayWatch()
            }
        }
    }
    @Published var selectedPaneID: UUID?
    @Published var desktopNotice: String?
    var desktopOwner: SessionManager? { isDesktop ? owner : nil }
    var desktopRoot: MirrorSession { desktopParent ?? self }
    @Published var isPaneMinimized = false
    @Published var isPaneMaximized = false
    var reopenWhenClosed: AndroidApp?
    var activePane: MirrorSession? {
        guard desktopHost != nil else { return self }
        return desktopChildren.first { $0.id == selectedPaneID && $0.isCurrent && !$0.isPaneMinimized }
    }
    var usesPanes: Bool { desktopHost != nil || projection?.desktop?.mode == .windows }
    var canvas: DesktopCanvas? { desktopRoot.mirrorWindowController?.desktopCanvas }

    private(set) var desktopVisibility: DesktopVisibility = .foreground
    private lazy var desktopVideoGate = DesktopVideoGate()
    private(set) lazy var desktopEncoder = DesktopEncoder()
    private(set) lazy var desktopNetwork = DesktopNetwork()
    private(set) lazy var desktopSnapshot = DesktopSnapshot()
    private(set) var desktopPressure: DesktopMemoryPressure = .normal
    private var pressureSource: DispatchSourceMemoryPressure?
    private var hiddenSince: ContinuousClock.Instant?
    private var reclaimTask: Task<Void, Never>?
    var desktopDecoderReleased: Bool { desktopParent != nil && isStreaming && currentDecoder == nil }

    func setDesktopVisibility(_ visibility: DesktopVisibility) {
        guard desktopParent != nil, desktopVisibility != visibility else { return }
        let resuming = desktopVisibility.suspended && !visibility.suspended
        if visibility.suspended { connection?.desktopTiming?.endPresentationInterval() }
        desktopVisibility = visibility
        if device.isWifi { desktopRoot.desktopNetwork.clear(id) }
        guard isStreaming else { return }
        applyDesktopVisibility()
        if resuming { mirrorWindowController?.scheduleDesktopResize() }
    }

    private var networkFrameLimit = false

    func setNetworkFrameLimit(_ enabled: Bool) {
        guard networkFrameLimit != enabled else { return }
        networkFrameLimit = enabled
        if isStreaming && desktopVisibility == .foreground { applyDesktopVisibility() }
    }

    private func applyDesktopVisibility() {
        if !desktopVisibility.suspended {
            hiddenSince = nil
            reclaimTask?.cancel()
            reclaimTask = nil
            if desktopDecoderReleased, let controller = mirrorWindowController {
                controller.restoreDesktopFrames()
                installDecoder(in: controller)
            }
        }
        let cap = decoderMode == .software || networkFrameLimit
        mirrorWindowController?.setDesktopFrameRate(for: desktopVisibility, limited: cap)
        let needsKeyFrame = desktopVideoGate.setSuspended(desktopVisibility.suspended)
        let mode: DesktopVisibility = cap && desktopVisibility == .foreground ? .background : desktopVisibility
        desktopEncoder.update(mode, needsKeyFrame: needsKeyFrame) { [weak self] message in
            guard let self, isCurrent, isStreaming else { return }
            if case .desktopVideo = message, device.isWifi { desktopRoot.desktopNetwork.clear(id) }
            connection?.sendControlMessage(message)
        }
        if desktopVisibility.suspended {
            desktopHealth = DesktopHealth()
            scheduleDesktopReclaim()
        } else if probeOnShow {
            probeOnShow = false
            checkAfterWake(requestFrame: !needsKeyFrame)
        }
    }

    private func watchDesktopMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressureSource = source
        source.setEventHandler { [weak self] in
            guard let self, let source = self.pressureSource else { return }
            self.applyDesktopPressure(DesktopMemoryPressure(source.data))
        }
        source.activate()
    }

    func applyDesktopPressure(_ pressure: DesktopMemoryPressure) {
        guard desktopHost != nil, isCurrent else { return }
        desktopPressure = pressure
        for pane in desktopChildren where pane.isCurrent && pane.isStreaming {
            if pressure == .critical || (pressure == .warning && !pane.desktopVisibility.suspended) {
                pane.desktopSnapshot.purge()
                pane.mirrorWindowController?.removeDesktopPreview()
            }
            if pane.desktopVisibility.suspended { pane.scheduleDesktopReclaim() }
        }
    }

    private func scheduleDesktopReclaim() {
        reclaimTask?.cancel()
        reclaimTask = nil
        guard let host = desktopParent, currentDecoder != nil,
              let delay = host.desktopPressure.delay(for: desktopVisibility) else { return }
        let since = hiddenSince ?? .now
        hiddenSince = since
        if host.desktopPressure == .critical {
            releaseDesktopVideo()
            return
        }
        reclaimTask = Task { [weak self] in
            do { try await Task.sleep(until: since + delay, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            _ = await self?.mirrorWindowController?.desktopThumbnail()
            guard !Task.isCancelled else { return }
            self?.releaseDesktopVideo()
        }
    }

    private func releaseDesktopVideo() {
        guard isCurrent, isStreaming, desktopVisibility.suspended, let decoder = currentDecoder else { return }
        desktopVideoGate.detach()
        currentDecoder = nil
        decoderMode = nil
        desktopOwner?.desktopResources.retired(decoder, kind: "解码器")
        decoder.invalidateAsync()
        mirrorWindowController?.releaseDesktopFrames()
        reclaimTask = nil
    }

    @discardableResult
    private func installDecoder(in controller: MirrorWindowController) -> VTDecoder {
        let decoder = VTDecoder(softwareOnly: softwareOnly, lowLatency: isDesktop)
        let gate = isDesktop ? desktopVideoGate : nil
        decoder.onModeChanged = { [weak self, weak decoder] mode in
            Task { @MainActor in
                guard let self, let decoder, self.isCurrent, self.currentDecoder === decoder,
                      self.decoderMode != mode else { return }
                self.decoderMode = mode
                if self.isDesktop {
                    if self.isStreaming { self.applyDesktopVisibility() }
                    self.canvas?.refreshTitles()
                }
            }
        }
        if isDesktop {
            decoder.onFailure = { [weak self, weak decoder] status in
                Task { @MainActor in
                    guard let self, let decoder, self.currentDecoder === decoder else { return }
                    self.recoverDecoder("VideoToolbox 错误 \(status)")
                }
            }
        }
        decoder.onTimedPixelBuffer = { [weak controller, weak decoder] buffer, timing in
            if let gate, let decoder {
                gate.deliver(from: decoder) { controller?.renderFrame(buffer, timing: timing?.decoded()) }
            } else if gate == nil {
                controller?.renderFrame(buffer)
            }
        }
        decoder.onFrameDecoded = { [weak self, weak decoder, telemetryAccumulator] latency in
            let record = {
                guard telemetryAccumulator.recordDecodedFrame(latencyMs: latency) else { return }
                Task { @MainActor [weak self] in self?.receiveFirstFrame() }
            }
            if let gate, let decoder { gate.deliver(from: decoder, record) }
            else if gate == nil { record() }
        }
        currentDecoder = decoder
        gate?.install(decoder)
        return decoder
    }

    func checkAfterWake(requestFrame: Bool = true) {
        guard isCurrent, isDesktop, projection != nil, isStreaming else { return }
        if desktopVisibility.suspended { probeOnShow = true; return }
        desktopHealth.probe()
        if requestFrame { connection?.sendControlMessage(.resetVideo) }
    }

    private func checkDesktopHealth() {
        guard owner?.macSleeping == false, instanceTask == nil else {
            desktopHealth = DesktopHealth()
            return
        }
        switch desktopHealth.check(frameProgress, hidden: desktopVisibility.suspended) {
        case .decoder: recoverDecoder("持续收包但解码没有进展")
        case .reconnect: serverFailed("唤醒后未收到新画面")
        case .none: break
        }
    }

    func recoverDecoder(_ reason: String) {
        guard isCurrent, isDesktop, projection != nil, let decoder = currentDecoder,
              let controller = mirrorWindowController else { return }
        if isStreaming && desktopVisibility.suspended {
            probeOnShow = true
            releaseDesktopVideo()
            return
        }
        if softwareOnly || decoderMode == .software {
            if !recoverStream(reason, lowerCodec: true) { stop(failure: "解码恢复失败，\(reason)") }
            return
        }
        // Keep the virtual screen and application alive. A decoder cannot
        // inherit its predecessor's reference frames, even on a static screen.
        softwareOnly = true
        desktopVideoGate.detach()
        currentDecoder = nil
        decoderMode = nil
        desktopOwner?.desktopResources.retired(decoder, kind: "解码器")
        decoder.invalidateAsync()
        installDecoder(in: controller)
        _ = desktopVideoGate.setSuspended(false)
        desktopHealth = DesktopHealth()
        desktopHealth.probe()
        connection?.sendControlMessage(.resetVideo)
        codecNotice = "\(reason)，此窗口改用软件解码"
        desktopRoot.mirrorWindowController?.desktopWorkspace?.record(projection?.app.name ?? "远程桌面",
            codecNotice ?? reason, symbol: "cpu")
    }

    @discardableResult
    private func recoverStream(_ detail: String, lowerCodec: Bool) -> Bool {
        guard let owner, isCurrent, isDesktop, projection != nil, owner.canChooseApp(on: device),
              let next = desktopRetry.next() else { return false }
        if lowerCodec, options.selectedCodec == "h265", owner.videoEncoders[device.id]?.h264 != false {
            options.selectedCodec = "h264"
        }
        replacement = next
        if desktopParent == nil { recoveryFrame = mirrorWindowController?.window?.frame ?? recoveryFrame }
        desktopRoot.mirrorWindowController?.desktopWorkspace?.record(projection?.app.name ?? "远程桌面",
            "\(detail)，\(next.message)", symbol: "arrow.clockwise")
        beginStop(failure: nil, closeApp: false)
        return true
    }

    func inheritRecovery(_ retry: DesktopRetry, from previous: MirrorSession) {
        desktopRetry = retry
        statusMessage = retry.message
        presentWindow = previous.presentWindow
        recoveryFrame = previous.recoveryFrame
        desktopBootID = previous.desktopBootID
        returnRetry = previous.returnRetry
        isPaneMinimized = previous.isPaneMinimized
        isPaneMaximized = previous.isPaneMaximized
        desktopLaunchOrientation = previous.desktopLaunchOrientation
    }

    private var lastMuMuInput: ContinuousClock.Instant?
    private var borrowedTasks: [MuMuAppStack.Target] = []

    func windowApp(_ app: AndroidApp) -> AndroidApp {
        if app.id == projection?.app.id { return app }
        return owner?.cachedCatalog(for: device)?.apps.first { $0.id == app.id } ?? app
    }

    var foregroundApp: AndroidApp? {
        if let desktopActivities {
            guard let package = desktopActivities.foreground, let app = projection?.app else { return nil }
            if package == app.packageName { return app }
            return owner?.cachedCatalog(for: device)?.apps.first { $0.space == app.space && $0.packageName == package }
        }
        return muMuApps?.foreground.map(windowApp) ?? projection?.app
    }
    var switchableApps: [AndroidApp] { muMuApps?.targets.map { windowApp($0.app) } ?? [] }
    var visibleAppTitle: String? {
        if isDesktop { return activePane?.foregroundApp.map { "远程桌面 · " + $0.name } ?? "远程桌面" }
        guard let appTitle, let current = foregroundApp, current.id != projection?.app.id else { return appTitle }
        return "\(current.name) · 来自 \(appTitle)"
    }
    var title: String { (visibleAppTitle.map { $0 + " · " } ?? "") + device.mirrorTitle }
    let generation: UInt64?
    private(set) var options: MirrorLaunchOptions
    let initiallyMuted: Bool
    private weak var owner: SessionManager?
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
    private let telemetryAccumulator = StreamTelemetryAccumulator()
    #if DEBUG
    var receivedVideo: (frames: Int, bytes: Int) { telemetryAccumulator.receivedVideo }
    #endif
    var frameProgress: FrameProgress {
        telemetryAccumulator.progress(presented: mirrorWindowController?.lastPresentation)
    }
    private var startup = AppStartGate()
    private var appLaunchSent = false
    private var displayLog = VirtualDisplayLog()
    let server: ScrcpyServer?
    private(set) var displayID: Int?
    private var instanceTask: Task<Void, Never>?
    private var startupLog = ServerStartupLog()
    let retryReason: VideoEncoderFailure?
    private(set) var codecNotice: String?
    private let adb: ADBManager
    private var audioStatus = "关闭"
    private var launchTask: Task<Void, Never>?
    private(set) var cleanupTask: Task<Void, Never>?
    private var startupTimeout: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private let displayLease: DisplayInputLease?
    private var displayWatch: Task<Void, Never>?
    private let installationAtLaunch: MuMuInstallation?
    private var appStopTask: Task<Void, Error>?
    var isClosingApp: Bool { appStopTask != nil }
    private var activeProcess: Process?
    private(set) var currentSocketName: String?
    private var shouldRemoveServer = false
    private var desktopUpload: Task<Void, Error>?
    private(set) var presentWindow = true
    private var currentDecoder: VTDecoder?
    @Published private(set) var decoderMode: VTDecoder.Mode?
    private(set) var softwareOnly = false
    var desktopRetry = DesktopRetry()
    var recoveryLaunching = false
    private(set) var replacement: DesktopRetry?
    var recoveryFrame: CGRect?
    private var desktopHealth = DesktopHealth()
    private var probeOnShow = false
    private var audioPlayer: AudioPlayer?
    private(set) var connection: ScrcpyConnection?
    private(set) var mirrorWindowController: MirrorWindowController?

    var isStreaming: Bool { phase == .streaming }
    var restartPending: Bool { phase == .stopping && owner?.hasPendingRestart(self) == true }
    var canStop: Bool { phase != .stopping || restartPending || replacement != nil }
    var isCurrent: Bool { phase != .stopping && owner?.isBound(self) == true }
    var canControl: Bool {
        isStreaming && isCurrent && !options.readOnlyMode && instanceTask == nil && displayLease?.isValid != false
    }
    var displayLeaseValid: Bool { displayLease?.isValid ?? true }
    var isAudioAvailable: Bool { options.isAudioEnabled && audioPlayer != nil }
    var isAlwaysOnTopActive: Bool { mirrorWindowController?.isAlwaysOnTop ?? liveOptions.alwaysOnTop }
    var activeKeyMapName: String? {
        guard isFullDevice, liveOptions.keyMapEnabled, !options.readOnlyMode else { return nil }
        return KeyMapManager.shared.preset(for: liveOptions.presetID)?.shortTitle
    }
    var displayModeDescription: String {
        if desktopHost != nil { return "自由窗口 · \(desktopPanes.count) 个应用" }
        guard let projection else { return "主屏幕 (Display #0)" }
        switch projection.screen {
        case .desktop:
            return displayID.map { "远程桌面 (Display #\($0))" } ?? "远程桌面"
        case .muMuNative:
            return displayID.map { "MuMu 独立屏 (Display #\($0))" } ?? "MuMu 独立屏"
        case .muMuVirtual, .virtual:
            return displayID.map { "scrcpy 虚拟屏 (Display #\($0))" } ?? "scrcpy 虚拟屏"
        }
    }

    init(device: ADBDevice, generation: UInt64?, options: MirrorLaunchOptions,
         projection: AppProjection? = nil, initiallyMuted: Bool, owner: SessionManager,
         retryReason: VideoEncoderFailure? = nil, desktopHost: DesktopConfiguration? = nil,
         server: ScrcpyServer? = nil) {
        self.server = server ?? owner.scrcpyServer
        self.desktopHost = desktopHost
        self.adb = owner.appService
        self.installationAtLaunch = projection.flatMap { owner.cachedCatalog(for: device)?.muMuInstallations[$0.app.id] }
        self.retryReason = retryReason
        self.device = device
        self.generation = generation
        self.projection = projection
        self.displayLease = (projection?.screen == .muMuNative || projection?.screen == .muMuVirtual) ? DisplayInputLease() : nil
        self.options = projection == nil && desktopHost == nil ? options : options.forAppDisplay()
        self.liveOptions = self.options
        self.liveTelemetry = LiveStreamTelemetry(codecName: VideoEncoders.name(self.options.selectedCodec))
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

    func waitForDesktopStartup() async {
        for await state in $phase.values {
            if state != .starting { break }
        }
    }

    @discardableResult
    func openDesktopApp(_ app: AndroidApp, restoring window: DesktopSessionWindow? = nil) -> Bool {
        guard isDesktop, desktopParent == nil, canControl, let owner, owner.canChooseApp(on: device),
              let user = desktopUser else { return false }
        if let catalog = owner.cachedCatalog(for: device) {
            guard catalog.desktopApps(user: user).contains(app) else { return false }
        } else {
            guard desktopHost != nil, let window, window.cachedApp(user: user) == app else { return false }
        }
        if desktopHost != nil { return openDesktopPane(app, restoring: window) }
        guard let displayID, displayID > 0 else { return false }
        launchInstance(app, display: displayID, restart: false)
        return true
    }

    func openProjectedApp(restart: Bool) {
        guard !isDesktop, canControl, let app = projection?.app else { return }
        if let muMuApps, let current = muMuApps.foreground, current.id != app.id {
            if restart {
                mirrorWindowController?.mtkView.showFeedback("请先切回「\(appTitle ?? app.title)」再重启")
            } else if !muMuApps.canSwitch {
                mirrorWindowController?.mtkView.showFeedback("请先处理当前权限请求")
            } else if let original = muMuApps.targets.first {
                switchMuMuApp(to: original)
            }
            return
        }
        if restart {
            guard canStopProjectedApp else {
                mirrorWindowController?.mtkView.showFeedback("请先切回原应用并等待前台校验完成")
                return
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "重启「\(appTitle ?? app.title)」？"
            let action = projection?.screen == .muMuNative ? "重新连接 MuMu 独立屏" : "在原窗口启动"
            alert.informativeText = "\(device.mirrorTitle) · 用户 \(app.space.user) · \(app.packageName)\n将强制停止此用户下的应用并\(action)，未保存的内容可能丢失。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "重启应用")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        openConfirmedInstance(restart: restart)
    }

    func openConfirmedInstance(restart: Bool) {
        guard !isDesktop, canControl, owner?.packageOperations.contains(device.id) == false, let app = projection?.app else { return }
        guard foregroundApp?.id == app.id, !restart || canStopProjectedApp else { return }
        guard let displayID else {
            mirrorWindowController?.mtkView.showFeedback("未确认虚拟屏编号，请重新投屏")
            return
        }
        if restart, projection?.screen == .muMuNative {
            owner?.restartMuMu(self, display: displayID)
            return
        }
        launchInstance(app, display: displayID, restart: restart)
    }

    func switchMuMuApp(to target: MuMuAppStack.Target, automatic: Bool = false) {
        guard canControl, let owner, owner.canChooseApp(on: device), let app = projection?.app,
              let stack = muMuApps, stack.canSwitch, stack.foreground?.id != target.app.id,
              stack.targets.contains(target), let displayID else { return }

        // A second MetalCast window may already own the destination task.
        // Do not pull the task off its screen or disrupt a parallel launch.
        if target.display != displayID, let peer = owner.sessions(for: device).first(where: {
            $0 !== self && ($0.displayID == target.display || $0.projection?.app.id == target.app.id)
        }) {
            if !automatic || mirrorWindowController?.window?.isKeyWindow == true { peer.focus() }
            return
        }

        lastMuMuInput = nil
        if projection?.screen == .muMuVirtual, target.display != displayID, !borrowedTasks.contains(target) {
            // Record before awaiting adb: the command may succeed just as this window closes.
            borrowedTasks.append(target)
        }
        displayWatch?.cancel()
        mirrorWindowController?.mtkView.endManualInput()
        displayLease?.invalidate()
        mirrorWindowController?.mtkView.isReadOnly = true
        instanceTask = Task { [weak self] in
            guard let self, self.isCurrent else { return }
            defer {
                self.instanceTask = nil
                if self.isCurrent {
                    self.mirrorWindowController?.mtkView.isReadOnly = self.options.readOnlyMode
                    self.watchMuMuDisplay(displayID, app: app)
                }
            }
            do {
                let updated = try await adb.switchMuMuApp(to: target, in: stack, on: device, automatic: automatic)
                guard isCurrent else { return }
                updateMuMuApps(updated)
            } catch {
                guard isCurrent else { return }
                if case ADBError.appUserChanged = error {
                    owner.appUserChanged(on: device)
                } else if !automatic, target.display > 0, target.display != displayID,
                          let live = try? await adb.muMuAppStack(app, on: device, display: displayID, native: projection?.screen == .muMuNative),
                          live.targets.contains(target), live.foreground?.id == stack.foreground?.id,
                          isCurrent, owner.canChooseApp(on: device), windowApp(target.app).canLaunch {
                    // Some builds forbid moving tasks. A manual choice can
                    // instead connect to the original tab without relaunching it.
                    mirrorWindowController?.mtkView.showFeedback("无法移动任务，正在新窗口连接目标独立屏")
                    let destination = AppProjection(app: windowApp(target.app), screen: .muMuNative, existingMuMuTarget: target)
                    owner.startOrFocus(device: device, projection: destination)
                } else {
                    let message = automatic ? "未能自动跳转，请在「切换应用」中选择目标应用" : "切换失败，\(error.localizedDescription)"
                    mirrorWindowController?.mtkView.showFeedback(message)
                }
            }
        }
    }

    func recordMuMuInput() {
        guard muMuApps != nil, canControl else { return }
        lastMuMuInput = .now
    }

    func launchInPane(_ app: AndroidApp, display: Int) {
        guard usesPanes, canControl, display > 0, displayID == display,
              app.space == projection?.app.space else { return }
        launchInstance(app, display: display, restart: false)
    }

    private func launchInstance(_ app: AndroidApp, display: Int, restart: Bool) {
        guard instanceTask == nil, !isDesktop || (!restart && displayID == display) else { return }
        if isStreaming {
            if isDesktop { cancelDisplayWatch() }
            mirrorWindowController?.mtkView.endManualInput()
            displayLease?.invalidate()
            mirrorWindowController?.mtkView.isReadOnly = true
            mirrorWindowController?.mtkView.showFeedback(restart ? "正在重启应用…" : "正在打开应用…")
        }
        instanceTask = Task { [weak self] in
            guard let self, self.isCurrent else { return }
            defer {
                self.instanceTask = nil
                if self.isCurrent {
                    self.mirrorWindowController?.mtkView.isReadOnly = self.options.readOnlyMode
                    if self.isDesktop {
                        self.desktopRoot.watchDesktop(user: app.space.user)
                        self.owner?.objectWillChange.send()
                    }
                }
            }
            do {
                guard let service = self.owner?.appService else { return }
                if self.projection?.screen == .muMuNative {
                    try await service.verifyMuMuDisplay(display, app: app, on: self.device)
                }
                let launchInfo = self.desktopLaunchInfo
                self.desktopLaunchInfo = nil
                try await service.launchInstance(app, on: self.device, display: display, restart: restart,
                                                 followMuMuIntents: self.projection?.screen == .muMuVirtual || self.projection?.screen == .muMuNative,
                                                 freeform: self.projection?.desktop?.mode == .native,
                                                 desktop: launchInfo)
                guard self.isCurrent else { return }
                if self.projection?.screen == .muMuVirtual, self.displayWatch == nil {
                    self.watchMuMuDisplay(display, app: app)
                }
                if self.isDesktop {
                    let switching = self.desktopParent != nil && self.projection?.app.id != app.id
                    if switching {
                        self.desktopLaunchOrientation = await service.desktopLaunchOrientation(app, on: self.device)
                        guard self.isCurrent, !Task.isCancelled else { return }
                    }
                    self.desktopActivities = nil
                    self.lastDesktopCheck = nil
                    self.projection?.app = app
                    if switching { self.canvas?.applicationChanged(in: self) }
                    self.mirrorWindowController?.mtkView.inputController.projection = self.projection
                    self.refreshAppPreferences()
                    self.mirrorWindowController?.updateDeviceName(self.title)
                    if self.isStreaming { self.owner?.sessionChanged(self) }
                }
                if self.isStreaming {
                    self.mirrorWindowController?.mtkView.showFeedback(restart ? "应用已重启" : "应用已打开")
                } else {
                    self.appLaunchSent = true
                    self.finishStartupIfReady()
                }
            } catch {
                guard self.isCurrent else { return }
                if case ADBError.appUserChanged = error {
                    self.owner?.appUserChanged(on: self.device)
                } else if self.isStreaming, self.isDesktop {
                    self.foregroundCheckFailed = true
                    self.applyAppInput(false)
                    self.mirrorWindowController?.mtkView.showFeedback("未能在桌面打开「\(app.name)」· \(error.localizedDescription)")
                } else if self.isStreaming, self.projection?.screen != .virtual, !restart {
                    self.mirrorWindowController?.mtkView.showFeedback("未能重新打开原投屏应用")
                } else {
                    self.stop(failure: error.localizedDescription)
                }
            }
        }
    }

    private var desktopTimer: Task<Void, Never>?
    private var lastInteraction = ContinuousClock.now
    private var lastDesktopCheck: ContinuousClock.Instant?
    private var slowPoll = false

    var desktopPollInterval: Duration {
        guard desktopHost != nil else { return .seconds(1) }
        let visible = desktopChildren.contains { $0.isCurrent && !$0.desktopVisibility.suspended }
        return DesktopVisibility.pollInterval(visible: visible, idle: lastInteraction.duration(to: .now))
    }

    func recordDesktopInteraction() {
        let root = desktopRoot
        guard root.desktopHost != nil else { return }
        root.lastInteraction = .now
        guard root.slowPoll, let user = root.hostUser, root.desktopPollInterval == .seconds(1) else { return }
        root.watchDesktop(user: user)
    }

    private func cancelDisplayWatch() {
        desktopTimer?.cancel()
        desktopTimer = nil
        slowPoll = false
        displayWatch?.cancel()
        displayWatch = nil
    }

    // A sleeping timer can be interrupted without cancelling an in-flight
    // dumpsys. All sibling streams, including paste checks, join one request.
    private func watchDesktop(user: Int, immediate: Bool = false) {
        guard isCurrent, displayWatch == nil, desktopTimer == nil || slowPoll || immediate else { return }
        desktopTimer?.cancel()
        desktopTimer = nil
        slowPoll = false
        displayWatch = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.pollDesktop(user: user)
            guard let self, !Task.isCancelled, isCurrent else { return }
            displayWatch = nil
            let interval = desktopPollInterval
            slowPoll = interval > .seconds(1)
            desktopTimer = Task { [weak self] in
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.desktopTimer = nil
                self.watchDesktop(user: user)
            }
        }
    }

    var needsDesktopPasteCheck: Bool {
        guard desktopParent != nil else { return false }
        return lastDesktopCheck.map { $0.duration(to: .now) > .seconds(1) } ?? true
    }

    func verifyDesktopPaste() async -> Bool {
        guard let root = desktopParent, let user = root.hostUser, root.activePane === self else { return false }
        let app = foregroundApp?.id
        root.watchDesktop(user: user, immediate: true)
        await root.displayWatch?.value
        return canControl && root.activePane === self && foregroundApp?.id == app &&
            !foregroundCheckFailed && !needsDesktopPasteCheck
    }

    private func pollDesktop(user: Int) async {
        let panes = desktopPanes.filter { $0.isCurrent && $0.instanceTask == nil && $0.displayID != nil }
        guard !panes.isEmpty, owner?.macSleeping == false else { return }
        let checkedAt = ContinuousClock.now
        var states = [Int: DesktopActivities]()
        do {
            states = try await adb.desktopActivities(on: device, displays: Set(panes.compactMap(\.displayID)), user: user)
        } catch ADBError.appUserChanged {
            if isCurrent, !Task.isCancelled { owner?.appUserChanged(on: device) }
            return
        } catch {
            // Unknown foreground: keep the display, but withhold manual clipboard input.
        }
        guard isCurrent, !Task.isCancelled else { return }
        for pane in panes where pane.isCurrent && pane.instanceTask == nil {
            guard let display = pane.displayID, let next = states[display] else {
                pane.foregroundCheckFailed = true
                pane.applyAppInput(false)
                continue
            }
            pane.lastDesktopCheck = checkedAt
            guard next != pane.desktopActivities || pane.foregroundCheckFailed else { continue }
            pane.foregroundCheckFailed = false
            pane.desktopActivities = next
            if pane.desktopParent != nil {
                canvas?.updateOrientation(for: pane, requested: next.requestedOrientation)
            }
            pane.refreshAppPreferences()
            if pane !== self { objectWillChange.send() }
            owner?.objectWillChange.send()
            canvas?.refreshTitles()
        }
    }

    private var foregroundCheckFailed = false

    var canStopProjectedApp: Bool {
        guard !isDesktop, let projection, !foregroundCheckFailed, instanceTask == nil, displayLeaseValid else { return false }
        return projection.screen == .virtual ||
            (muMuApps?.permitsManualInput == true && muMuApps?.foreground?.id == projection.app.id)
    }

    func refreshAppPreferences() {
        if desktopHost != nil {
            desktopChildren.forEach { $0.refreshAppPreferences() }
            return
        }
        guard let owner, let projection else { return }
        if isDesktop {
            let base = owner.appOptions(for: device)
            let allow = foregroundApp.map { owner.appOptions(for: device, app: $0).allowClipboardPaste } ?? false
            applyAppInput(base.allowClipboardPaste && allow && !foregroundCheckFailed)
            applyLiveOptions(options.applyingAppOptions(base))
            return
        }
        let prefs = owner.appOptions(for: device, app: projection.app)
        var allow = prefs.allowClipboardPaste && !foregroundCheckFailed
        if let stack = muMuApps {
            allow = allow && stack.permitsManualInput
            if let front = stack.foreground, front.id != projection.app.id {
                allow = allow && owner.appOptions(for: device, app: windowApp(front)).allowClipboardPaste
            }
        }
        applyAppInput(allow)
        applyLiveOptions(options.applyingAppOptions(prefs))
        objectWillChange.send()
    }

    func applyAppInput(_ allowed: Bool) {
        guard var target = projection, target.allowClipboardPaste != allowed else { return }
        if !allowed { mirrorWindowController?.mtkView.endManualInput() }
        target.allowClipboardPaste = allowed
        mirrorWindowController?.applyAppInput(allowed)
        projection = target
    }

    func applyLiveOptions(_ settings: MirrorLaunchOptions) {
        let next = isFullDevice ? settings : settings.forAppDisplay()
        let previous = liveOptions
        // Never let a settings refresh replace the launch snapshot or current window state.
        liveOptions.rightClickAction = next.rightClickAction
        liveOptions.invertScroll = next.invertScroll
        liveOptions.keyMapEnabled = next.keyMapEnabled
        liveOptions.presetID = next.presetID
        mirrorWindowController?.applyLiveInputPreferences(rightClickAction: next.rightClickAction, invertScroll: next.invertScroll)
        if previous.presetID != next.presetID || previous.keyMapEnabled != next.keyMapEnabled {
            updateKeyMapProfile()
        }
    }

    func updateKeyMapProfile() {
        guard isFullDevice, !options.readOnlyMode, let window = mirrorWindowController else { return }
        let library = KeyMapManager.shared
        let preset = liveOptions.keyMapEnabled ? library.preset(for: liveOptions.presetID) : nil
        let profile = preset.flatMap { library.loadProfile(from: $0.filePath) }
        window.setKeyMapProfile(profile, name: preset?.displayName ?? "")
    }

    func focusChanged(isKey: Bool) { owner?.focusChanged(self, isKey: isKey) }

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

    func updateScreenOffState(_ isOff: Bool) {
        guard isScreenOffState != isOff else { return }
        isScreenOffState = isOff
        owner?.objectWillChange.send()
    }

    func toggleLiveScreenPower() {
        guard isFullDevice, canControl else { return }
        let nextOff = !isScreenOffState
        mirrorWindowController?.setScreenPowerVisual(isOff: nextOff)
        mirrorWindowController?.toolbarDidToggleScreenPower(nextOff)
    }

    func toggleLiveAlwaysOnTop() {
        guard isStreaming, let controller = mirrorWindowController else { return }
        let nextPin = !controller.isAlwaysOnTop
        controller.setAlwaysOnTop(nextPin)
        activePane?.mirrorWindowController?.mtkView.showFeedback(nextPin ? "窗口已置顶" : "已取消窗口置顶", symbolName: "pin.fill")
        objectWillChange.send()
        owner?.objectWillChange.send()
    }

    func openLiveAutoClickPanel() {
        guard isFullDevice, isStreaming else { return }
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
            let encoders = await owner.detectVideoEncoders(for: device, server: server)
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
        if isDesktop {
            let changed = desktopEncoder.receive(fragment)
            if desktopEncoder.supportsTiming { connection?.desktopTiming?.enable() }
            if desktopEncoder.supportsDirect && device.isWifi { connection?.offerDirectInput(serial: device.serial) }
            if changed && isStreaming { applyDesktopVisibility() }
        }
        if !hasReceivedFirstFrame || (projection != nil && !appLaunchSent) {
            startupLog.append(fragment)
        }
        if let app = projection?.app, !appLaunchSent, startupLog.appLaunchFailed {
            stop(failure: "无法在虚拟屏启动「\(app.name)」，请刷新应用列表后重试")
            return
        }
        if projection != nil, displayID == nil, let id = displayLog.feed(fragment) {
            displayID = id
            finishStartupIfReady()
        }
    }

    func receiveFirstFrame() {
        guard isCurrent, !hasReceivedFirstFrame else { return }
        hasReceivedFirstFrame = true
        // Discard any warnings from configurations scrcpy has already recovered from.
        if projection == nil || appLaunchSent { startupLog = ServerStartupLog() }
        finishStartupIfReady()
    }

    func serverFailed(_ detail: String) {
        guard isCurrent else { return }
        let failure = hasReceivedFirstFrame ? nil : startupLog.videoFailure
        if isDesktop, projection != nil, isStreaming || recoveringDesktop || (failure != nil && options.selectedCodec == "h265") {
            if recoverStream(detail, lowerCodec: failure != nil) { return }
        }
        if !isDesktop, let failure, owner?.retryWithH264(self, reason: failure) == true { return }
        let exhausted = isDesktop && desktopRetry.next() == nil
        let prefix = exhausted ? "多次重连失败，已停止重试。" : (hasReceivedFirstFrame ? "" : (retryReason?.fallbackNotice ?? ""))
        stop(failure: prefix + (failure?.message(codec: options.selectedCodec) ?? detail))
    }

    /// The desktop reserves the device, but owns no display, encoder, socket or foreground application.
    private func launchDesktopHost(_ configuration: DesktopConfiguration) async {
        MetalRenderer.prewarm()
        do {
            let user = try await adb.activeAppUser(on: device)
            guard isCurrent, !Task.isCancelled else { return }
            if let expected = returningDesktop?.user, expected != user {
                owner?.appUserChanged(on: device)
                return
            }
            hostUser = user
            let controller = MirrorWindowController(
                serial: device.serial, deviceName: title, desktopHost: configuration,
                width: 1920, height: 1080, isAudioEnabled: false, layout: options.layout ?? .init()
            )
            mirrorWindowController = controller
            controller.bind(to: self)
            returningDesktop = nil
            controller.setAlwaysOnTop(options.alwaysOnTop)
            controller.onClose = { [weak self] in self?.stop() }
            watchDesktopMemory()
            statusMessage = "桌面已就绪"
            phase = .streaming
            if presentWindow { focus() }
            await controller.desktopWorkspace?.resumeSession()
        } catch {
            if isCurrent { stop(failure: error.localizedDescription) }
        }
    }

    /// The host owns the staged jar. Closing a single pane must neither cancel
    /// a sibling's upload nor remove the source for a later launch.
    private func stageDesktopServer(_ localPath: String) async throws {
        guard isCurrent, !Task.isCancelled else { throw CancellationError() }
        if let desktopUpload { return try await desktopUpload.value }
        let remotePath = ADBManager.mirrorServerPath(id: id)
        shouldRemoveServer = true
        let upload = Task { [adb, device] in
            try await adb.pushServer(serial: device.serial, transportId: device.transportId,
                                     localPath: localPath, remotePath: remotePath)
        }
        desktopUpload = upload
        do { try await upload.value }
        catch {
            desktopUpload = nil
            throw error
        }
    }

    func launch(presentWindow: Bool = true, powerOn: Bool = true) async {
        self.presentWindow = presentWindow
        guard isCurrent, let clipboard = owner?.clipboard else { return }
        if let configuration = desktopHost {
            await launchDesktopHost(configuration)
            return
        }
        let launchControl = !options.readOnlyMode
        let launchClipboard = options.clipboardAllowed
        audioStatus = options.isAudioEnabled ? (initiallyMuted ? "静音" : "开启") : "关闭"
        if desktopParent == nil, !(await prepareVideoCodec()) { return }
        let telemetryAccumulator = self.telemetryAccumulator

        do {
            // 1. 推送 scrcpy-server.jar
            guard let server else {
                stop(failure: "未找到完整的 scrcpy 服务包，请检查兼容设置或重新安装")
                return
            }

            let serverRemotePath = ADBManager.mirrorServerPath(id: id)
            if let desktopParent, let app = projection?.app {
                async let info = adb.desktopLaunchInfo(app, on: device)
                async let staged: Void = desktopParent.stageDesktopServer(server.desktop.path)
                guard await prepareVideoCodec() else { return }
                try await staged
                desktopLaunchInfo = await info
                desktopLaunchOrientation = desktopLaunchInfo?.orientation
            } else {
                shouldRemoveServer = true
                let archive = isDesktop && device.isWifi ? server.desktop : server.stock
                try await adb.pushServer(serial: device.serial, transportId: device.transportId,
                                         localPath: archive.path, remotePath: serverRemotePath)
            }
            guard isCurrent, !Task.isCancelled else { return }

            let scid = UInt32.random(in: 0x10000000...0x7FFFFFFF)
            let socketName = String(format: "scrcpy_%08x", scid)

            // 2. 构建解码流水线与音频输出
            let targetVideoCodec: VideoCodec = (options.selectedCodec == "h265") ? .h265 : .h264
            let parser = AnnexBParser(codec: targetVideoCodec)
            let gate = isDesktop ? desktopVideoGate : nil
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
                controlEnabled: launchControl,
                inputLease: displayLease,
                independentVideo: isDesktop, wirelessDesktop: isDesktop && device.isWifi
            )
            if let gate {
                connection.admitVideoPacket = { bytes, config, keyFrame in
                    telemetryAccumulator.recordVideoBytes(bytes, config: config)
                    return gate.accepts(config: config, keyFrame: keyFrame)
                }
                connection.onDesktopVideoData = { packet, referenceOnly, picture in
                    parser.parsePacket(packet) { gate.decode($0, referenceOnly: referenceOnly, picture: picture) }
                }
            } else {
                connection.onVideoData = { chunk in
                    telemetryAccumulator.recordVideoBytes(chunk.count)
                    parser.parsePacket(chunk)
                }
            }

            if let audioP = localAudioPlayer {
                connection.onAudioData = { chunk in
                    audioP.enqueue(data: chunk)
                }
            }

            connection.onDeviceMessage = { [weak self] msg in
                if case .desktopNetwork(let sequence, let rate) = msg {
                    let received = ContinuousClock.now
                    Task { @MainActor [weak self] in
                        guard let self, self.isDesktop, self.isCurrent, self.device.isWifi else { return }
                        self.desktopRoot.desktopNetwork.receive(from: self, sequence: sequence, bitrate: rate, at: received)
                    }
                    return
                }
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

            self.audioPlayer = localAudioPlayer
            self.connection = connection

            if desktopParent != nil {
                await MetalRenderer.prewarm().value
                guard isCurrent, !Task.isCancelled else { return }
            }
            let winController = MirrorWindowController(
                serial: device.serial,
                deviceName: title,
                projection: projection,
                width: isDesktop ? (options.appDisplay?.oriented.width ?? 1920) : 720,
                height: isDesktop ? (options.appDisplay?.oriented.height ?? 1080) : 1600,
                isReadOnly: options.readOnlyMode,
                isAudioEnabled: options.isAudioEnabled,
                layout: options.layout ?? .init(),
                embedded: desktopParent != nil
            )
            self.mirrorWindowController = winController
            winController.bind(to: self)
            if let recoveryFrame { winController.window?.setFrame(recoveryFrame, display: false) }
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

            let desktop = isDesktop
            let decoder = installDecoder(in: winController)
            if gate == nil {
                parser.onSampleBuffer = { [weak decoder] in decoder?.decode(sampleBuffer: $0) }
            }

            parser.onFormatDescription = { [weak winController, weak decoder] formatDesc in
                let dim = CMVideoFormatDescriptionGetDimensions(formatDesc)
                print("📐 [Session] 提取到视频格式描述: \(dim.width)x\(dim.height)")
                telemetryAccumulator.recordResolution(width: Int(dim.width), height: Int(dim.height))
                if gate == nil { decoder?.updateFormatDescription(formatDesc) }
                guard !desktop else { return }
                DispatchQueue.main.async {
                    winController?.updateResolution(width: Int(dim.width), height: Int(dim.height))
                }
            }

            winController.attachConnection(connection)

            connection.onDeviceName = { [weak self] name, codec, w, h in
                print("🎉 [Session] 成功握手设备: \(name) (\(codec), \(w)x\(h))")
                telemetryAccumulator.recordResolution(width: w, height: h)
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent, w > 0, h > 0 else { return }
                    if !desktop { self.mirrorWindowController?.updateResolution(width: w, height: h) }
                    self.startup.hasDisplay = true
                    self.finishStartupIfReady()
                }
            }

            connection.onControlReady = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent else { return }
                    self.startup.hasControl = true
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
            if let projection, projection.screen == .muMuNative {
                guard let service = owner?.appService else { return }
                statusMessage = "正在连接 MuMu 独立屏…"
                let display: Int
                if let target = projection.existingMuMuTarget {
                    guard target.app.id == projection.app.id else { throw ADBError.commandFailed("独立屏目标已变化") }
                    display = try await service.existingMuMuDisplay(for: target, on: device)
                } else {
                    display = try await service.openMuMuDisplay(projection.app, on: device,
                                                               restartDisplay: projection.restartDisplay)
                }
                guard isCurrent else { return }
                displayID = display
                appLaunchSent = true
                watchMuMuDisplay(display, app: projection.app)
            }
            connection.armChannelTimeout()
            statusMessage = "正在等待视频首帧和设备连接…"
            // Native MuMu sessions have already waited for unlock above. The
            // virtual path launches its app after the server creates a display.
            var timeout: Duration = projection == nil ? .seconds(12) : .seconds(30)
            if projection?.screen == .muMuVirtual, case .muMu = projection?.app.space {
                timeout = .seconds(90)
            }
            startupTimeout = Task { @MainActor [weak self, timeout] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self, self.isCurrent, !self.isStreaming else { return }
                if self.projection?.screen == .muMuNative {
                    self.serverFailed("等待 MuMu 独立屏画面或控制通道超时，请降低分辨率或改用虚拟屏")
                } else if let app = self.projection?.app {
                    self.serverFailed("未能在虚拟屏打开「\(app.name)」，请检查副屏支持或降低分辨率后重试")
                } else {
                    self.serverFailed(self.hasReceivedFirstFrame ? "控制通道连接超时" : "等待视频首帧超时")
                }
            }

            shouldRemoveServer = true
            let proc = try await adb.executeServer(
                serial: device.serial,
                transportId: device.transportId,
                desktopServer: desktopParent.map { (host: $0.id, pane: id) },
                serverRemotePath: serverRemotePath,
                version: server.version.rawValue,
                sessionID: id,
                appDisplay: projection != nil,
                muMuDisplayID: projection?.screen == .muMuNative ? displayID : nil,
                localIME: projection?.screen != .muMuVirtual,
                virtualDisplay: options.appDisplay.map {
                    let size = winController.initialDesktopResolution() ?? $0.oriented
                    return VirtualDisplaySpec(width: size.width, height: size.height, dpi: $0.dpi, flexible: isDesktop)
                },
                maxSize: options.encodingLimit,
                bitRate: options.selectedBitrate,
                maxFps: options.selectedFps,
                control: launchControl,
                powerOn: projection == nil && powerOn,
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
                    if self.isDesktop { self.checkDesktopHealth() }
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
                    if self.isDesktop && self.device.isWifi { self.desktopRoot.desktopNetwork.tick(self.desktopRoot) }
                }
            }

        } catch {
            guard isCurrent else { return }
            if case ADBError.appUserChanged = error {
                owner?.appUserChanged(on: device)
            } else if recoveringDesktop {
                serverFailed("重新连接失败，\(error.localizedDescription)")
            } else {
                stop(failure: "启动失败，\(error.localizedDescription)")
            }
        }
    }

    private func updateMuMuApps(_ stack: MuMuAppStack?) {
        guard muMuApps != stack || foregroundCheckFailed else { return }
        foregroundCheckFailed = false
        let changed = muMuApps?.foreground?.id != stack?.foreground?.id
        muMuApps = stack
        refreshAppPreferences()
        mirrorWindowController?.setAppSwitchAvailable(stack?.canSwitch == true)
        if changed {
            displayLease?.invalidate()
            mirrorWindowController?.mtkView.endManualInput()
            mirrorWindowController?.updateDeviceName(title)
            owner?.objectWillChange.send()
        }
    }

    private func watchMuMuDisplay(_ display: Int, app: AndroidApp) {
        let native = projection?.screen == .muMuNative
        displayWatch = Task { [weak self, device, adb, displayLease] in
            var missingDisplay = 0
            while !Task.isCancelled {
                let started = ContinuousClock.now
                do {
                    let stack = try await adb.muMuAppStack(app, on: device, display: display, native: native)
                    guard !Task.isCancelled, let self, self.isCurrent else { return }
                    missingDisplay = 0
                    if self.instanceTask == nil {
                        let previous = self.muMuApps
                        self.updateMuMuApps(stack)
                        displayLease?.confirm(checkedAt: started)
                        self.finishStartupIfReady()
                        let recentInput = self.lastMuMuInput.map { $0 >= started - .seconds(4) } ?? false
                        if let previous, let redirect = stack.redirect(from: previous, recentInput: recentInput) {
                            self.switchMuMuApp(to: redirect, automatic: true)
                        } else if recentInput, let input = self.lastMuMuInput, let previous,
                                  stack.foreground?.id == previous.foreground?.id,
                                  let target = try? await adb.reusedMuMuTarget(in: stack, after: input, on: device),
                                  !Task.isCancelled, self.lastMuMuInput == input, previous.targets.contains(target) {
                            self.switchMuMuApp(to: target, automatic: true)
                        }
                    }
                } catch {
                    guard !Task.isCancelled, let self, self.isCurrent else { return }
                    displayLease?.invalidate()
                    self.foregroundCheckFailed = true
                    self.applyAppInput(false)
                    if case ADBError.appUserChanged = error {
                        owner?.appUserChanged(on: device)
                        return
                    }
                    // A transient read error or a missing resumed activity does
                    // not mean Android closed the window.
                    missingDisplay = error is MuMuDisplayMismatch ? missingDisplay + 1 : 0
                    if native && missingDisplay >= 3 {
                        stop(failure: error.localizedDescription)
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }

    private func finishStartupIfReady() {
        guard isCurrent, !isStreaming, activeProcess?.isRunning == true else { return }
        if let app = projection?.app, !appLaunchSent {
            guard let displayID, connection != nil, startup.claim() else { return }
            statusMessage = "正在虚拟屏启动「\(appTitle ?? app.title)」…"
            launchInstance(app, display: displayID, restart: false)
            return
        }
        guard hasReceivedFirstFrame, options.readOnlyMode || startup.hasControl, displayLease?.isValid != false else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        phase = .streaming
        if isDesktop {
            desktopRetry.connected()
            desktopRoot.rememberDesktopBoot()
            mirrorWindowController?.scheduleDesktopResize()
            // Even minimized restores need a decoded first frame to finish startup.
            applyDesktopVisibility()
        }
        updateStreamingStatus()
        if let desktopParent, let app = projection?.app {
            canvas?.refreshTitles()
            desktopParent.mirrorWindowController?.desktopWorkspace?.record(app.name, desktopRetry.attempt == 0 ? "已打开窗口" : "连接已恢复", symbol: "macwindow")
        }
        if presentWindow, let owner {
            let frames = owner.sessions.values.compactMap { other in
                other !== self && other.isStreaming ? other.mirrorWindowController?.window?.frame : nil
            }
            if recoveryFrame == nil { mirrorWindowController?.avoidOverlap(with: frames) }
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
        if let desktopParent { activateDesktopPane(); desktopParent.focus(); return }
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
        if replacement != nil || recoveringDesktop { return "取消重连" }
        if restartPending { return "取消重启" }
        if phase == .starting { return "取消连接" }
        if phase == .stopping { return "停止中" }
        if desktopParent != nil { return "关闭此窗口" }
        if isDesktop { return "关闭远程桌面" }
        guard let app = projection?.app, let owner else { return "停止投屏" }
        switch owner.appOptions(for: device, app: app).closePolicy {
        case .mirrorOnly: return "仅停止投屏"
        case .stopApp: return "停止投屏并关闭应用"
        case .ask: return "停止投屏…"
        }
    }

    /// Only explicit, interactive closes may request a force-stop. Internal stops
    /// (transport changes, retries, switching modes, shutdown) never consult preferences.
    func requestUserStop(confirmAppClose: Bool = false) {
        guard let owner, canStop else { return }
        guard projection != nil, !isDesktop, isStreaming else {
            if !confirmAppClose { stop() }
            return
        }
        if !canStopProjectedApp, let app = projection?.app,
           confirmAppClose || owner.appOptions(for: device, app: app).closePolicy != .mirrorOnly {
            let alert = NSAlert()
            alert.messageText = "无法确认「\(app.title)」正在前台运行"
            alert.informativeText = "如需关闭应用，请先切回原应用。仅停止投屏不会强制停止任何应用。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "仅停止投屏")
            if alert.runModal() == .alertSecondButtonReturn, isCurrent { stop() }
            return
        }
        owner.requestAppWindowStop(on: device, single: self, confirmAppClose: confirmAppClose)
    }

    func stop(failure: String? = nil) {
        appStopTask?.cancel()
        if replacement != nil {
            replacement = nil
            desktopParent?.canvas?.detach(self)
        }
        beginStop(failure: failure, closeApp: false)
    }

    func stopAfterUserChoice(closeApp: Bool) {
        guard canStop else { return }
        beginStop(failure: nil, closeApp: closeApp && !isDesktop && isStreaming && isCurrent && projection != nil)
    }

    private func beginStop(failure: String?, closeApp: Bool) {
        owner?.cancelRestart(self)
        guard phase != .stopping else { return }
        if closeApp, let projection {
            let busy = instanceTask != nil
            appStopTask = Task { [self] in
                try Task.checkCancellation()
                guard !busy, let displayID, let owner, owner.isBound(self), owner.canManageApps(on: device),
                      !owner.packageOperations.contains(device.id) else {
                    throw ADBError.commandFailed("应用正在操作中或设备连接已变化")
                }
                try await adb.stopProjectedInstance(projection.app, on: device, display: displayID,
                                                    muMuNative: projection.screen == .muMuNative,
                                                    installation: installationAtLaunch)
            }
        }
        // Capture stacking before stopping children detaches their views.
        if desktopHost != nil { canvas?.saveSession() }
        if isDesktop && device.isWifi { desktopRoot.desktopNetwork.clear(id) }
        phase = .stopping
        let panes = desktopChildren
        for pane in panes { pane.stop() }
        pressureSource?.cancel()
        pressureSource = nil
        if desktopParent != nil {
            reclaimTask?.cancel()
            reclaimTask = nil
            desktopSnapshot.purge()
            desktopEncoder.cancel()
            desktopVideoGate.detach()
        }
        if replacement == nil { desktopParent?.canvas?.detach(self) }
        else { desktopParent?.canvas?.refreshTitles() }
        hasControlChannel = false
        let launch = launchTask
        launchTask = nil
        launch?.cancel()
        desktopUpload?.cancel()
        bootCheck?.cancel()
        let instance = instanceTask
        instance?.cancel()
        startupTimeout?.cancel()
        telemetryTask?.cancel()
        cancelDisplayWatch()
        displayLease?.invalidate()

        audioPlayer?.stopAsync()
        audioPlayer = nil
        let controller = mirrorWindowController
        mirrorWindowController = nil
        desktopOwner?.desktopResources.retired(controller, kind: "窗口控制器")
        controller?.teardown()
        if let window = controller?.window, window.isVisible || window.isMiniaturized {
            controller?.close()
        }
        // The remote display must still exist while checking its owner. The Mac
        // window and input are already detached, and the session still owns its slot.
        if appStopTask == nil && borrowedTasks.isEmpty { closeStream() }
        let process = activeProcess
        if projection == nil, let process, process.isRunning { process.terminate() }
        activeProcess = nil

        // Keep the device slot until startup has unwound, including any late process handle.
        cleanupTask = Task { [self] in
            await launch?.value
            await instance?.value
            for pane in panes { await pane.cleanupTask?.value }
            var finalFailure = failure
            if let task = appStopTask {
                let timeout = Task {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { task.cancel() }
                }
                do {
                    try await task.value
                } catch {
                    if owner?.isBound(self) == true {
                        let detail = task.isCancelled ? "操作超时或已取消" : error.localizedDescription
                        finalFailure = "投屏已停止，未能确认应用已关闭。\(detail)"
                    }
                }
                timeout.cancel()
                appStopTask = nil
            }
            if !borrowedTasks.isEmpty, let displayID, let original = projection?.app, owner?.isBound(self) == true {
                do {
                    try await adb.returnMuMuTasks(borrowedTasks, from: displayID, original: original, on: device)
                } catch {
                    print("[Mirror] 无法将移入虚拟屏的任务送回原屏幕，\(error.localizedDescription)")
                }
            }
            if connection != nil { closeStream() }
            // Closing the control socket asks scrcpy to release this virtual display.
            // A killed host adb process may exit before Android finishes that release.
            if projection != nil, let process, process.isRunning {
                let deadline = ContinuousClock.now + .milliseconds(1500)
                while process.isRunning && ContinuousClock.now < deadline && owner?.isBound(self) == true {
                    try? await Task.sleep(for: .milliseconds(30))
                }
                if process.isRunning { process.terminate() }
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
            if shouldRemoveServer, owner?.isBound(self) == true {
                do { try await adb.removeMirrorServer(from: device, id: id) }
                catch { print("[Mirror] 清理服务文件失败: \(error.localizedDescription)") }
            }
            owner?.didFinish(self, failure: finalFailure)
            cleanupTask = nil
        }
    }

    private func closeStream() {
        desktopOwner?.desktopResources.retired(connection, kind: "视频连接")
        desktopOwner?.desktopResources.retired(currentDecoder, kind: "解码器")
        connection?.stop()
        connection = nil
        currentDecoder?.invalidateAsync()
        currentDecoder = nil
    }
}
