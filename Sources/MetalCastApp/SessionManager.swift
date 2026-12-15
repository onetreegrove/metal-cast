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
    private var hasDecodedFrame = false
    private var latencySumMs: Double = 0
    private var width: Int = 0
    private var height: Int = 0

    func recordVideoBytes(_ count: Int) {
        lock.lock()
        videoBytes += count
        lock.unlock()
    }

    func recordDecodedFrame(latencyMs: Double) -> Bool {
        lock.lock()
        decodedFrames += 1
        latencySumMs += latencyMs
        let first = !hasDecodedFrame
        hasDecodedFrame = true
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
public final class SessionManager: ObservableObject {
    public static let shared = SessionManager()

    @Published public var devices: [ADBDevice] = []
    @Published public var selectedDevice: ADBDevice?
    @Published public var discoveredWirelessDevices: [DiscoveredWirelessDevice] = []
    @Published public var isScanningWireless = false
    @Published public var isPairingWireless = false
    @Published public var isSwitchingWireless = false
    private var wirelessScanDepth = 0
    @Published public private(set) var isRunning = false
    @Published public private(set) var isStreaming = false
    private var receivedFrame = false
    private var controlReady = false
    private var screenOffWhenReady = false
    private var startupTimeout: Task<Void, Never>?
    private var audioStatus = "关闭"
    @Published public private(set) var mirroringSerial: String?
    @Published public private(set) var liveTelemetry = LiveStreamTelemetry()
    @Published public private(set) var wirelessEndpointHistory = WirelessEndpointSnapshot()
    @Published public var statusMessage = "就绪"

    private enum PrefKey {
        static let selectedResolution = "MetalCast.Pref.selectedResolution"
        static let selectedFps = "MetalCast.Pref.selectedFps"
        static let selectedBitrate = "MetalCast.Pref.selectedBitrate"
        static let selectedCodec = "MetalCast.Pref.selectedCodec"
        static let isAudioEnabled = "MetalCast.Pref.isAudioEnabled"
        static let screenOffOnStart = "MetalCast.Pref.screenOffOnStart"
        static let stayAwake = "MetalCast.Pref.stayAwake"
        static let alwaysOnTop = "MetalCast.Pref.alwaysOnTop"
        static let audioVolume = "MetalCast.Pref.audioVolume"
        static let audioSource = "MetalCast.Pref.audioSource"
        static let audioDuplicate = "MetalCast.Pref.audioDuplicate"
        static let clipboardSyncEnabled = "MetalCast.Pref.clipboardSyncEnabled"
        static let powerOffOnClose = "MetalCast.Pref.powerOffOnClose"
        static let showTouches = "MetalCast.Pref.showTouches"
        static let readOnlyMode = "MetalCast.Pref.readOnlyMode"
        static let captureOrientation = "MetalCast.Pref.captureOrientation"
        static let rightClickAction = "MetalCast.Pref.rightClickAction"
        static let invertScroll = "MetalCast.Pref.invertScroll"
        static let screenshotCopyOnly = "MetalCast.Pref.screenshotCopyOnly"
        static let screenshotDirectoryPath = "MetalCast.Pref.screenshotDirectoryPath"
    }

    @Published public var selectedResolution: UInt16 = 0 { // 0 = 原生
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(Int(selectedResolution), forKey: PrefKey.selectedResolution)
        }
    }
    @Published public var selectedFps: UInt16 = 0 {        // 0 = 自适应
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(Int(selectedFps), forKey: PrefKey.selectedFps)
        }
    }
    @Published public var selectedBitrate: UInt32 = 16_000_000 {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(Int(selectedBitrate), forKey: PrefKey.selectedBitrate)
        }
    }
    @Published public var selectedCodec: String = "h264" { // "h264" 或 "h265"
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(selectedCodec, forKey: PrefKey.selectedCodec)
        }
    }
    @Published public var isAudioEnabled: Bool = true {    // 低延迟音频转发开关
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(isAudioEnabled, forKey: PrefKey.isAudioEnabled)
        }
    }
    @Published public var screenOffOnStart: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(screenOffOnStart, forKey: PrefKey.screenOffOnStart)
        }
    }
    @Published public var stayAwake: Bool = true {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(stayAwake, forKey: PrefKey.stayAwake)
        }
    }
    @Published public var alwaysOnTop: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(alwaysOnTop, forKey: PrefKey.alwaysOnTop)
            mirrorWindowController?.setAlwaysOnTop(alwaysOnTop)
        }
    }
    @Published public var audioVolume: Float = 1.0 {
        didSet {
            let clamped = max(0, min(1, audioVolume))
            if clamped != audioVolume {
                audioVolume = clamped
                return
            }
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(clamped, forKey: PrefKey.audioVolume)
            audioPlayer?.volume = clamped
        }
    }
    @Published public var audioSource: MirrorAudioSource = .output {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(audioSource.rawValue, forKey: PrefKey.audioSource)
        }
    }
    @Published public var audioDuplicate: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(audioDuplicate, forKey: PrefKey.audioDuplicate)
        }
    }
    @Published public var clipboardSyncEnabled: Bool = true {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(clipboardSyncEnabled, forKey: PrefKey.clipboardSyncEnabled)
            if isRunning && !activeSessionReadOnly && oldValue != clipboardSyncEnabled {
                stopMirroring(finalStatus: "剪贴板设置已更改，请重新投屏")
            }
        }
    }
    @Published public var powerOffOnClose: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(powerOffOnClose, forKey: PrefKey.powerOffOnClose)
        }
    }
    @Published public var showTouches: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(showTouches, forKey: PrefKey.showTouches)
        }
    }
    @Published public var readOnlyMode: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(readOnlyMode, forKey: PrefKey.readOnlyMode)
            if isRunning && oldValue != readOnlyMode {
                stopMirroring(finalStatus: "只读设置已更改，请重新投屏")
            }
        }
    }
    @Published public var captureOrientation: MirrorCaptureOrientation = .auto {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(captureOrientation.rawValue, forKey: PrefKey.captureOrientation)
        }
    }
    @Published public var rightClickAction: MirrorRightClickAction = .back {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(rightClickAction.rawValue, forKey: PrefKey.rightClickAction)
            mirrorWindowController?.applyLiveInputPreferences(rightClickAction: rightClickAction, invertScroll: invertScroll)
        }
    }
    @Published public var invertScroll: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(invertScroll, forKey: PrefKey.invertScroll)
            mirrorWindowController?.applyLiveInputPreferences(rightClickAction: rightClickAction, invertScroll: invertScroll)
        }
    }
    @Published public var screenshotCopyOnly: Bool = false {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(screenshotCopyOnly, forKey: PrefKey.screenshotCopyOnly)
        }
    }
    @Published public var screenshotDirectoryPath: String = "" {
        didSet {
            guard !isRestoringPreferences else { return }
            UserDefaults.standard.set(screenshotDirectoryPath, forKey: PrefKey.screenshotDirectoryPath)
        }
    }

    public var hasValidCustomScreenshotDirectory: Bool {
        let trimmed = screenshotDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDir) && isDir.boolValue
    }

    public var resolvedScreenshotDirectoryURL: URL {
        if hasValidCustomScreenshotDirectory {
            let trimmed = screenshotDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
            return URL(fileURLWithPath: trimmed)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    public var screenshotDirectoryDisplayName: String {
        guard hasValidCustomScreenshotDirectory else { return "桌面 (Desktop)" }
        let trimmed = screenshotDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed as NSString).abbreviatingWithTildeInPath
    }

    private let wirelessEndpointStore = WirelessEndpointStore()
    private var isRestoringPreferences = false
    private var activeSessionReadOnly = false

    private var activeConnection: ScrcpyConnection?
    private var activeProcess: Process?
    private var mirrorWindowController: MirrorWindowController?
    @Published private(set) var autoClickActive = false
    func stopAutoClick() { mirrorWindowController?.stopAutoClick() }
    private var currentSocketName: String?
    private var currentSerial: String?
    private var currentParser: AnnexBParser?
    private var currentDecoder: VTDecoder?
    private var audioPlayer: AudioPlayer?
    private var deviceTracker: ADBDeviceTracker?
    private var trackingTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var isStartingTracking = false
    private var sessionGeneration: UInt64 = 0

    public init() {
        restorePreferences()
    }

    private func restorePreferences() {
        isRestoringPreferences = true
        defer { isRestoringPreferences = false }

        let defaults = UserDefaults.standard
        selectedResolution = loadUInt16(PrefKey.selectedResolution, from: defaults, default: 0)
        selectedFps = loadUInt16(PrefKey.selectedFps, from: defaults, default: 0)
        selectedBitrate = loadUInt32(PrefKey.selectedBitrate, from: defaults, default: 16_000_000)
        if let codec = defaults.string(forKey: PrefKey.selectedCodec), codec == "h264" || codec == "h265" {
            selectedCodec = codec
        }
        isAudioEnabled = loadBool(PrefKey.isAudioEnabled, from: defaults, default: true)
        screenOffOnStart = loadBool(PrefKey.screenOffOnStart, from: defaults, default: false)
        stayAwake = loadBool(PrefKey.stayAwake, from: defaults, default: true)
        alwaysOnTop = loadBool(PrefKey.alwaysOnTop, from: defaults, default: false)
        audioVolume = max(0, min(1, loadFloat(PrefKey.audioVolume, from: defaults, default: 1.0)))
        audioSource = defaults.string(forKey: PrefKey.audioSource)
            .flatMap(MirrorAudioSource.init(rawValue:)) ?? .output
        audioDuplicate = loadBool(PrefKey.audioDuplicate, from: defaults, default: false)
        clipboardSyncEnabled = loadBool(PrefKey.clipboardSyncEnabled, from: defaults, default: true)
        powerOffOnClose = loadBool(PrefKey.powerOffOnClose, from: defaults, default: false)
        showTouches = loadBool(PrefKey.showTouches, from: defaults, default: false)
        readOnlyMode = loadBool(PrefKey.readOnlyMode, from: defaults, default: false)
        captureOrientation = defaults.string(forKey: PrefKey.captureOrientation)
            .flatMap(MirrorCaptureOrientation.init(rawValue:)) ?? .auto
        rightClickAction = defaults.string(forKey: PrefKey.rightClickAction)
            .flatMap(MirrorRightClickAction.init(rawValue:)) ?? .back
        invertScroll = loadBool(PrefKey.invertScroll, from: defaults, default: false)
        screenshotCopyOnly = loadBool(PrefKey.screenshotCopyOnly, from: defaults, default: false)
        screenshotDirectoryPath = defaults.string(forKey: PrefKey.screenshotDirectoryPath) ?? ""
        wirelessEndpointHistory = wirelessEndpointStore.load()
    }

    private func loadBool(_ key: String, from defaults: UserDefaults, default fallback: Bool) -> Bool {
        defaults.object(forKey: key) != nil ? defaults.bool(forKey: key) : fallback
    }

    private func loadFloat(_ key: String, from defaults: UserDefaults, default fallback: Float) -> Float {
        defaults.object(forKey: key) != nil ? defaults.float(forKey: key) : fallback
    }

    private func loadUInt16(_ key: String, from defaults: UserDefaults, default fallback: UInt16) -> UInt16 {
        defaults.object(forKey: key) != nil ? UInt16(clamping: max(0, defaults.integer(forKey: key))) : fallback
    }

    private func loadUInt32(_ key: String, from defaults: UserDefaults, default fallback: UInt32) -> UInt32 {
        defaults.object(forKey: key) != nil ? UInt32(clamping: max(0, defaults.integer(forKey: key))) : fallback
    }

    private func resolveServerPath() -> String? {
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

    public func startDeviceTrackingIfNeeded() async {
        guard trackingTask == nil && !isStartingTracking else { return }
        isStartingTracking = true
        defer { isStartingTracking = false }
        do {
            // Reuse the shared ADBDeviceTracker owned by ADBFileService to avoid duplicate track-devices connections.
            let tracker = try await ADBFileService.shared.ensureTrackerStarted()
            self.deviceTracker = tracker
            let stream = await tracker.events()
            guard trackingTask == nil else { return }

            trackingTask = Task { [weak self] in
                for await event in stream {
                    guard let self else { break }
                    switch event {
                    case .snapshot(_, let list, _):
                        self.applyDeviceList(list)
                    case .disconnected(_, let reason):
                        self.devices = []
                        self.selectedDevice = nil
                        self.statusMessage = "ADB 设备跟踪已断开: \(reason)"
                    }
                }
            }
        } catch {
            self.statusMessage = error.localizedDescription
        }
    }

    public func refreshDevices(updateStatusMessage: Bool = true, includeWirelessScan: Bool = true) async {
        await startDeviceTrackingIfNeeded()
        do {
            let list: [ADBDevice]
            if let tracker = deviceTracker {
                list = try await tracker.refreshOnce().devices
            } else {
                list = try await ADBManager.shared.getDevices()
            }
            applyDeviceList(list)
            if updateStatusMessage {
                self.statusMessage = "扫描完成: 发现 \(list.count) 台设备"
            }
        } catch {
            if updateStatusMessage {
                self.statusMessage = "扫描设备失败: \(error.localizedDescription)"
            }
        }
        if includeWirelessScan {
            await scanWirelessDevices()
        }
    }

    private func applyDeviceList(_ list: [ADBDevice]) {
        self.devices = list
        if let current = selectedDevice {
            selectedDevice = list.first(where: { $0.id == current.id })
                ?? list.first(where: { $0.serial == current.serial && $0.state == .device })
        } else {
            selectedDevice = list.first(where: { $0.state == .device })
        }
    }

    public enum WirelessPairOutcome: Sendable, Equatable {
        case failed(String)
        case pairedOnly(address: String, hostIP: String, message: String)
        case pairedAndConnected(address: String, connectedTarget: String)

        public var didPair: Bool {
            switch self {
            case .failed: return false
            case .pairedOnly, .pairedAndConnected: return true
            }
        }

        public var didConnect: Bool {
            if case .pairedAndConnected = self { return true }
            return false
        }
    }

    @discardableResult
    private func performWirelessScan() async -> [DiscoveredWirelessDevice] {
        wirelessScanDepth += 1
        isScanningWireless = true
        defer {
            wirelessScanDepth = max(0, wirelessScanDepth - 1)
            isScanningWireless = wirelessScanDepth > 0
        }

        do {
            let list = try await ADBManager.shared.getMdnsServices()
            self.discoveredWirelessDevices = list
            return list
        } catch {
            print("⚠️ [Session] 扫描无线设备失败: \(error.localizedDescription)")
            return []
        }
    }

    public func scanWirelessDevices() async {
        guard !isScanningWireless else { return }
        await performWirelessScan()
    }

    public func rememberWirelessConnectEndpoint(ip: String, port: Int) {
        if let updated = wirelessEndpointStore.saveConnectEndpoint(ip: ip, port: port) {
            wirelessEndpointHistory = updated
        }
    }

    public func rememberWirelessPairEndpoint(ip: String, port: Int) {
        if let updated = wirelessEndpointStore.savePairEndpoint(ip: ip, port: port) {
            wirelessEndpointHistory = updated
        }
    }

    @discardableResult
    public func connectWifi(ip: String, port: Int = 5555) async -> Bool {
        guard let endpoint = WirelessEndpoint(ip: ip, port: port) else {
            statusMessage = "Wi-Fi 连接地址或端口无效"
            return false
        }
        let target = ADBManager.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port)
        do {
            statusMessage = "正在通过 Wi-Fi 连接 \(target) ..."
            let success = try await ADBManager.shared.connectWifi(ip: endpoint.ip, port: endpoint.port)
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            if success {
                rememberWirelessConnectEndpoint(ip: endpoint.ip, port: endpoint.port)
                if let matched = devices.first(where: { $0.serial == target && $0.state == .device }) {
                    selectedDevice = matched
                }
                statusMessage = "Wi-Fi 连接成功: \(target)"
                return true
            } else {
                statusMessage = "Wi-Fi 连接未响应，请检查手机 IP 与端口"
                return false
            }
        } catch {
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            statusMessage = "Wi-Fi 连接失败: \(error.localizedDescription)"
            return false
        }
    }

    public func pairAndConnectWirelessDevice(address: String, code: String) async -> WirelessPairOutcome {
        guard !isPairingWireless else {
            return .failed("当前已有无线配对任务正在进行中，请稍候")
        }

        isPairingWireless = true
        defer { isPairingWireless = false }

        let normalizedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairedHostIP = DiscoveredWirelessDevice.parseEndpoint(normalizedAddress).ip
        let previousOnlineSerials = Set(devices.filter { $0.state == .device }.map(\.serial))

        statusMessage = "正在配对设备 \(normalizedAddress) ..."
        do {
            let res = try await ADBManager.shared.pairDeviceDetailed(address: normalizedAddress, code: normalizedCode)
            guard res.success else {
                let detail = res.message.isEmpty ? "请核对配对地址与 6 位配对码" : res.message
                let msg = "配对失败: \(detail)"
                statusMessage = msg
                return .failed(msg)
            }

            if let endpoint = WirelessEndpoint(address: normalizedAddress) {
                rememberWirelessPairEndpoint(ip: endpoint.ip, port: endpoint.port)
            }

            statusMessage = "配对成功，正在自动扫描并连接无线调试端口..."
            let retryDelaysNs: [UInt64] = [450_000_000, 750_000_000, 900_000_000]
            var lastConnectError: Error?

            for attemptIndex in retryDelaysNs.indices {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: retryDelaysNs[attemptIndex])
                try Task.checkCancellation()

                await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                if let autoConnected = ADBDevice.selectAutoConnectedDevice(
                    from: devices,
                    pairedHostIP: pairedHostIP,
                    pairedGuid: res.pairedGuid,
                    previousOnlineSerials: previousOnlineSerials
                ) {
                    selectedDevice = autoConnected
                    let services = await performWirelessScan()
                    if let endpoint = DiscoveredWirelessDevice.endpointForOnlineDevice(
                        serial: autoConnected.serial, pairedGuid: res.pairedGuid, services: services
                    ) {
                        rememberWirelessConnectEndpoint(ip: endpoint.ip, port: endpoint.port)
                    }
                    statusMessage = "🎉 配对并自动连接成功: \(autoConnected.serial)"
                    return .pairedAndConnected(address: normalizedAddress, connectedTarget: autoConnected.serial)
                }

                let services = await performWirelessScan()
                if let candidate = DiscoveredWirelessDevice.selectConnectCandidate(
                    from: services,
                    pairedHostIP: pairedHostIP,
                    pairedGuid: res.pairedGuid
                ) {
                    statusMessage = "已发现无线端口 \(candidate.address)，正在自动连接..."
                    let target = ADBManager.formatEndpointTarget(ip: candidate.ip, port: candidate.port)
                    var connected = false
                    do {
                        connected = try await ADBManager.shared.connectWifi(ip: candidate.ip, port: candidate.port)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastConnectError = error
                    }
                    await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)

                    let matchedDevice = devices.first(where: { $0.serial == target && $0.state == .device })
                        ?? ADBDevice.selectAutoConnectedDevice(
                            from: devices,
                            pairedHostIP: pairedHostIP,
                            pairedGuid: res.pairedGuid,
                            previousOnlineSerials: previousOnlineSerials
                        )
                    if connected || matchedDevice != nil {
                        rememberWirelessConnectEndpoint(ip: candidate.ip, port: candidate.port)
                        if let matchedDevice {
                            selectedDevice = matchedDevice
                        }
                        await performWirelessScan()
                        let finalTarget = matchedDevice?.serial ?? target
                        statusMessage = "🎉 配对并自动连接成功: \(finalTarget)"
                        return .pairedAndConnected(address: normalizedAddress, connectedTarget: finalTarget)
                    }
                    if let lastConnectError, lastConnectError.localizedDescription.contains("尚未授权") {
                        break
                    }
                }
            }

            let errorDetail = lastConnectError.map { "（\($0.localizedDescription)）" } ?? ""
            let message = "已完成配对 \(normalizedAddress)，但暂未自动连入调试端口\(errorDetail)；请核对列表刷新结果或手动输入连接端口"
            statusMessage = message
            return .pairedOnly(address: normalizedAddress, hostIP: pairedHostIP, message: message)
        } catch is CancellationError {
            let msg = "已取消无线配对"
            statusMessage = msg
            return .failed(msg)
        } catch {
            let msg = "配对异常: \(error.localizedDescription)"
            statusMessage = msg
            return .failed(msg)
        }
    }

    @discardableResult
    public func pairWirelessDevice(address: String, code: String) async -> Bool {
        await pairAndConnectWirelessDevice(address: address, code: code).didPair
    }

    @discardableResult
    public func connectDiscoveredWirelessDevice(_ device: DiscoveredWirelessDevice) async -> Bool {
        let ok = await connectWifi(ip: device.ip, port: device.port)
        if !ok && device.isTlsConnect && statusMessage.contains("未响应") {
            statusMessage = "连接 \(device.address) 未成功：若该设备尚未与当前 Mac 配对，请先在手机「使用配对码配对设备」中完成配对"
        }
        return ok
    }

    public func switchSelectedDeviceToWireless() async {
        guard !isSwitchingWireless else { return }
        guard let device = selectedDevice, !device.isWifi else { return }

        isSwitchingWireless = true
        defer { isSwitchingWireless = false }

        statusMessage = "正在为 \(device.model ?? device.serial) 切换无线免插线模式..."
        do {
            let ip = try await ADBManager.shared.switchToWireless(serial: device.serial)
            rememberWirelessConnectEndpoint(ip: ip, port: 5555)
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            let wifiSerial = "\(ip):5555"
            if let wifiDevice = devices.first(where: { $0.serial == wifiSerial && $0.state == .device }) {
                selectedDevice = wifiDevice
            }
            statusMessage = "🎉 成功切换为无线投屏模式 (\(wifiSerial))！现在可以拔下 USB 数据线。"
        } catch is CancellationError {
            statusMessage = "已取消切换无线模式"
        } catch {
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            statusMessage = "切换无线模式失败: \(error.localizedDescription)"
        }
    }

    public func setAudioMuted(_ isMuted: Bool) {
        audioPlayer?.isMuted = isMuted
    }

    public func startMirroring() async {
        guard let device = selectedDevice, device.state == .device else {
            statusMessage = "请先选择已连接且授权的 Android 设备"
            return
        }

        guard !isRunning else { return }
        sessionGeneration &+= 1
        let gen = sessionGeneration

        let launchResolution = selectedResolution
        let launchFps = selectedFps
        let launchBitrate = selectedBitrate
        let launchCodec = selectedCodec
        let launchAudioEnabled = isAudioEnabled
        let launchAudioSource = audioSource
        let launchAudioDup = audioDuplicate && audioSource == .output
        let launchAudioVolume = audioVolume
        let launchReadOnly = readOnlyMode
        let launchControl = !launchReadOnly
        let launchClipboard = launchControl && clipboardSyncEnabled
        let launchStayAwake = stayAwake
        let launchPowerOffOnClose = powerOffOnClose
        let launchShowTouches = showTouches
        let launchOrientation = captureOrientation
        screenOffWhenReady = launchControl && screenOffOnStart

        activeSessionReadOnly = launchReadOnly
        receivedFrame = false
        controlReady = false
        audioStatus = launchAudioEnabled ? "开启" : "关闭"
        isRunning = true
        mirroringSerial = device.serial
        currentSerial = device.serial
        liveTelemetry = LiveStreamTelemetry(codecName: launchCodec == "h265" ? "H.265" : "H.264")
        let telemetryAccumulator = StreamTelemetryAccumulator()
        statusMessage = "正在初始化推流服务..."

        do {
            // 1. 推送 scrcpy-server.jar
            guard let serverLocalPath = resolveServerPath() else {
                statusMessage = "未找到 scrcpy-server 资源文件"
                isRunning = false
                activeSessionReadOnly = false
                mirroringSerial = nil
                currentSerial = nil
                liveTelemetry = LiveStreamTelemetry()
                return
            }

            let serverRemotePath = "/data/local/tmp/scrcpy-server.jar"
            try await ADBManager.shared.pushServer(serial: device.serial, localPath: serverLocalPath, remotePath: serverRemotePath)
            guard isRunning && sessionGeneration == gen else { return }

            // 2. 建立隧道
            let scid = UInt32.random(in: 0x10000000...0x7FFFFFFF)
            let socketName = String(format: "scrcpy_%08x", scid)
            let localPort: UInt16 = UInt16.random(in: 27200...28000)

            try await ADBManager.shared.reverse(serial: device.serial, remoteSocket: socketName, localPort: localPort)
            guard isRunning && sessionGeneration == gen else {
                Task { try? await ADBManager.shared.removeReverse(serial: device.serial, remoteSocket: socketName) }
                return
            }
            currentSocketName = socketName

            // 3. 构建解码流水线与音频输出
            let targetVideoCodec: VideoCodec = (launchCodec == "h265") ? .h265 : .h264
            let parser = AnnexBParser(codec: targetVideoCodec)
            let decoder = VTDecoder()
            var localAudioPlayer: AudioPlayer?
            if launchAudioEnabled {
                let player = AudioPlayer()
                player.volume = launchAudioVolume
                localAudioPlayer = player
            }

            // 4. 建立 TCP 服务
            let connection = ScrcpyConnection(
                port: localPort,
                audioEnabled: launchAudioEnabled,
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
                if case .clipboard(let text) = msg {
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == gen, self.isStreaming, launchClipboard, self.clipboardSyncEnabled else { return }
                        ClipboardManager.shared.handleDeviceClipboard(text)
                    }
                }
            }

            connection.onDisconnected = { [weak self] in
                print("🛑 [Session] 收到设备连接中断通知")
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.stopMirroring(finalStatus: "连接已中断")
                }
            }

            parser.onSampleBuffer = { [weak decoder] sample in
                decoder?.decode(sampleBuffer: sample)
            }

            self.currentParser = parser
            self.currentDecoder = decoder
            self.audioPlayer = localAudioPlayer
            self.activeConnection = connection

            let winController = MirrorWindowController(
                serial: device.serial,
                deviceName: device.model ?? "Android",
                isReadOnly: launchReadOnly,
                isAudioEnabled: launchAudioEnabled
            )
            winController.setAlwaysOnTop(alwaysOnTop)
            winController.applyLiveInputPreferences(rightClickAction: rightClickAction, invertScroll: invertScroll)
            self.mirrorWindowController = winController
            guard winController.rendererReady else {
                stopMirroring(finalStatus: "无法初始化 Metal 渲染器")
                return
            }
            winController.onAutoClickActivity = { [weak self] active in
                guard let self, self.sessionGeneration == gen, self.autoClickActive != active else { return }
                self.autoClickActive = active
            }

            winController.onClose = { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.stopMirroring()
                }
            }

            decoder.onPixelBuffer = { [weak winController] pixelBuffer in
                winController?.renderFrame(pixelBuffer)
            }

            decoder.onFrameDecoded = { [weak self] latencyMs in
                guard telemetryAccumulator.recordDecodedFrame(latencyMs: latencyMs) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.receivedFrame = true
                    self.finishStartupIfReady()
                }
            }

            parser.onFormatDescription = { [weak winController, weak decoder] formatDesc in
                let dim = CMVideoFormatDescriptionGetDimensions(formatDesc)
                print("📐 [Session] 提取到视频格式描述: \(dim.width)x\(dim.height)")
                telemetryAccumulator.recordResolution(width: Int(dim.width), height: Int(dim.height))
                decoder?.updateFormatDescription(formatDesc)
                DispatchQueue.main.async {
                    winController?.updateResolution(width: Int(dim.width), height: Int(dim.height))
                }
            }

            winController.attachConnection(connection)

            connection.onDeviceName = { [weak winController] name, codec, w, h in
                print("🎉 [Session] 成功握手设备: \(name) (\(codec), \(w)x\(h))")
                telemetryAccumulator.recordResolution(width: w, height: h)
                DispatchQueue.main.async {
                    winController?.updateResolution(width: w, height: h)
                }
            }

            connection.onControlReady = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.controlReady = true
                    self.finishStartupIfReady()
                }
            }
            connection.onAudioUnavailable = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.audioStatus = "不可用"
                    self.audioPlayer?.stopAsync()
                    self.audioPlayer = nil
                    self.mirrorWindowController?.setAudioUnavailable()
                    if self.isStreaming { self.updateStreamingStatus() }
                }
            }

            // Install all handlers before a device can send its first configuration packet.
            try await connection.startListening()
            guard isRunning && sessionGeneration == gen else { return }
            statusMessage = "正在等待视频首帧和设备连接…"
            startupTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled, let self, self.sessionGeneration == gen, !self.isStreaming else { return }
                self.stopMirroring(finalStatus: self.receivedFrame ? "控制通道连接超时" : "等待视频首帧超时")
            }

            let proc = try await ADBManager.shared.executeServer(
                serial: device.serial,
                serverRemotePath: serverRemotePath,
                maxSize: launchResolution,
                bitRate: launchBitrate,
                maxFps: launchFps,
                control: launchControl,
                audio: launchAudioEnabled,
                audioCodec: "raw",
                audioSource: launchAudioSource.rawValue,
                audioDup: launchAudioDup,
                videoCodec: launchCodec,
                stayAwake: launchStayAwake,
                powerOffOnClose: launchPowerOffOnClose,
                showTouches: launchShowTouches,
                clipboardAutosync: launchClipboard,
                captureOrientation: launchOrientation.serverArg,
                scid: scid,
                onExit: { [weak self] code in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == gen else { return }
                        let reason = self.isStreaming ? "投屏服务已退出" : "投屏服务启动失败"
                        self.stopMirroring(finalStatus: "\(reason)（退出码 \(code)）")
                    }
                },
                onLog: { log in
                    let clean = log.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        print("📱 [Server Log] \(clean)")
                    }
                }
            )

            guard isRunning && sessionGeneration == gen else {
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
                          self.isRunning,
                          self.sessionGeneration == gen else { break }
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
                }
            }

        } catch {
            guard isRunning && sessionGeneration == gen else { return }
            stopMirroring(finalStatus: "启动失败: \(error.localizedDescription)")
        }
    }

    private func finishStartupIfReady() {
        guard isRunning, !isStreaming, receivedFrame, activeSessionReadOnly || controlReady,
              activeProcess?.isRunning == true else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        isStreaming = true
        updateStreamingStatus()
        focusMirrorWindow()
        guard !activeSessionReadOnly, let connection = activeConnection else { return }
        if clipboardSyncEnabled { ClipboardManager.shared.startMonitoring(connection: connection) }
        if screenOffWhenReady {
            let gen = sessionGeneration
            connection.sendControlMessage(.setScreenPower(on: false)) { [weak self] sent in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    if sent { self.mirrorWindowController?.setScreenPowerVisual(isOff: true) }
                    else { self.statusMessage = "发送熄屏指令失败" }
                }
            }
        }
    }

    private func updateStreamingStatus() {
        statusMessage = "投屏运行中 (音频: \(audioStatus), 编码: \(liveTelemetry.codecName)\(activeSessionReadOnly ? ", 只读" : ""))"
    }

    public var mirroringDeviceDisplayName: String? {
        guard isRunning, let serial = mirroringSerial else { return nil }
        if let device = devices.first(where: { $0.serial == serial }) {
            return device.model ?? device.serial
        }
        return serial
    }

    public func focusMirrorWindow() {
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

    public func updateActiveKeyMapProfile() {
        if let winController = mirrorWindowController {
            let activeProf = KeyMapManager.shared.activeProfile
            let name = KeyMapManager.shared.activePreset?.displayName ?? ""
            winController.setKeyMapProfile(activeProf, name: name)
        }
    }

    public func stopMirroring(finalStatus: String = "已断开连接") {
        guard let reverseTarget = performStopMirroring(finalStatus: finalStatus) else { return }
        Task {
            try? await ADBManager.shared.removeReverse(serial: reverseTarget.serial, remoteSocket: reverseTarget.socket)
        }
    }

    public func stopMirroringAndAwaitCleanup(finalStatus: String = "已断开连接", timeout: TimeInterval = 2.0) async {
        guard let reverseTarget = performStopMirroring(finalStatus: finalStatus) else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await ADBManager.shared.removeReverse(serial: reverseTarget.serial, remoteSocket: reverseTarget.socket)
            }
            group.addTask {
                let ns = UInt64(max(0.1, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
            await group.next()
            group.cancelAll()
        }
    }

    private func performStopMirroring(finalStatus: String) -> (serial: String, socket: String)? {
        guard isRunning else { return nil }
        sessionGeneration &+= 1
        isRunning = false
        isStreaming = false
        startupTimeout?.cancel()
        startupTimeout = nil
        activeSessionReadOnly = false
        mirroringSerial = nil
        telemetryTask?.cancel()
        telemetryTask = nil
        liveTelemetry = LiveStreamTelemetry()
        print("🛑 [Session] 正在停止投屏会话...")

        audioPlayer?.stopAsync()
        audioPlayer = nil

        ClipboardManager.shared.stopMonitoring()

        mirrorWindowController?.endAutoClickSession()
        autoClickActive = false
        mirrorWindowController?.teardown()
        activeConnection?.stop()
        activeConnection = nil

        currentDecoder?.invalidateAsync()
        currentDecoder = nil

        currentParser?.onFormatDescription = nil
        currentParser?.onSampleBuffer = nil
        currentParser = nil

        let processToTerminate = activeProcess
        activeProcess = nil
        if let processToTerminate, processToTerminate.isRunning {
            processToTerminate.terminate()
        }

        let serial = currentSerial
        let socket = currentSocketName
        currentSerial = nil
        currentSocketName = nil

        if let winController = mirrorWindowController {
            mirrorWindowController = nil
            if let win = winController.window, win.isVisible || win.isMiniaturized {
                winController.close()
            }
        }

        statusMessage = finalStatus
        if let serial, let socket {
            return (serial, socket)
        }
        return nil
    }
}
