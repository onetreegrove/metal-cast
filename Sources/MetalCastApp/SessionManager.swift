import AppKit
import MetalCastCore

@MainActor
public final class SessionManager: ObservableObject {
    public static let shared = SessionManager()

    @Published public var devices: [ADBDevice] = []
    @Published public var selectedDevice: ADBDevice? {
        didSet {
            guard oldValue?.id != selectedDevice?.id else { return }
            loadingOptions = true
            options = preferences.load(for: selectedDevice)
            loadingOptions = false
        }
    }
    @Published public var discoveredWirelessDevices: [DiscoveredWirelessDevice] = []
    @Published public var isScanningWireless = false
    @Published public var isPairingWireless = false
    var isSwitchingWireless: Bool { switchingSerial != nil }
    private var wirelessScanDepth = 0
    @Published public private(set) var wirelessEndpointHistory = WirelessEndpointSnapshot()
    @Published public var statusMessage = "就绪"
    @Published private(set) var sessions: [ADBDevice.ID: MirrorSession] = [:]
    @Published private(set) var failures: [ADBDevice.ID: String] = [:]
    @Published var options: MirrorLaunchOptions {
        didSet {
            guard !loadingOptions, oldValue != options else { return }
            preferences.save(options, for: selectedDevice)
            guard let mirror = selectedSession else { return }
            if oldValue.readOnlyMode != options.readOnlyMode ||
                (mirror.projection == nil && oldValue.clipboardAllowed != options.clipboardAllowed) {
                mirror.stop()
            } else {
                mirror.applyLiveOptions(options)
            }
        }
    }
    private var loadingOptions = false
    private let preferences: MirrorPreferenceStore
    private let launcher: @MainActor (MirrorSession) async -> Void
    let clipboard: ClipboardManager
    private var generation: UInt64?
    private var appLists: [ADBDevice.ID: [AndroidApp]] = [:]
    private var terminating = false
    private var focusedID: UUID?
    private var latestFocusRequest: UUID?
    private var wirelessAliases: [String: String] = [:]
    @Published private(set) var switchingSerial: String?

    @Published public var screenshotCopyOnly: Bool {
        didSet { preferences.defaults.set(screenshotCopyOnly, forKey: "MetalCast.Pref.screenshotCopyOnly") }
    }
    @Published public var screenshotDirectoryPath: String {
        didSet { preferences.defaults.set(screenshotDirectoryPath, forKey: "MetalCast.Pref.screenshotDirectoryPath") }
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
    private var deviceTracker: ADBDeviceTracker?
    private var trackingTask: Task<Void, Never>?
    private var isStartingTracking = false

    init(defaults: UserDefaults = .standard, clipboard: ClipboardManager? = nil,
         launcher: @escaping @MainActor (MirrorSession) async -> Void = { await $0.launch() }) {
        self.preferences = MirrorPreferenceStore(defaults: defaults)
        self.options = preferences.load(for: nil)
        self.clipboard = clipboard ?? ClipboardManager()
        self.launcher = launcher
        screenshotCopyOnly = defaults.bool(forKey: "MetalCast.Pref.screenshotCopyOnly")
        screenshotDirectoryPath = defaults.string(forKey: "MetalCast.Pref.screenshotDirectoryPath") ?? ""
        wirelessEndpointHistory = wirelessEndpointStore.load()
    }

    var selectedSession: MirrorSession? { selectedDevice.flatMap { sessions[$0.id] } }
    var orderedSessions: [MirrorSession] {
        sessions.values.sorted { $0.device.mirrorTitle < $1.device.mirrorTitle }
    }

    func recentAppIDs(for device: ADBDevice) -> [String] {
        preferences.defaults.stringArray(forKey: "MetalCast.RecentApps." + device.serial) ?? []
    }

    func canChooseApp(on device: ADBDevice) -> Bool {
        !terminating && isOnline(device) && sessions[device.id] == nil && selectedDevice?.id == device.id &&
            !options.readOnlyMode && switchingSerial != device.serial
    }

    /// Keep names in memory only for this connection. An explicit refresh re-queries Android.
    func availableApps(on device: ADBDevice, refresh: Bool) async throws -> [AndroidApp] {
        guard canChooseApp(on: device) else { throw ADBError.commandFailed("设备已断开或正在投屏") }
        if !refresh, let list = appLists[device.id] { return list }
        guard let path = MirrorSession.resolveServerPath() else {
            throw ADBError.commandFailed("未找到 scrcpy-server 资源文件")
        }
        let originalGeneration = generation
        let list = try await ADBManager.shared.listMirrorApps(on: device, serverPath: path)
        try Task.checkCancellation()
        guard originalGeneration == generation, canChooseApp(on: device) else {
            throw ADBError.commandFailed("设备连接已变化，请重新选择应用")
        }
        let sorted = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        appLists[device.id] = sorted
        return sorted
    }

    func startOrFocus(device: ADBDevice, projection: AppProjection? = nil) {
        guard !terminating else { return }
        if let existing = sessions[device.id] {
            latestFocusRequest = existing.id
            existing.focus()
            return
        }
        guard switchingSerial != (wirelessAliases[device.serial] ?? device.serial), isOnline(device) else {
            failures[device.id] = "设备连接已变化或目标不唯一，请刷新后重试"
            return
        }
        let physicalKey = wirelessAliases[device.serial] ?? device.serial
        if let other = sessions.values.first(where: {
            (wirelessAliases[$0.device.serial] ?? $0.device.serial) == physicalKey
        }) {
            failures[device.id] = "同一设备已有投屏，请先停止 \(other.device.mirrorTitle)"
            return
        }
        let settings = preferences.load(for: device)
        guard projection == nil || !settings.readOnlyMode else {
            failures[device.id] = "启动应用需要控制通道，请先关闭只读投屏"
            return
        }
        let mirror = MirrorSession(device: device, generation: generation, options: settings, projection: projection,
                                   initiallyMuted: !sessions.isEmpty, owner: self)
        failures[device.id] = nil
        latestFocusRequest = mirror.id
        // Register synchronously before starting any asynchronous ADB work.
        sessions[device.id] = mirror
        updateClipboardOwner()
        mirror.start(using: launcher)
    }

    private func isOnline(_ device: ADBDevice) -> Bool {
        guard device.state == .device, devices.contains(where: { $0.id == device.id && $0.state == .device }) else {
            return false
        }
        if device.transportId?.isEmpty != false {
            return devices.filter { $0.serial == device.serial && $0.state == .device }.count == 1
        }
        return true
    }

    func isBound(_ mirror: MirrorSession) -> Bool {
        sessions[mirror.device.id] === mirror && mirror.generation == generation && isOnline(mirror.device)
    }

    func mayTakeFocus(_ mirror: MirrorSession) -> Bool {
        latestFocusRequest == mirror.id && NSApp.isActive && focusedID == nil
    }

    func focusChanged(_ mirror: MirrorSession, isKey: Bool) {
        guard sessions[mirror.device.id] === mirror else { return }
        if isKey {
            focusedID = mirror.id
            latestFocusRequest = mirror.id
        } else if focusedID == mirror.id {
            focusedID = nil
        }
        updateClipboardOwner()
    }

    func sessionChanged(_ mirror: MirrorSession) {
        guard sessions[mirror.device.id] === mirror else { return }
        if mirror.isStreaming, let app = mirror.projection?.app {
            let recent = [app.id] + recentAppIDs(for: mirror.device).filter { $0 != app.id }
            preferences.defaults.set(Array(recent.prefix(4)), forKey: "MetalCast.RecentApps." + mirror.device.serial)
        }
        objectWillChange.send()
        updateClipboardOwner()
    }

    private func updateClipboardOwner() {
        let active = sessions.values.filter { $0.phase != .stopping }
        let candidate = active.count == 1 ? active.first : active.first { $0.id == focusedID }
        guard !terminating, let mirror = candidate, mirror.isStreaming, mirror.options.clipboardAllowed,
              isBound(mirror), let connection = mirror.connection else {
            clipboard.setOwner(nil)
            return
        }
        clipboard.setOwner(mirror.id) { [weak connection] text in
            connection?.sendControlMessage(.setClipboard(text: text, paste: false))
        }
    }

    func didFinish(_ mirror: MirrorSession, failure: String?) {
        guard sessions[mirror.device.id] === mirror else { return }
        if focusedID == mirror.id { focusedID = nil }
        sessions.removeValue(forKey: mirror.device.id)
        if mirror.projection != nil && failure != nil { appLists[mirror.device.id] = nil }
        failures[mirror.device.id] = failure
        updateClipboardOwner()
    }

    func stopAllAndAwaitCleanup(timeout: TimeInterval = 2) async {
        terminating = true
        clipboard.setOwner(nil)
        let deadline = ContinuousClock.now + .seconds(timeout)
        for mirror in Array(sessions.values) { mirror.stop() }
        // All cleanup tasks run concurrently. Never multiply the quit budget by device count.
        while !sessions.isEmpty && ContinuousClock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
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
                    case .snapshot(let generation, let list, _):
                        self.applyDeviceList(list, generation: generation)
                    case .disconnected(let generation, let reason):
                        self.applyDeviceList([], generation: generation)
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
            var currentGeneration: UInt64?
            if let tracker = deviceTracker {
                _ = try await tracker.waitForInitialSnapshot()
                let snapshot = try await tracker.refreshOnce()
                currentGeneration = snapshot.generation
                list = snapshot.devices
            } else {
                list = try await ADBManager.shared.getDevices()
            }
            applyDeviceList(list, generation: currentGeneration)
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

    func applyDeviceList(_ list: [ADBDevice], generation: UInt64?) {
        if let previous = self.generation {
            guard let generation, generation >= previous else { return }
        }
        if self.generation != generation { appLists.removeAll() }
        let online = Set(list.filter { $0.state == .device }.map(\.id))
        appLists = appLists.filter { online.contains($0.key) }
        self.generation = generation
        self.devices = list
        for mirror in Array(sessions.values) where !isBound(mirror) {
            mirror.stop(failure: "设备已断开或连接已变化，请重新投屏")
        }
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

    func switchToWireless(_ device: ADBDevice, stopping mirror: MirrorSession?) async {
        guard !isSwitchingWireless, !device.isWifi, isOnline(device),
              sessions[device.id] === mirror else { return }
        if let alias = sessions.values.first(where: { wirelessAliases[$0.device.serial] == device.serial }) {
            statusMessage = "已在无线投屏：\(alias.device.mirrorTitle)"
            return
        }
        let originalGeneration = generation
        switchingSerial = device.serial
        defer { switchingSerial = nil }
        if let mirror {
            mirror.stop()
            await mirror.cleanupTask?.value
        }
        guard !terminating, originalGeneration == generation, isOnline(device) else { return }

        statusMessage = "正在为 \(device.model ?? device.serial) 切换无线免插线模式..."
        do {
            let ip = try await ADBManager.shared.switchToWireless(serial: device.serial, transportId: device.transportId)
            wirelessAliases["\(ip):5555"] = device.serial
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
}
