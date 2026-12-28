import AppKit
import MetalCastCore

@MainActor
public final class SessionManager: ObservableObject {
    public static let shared = SessionManager(workspaces: .shared)
    let workspaces: DeviceWorkspaceCoordinator
    lazy var filePanels: FilePanelCoordinator = workspaces === DeviceWorkspaceCoordinator.shared ? .shared : FilePanelCoordinator()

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
    @Published private(set) var wirelessConnectionCount = 0
    enum CleanupOperation { case connections, history }
    enum WirelessSwitchFeedback: Equatable {
        case connected(target: WirelessTarget)
        case failed(String)
    }
    @Published var cleanupOperation: CleanupOperation?
    @Published var connectionCleanupMessage: String?
    @Published var wirelessSwitchFeedback: WirelessSwitchFeedback?
    var canStartCleanup: Bool {
        !terminating && cleanupOperation == nil && wirelessConnectionCount == 0 && !isPairingWireless && !isSwitchingWireless
    }
    var isSwitchingWireless: Bool { switchingSerial != nil }
    @Published private(set) var wirelessScanFailed = false
    private var wirelessScan: Task<[DiscoveredWirelessDevice], Never>?
    private var transportLifetimes: [ADBDevice.ID: UUID] = [:]
    @Published public private(set) var wirelessEndpointHistory = WirelessEndpointSnapshot()
    @Published public var statusMessage = "就绪"
    @Published private(set) var sessions: [ADBDevice.ID: MirrorSession] = [:]
    @Published private(set) var failures: [ADBDevice.ID: String] = [:]
    @Published var options: MirrorLaunchOptions {
        didSet {
            guard !loadingOptions, oldValue != options, let device = selectedDevice else { return }
            if let issue = preferences.bindingIssue(for: device) {
                statusMessage = issue
                options = preferences.load(for: device)
                reconcileRunningSessions(on: device, with: options)
                return
            }
            var link = preferences.deviceLink(device.serial)
            var patch = ProjectionValues.full(options).differing(from: .full(oldValue))
            if options.qualityPreset != .custom && options.qualityPreset != oldValue.qualityPreset {
                patch.edge = options.selectedResolution
                patch.fps = options.selectedFps
                patch.bitrate = options.selectedBitrate
                patch.codec = options.selectedCodec
            }
            if patch.readOnly != nil {
                preferences.setProtection(options.readOnlyMode, serial: device.serial)
                patch.readOnly = false
            }
            link.custom = link.custom.merging(patch)
            preferences.saveLink(link, serial: device.serial)
            reconcileRunningSessions(on: device, with: options)
        }
    }
    @Published var globalDefaultFullOptions: MirrorLaunchOptions {
        didSet {
            guard !loadingOptions, oldValue != globalDefaultFullOptions else { return }
            preferences.save(globalDefaultFullOptions, for: nil)
            refreshProjectionSettings()
        }
    }
    @Published public var keepMenuBarResident: Bool {
        didSet { preferences.keepMenuBarResident = keepMenuBarResident }
    }
    @Published public var autoMuteAdditionalWindows: Bool {
        didSet { preferences.autoMuteAdditionalWindows = autoMuteAdditionalWindows }
    }
    @Published public private(set) var groupControlLeaderID: UUID?
    let groupInputs = GroupInputRouter()
    @Published private(set) var syncManualInput = false

    func setManualInputSync(_ enabled: Bool) {
        groupInputs.releaseAll()
        syncManualInput = enabled && groupControlEnabled
    }

    func endGroupGesture(for mirror: MirrorSession) {
        if groupControlLeaderID == mirror.id { groupInputs.releaseAll() }
        else { groupInputs.release(mirror.id) }
    }

    func routeManualInput(_ message: ControlMessage, from leader: MirrorSession) {
        guard syncManualInput, groupControlLeaderID == leader.id, isBound(leader), leader.canControl else { return }
        groupInputs.route(message, to: orderedSessions.filter {
            $0 !== leader && isBound($0) && $0.canControl && !$0.autoClickActive
        })
    }

    public var groupControlEnabled: Bool { groupControlLeaderID != nil }
    @Published private(set) var clipboardOwnerID: UUID?
    private var loadingOptions = false
    private(set) var preferences: MirrorPreferenceStore
    let appService: ADBManager
    private let taskPanels = NSHashTable<TaskSwitcherModel>.weakObjects()

    func registerTaskPanel(_ model: TaskSwitcherModel) {
        taskPanels.add(model)
    }

    private func syncTaskPanels() {
        for model in taskPanels.allObjects { model.syncBinding() }
    }
    private let launcher: @MainActor (MirrorSession) async -> Void
    let clipboard: ClipboardManager
    private(set) var generation: UInt64?
    // A restart belongs to exactly one outgoing session. Finish it synchronously
    // with removal from sessions, so Stop All cannot race an untracked Task.
    private enum PendingRestartTarget {
        case fullDevice
        case retryH264(VideoEncoderFailure)
        case retryStockServer
        case recoverStream
    }
    private var pendingRestarts: [UUID: PendingRestartTarget] = [:]
    @Published private(set) var videoEncoders: [ADBDevice.ID: VideoEncoders] = [:]
    private var encoderProbes: [ADBDevice.ID: Task<VideoEncoders?, Never>] = [:]
    private var appLists: [ADBDevice.ID: AndroidAppCatalog] = [:]
    // Views own the model. The registry lets either entry point find it without retaining
    // old transports or forming a SessionManager -> model -> SessionManager cycle.
    private let appManagers = NSMapTable<NSString, AppManagerModel>.strongToWeakObjects()
    func appManager(for device: ADBDevice) -> AppManagerModel {
        if let model = appManagers.object(forKey: device.id as NSString), model.isConnected { return model }
        let model = AppManagerModel(device: device, session: self)
        appManagers.setObject(model, forKey: device.id as NSString)
        return model
    }

    private func refreshAppManager(on device: ADBDevice) {
        guard let model = appManagers.object(forKey: device.id as NSString), model.isConnected else { return }
        model.cancelLoading()
        model.refresh()
    }

    @Published private(set) var packageOperations: Set<ADBDevice.ID> = []
    private(set) var terminating = false
    lazy var wirelessKeepAlive = WirelessKeepAlive(owner: self)
    private var focusedID: UUID?
    private var latestFocusRequest: UUID?
    private var wirelessSwitches: [String: (usb: String, target: WirelessTarget)] = [:]
    // Cleanup protects remembered associations, but a recycled IP cannot identify a live session.
    var wirelessAliases: [String: String] { wirelessSwitches.mapValues { $0.usb } }
    @Published private(set) var switchingSerial: String?
    private var switchingEndpoint: String?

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

    let deviceHistory: DeviceHistoryStore
    private let wirelessEndpointStore: WirelessEndpointStore
    private var deviceTracker: ADBDeviceTracker?
    private var trackingTask: Task<Void, Never>?
    private var isStartingTracking = false

    init(defaults: UserDefaults = .standard, clipboard: ClipboardManager? = nil, appService: ADBManager = .shared,
         workspaces: DeviceWorkspaceCoordinator? = nil,
         launcher: @escaping @MainActor (MirrorSession) async -> Void = { await $0.launch() }) {
        self.deviceHistory = DeviceHistoryStore(defaults: defaults)
        self.preferences = MirrorPreferenceStore(defaults: defaults)
        self.appService = appService
        self.workspaces = workspaces ?? DeviceWorkspaceCoordinator()
        let defaultFull = preferences.load(for: nil)
        self.options = defaultFull
        self.globalDefaultFullOptions = defaultFull
        self.keepMenuBarResident = preferences.keepMenuBarResident
        self.autoMuteAdditionalWindows = preferences.autoMuteAdditionalWindows
        self.clipboard = clipboard ?? ClipboardManager()
        self.launcher = launcher
        screenshotCopyOnly = defaults.bool(forKey: "MetalCast.Pref.screenshotCopyOnly")
        screenshotDirectoryPath = defaults.string(forKey: "MetalCast.Pref.screenshotDirectoryPath") ?? ""
        wirelessEndpointStore = WirelessEndpointStore(defaults: defaults)
        wirelessEndpointHistory = wirelessEndpointStore.load()
    }

    var hasCustomFullOptionsForSelectedDevice: Bool {
        selectedDevice.map { preferences.hasCustomOptions(for: $0) } ?? false
    }

    private func needsStop(_ mirror: MirrorSession, for target: MirrorLaunchOptions) -> Bool {
        mirror.options.readOnlyMode != target.readOnlyMode ||
        mirror.options.clipboardAllowed != target.clipboardAllowed
    }

    private func reconcileRunningSessions(on device: ADBDevice, with target: MirrorLaunchOptions) {
        syncTaskPanels()
        for mirror in sessions(for: device) {
            if needsStop(mirror, for: target) {
                mirror.stop()
            } else {
                mirror.applyLiveOptions(target)
            }
        }
    }

    /// Nil means remove this device's override. Revalidate after a modal alert's nested run loop.
    @discardableResult
    func updateFullOptions(_ override: MirrorLaunchOptions?, for device: ADBDevice,
                           confirm: ([MirrorSession]) -> Bool) -> Bool {
        guard selectedDevice?.id == device.id, preferences.bindingIssue(for: device) == nil else { return false }
        let target = override ?? preferences.load(for: device, ignoringOverrides: true)
        let previous = options
        let expectedGeneration = generation
        func affected() -> [MirrorSession] {
            sessions(for: device).filter { $0.canStop && needsStop($0, for: target) }
        }
        let pending = affected()
        guard pending.isEmpty || confirm(pending),
              selectedDevice?.id == device.id, generation == expectedGeneration, options == previous,
              target == (override ?? preferences.load(for: device, ignoringOverrides: true)),
              Set(pending.map(\.id)) == Set(affected().map(\.id)) else { return false }
        if let override {
            options = override
        } else {
            preferences.resetOptions(for: device)
            loadingOptions = true
            options = target
            loadingOptions = false
            reconcileRunningSessions(on: device, with: target)
        }
        return true
    }

    func refreshProjectionSettings() {
        loadingOptions = true
        globalDefaultFullOptions = preferences.load(for: nil)
        options = preferences.load(for: selectedDevice)
        loadingOptions = false
        syncTaskPanels()
        for mirror in orderedSessions where mirror.isCurrent {
            let target = preferences.load(for: mirror.device)
            if needsStop(mirror, for: target) {
                mirror.stop()
            } else {
                mirror.applyLiveOptions(target)
            }
        }
    }

    func recognizeMuMu(_ device: ADBDevice) {
        guard isOnline(device), preferences.muMuDevices[device.id] == nil else { return }
        preferences.muMuDevices[device.id] = device.serial
        if selectedDevice?.id == device.id {
            loadingOptions = true
            options = preferences.load(for: device)
            loadingOptions = false
        } else {
            objectWillChange.send()
        }
        syncTaskPanels()
    }

    func identifyForSettings(_ device: ADBDevice) async {
        guard session(for: device) == nil, canManageApps(on: device),
              preferences.muMuDevices[device.id] == nil else { return }
        let expected = generation
        let scoped = appService.scoped { [weak self] target in
            self?.generation == expected && self?.canManageApps(on: target) == true
        }
        guard (try? await scoped.hasMuMuCloner(device, timeout: 3)) == true,
              !Task.isCancelled, generation == expected, session(for: device) == nil else { return }
        recognizeMuMu(device)
    }

    /// Share one probe between settings and concurrent launches on the same transport.
    /// A failed probe is inconclusive and must not block a launch or poison the cache.
    @discardableResult
    func detectVideoEncoders(for device: ADBDevice) async -> VideoEncoders? {
        guard isOnline(device), !terminating else { return nil }
        if let found = videoEncoders[device.id] { return found }
        if let pending = encoderProbes[device.id] { return await pending.value }
        guard let path = MirrorSession.resolveServerPath() else { return nil }
        let expected = generation
        let probe = Task { @MainActor [weak self, appService] () -> VideoEncoders? in
            let result = try? await appService.listVideoEncoders(on: device, serverPath: path)
            guard !Task.isCancelled, let self, self.generation == expected else { return nil }
            self.encoderProbes[device.id] = nil
            guard self.isOnline(device) else { return nil }
            if let result { self.videoEncoders[device.id] = result }
            return result
        }
        encoderProbes[device.id] = probe
        return await probe.value
    }

    private func discardEncoderProbes(except retained: Set<ADBDevice.ID>) {
        for (key, task) in encoderProbes where !retained.contains(key) {
            task.cancel()
            encoderProbes[key] = nil
        }
        if !videoEncoders.keys.allSatisfy(retained.contains) {
            videoEncoders = videoEncoders.filter { retained.contains($0.key) }
        }
    }

    var clipboardOwnerSession: MirrorSession? {
        guard let ownerID = clipboardOwnerID else { return nil }
        return sessions.values.first { $0.id == ownerID }
    }

    var selectedSessions: [MirrorSession] { selectedDevice.map(sessions(for:)) ?? [] }
    var selectedSession: MirrorSession? { selectedSessions.first }
    var orderedSessions: [MirrorSession] {
        sessions.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func sessions(for device: ADBDevice) -> [MirrorSession] {
        sessions[device.id].map { [$0] } ?? []
    }

    func session(for device: ADBDevice) -> MirrorSession? {
        sessions[device.id]
    }

    func resumeFullAfterPermissionChange(_ mirror: MirrorSession) {
        guard isBound(mirror), mirror.phase == .stopping else { return }
        pendingRestarts[mirror.id] = .fullDevice
        mirror.objectWillChange.send()
        objectWillChange.send()
    }

    /// Reconnects ONLY this single mirror window without disturbing peer windows or other devices.
    func reconnectSingleSession(_ mirror: MirrorSession) {
        guard mirror.isCurrent else { return }
        mirror.stop()
        pendingRestarts[mirror.id] = .fullDevice
        mirror.objectWillChange.send()
        objectWillChange.send()
    }

    /// Only before the first frame. The outgoing session retains the slot and owns
    /// the retry until its process, reverse tunnel and display have been cleaned up.
    func retryWithH264(_ mirror: MirrorSession, reason: VideoEncoderFailure) -> Bool {
        guard mirror.isCurrent, mirror.phase == .starting, !mirror.hasReceivedFirstFrame,
              mirror.options.selectedCodec == "h265", mirror.retryReason == nil,
              videoEncoders[mirror.device.id]?.h264 != false, !terminating else { return false }
        if wirelessKeepAlive.fallback(mirror, codec: reason) { return true }
        mirror.stop()
        pendingRestarts[mirror.id] = .retryH264(reason)
        mirror.objectWillChange.send()
        objectWillChange.send()
        return true
    }

    func retryWithStockServer(_ mirror: MirrorSession) -> Bool {
        guard mirror.isCurrent, mirror.phase == .starting, !mirror.hasReceivedFirstFrame,
              mirror.usesWirelessPacing, !mirror.wirelessFallback, !terminating else { return false }
        if wirelessKeepAlive.fallback(mirror, stock: true) { return true }
        mirror.stop()
        pendingRestarts[mirror.id] = .retryStockServer
        mirror.objectWillChange.send()
        objectWillChange.send()
        return true
    }

    /// Reuse the existing cleanup and cancellation path. The transport must
    /// remain online continuously. Never resume a recording, script or mic.
    func recoverStream(_ mirror: MirrorSession) -> Bool {
        if wirelessKeepAlive.isEnabled(for: mirror), mirror.isCurrent, mirror.isStreaming {
            mirror.stop(failure: "无线投屏已中断，正在核对原设备…", recoverWireless: true)
            return true
        }
        guard !terminating, mirror.isCurrent, mirror.isStreaming,
              mirror.device.isRemoteVideoTransport, mirror.device.transportId != nil,
              mirror.recoveryScreenOff == nil, !mirror.isRecordingVideo, !mirror.autoClickActive,
              !mirror.options.isAudioEnabled || mirror.options.audioSource != .mic else { return false }
        mirror.stop()
        pendingRestarts[mirror.id] = .recoverStream
        mirror.objectWillChange.send()
        objectWillChange.send()
        return true
    }

    func hasPendingRestart(_ mirror: MirrorSession) -> Bool { pendingRestarts[mirror.id] != nil }

    func cancelRestart(_ mirror: MirrorSession) {
        guard pendingRestarts.removeValue(forKey: mirror.id) != nil else { return }
        mirror.objectWillChange.send()
        objectWillChange.send()
    }

    enum GroupControlAction {
        case back
        case home
        case screenPower(off: Bool)
        case volumeUp
        case volumeDown
        case cleanBackground
    }

    /// The launcher requests an explicit on/off state, regardless of the current leader or list order.
    func setGroupControlEnabled(_ enabled: Bool) {
        guard enabled != groupControlEnabled else { return }
        if enabled {
            if let first = orderedSessions.first(where: \.canControl) {
                enableGroupControl(leader: first)
            }
        } else {
            let leader = sessions.values.first { $0.id == groupControlLeaderID }
            setManualInputSync(false)
            groupControlLeaderID = nil
            leader?.activeMTKView?.showFeedback("已关闭群控同步")
        }
    }

    func toggleGroupControl(leader: MirrorSession) {
        if groupControlLeaderID == leader.id {
            setGroupControlEnabled(false)
        } else {
            enableGroupControl(leader: leader)
        }
    }

    private func enableGroupControl(leader: MirrorSession) {
        guard sessions[leader.key] === leader, leader.canControl else {
            leader.activeMTKView?.showFeedback("当前窗口只读或未就绪，无法作为群控主控")
            return
        }
        let followers = orderedSessions.filter { $0.id != leader.id && $0.canControl }
        setManualInputSync(false)
        groupControlLeaderID = leader.id
        leader.activeMTKView?.showFeedback("已开启群控同步（\(followers.count) 个跟随窗口）", symbolName: "person.2.wave.2")
    }

    func broadcastGroupAction(_ action: GroupControlAction, from leader: MirrorSession) {
        guard groupControlLeaderID == leader.id, leader.canControl else { return }
        let followers = orderedSessions.filter { $0.id != leader.id && $0.canControl }
        for target in followers {
            guard let ws = target.workspace else { continue }
            switch action {
            case .back: ws.mtkView.inputController.sendBack()
            case .home: ws.mtkView.inputController.sendHome()
            case .screenPower(let off):
                ws.mtkView.inputController.setScreenPower(on: !off)
                ws.setScreenPowerVisual(isOff: off)
            case .volumeUp: ws.mtkView.inputController.sendVolumeUp()
            case .volumeDown: ws.mtkView.inputController.sendVolumeDown()
            case .cleanBackground: ws.triggerCleanBackgroundFromGroup()
            }
        }
    }

    func stopSessions(for device: ADBDevice) {
        for mirror in sessions(for: device) { mirror.stop() }
    }

    func cachedCatalog(for device: ADBDevice) -> AndroidAppCatalog? {
        appLists[device.id]
    }

    func profileReady(on device: ADBDevice, parent: Int) async throws -> Bool {
        guard canManageApps(on: device) else { return false }
        return try await appService.profileReady(on: device, parent: parent)
    }

    func copyAlias(for app: AndroidApp, on device: ADBDevice) -> String? {
        preferences.defaults.string(forKey: MirrorPreferenceStore.aliasPrefix + device.serial + "." + app.id)
    }

    func setCopyAlias(_ alias: String?, for app: AndroidApp, on device: ADBDevice) {
        guard app.space.badge != nil else { return }
        preferences.defaults.set(alias, forKey: MirrorPreferenceStore.aliasPrefix + device.serial + "." + app.id)
        objectWillChange.send()
    }

    private func physicalKey(for device: ADBDevice) -> String {
        guard let link = wirelessSwitches[device.serial], link.target.device.id == device.id,
              resolve(link.target) != nil else { return device.serial }
        return link.usb
    }

    private func isSwitching(_ device: ADBDevice) -> Bool {
        switchingEndpoint == device.serial || switchingSerial == physicalKey(for: device)
    }

    func canManageApps(on device: ADBDevice) -> Bool {
        !terminating && isOnline(device) && device.transportId?.isEmpty == false && !isSwitching(device)
    }

    func isReadOnly(_ device: ADBDevice) -> Bool {
        session(for: device)?.options.readOnlyMode == true || preferences.load(for: device).readOnlyMode
    }

    private func readCatalog(for device: ADBDevice, generation expected: UInt64?) async throws -> AndroidAppCatalog {
        let previous = appLists[device.id]
        for attempt in 0...1 {
            do {
                let list = try await appService.appCatalog(on: device, serverPath: MirrorSession.resolveServerPath())
                if !list.copiesIncomplete || attempt == 1 || (list.profile != .muMu && previous?.profile != .muMu) {
                    return list
                }
            } catch {
                try Task.checkCancellation()
                if case ADBError.appUserChanged = error { throw error }
                guard let previous, previous.profile == .muMu else { throw error }
                if attempt == 1 {
                    guard try await appService.activeAppUser(on: device) == previous.user else { throw ADBError.appUserChanged }
                    return previous.markingCopiesIncomplete()
                }
            }
            try await Task.sleep(for: .milliseconds(350))
            guard expected == generation && canManageApps(on: device) else { throw ADBError.commandFailed("设备连接已变化") }
        }
        throw ADBError.commandFailed("分身列表读取失败")
    }

    /// The window is bound to its device even if another device is selected on the dashboard.
    func catalog(for device: ADBDevice, refresh: Bool) async throws -> AndroidAppCatalog {
        guard canManageApps(on: device) else { throw ADBError.commandFailed("设备已断开或正在切换连接") }
        let originalGeneration = generation
        if !refresh, let cached = appLists[device.id], !cached.copiesIncomplete, try await appService.activeAppUser(on: device) == cached.user,
           generation == originalGeneration, canManageApps(on: device), !packageOperations.contains(device.id),
           let current = appLists[device.id], current.user == cached.user { return current }
        let list = try await readCatalog(for: device, generation: originalGeneration)
        try Task.checkCancellation()
        guard originalGeneration == generation, canManageApps(on: device) else {
            throw ADBError.commandFailed("设备连接已变化，请重新打开应用管理")
        }
        let updated = list.showingPausedCopies(from: appLists[device.id])
        appLists[device.id] = updated
        if updated.profile == .muMu, session(for: device) == nil { recognizeMuMu(device) }
        objectWillChange.send()
        return updated
    }

    func appUserChanged(on device: ADBDevice, refresh: Bool = true) {
        appLists[device.id] = nil
        if refresh { refreshAppManager(on: device) }
    }

    func installDroppedAPK(_ file: URL, on device: ADBDevice, user: Int) async throws {
        try await changePackage(.install(file), on: device, user: user, refreshManager: true)
    }

    func changePackage(_ change: AppPackageChange, on device: ADBDevice, user: Int, refreshManager: Bool = false) async throws {
        guard canManageApps(on: device), let lifetime = transportLifetimes[device.id] else {
            throw ADBError.commandFailed("请重新打开该设备的应用管理")
        }
        let readOnlyError = ADBError.commandFailed("只读模式下无法安装、卸载应用或管理设备上的分身。")
        guard !isReadOnly(device) else { throw readOnlyError }
        if case .uninstall(let app) = change {
            guard app.canRemove, app.space.parent == user else { throw ADBError.commandFailed("此应用不可移除") }
        }
        try Task.checkCancellation()
        guard packageOperations.insert(device.id).inserted else {
            throw ADBError.commandFailed("正在处理其他应用操作")
        }
        appLists[device.id] = nil
        defer {
            appLists[device.id] = nil
            packageOperations.remove(device.id)
            if refreshManager, transportLifetimes[device.id] == lifetime { refreshAppManager(on: device) }
        }
        // Device identity and permissions can change while ADB checks the Android user or profile.
        let service = appService.scoped { [weak self] target in
            guard let self, target.id == device.id, self.transportLifetimes[target.id] == lifetime else { return false }
            return self.canManageApps(on: target) && !self.isReadOnly(target)
        }
        do {
            try await service.changePackage(change, on: device, user: user)
        } catch is CancellationError where !Task.isCancelled && isReadOnly(device) {
            throw readOnlyError
        }
        if case .uninstall(let app) = change {
            preferences.removeCopyAlias(id: app.id, serial: device.serial)
            objectWillChange.send()
        }
    }

    func startOrFocus(device: ADBDevice) {
        if sessions[device.id] == nil { wirelessKeepAlive.cancel(device.serial) }
        startOrFocus(device: device, retry: nil)
    }

    func resumeWireless(_ device: ADBDevice, previous: MirrorSession,
                        reason: VideoEncoderFailure?, stock: Bool) -> MirrorSession? {
        guard !terminating, !isSwitching(device), cleanupOperation == nil, isOnline(device),
              !packageOperations.contains(device.id),
              !sessions.values.contains(where: { $0.device.serial == device.serial }) else { return nil }
        startOrFocus(device: device, retry: (previous, reason, stock), recovering: true)
        return sessions[device.id]
    }

    private func startOrFocus(device: ADBDevice,
                              retry: (previous: MirrorSession, reason: VideoEncoderFailure?, stock: Bool)?,
                              recovering: Bool = false) {
        guard !terminating else { return }
        if let existing = sessions[device.id] {
            latestFocusRequest = existing.id
            existing.focus()
            return
        }
        let key = physicalKey(for: device)
        guard !isSwitching(device), isOnline(device), !packageOperations.contains(device.id) else {
            failures[device.id] = "设备连接已变化或正在处理应用，请稍后重试"
            return
        }
        if sessions.values.contains(where: { physicalKey(for: $0.device) == key && $0.device.id != device.id }) {
            failures[device.id] = "该设备已有正在运行的投屏窗口"
            return
        }
        var settings = preferences.load(for: device)
        if let issue = preferences.bindingIssue(for: device) { statusMessage = issue }
        if let previous = retry?.previous {
            guard !needsStop(previous, for: settings) else { return }
            settings = previous.options
            if retry?.reason != nil { settings.selectedCodec = "h264" }
        }
        let recoveryScreenOff = recovering ? retry?.previous.isScreenOffState : retry?.previous.recoveryScreenOff
        let mirror = MirrorSession(device: device, generation: generation, options: settings,
                                   initiallyMuted: retry?.previous.isAudioMuted ?? (autoMuteAdditionalWindows && !sessions.isEmpty),
                                   owner: self, retryReason: retry?.reason, wirelessFallback: retry?.stock ?? false,
                                   recoveryScreenOff: recoveryScreenOff)
        failures[device.id] = nil
        if retry == nil || latestFocusRequest == retry?.previous.id { latestFocusRequest = mirror.id }
        sessions[device.id] = mirror
        workspaces.controller(for: device)?.bind(session: mirror)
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
        sessions[mirror.key] === mirror && mirror.generation == generation && isOnline(mirror.device)
    }

    func mayTakeFocus(_ mirror: MirrorSession) -> Bool {
        latestFocusRequest == mirror.id && NSApp.isActive && focusedID == nil
    }

    func focusChanged(_ mirror: MirrorSession, isKey: Bool) {
        guard sessions[mirror.key] === mirror else { return }
        if isKey {
            focusedID = mirror.id
            latestFocusRequest = mirror.id
        } else if focusedID == mirror.id {
            focusedID = nil
        }
        updateClipboardOwner()
    }

    func sessionChanged(_ mirror: MirrorSession) {
        guard sessions[mirror.key] === mirror else { return }
        objectWillChange.send()
        updateClipboardOwner()
    }

    private func updateClipboardOwner() {
        // A single remaining window can still be in the background.
        guard !terminating, let focusedID, let mirror = sessions.values.first(where: { $0.id == focusedID }),
              mirror.isStreaming, mirror.options.clipboardAllowed,
              isBound(mirror), let connection = mirror.connection else {
            clipboardOwnerID = nil
            clipboard.setOwner(nil)
            return
        }
        clipboardOwnerID = mirror.id
        clipboard.setOwner(mirror.id) { [weak connection] text in
            connection?.sendControlMessage(.setClipboard(text: text, paste: false))
        }
    }

    func didFinish(_ mirror: MirrorSession, failure: String?) {
        let restart = pendingRestarts.removeValue(forKey: mirror.id)
        guard sessions[mirror.key] === mirror else { return }
        if groupControlLeaderID == mirror.id {
            setManualInputSync(false)
            groupControlLeaderID = nil
        }
        if focusedID == mirror.id { focusedID = nil }
        sessions.removeValue(forKey: mirror.key)
        syncTaskPanels()
        if let failure {
            failures[mirror.device.id] = failure
        }
        updateClipboardOwner()
        if let restart, failure == nil, mirror.generation == generation {
            switch restart {
            case .fullDevice:
                if isOnline(mirror.device) {
                    startOrFocus(device: mirror.device)
                }
            case .retryH264(let reason):
                startOrFocus(device: mirror.device, retry: (mirror, reason, mirror.wirelessFallback))
            case .retryStockServer:
                startOrFocus(device: mirror.device, retry: (mirror, mirror.retryReason, true))
            case .recoverStream:
                let current = preferences.load(for: mirror.device)
                guard isOnline(mirror.device), !needsStop(mirror, for: current),
                      current.isAudioEnabled == mirror.options.isAudioEnabled,
                      current.audioSource == mirror.options.audioSource else { return }
                startOrFocus(device: mirror.device, retry: (mirror, mirror.retryReason, mirror.wirelessFallback),
                             recovering: true)
            }
        }
    }

    private var pendingRecordings: [UUID: Task<Void, Never>] = [:]
    var hasPendingRecordings: Bool { !pendingRecordings.isEmpty }

    func trackRecording(_ finish: Task<Void, Never>) {
        let id = UUID()
        pendingRecordings[id] = finish
        Task { [weak self] in
            await finish.value
            self?.pendingRecordings[id] = nil
        }
    }

    func stopAllAndAwaitCleanup(timeout: TimeInterval = 2) async {
        terminating = true
        wirelessKeepAlive.cancelAll()
        deviceHistory.update(from: devices, to: [])
        discardEncoderProbes(except: [])
        clipboard.setOwner(nil)
        let deadline = ContinuousClock.now + .seconds(timeout)
        for mirror in Array(sessions.values) { mirror.stop() }
        // The ADB deadline must never cut short a writer that is sealing an MP4.
        for finish in Array(pendingRecordings.values) { await finish.value }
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
                    let latest = await tracker.snapshot
                    guard self.applySnapshot(latest) else { continue }
                    if case .disconnected(let generation, let reason) = event,
                       generation == latest.generation, latest.devices.isEmpty {
                        self.statusMessage = "ADB 设备跟踪已断开: \(reason)"
                    }
                }
            }
        } catch {
            self.statusMessage = error.localizedDescription
        }
    }

    /// Keep tracker revisions authoritative. Without a tracker, accept the verified CLI list.
    func refreshAfterTransportChange(_ verified: [ADBDevice]? = nil, generation expected: UInt64?) async throws {
        if let tracker = deviceTracker {
            _ = try await tracker.refreshOnce()
            _ = applySnapshot(await tracker.snapshot)
        } else {
            let list: [ADBDevice]
            if let verified { list = verified }
            else { list = try await appService.getDevices(requireCompleteList: true) }
            if generation == expected { applyDeviceList(list, generation: expected) }
        }
    }

    public func refreshDevices(updateStatusMessage: Bool = true, includeWirelessScan: Bool = true) async {
        guard !Task.isCancelled else { return }
        await startDeviceTrackingIfNeeded()
        guard !Task.isCancelled else { return }
        do {
            let list: [ADBDevice]
            if let tracker = deviceTracker {
                _ = try await tracker.waitForInitialSnapshot()
                _ = try await tracker.refreshOnce()
                let latest = await tracker.snapshot
                guard !Task.isCancelled, applySnapshot(latest) else { return }
                list = latest.devices
            } else {
                list = try await appService.getDevices()
                try Task.checkCancellation()
                applyDeviceList(list, generation: nil)
            }
            if updateStatusMessage {
                self.statusMessage = "扫描完成: 发现 \(list.count) 台设备"
            }
        } catch {
            if updateStatusMessage {
                self.statusMessage = "扫描设备失败: \(error.localizedDescription)"
            }
        }
        if includeWirelessScan && !Task.isCancelled {
            await scanWirelessDevices()
        }
    }

    private var appliedRevision: UInt64 = 0

    @discardableResult
    func applySnapshot(_ snapshot: (generation: UInt64, revision: UInt64, devices: [ADBDevice])) -> Bool {
        if let generation {
            guard snapshot.generation > generation ||
                (snapshot.generation == generation && snapshot.revision >= appliedRevision) else { return false }
        }
        appliedRevision = snapshot.revision
        applyDeviceList(snapshot.devices, generation: snapshot.generation)
        return true
    }

    func applyDeviceList(_ list: [ADBDevice], generation: UInt64?) {
        if let previous = self.generation {
            guard let generation, generation >= previous else { return }
        }
        if self.generation != generation { appLists.removeAll(); wirelessKeepAlive.cancelAll() }
        let online = Set(list.filter { $0.state == .device }.map(\.id))
        let retained = self.generation == generation ? online : []
        // A transport ID can be reused after disconnect or an ADB server restart.
        transportLifetimes = transportLifetimes.filter { retained.contains($0.key) }
        for id in online where transportLifetimes[id] == nil { transportLifetimes[id] = UUID() }
        discardEncoderProbes(except: retained)
        let previousMuMu = preferences.muMuDevices
        preferences.muMuDevices = previousMuMu.filter { retained.contains($0.key) }
        appLists = appLists.filter { online.contains($0.key) }
        self.generation = generation
        deviceHistory.update(from: devices, to: list)
        self.devices = list
        syncTaskPanels()
        workspaces.syncConnectedDevices(list)
        filePanels.discardDisconnectedDevices(list)
        if statusMessage.hasPrefix("扫描完成: 发现 ") {
            let onlineCount = list.filter { $0.state == .device }.count
            statusMessage = onlineCount > 0 ? "就绪 · 已连接 \(onlineCount) 台设备" : "扫描完成: 发现 \(list.count) 台设备"
        }
        for model in appManagers.objectEnumerator()?.allObjects as? [AppManagerModel] ?? [] where !model.isConnected {
            model.close()
            appManagers.removeObject(forKey: model.device.id as NSString)
        }
        for mirror in Array(sessions.values) where !isBound(mirror) {
            mirror.stop(failure: "设备已断开或连接已变化，请重新投屏", recoverWireless: true)
        }
        if let current = selectedDevice {
            selectedDevice = list.first(where: { $0.id == current.id })
                ?? list.first(where: { $0.serial == current.serial && $0.state == .device })
            if selectedDevice?.id == current.id, previousMuMu[current.id] != preferences.muMuDevices[current.id] {
                loadingOptions = true
                options = preferences.load(for: current)
                loadingOptions = false
            }
        } else {
            selectedDevice = list.first(where: { $0.state == .device })
        }
    }

    public struct WirelessTarget: Equatable, Sendable {
        let device: ADBDevice
        fileprivate let lifetime: UUID
    }

    func wirelessTarget(serial: String) -> WirelessTarget? {
        let matches = devices.filter { $0.serial == serial && $0.state == .device }
        guard matches.count == 1, let device = matches.first,
              let lifetime = transportLifetimes[device.id] else { return nil }
        return WirelessTarget(device: device, lifetime: lifetime)
    }

    func resolve(_ target: WirelessTarget) -> ADBDevice? {
        guard transportLifetimes[target.device.id] == target.lifetime else { return nil }
        return devices.first { $0.id == target.device.id && $0.state == .device }
    }

    public enum WirelessPairOutcome: Sendable, Equatable {
        case failed(String)
        case pairedOnly(address: String, hostIP: String, message: String)
        case pairedAndConnected(address: String, connectedTarget: WirelessTarget)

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

    /// All callers await the same published snapshot, even if one window closes.
    @discardableResult
    public func scanWirelessDevices() async -> [DiscoveredWirelessDevice] {
        if let wirelessScan { return await wirelessScan.value }
        let scan = Task { @MainActor () -> [DiscoveredWirelessDevice] in
            defer {
                wirelessScan = nil
                isScanningWireless = false
            }
            do {
                let list = try await appService.getMdnsServices()
                discoveredWirelessDevices = list
                return list
            } catch {
                discoveredWirelessDevices = []
                wirelessScanFailed = !(error is CancellationError)
                return []
            }
        }
        wirelessScan = scan
        wirelessScanFailed = false
        isScanningWireless = true
        return await scan.value
    }

    func reconnectEndpoint(serial: String) async -> WirelessEndpoint? {
        if let endpoint = WirelessEndpoint(address: serial) { return endpoint }
        let services = await scanWirelessDevices()
        guard !Task.isCancelled else { return nil }
        return DiscoveredWirelessDevice.endpointForOnlineDevice(serial: serial, pairedGuid: nil, services: services)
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

    enum WirelessConnectionResult: Equatable {
        case connected(WirelessTarget)
        case failed(String)

        var didConnect: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    @discardableResult
    public func connectWifi(ip: String, port: Int = 5555) async -> Bool {
        guard let endpoint = WirelessEndpoint(ip: ip, port: port) else {
            statusMessage = "Wi-Fi 连接地址或端口无效"
            return false
        }
        return await connectWireless(endpoint).didConnect
    }

    func connectWireless(_ endpoint: WirelessEndpoint, tls: Bool = false) async -> WirelessConnectionResult {
        guard !Task.isCancelled else { return .failed("已取消连接") }
        guard cleanupOperation == nil else { return .failed("正在清理设备，请稍后再试") }
        wirelessConnectionCount += 1
        defer { wirelessConnectionCount -= 1 }
        let target = ADBManager.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port)
        statusMessage = "正在通过 Wi-Fi 连接 \(target) ..."
        do {
            let success = try await appService.connectWifi(ip: endpoint.ip, port: endpoint.port)
            try Task.checkCancellation()
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            try Task.checkCancellation()
            guard success else {
                statusMessage = tls ? "连接 \(target) 未成功，请检查是否已与这台 Mac 配对。"
                    : "Wi-Fi 连接未响应，请检查手机 IP 与端口"
                return .failed(statusMessage)
            }
            guard let match = wirelessTarget(serial: target) else {
                statusMessage = "未能确认设备连接，请刷新后重试。"
                return .failed(statusMessage)
            }
            rememberWirelessConnectEndpoint(ip: endpoint.ip, port: endpoint.port)
            selectedDevice = match.device
            statusMessage = "Wi-Fi 连接成功: \(target)"
            return .connected(match)
        } catch {
            guard !Task.isCancelled else { return .failed("已取消连接") }
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            guard !Task.isCancelled else { return .failed("已取消连接") }
            statusMessage = "Wi-Fi 连接失败: \(error.localizedDescription)"
            return .failed(statusMessage)
        }
    }

    public func pairAndConnectWirelessDevice(address: String, code: String) async -> WirelessPairOutcome {
        guard !Task.isCancelled else { return .failed("已取消无线配对") }
        guard cleanupOperation == nil else { return .failed("正在清理设备，请稍后再试") }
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
            let res = try await appService.pairDeviceDetailed(address: normalizedAddress, code: normalizedCode)
            try Task.checkCancellation()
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
                try Task.checkCancellation()
                if let autoConnected = ADBDevice.selectAutoConnectedDevice(
                    from: devices,
                    pairedHostIP: pairedHostIP,
                    pairedGuid: res.pairedGuid,
                    previousOnlineSerials: previousOnlineSerials
                ), let match = wirelessTarget(serial: autoConnected.serial) {
                    let services = await scanWirelessDevices()
                    try Task.checkCancellation()
                    guard let current = resolve(match) else { continue }
                    selectedDevice = current
                    if let endpoint = DiscoveredWirelessDevice.endpointForOnlineDevice(
                        serial: autoConnected.serial, pairedGuid: res.pairedGuid, services: services
                    ) {
                        rememberWirelessConnectEndpoint(ip: endpoint.ip, port: endpoint.port)
                    }
                    statusMessage = "🎉 配对并自动连接成功: \(autoConnected.serial)"
                    return .pairedAndConnected(address: normalizedAddress, connectedTarget: match)
                }

                let services = await scanWirelessDevices()
                try Task.checkCancellation()
                if let candidate = DiscoveredWirelessDevice.selectConnectCandidate(
                    from: services,
                    pairedHostIP: pairedHostIP,
                    pairedGuid: res.pairedGuid
                ) {
                    statusMessage = "已发现无线端口 \(candidate.address)，正在自动连接..."
                    let target = ADBManager.formatEndpointTarget(ip: candidate.ip, port: candidate.port)
                    do {
                        _ = try await appService.connectWifi(ip: candidate.ip, port: candidate.port)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastConnectError = error
                    }
                    try Task.checkCancellation()
                    await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                    try Task.checkCancellation()
                    let matchedDevice = devices.first(where: { $0.serial == target && $0.state == .device })
                        ?? ADBDevice.selectAutoConnectedDevice(
                            from: devices,
                            pairedHostIP: pairedHostIP,
                            pairedGuid: res.pairedGuid,
                            previousOnlineSerials: previousOnlineSerials
                        )
                    if let matchedDevice, let match = wirelessTarget(serial: matchedDevice.serial) {
                        await scanWirelessDevices()
                        try Task.checkCancellation()
                        guard let current = resolve(match) else { continue }
                        rememberWirelessConnectEndpoint(ip: candidate.ip, port: candidate.port)
                        selectedDevice = current
                        statusMessage = "🎉 配对并自动连接成功: \(current.serial)"
                        return .pairedAndConnected(address: normalizedAddress, connectedTarget: match)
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
            return .failed("已取消无线配对")
        } catch {
            guard !Task.isCancelled else { return .failed("已取消无线配对") }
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
        guard let endpoint = WirelessEndpoint(address: device.address), !device.isPairing else { return false }
        return await connectWireless(endpoint, tls: device.isTlsConnect).didConnect
    }

    func canSwitchToWireless(_ device: ADBDevice) -> Bool {
        !terminating
            && cleanupOperation == nil
            && !isSwitchingWireless
            && !device.isWifi
            && isOnline(device)
            && !packageOperations.contains(device.id)
            && !sessions(for: device).contains { $0.phase == .stopping }
    }

    @discardableResult
    func switchToWirelessWithFeedback(_ device: ADBDevice, confirm: ([MirrorSession]) -> Bool) async -> WirelessConnectionResult? {
        guard canSwitchToWireless(device) else { return nil }
        wirelessSwitchFeedback = nil
        let result = await switchToWireless(device, confirm: confirm)
        switch result {
        case .connected(let target):
            wirelessSwitchFeedback = .connected(target: target)
        case .failed(let message):
            wirelessSwitchFeedback = .failed(message)
        case nil:
            break
        }
        return result
    }

    @discardableResult
    func requestWirelessSwitch(_ device: ADBDevice, confirm: ([MirrorSession]) -> Bool) async -> Bool {
        await switchToWireless(device, confirm: confirm) != nil
    }

    /// Carry only the restriction across a verified switch. Keep endpoint-specific profiles
    /// independent, and never grant control just because the USB side permits it.
    private func protectWirelessTarget(_ target: ADBDevice) {
        preferences.setProtection(true, serial: target.serial)
        let settings = preferences.load(for: target)
        if selectedDevice?.id == target.id {
            loadingOptions = true
            options = settings
            loadingOptions = false
        }
        reconcileRunningSessions(on: target, with: settings)
    }

    /// A cancelled confirmation or a changed transport produces no feedback.
    func switchToWireless(_ device: ADBDevice, confirm: ([MirrorSession]) -> Bool) async -> WirelessConnectionResult? {
        guard cleanupOperation == nil else { return .failed("正在清理设备，请稍后再试") }
        let mirrors = sessions(for: device)
        let expectedGeneration = generation
        func canSwitch() -> Bool {
            !Task.isCancelled && !terminating && cleanupOperation == nil && !isSwitchingWireless && !device.isWifi && isOnline(device)
                && !packageOperations.contains(device.id) && generation == expectedGeneration
                && !mirrors.contains(where: { $0.phase == .stopping })
        }
        guard canSwitch(), mirrors.isEmpty || confirm(mirrors), canSwitch(),
              Set(sessions(for: device).map(\.id)) == Set(mirrors.map(\.id)) else { return nil }
        let readOnly = preferences.load(for: device).readOnlyMode || mirrors.contains { $0.options.readOnlyMode }
        if let alias = sessions.values.first(where: { $0.device.isWifi && physicalKey(for: $0.device) == device.serial }) {
            guard alias.isCurrent, let match = wirelessTarget(serial: alias.device.serial),
                  alias.device.id == match.device.id else { return nil }
            let mustStop = readOnly && !alias.options.readOnlyMode
            if mustStop {
                guard confirm([alias]), canSwitch(), alias.isCurrent, resolve(match) != nil else { return nil }
            }
            if readOnly { protectWirelessTarget(match.device) }
            statusMessage = mustStop ? "已启用无线只读保护，请重新投屏。" : "已在无线投屏：\(alias.device.mirrorTitle)"
            return .connected(match)
        }
        switchingSerial = device.serial
        defer {
            switchingEndpoint = nil
            switchingSerial = nil
            syncTaskPanels()
        }
        for mirror in mirrors { mirror.stop() }
        for mirror in mirrors { await mirror.cleanupTask?.value }
        guard !Task.isCancelled, !terminating, expectedGeneration == generation, isOnline(device) else { return nil }

        statusMessage = "正在为 \(device.model ?? device.serial) 切换无线免插线模式..."
        do {
            let ip = try await appService.switchToWireless(serial: device.serial, transportId: device.transportId) { endpoint in
                guard !self.terminating, self.generation == expectedGeneration, self.isOnline(device) else {
                    throw CancellationError()
                }
                // A separately opened wireless window may be recording. An IP alone
                // does not authorize stopping it or changing its permissions.
                guard !self.sessions.values.contains(where: { $0.device.serial == endpoint }) else {
                    throw ADBError.commandFailed("该无线地址已有投屏窗口，请核对设备并停止该窗口后再切换。")
                }
                self.switchingEndpoint = endpoint
            }
            try Task.checkCancellation()
            let wifiSerial = ADBManager.formatEndpointTarget(ip: ip, port: 5555)
            try await refreshAfterTransportChange(generation: expectedGeneration)
            try Task.checkCancellation()
            guard !terminating, generation == expectedGeneration, let match = wirelessTarget(serial: wifiSerial) else {
                return .failed("未能确认无线连接，请保留 USB 连接并刷新设备。")
            }
            if readOnly || preferences.load(for: device).readOnlyMode {
                protectWirelessTarget(match.device)
            }
            wirelessSwitches[wifiSerial] = (device.serial, match)
            rememberWirelessConnectEndpoint(ip: ip, port: 5555)
            selectedDevice = match.device
            statusMessage = "🎉 成功切换为无线投屏模式 (\(wifiSerial))！现在可以拔下 USB 数据线。"
            return .connected(match)
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            try? await refreshAfterTransportChange(generation: expectedGeneration)
            guard !Task.isCancelled else { return nil }
            statusMessage = "切换无线模式失败: \(error.localizedDescription)"
        }
        return .failed(statusMessage)
    }
}
