import AppKit
import MetalCastCore

/// Reserve the target synchronously, including during startup and asynchronous cleanup.
struct MirrorSessionKey: Hashable {
    let deviceID: ADBDevice.ID
    let userID: Int?
    let packageName: String?

    private let desktopHost: Bool

    init(_ device: ADBDevice, projection: AppProjection?, desktopHost: Bool = false) {
        self.desktopHost = desktopHost
        deviceID = device.id
        userID = projection?.app.space.user
        packageName = projection?.desktop == nil ? projection?.app.packageName : nil
    }

    init(_ device: ADBDevice, app: AndroidApp? = nil) {
        desktopHost = false
        deviceID = device.id
        userID = app?.space.user
        packageName = app?.packageName
    }
}

enum DeviceMirrorMode { case idle, fullDevice, applications, desktop }

@MainActor
public final class SessionManager: ObservableObject {
    public static let shared = SessionManager()

    @Published public var devices: [ADBDevice] = []
    @Published public var selectedDevice: ADBDevice? {
        didSet {
            guard oldValue?.id != selectedDevice?.id else { return }
            loadingOptions = true
            options = preferences.load(for: selectedDevice)
            appOptions = preferences.loadAppOptions(for: selectedDevice)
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
    @Published private(set) var sessions: [MirrorSessionKey: MirrorSession] = [:]
    @Published private(set) var failures: [ADBDevice.ID: String] = [:]
    @Published var options: MirrorLaunchOptions {
        didSet {
            guard !loadingOptions, oldValue != options, let device = selectedDevice else { return }
            var link = preferences.deviceLink(device.serial, .full)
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
            preferences.saveLink(link, serial: device.serial, mode: .full)
            reconcileRunningSessions(on: device, with: options)
        }
    }
    @Published var appOptions: AppMirrorOptions {
        didSet {
            guard !loadingOptions, oldValue != appOptions, let device = selectedDevice else { return }
            var link = preferences.deviceLink(device.serial, .app)
            var patch = ProjectionValues.app(appOptions).differing(from: .app(oldValue))
            if appOptions.qualityPreset != .custom && appOptions.qualityPreset != oldValue.qualityPreset {
                patch.edge = appOptions.displaySettings.longEdge
                patch.fps = appOptions.selectedFps
                patch.bitrate = appOptions.selectedBitrate
                patch.codec = appOptions.selectedCodec
                patch.size = appOptions.displaySettings.size
                patch.dpi = appOptions.displaySettings.dpi
            }
            link.custom = link.custom.merging(patch)
            preferences.saveLink(link, serial: device.serial, mode: .app)
            applyAppInputPreferences(on: device)
        }
    }
    @Published var globalDefaultFullOptions: MirrorLaunchOptions {
        didSet {
            guard !loadingOptions, oldValue != globalDefaultFullOptions else { return }
            preferences.save(globalDefaultFullOptions, for: nil)
            refreshProjectionSettings()
        }
    }
    @Published var globalDefaultAppOptions: AppMirrorOptions {
        didSet {
            guard !loadingOptions, oldValue != globalDefaultAppOptions else { return }
            preferences.saveAppOptions(globalDefaultAppOptions, for: nil)
            refreshProjectionSettings()
        }
    }
    @Published var useLegacyScrcpy: Bool {
        didSet {
            guard oldValue != useLegacyScrcpy else { return }
            preferences.defaults.set(useLegacyScrcpy, forKey: Self.legacyServerKey)
            discardEncoderProbes(except: [])
            // Preserve the active task inventory while forcing a fresh read
            // with the selected server, including after a failed 5.1 listing.
            for read in catalogReads.values { read.cancel() }
            catalogReads.removeAll()
            catalogDates.removeAll()
        }
    }
    private static let legacyServerKey = "MetalCast.Pref.useLegacyScrcpy"
    var scrcpyServer: ScrcpyServer? { ScrcpyServer.bundled(legacyOnly: useLegacyScrcpy) }

    @Published public var keepMenuBarResident: Bool {
        didSet { preferences.keepMenuBarResident = keepMenuBarResident }
    }
    @Published public var autoMuteAdditionalWindows: Bool {
        didSet { preferences.autoMuteAdditionalWindows = autoMuteAdditionalWindows }
    }
    @Published private(set) var clipboardOwnerID: UUID?
    private var loadingOptions = false
    let preferences: MirrorPreferenceStore
    let appService: ADBManager
    let desktopIcons = DesktopIcons()
    let desktopResources = DesktopResources()
    private let launcher: @MainActor (MirrorSession) async -> Void
    let clipboard: ClipboardManager
    private(set) var generation: UInt64?
    // A restart belongs to exactly one outgoing session. Finish it synchronously
    // with removal from sessions, so Stop All cannot race an untracked Task.
    private enum PendingRestartTarget {
        case fullDevice
        case desktop(DesktopConfiguration)
        case app(AppProjection)
        case retryH264(VideoEncoderFailure)
    }
    private var pendingRestarts: [UUID: PendingRestartTarget] = [:]
    private var pendingFullSwitches: [ADBDevice.ID: Set<UUID>] = [:]
    @Published private(set) var videoEncoders: [ADBDevice.ID: VideoEncoders] = [:]
    private var encoderProbes: [ADBDevice.ID: Task<VideoEncoders?, Never>] = [:]
    private var appLists: [ADBDevice.ID: AndroidAppCatalog] = [:]
    private var catalogDates: [ADBDevice.ID: ContinuousClock.Instant] = [:]
    private var catalogReads: [ADBDevice.ID: Task<AndroidAppCatalog, Error>] = [:]

    func desktopCatalogIsFresh(on device: ADBDevice, user: Int) -> Bool {
        // Freeform desktops can only launch personal apps. An unreadable
        // work/copy inventory does not invalidate a verified personal list.
        guard let list = appLists[device.id], list.user == user, list.launchWarning == nil,
              let date = catalogDates[device.id] else { return false }
        return date.duration(to: .now) < .seconds(60)
    }

    private func invalidateCatalog(on id: ADBDevice.ID) {
        catalogReads.removeValue(forKey: id)?.cancel()
        catalogDates[id] = nil
        appLists[id] = nil
    }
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
    private var terminating = false
    private(set) var macSleeping = false
    private var wakeTask: Task<Void, Never>?
    @Published private(set) var pendingDesktops: [String: Task<Void, Never>] = [:]
    private var focusedID: UUID?
    private var latestFocusRequest: UUID?
    private(set) var wirelessAliases: [String: String] = [:]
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

    init(defaults: UserDefaults = .standard, clipboard: ClipboardManager? = nil, appService: ADBManager = .shared,
         launcher: @escaping @MainActor (MirrorSession) async -> Void = { await $0.launch() }) {
        self.preferences = MirrorPreferenceStore(defaults: defaults)
        self.appService = appService
        let defaultFull = preferences.load(for: nil)
        let defaultApp = preferences.loadAppOptions(for: nil)
        self.options = defaultFull
        self.appOptions = defaultApp
        self.globalDefaultFullOptions = defaultFull
        self.globalDefaultAppOptions = defaultApp
        self.keepMenuBarResident = preferences.keepMenuBarResident
        self.useLegacyScrcpy = defaults.bool(forKey: Self.legacyServerKey)
        self.autoMuteAdditionalWindows = preferences.autoMuteAdditionalWindows
        self.clipboard = clipboard ?? ClipboardManager()
        self.launcher = launcher
        screenshotCopyOnly = defaults.bool(forKey: "MetalCast.Pref.screenshotCopyOnly")
        screenshotDirectoryPath = defaults.string(forKey: "MetalCast.Pref.screenshotDirectoryPath") ?? ""
        wirelessEndpointHistory = wirelessEndpointStore.load()
    }

    var hasCustomFullOptionsForSelectedDevice: Bool {
        selectedDevice.map { preferences.hasCustomOptions(for: $0) } ?? false
    }

    var hasCustomAppOptionsForSelectedDevice: Bool {
        selectedDevice.map { preferences.hasCustomAppOptions(for: $0) } ?? false
    }

    // Compare against what is actually running, including legacy defaults. An app never
    // owns automatic clipboard sync, so a full-device clipboard change must leave it alone.
    private func needsStop(_ mirror: MirrorSession, for target: MirrorLaunchOptions) -> Bool {
        mirror.options.readOnlyMode != target.readOnlyMode ||
        (mirror.isFullDevice && mirror.options.clipboardAllowed != target.clipboardAllowed)
    }

    private func reconcileRunningSessions(on device: ADBDevice, with target: MirrorLaunchOptions) {
        for mirror in sessions(for: device) {
            if !mirror.isFullDevice && !preferences.protected(device.serial) { continue }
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
        guard selectedDevice?.id == device.id else { return false }
        let target = override ?? globalDefaultFullOptions
        let previous = options
        let expectedGeneration = generation
        func affected() -> [MirrorSession] {
            sessions(for: device).filter { $0.canStop && needsStop($0, for: target) }
        }
        let pending = affected()
        guard pending.isEmpty || confirm(pending),
              selectedDevice?.id == device.id, generation == expectedGeneration, options == previous,
              target == (override ?? globalDefaultFullOptions),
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
        globalDefaultAppOptions = preferences.loadAppOptions(for: nil)
        options = preferences.load(for: selectedDevice)
        appOptions = preferences.loadAppOptions(for: selectedDevice)
        loadingOptions = false
        for mirror in orderedSessions where mirror.isCurrent {
            if !mirror.isFullDevice {
                mirror.refreshAppPreferences()
            } else {
                mirror.applyLiveOptions(preferences.load(for: mirror.device))
            }
        }
    }

    private func applyAppInputPreferences(on device: ADBDevice) {
        for mirror in sessions(for: device) {
            mirror.refreshAppPreferences()
        }
    }

    func updateAppOptions(_ override: AppMirrorOptions?, for device: ADBDevice) {
        guard selectedDevice?.id == device.id else { return }
        if let override {
            appOptions = override
        } else {
            preferences.resetAppOptions(for: device)
            loadingOptions = true
            appOptions = globalDefaultAppOptions
            loadingOptions = false
            applyAppInputPreferences(on: device)
        }
    }

    /// Share one probe between settings and concurrent launches on the same transport.
    /// A failed probe is inconclusive and must not block a launch or poison the cache.
    @discardableResult
    func detectVideoEncoders(for device: ADBDevice, server: ScrcpyServer? = nil) async -> VideoEncoders? {
        guard isOnline(device), !terminating else { return nil }
        if let found = videoEncoders[device.id] { return found }
        if let pending = encoderProbes[device.id] { return await pending.value }
        guard let server = server ?? scrcpyServer else { return nil }
        let expected = generation
        let probe = Task { @MainActor [weak self, appService] () -> VideoEncoders? in
            let result = try? await appService.listVideoEncoders(on: device, server: server)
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

    func appOptions(for device: ADBDevice) -> AppMirrorOptions {
        preferences.loadAppOptions(for: device)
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
        orderedSessions.filter { $0.device.id == device.id }
    }

    func session(for device: ADBDevice, app: AndroidApp? = nil) -> MirrorSession? {
        sessions[MirrorSessionKey(device, app: app)]
    }

    func mode(for device: ADBDevice) -> DeviceMirrorMode {
        if session(for: device) != nil { return .fullDevice }
        if desktop(for: device) != nil { return .desktop }
        return sessions.keys.contains { $0.deviceID == device.id } ? .applications : .idle
    }

    func restartMuMu(_ mirror: MirrorSession, display: Int) {
        guard mirror.isCurrent, display > 0, var projection = mirror.projection,
              projection.screen == .muMuNative, canChooseApp(on: mirror.device) else { return }
        projection.restartDisplay = display
        projection.existingMuMuTarget = nil
        mirror.stop()
        pendingRestarts[mirror.id] = .app(projection)
        mirror.objectWillChange.send()
        objectWillChange.send()
    }

    func resumeFullAfterPermissionChange(_ mirror: MirrorSession) {
        guard isBound(mirror), mirror.phase == .stopping, mirror.isFullDevice else { return }
        pendingRestarts[mirror.id] = .fullDevice
        mirror.objectWillChange.send()
        objectWillChange.send()
    }

    /// Reconnects ONLY this single mirror window without disturbing peer windows or other devices.
    /// Optionally switches a MuMu native app session back to a scrcpy virtual display.
    func reconnectSingleSession(_ mirror: MirrorSession, fallbackToVirtualDisplay: Bool = false) {
        guard mirror.isCurrent else { return }
        if let host = mirror.desktopHost {
            mirror.stop()
            pendingRestarts[mirror.id] = .desktop(host)
        } else if var projection = mirror.projection {
            projection.restartDisplay = nil
            projection.existingMuMuTarget = nil
            if projection.screen == .muMuNative || projection.screen == .muMuVirtual {
                let useNative = !fallbackToVirtualDisplay && appOptions(for: mirror.device, app: projection.app).preferMuMuNativeDisplay
                projection.screen = useNative ? .muMuNative : .muMuVirtual
            }
            mirror.stop()
            pendingRestarts[mirror.id] = .app(projection)
        } else {
            mirror.stop()
            pendingRestarts[mirror.id] = .fullDevice
        }
        mirror.objectWillChange.send()
        objectWillChange.send()
    }

    /// Only before the first frame. The outgoing session retains the slot and owns
    /// the retry until its process, reverse tunnel and display have been cleaned up.
    func retryWithH264(_ mirror: MirrorSession, reason: VideoEncoderFailure) -> Bool {
        guard mirror.desktopParent == nil, mirror.isCurrent, mirror.phase == .starting, !mirror.hasReceivedFirstFrame,
              mirror.options.selectedCodec == "h265", mirror.retryReason == nil,
              videoEncoders[mirror.device.id]?.h264 != false, !terminating else { return false }
        mirror.stop()
        pendingRestarts[mirror.id] = .retryH264(reason)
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

    func isSwitchingToFull(_ device: ADBDevice) -> Bool { pendingFullSwitches[device.id] != nil }

    func stopSessions(for device: ADBDevice) {
        cancelDesktopReturn(device.serial)
        if pendingFullSwitches.removeValue(forKey: device.id) != nil { objectWillChange.send() }
        for mirror in sessions(for: device) { mirror.stop() }
    }

    /// Stops all active app windows on `device` and starts full-device mirroring once cleanup finishes.
    /// Peer devices and independent file transfers remain completely untouched.
    func switchDeviceToFullScreen(_ device: ADBDevice) {
        let targets = sessions(for: device)
        guard !targets.isEmpty, targets.allSatisfy({ $0.projection != nil && $0.isCurrent }),
              !packageOperations.contains(device.id), !terminating else { return }
        // The last outgoing window completes the switch. A later stop or disconnect cancels it.
        pendingFullSwitches[device.id] = Set(targets.map(\.id))
        for mirror in targets { mirror.stop() }
    }

    func recentAppIDs(for device: ADBDevice) -> [String] {
        preferences.defaults.stringArray(forKey: MirrorPreferenceStore.recentPrefix + device.serial) ?? []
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
        if let mirror = session(for: device, app: app) {
            mirror.mirrorWindowController?.updateDeviceName(mirror.title)
            mirror.objectWillChange.send()
        }
        objectWillChange.send()
    }

    func canManageApps(on device: ADBDevice) -> Bool {
        !terminating && isOnline(device) && device.transportId?.isEmpty == false &&
            switchingSerial != (wirelessAliases[device.serial] ?? device.serial)
    }

    func canRequestApp(on device: ADBDevice) -> Bool {
        canManageApps(on: device) && !packageOperations.contains(device.id) && !isSwitchingToFull(device) &&
            session(for: device)?.phase != .stopping && !preferences.protected(device.serial)
    }

    func canChooseApp(on device: ADBDevice) -> Bool {
        canRequestApp(on: device) && mode(for: device) != .fullDevice
    }

    /// Commit a confirmed mode switch only for the exact window the user saw.
    /// didFinish starts the new instance after cleanup, and Stop All can still cancel it.
    @discardableResult
    func requestAppProjection(_ projection: AppProjection, on device: ADBDevice,
                              confirm: (MirrorSession) -> Bool) -> Bool {
        guard canRequestApp(on: device), projection.app.canLaunch, projection.desktop == nil,
              desktop(for: device) == nil else { return false }
        if projection.screen == .virtual, appOptions(for: device, app: projection.app).displaySettings.source == .native {
            failures[device.id] = "此设备不支持 MuMu 独立屏，请将屏幕来源改为自动或虚拟屏"
            return false
        }
        if let full = session(for: device) {
            guard full.isCurrent, confirm(full), full.isCurrent, canRequestApp(on: device) else { return false }
            full.stop()
            pendingRestarts[full.id] = .app(projection)
            full.objectWillChange.send()
            objectWillChange.send()
            return true
        }
        startOrFocus(device: device, projection: projection)
        return session(for: device, app: projection.app)?.isCurrent == true
    }

    /// Remember verified installations across disconnects. MuMu can keep an
    /// empty user and later put a different account in the same package slot.
    private func reconcileMuMu(_ list: AndroidAppCatalog, on device: ADBDevice) -> Set<String> {
        guard list.profile == .muMu, !list.copiesIncomplete else { return [] }
        let defaults = preferences.defaults
        let key = MirrorPreferenceStore.installationsPrefix + device.serial
        let previous = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: MuMuInstallation].self, from: $0)
        } ?? [:]
        var current = list.muMuInstallations
        var removed = Set<String>()
        for (id, old) in previous {
            if let new = current[id] {
                if new == MuMuInstallation.unknown { current[id] = old }
                if !new.replaces(old) { continue }
            }
            removed.insert(id)
        }
        if current != previous, let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: key)
        }
        return removed
    }

    private func readCatalog(for device: ADBDevice, generation expected: UInt64?) async throws -> AndroidAppCatalog {
        let previous = appLists[device.id]
        for attempt in 0...1 {
            do {
                let list = try await appService.appCatalog(on: device, server: scrcpyServer)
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
        if !refresh, catalogDates[device.id] != nil, let cached = appLists[device.id], !cached.copiesIncomplete,
           try await appService.activeAppUser(on: device) == cached.user,
           generation == originalGeneration, canManageApps(on: device), !packageOperations.contains(device.id),
           catalogDates[device.id] != nil, let current = appLists[device.id], current.user == cached.user { return current }
        try Task.checkCancellation()
        guard generation == originalGeneration, canManageApps(on: device) else {
            throw ADBError.commandFailed("设备连接已变化，请重新打开应用管理")
        }
        // The launcher, Dock and restore pass may all need a cold inventory
        // simultaneously. Share the read and apply its reconciliation just once.
        if let pending = catalogReads[device.id] { return try await pending.value }
        let read = Task { @MainActor in
            defer { if !Task.isCancelled { catalogReads[device.id] = nil } }
            try Task.checkCancellation()
            return try await refreshCatalog(for: device, generation: originalGeneration)
        }
        catalogReads[device.id] = read
        return try await read.value
    }

    private func refreshCatalog(for device: ADBDevice, generation originalGeneration: UInt64?) async throws -> AndroidAppCatalog {
        let list = try await readCatalog(for: device, generation: originalGeneration)
        try Task.checkCancellation()
        guard originalGeneration == generation, canManageApps(on: device) else {
            throw ADBError.commandFailed("设备连接已变化，请重新打开应用管理")
        }
        let updated = list.showingPausedCopies(from: appLists[device.id])
        appLists[device.id] = updated
        catalogDates[device.id] = .now
        objectWillChange.send()
        let removed = reconcileMuMu(updated, on: device)
            .union(preferences.replacedProfiles(on: device, serials: updated.profileSerials))
        for mirror in sessions(for: device) {
            if let user = mirror.desktopUser, user != list.user {
                mirror.stop(failure: ADBError.appUserChanged.localizedDescription)
                continue
            }
            guard let app = mirror.projection?.app else { continue }
            if case .muMu = app.space, app.space.parent == list.user {
                if list.copiesIncomplete { continue }
                if updated.muMuInstallations[app.id] != nil && !removed.contains(app.id) { continue }
            }
            if app.space.parent != list.user || updated.isUnavailable(app) || removed.contains(app.id)
                || (app.space.badge != nil && !updated.apps.contains { $0.space == app.space && $0.id == app.id }) {
                mirror.stop(failure: "应用所属的 Android 用户或分身状态已变化，请刷新后重新投屏")
            }
        }
        // Window teardown may save its last frame, so purge only after closing it.
        for id in removed { preferences.removeProjectionApp(id, serial: device.serial) }
        return updated
    }

    func appUserChanged(on device: ADBDevice, refresh: Bool = true) {
        cancelDesktopReturn(device.serial)
        invalidateCatalog(on: device.id)
        for mirror in sessions(for: device) where !mirror.isFullDevice {
            mirror.stop(failure: ADBError.appUserChanged.localizedDescription)
        }
        if refresh { refreshAppManager(on: device) }
    }

    private func beginPackageOperation(on device: ADBDevice) throws {
        guard !terminating, isOnline(device), switchingSerial != (wirelessAliases[device.serial] ?? device.serial),
              !sessions(for: device).contains(where: \.isClosingApp),
              packageOperations.insert(device.id).inserted else {
            throw ADBError.commandFailed("设备不可用或正在处理其他应用操作")
        }
        invalidateCatalog(on: device.id)
    }

    private func finishPackageOperation(on device: ADBDevice) {
        invalidateCatalog(on: device.id)
        packageOperations.remove(device.id)
    }

    func installDroppedAPK(_ file: URL, on device: ADBDevice, user: Int) async throws {
        try beginPackageOperation(on: device)
        let expectedGeneration = generation
        defer {
            finishPackageOperation(on: device)
            if generation == expectedGeneration { refreshAppManager(on: device) }
        }
        try await appService.installApk(serial: device.serial, transportId: device.transportId, apkPath: file.path, user: user)
    }

    func changePackage(_ change: AppPackageChange, on device: ADBDevice, user: Int) async throws {
        guard canManageApps(on: device) else { throw ADBError.commandFailed("请重新打开该设备的应用管理") }
        try beginPackageOperation(on: device)
        defer { finishPackageOperation(on: device) }
        let originalGeneration = generation
        if case .uninstall(let app) = change {
            guard app.canRemove, app.space.parent == user else { throw ADBError.commandFailed("此应用不可移除") }
            if let target = session(for: device, app: app) {
                // A stale list must not close a live window. The service rechecks
                // the same identity after asynchronous display cleanup.
                try await appService.validateRemoval(app, on: device, user: user)
                try Task.checkCancellation()
                guard target.isCurrent else { throw ADBError.commandFailed("投屏状态已变化，请刷新应用列表") }
                target.stop()
                await target.cleanupTask?.value
            }
        }
        try Task.checkCancellation()
        guard originalGeneration == generation, canManageApps(on: device) else {
            throw ADBError.commandFailed("设备连接已变化，已取消操作")
        }
        try await appService.changePackage(change, on: device, user: user)
        if case .uninstall(let app) = change {
            preferences.removeProjectionApp(app.id, serial: device.serial)
            objectWillChange.send()
        }
    }

    func startOrFocus(device: ADBDevice, projection: AppProjection? = nil, desktopHost: DesktopConfiguration? = nil) {
        startOrFocus(device: device, projection: projection, desktopHost: desktopHost, retry: nil)
    }

    private func startOrFocus(device: ADBDevice, projection: AppProjection?, desktopHost: DesktopConfiguration? = nil,
                              retry: (previous: MirrorSession, reason: VideoEncoderFailure)?, returning: DesktopReturn? = nil) {
        guard !terminating, !isSwitchingToFull(device) else { return }
        guard projection?.desktop?.mode != .windows else { return } // Only a desktop can create pane streams.
        cancelDesktopReturn(device.serial)
        let key = MirrorSessionKey(device, projection: projection, desktopHost: desktopHost != nil)
        if let existing = sessions[key] {
            latestFocusRequest = existing.id
            existing.focus()
            return
        }
        let physicalKey = wirelessAliases[device.serial] ?? device.serial
        guard switchingSerial != physicalKey, isOnline(device), !packageOperations.contains(device.id) else {
            failures[device.id] = "设备连接已变化或正在处理应用，请稍后重试"
            return
        }
        // Different packages or user spaces on the same transport may share a phone.
        if let other = sessions.values.first(where: {
            (wirelessAliases[$0.device.serial] ?? $0.device.serial) == physicalKey &&
                ($0.device.id != device.id || projection == nil || $0.projection == nil || $0.isDesktop || projection?.desktop != nil)
        }) {
            let mode = other.isDesktop ? "远程桌面" : (other.projection == nil ? "整机投屏" : "所有应用投屏")
            failures[device.id] = "请先停止该设备的\(mode)"
            return
        }
        var settings = preferences.load(for: device)
        var target = projection
        if let desktopHost {
            guard projection == nil, desktopHost.mode == .windows, desktopHost.isValid,
                  canChooseApp(on: device) else { return }
            settings = settings.applyingAppOptions(desktopHost.applying(to: appOptions(for: device)))
        } else if let app = target?.app {
            guard app.canLaunch else {
                failures[device.id] = "该应用没有可用的启动入口"
                return
            }
            guard !preferences.protected(device.serial) else {
                failures[device.id] = "启动应用需要控制通道，请先关闭设备只读保护"
                return
            }
            let effectiveAppOptions: AppMirrorOptions
            if let desktop = projection?.desktop {
                guard desktop.isValid, app.space == .personal(app.space.user), canChooseApp(on: device) else {
                    failures[device.id] = "请使用当前用户的应用并检查桌面参数"
                    return
                }
                effectiveAppOptions = desktop.applying(to: appOptions(for: device))
            } else {
                effectiveAppOptions = appOptions(for: device, app: app)
            }
            if effectiveAppOptions.displaySettings.source == .native && projection?.screen == .virtual {
                failures[device.id] = "此设备不支持 MuMu 独立屏，请将屏幕来源改为自动或虚拟屏"
                return
            }
            target?.allowClipboardPaste = effectiveAppOptions.allowClipboardPaste &&
                (projection?.desktop == nil || appOptions(for: device, app: app).allowClipboardPaste)
            settings = settings.applyingAppOptions(effectiveAppOptions)
        }
        if let previous = retry?.previous {
            guard !needsStop(previous, for: settings) else { return }
            settings = previous.options
            settings.selectedCodec = "h264"
        }
        let mirror = MirrorSession(device: device, generation: generation, options: settings, projection: target,
                                   initiallyMuted: retry?.previous.isAudioMuted ?? (autoMuteAdditionalWindows && !sessions.isEmpty),
                                   owner: self, retryReason: retry?.reason, desktopHost: desktopHost,
                                   server: returning?.server ?? retry?.previous.server)
        mirror.returningDesktop = returning
        if let returning { mirror.returnRetry = returning.budget }
        mirror.recoveryFrame = returning?.frame
        failures[device.id] = nil
        if retry == nil || latestFocusRequest == retry?.previous.id { latestFocusRequest = mirror.id }
        sessions[key] = mirror
        if mirror.isDesktop { desktopResources.start(self) }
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
        if let parent = mirror.desktopParent {
            return isBound(parent) && parent.desktopChildren.contains { $0 === mirror }
        }
        return sessions[mirror.key] === mirror && mirror.generation == generation && isOnline(mirror.device)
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
        guard sessions[mirror.key] === mirror.desktopRoot else { return }
        mirror.desktopParent?.objectWillChange.send()
        if mirror.isStreaming, let app = mirror.projection?.app {
            let recent = [app.id] + recentAppIDs(for: mirror.device).filter { $0 != app.id }
            preferences.defaults.set(Array(recent.prefix(6)), forKey: MirrorPreferenceStore.recentPrefix + mirror.device.serial)
        }
        objectWillChange.send()
        updateClipboardOwner()
    }

    private func updateClipboardOwner() {
        let active = sessions.values.filter { $0.phase != .stopping }
        let candidate = active.count == 1 ? active.first : active.first { $0.id == focusedID }
        guard !terminating, let mirror = candidate, mirror.isStreaming, mirror.options.clipboardAllowed,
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

    func cancelDesktopReturn(_ serial: String) {
        if let task = pendingDesktops.removeValue(forKey: serial) { task.cancel() }
    }

    private func waitForDesktop(_ request: DesktopReturn) {
        let serial = request.original.serial
        guard !terminating, pendingDesktops[serial] == nil else { return }
        pendingDesktops[serial] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.pendingDesktops[serial] = nil } }
            let deadline = SuspendingClock.now + .seconds(60)
            var delay = request.budget.delay
            while !Task.isCancelled, SuspendingClock.now < deadline {
                do { try await Task.sleep(for: delay) } catch { return }
                delay = .seconds(1)
                guard let self, !terminating, !Task.isCancelled, SuspendingClock.now < deadline else { return }
                guard !macSleeping, !sessions.values.contains(where: { $0.device.serial == serial }),
                      let target = DesktopReturn.candidate(for: request.original, in: devices),
                      canChooseApp(on: target) else { continue }
                let expected = generation
                do {
                    let boot = try await appService.desktopBootID(on: target)
                    let user = try await appService.activeAppUser(on: target)
                    guard !Task.isCancelled, !terminating, SuspendingClock.now < deadline else { return }
                    guard !macSleeping, generation == expected, canChooseApp(on: target),
                          DesktopReturn.candidate(for: request.original, in: devices) == target else { continue }
                    guard boot == request.bootID, user == request.user else {
                        failures[target.id] = "设备启动标识或 Android 用户已变化，已取消桌面重连"
                        return
                    }
                    pendingDesktops[serial] = nil
                    failures[request.original.id] = nil
                    startOrFocus(device: target, projection: request.projection, desktopHost: request.host,
                                 retry: nil, returning: request)
                    return
                } catch {
                    // An online transport can precede the Android shell becoming ready.
                }
            }
        }
    }

    func systemWillSleep() {
        macSleeping = true
        wakeTask?.cancel()
        for root in sessions.values where root.isDesktop && root.device.isWifi { root.desktopNetwork.pause() }
    }

    func systemDidWake() {
        macSleeping = false
        wakeTask?.cancel()
        guard !terminating, !pendingDesktops.isEmpty || sessions.values.contains(where: \.isDesktop) else { return }
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled else { return }
            if deviceTracker != nil {
                await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            }
            for root in Array(sessions.values) where root.isDesktop && root.isStreaming && root.isCurrent {
                guard !Task.isCancelled, !terminating, let user = root.desktopUser else { return }
                let current = try? await appService.activeAppUser(on: root.device)
                guard !Task.isCancelled, root.isCurrent else { continue }
                if let current, current != user {
                    appUserChanged(on: root.device)
                    continue
                }
                for pane in root.desktopPanes { pane.checkAfterWake() }
            }
        }
    }

    // Retire the old transport completely before allocating the next one.
    // Late socket, process and decoder callbacks still refer to the old UUID.
    private func replaceStream(_ old: MirrorSession, retry: DesktopRetry) -> Bool {
        guard isBound(old), canChooseApp(on: old.device), let target = old.projection, old.isDesktop else { return false }
        let new = MirrorSession(device: old.device, generation: generation, options: old.options, projection: target,
                                initiallyMuted: old.isAudioMuted, owner: self, server: old.server)
        new.inheritRecovery(retry, from: old)
        if let parent = old.desktopParent {
            guard parent.isCurrent, let canvas = parent.canvas,
                  let index = parent.desktopChildren.firstIndex(where: { $0 === old }) else { return false }
            new.desktopParent = parent
            parent.desktopChildren[index] = new
            canvas.transfer(from: old, to: new)
        } else {
            sessions[old.key] = new
            if focusedID == old.id { focusedID = nil }
            if latestFocusRequest == old.id { latestFocusRequest = new.id }
            updateClipboardOwner()
        }
        new.start { await $0.launchReplacement(present: $0.presentWindow) }
        return true
    }

    func didFinish(_ mirror: MirrorSession, failure: String?) {
        if let retry = mirror.replacement {
            if failure == nil, replaceStream(mirror, retry: retry) { return }
            mirror.desktopParent?.canvas?.detach(mirror)
        }
        if let parent = mirror.desktopParent {
            parent.desktopChildren.removeAll { $0 === mirror }
            if parent.isCurrent {
                if let failure { parent.showDesktopFailure(failure) }
                else if let app = mirror.projection?.app {
                    parent.mirrorWindowController?.desktopWorkspace?.record(app.name, "已关闭窗口", symbol: "xmark.rectangle")
                }
                if let app = mirror.reopenWhenClosed, !parent.openDesktopApp(app) {
                    parent.showDesktopFailure("应用状态已变化，请刷新应用列表后重试")
                }
            }
            return
        }
        let restart = pendingRestarts.removeValue(forKey: mirror.id)
        guard sessions[mirror.key] === mirror else { return }
        if focusedID == mirror.id { focusedID = nil }
        sessions.removeValue(forKey: mirror.key)
        if let app = mirror.projection?.app, failure != nil, let list = appLists[mirror.device.id],
           list.user == app.space.parent, !list.isUnavailable(app) {
            invalidateCatalog(on: mirror.device.id)
        }
        if let failure {
            failures[mirror.device.id] = (mirror.appTitle.map { "\($0) · " } ?? "") + failure
        }
        updateClipboardOwner()
        if var remaining = pendingFullSwitches[mirror.device.id], remaining.remove(mirror.id) != nil {
            let valid = failure == nil && mirror.generation == generation && isOnline(mirror.device)
            pendingFullSwitches[mirror.device.id] = valid && !remaining.isEmpty ? remaining : nil
            if valid && remaining.isEmpty && sessions(for: mirror.device).isEmpty {
                startOrFocus(device: mirror.device)
            }
        }
        if let restart, failure == nil, mirror.generation == generation {
            switch restart {
            case .fullDevice:
                if isOnline(mirror.device) {
                    startOrFocus(device: mirror.device)
                }
            case .desktop(let configuration):
                startDesktop(on: mirror.device, configuration: configuration)
            case .retryH264(let reason):
                var projection = mirror.projection
                // A MuMu force-stop, if requested, has already happened on the first attempt.
                projection?.restartDisplay = nil
                startOrFocus(device: mirror.device, projection: projection, retry: (mirror, reason))
            case .app(let projection):
                if canChooseApp(on: mirror.device) {
                    startOrFocus(device: mirror.device, projection: projection)
                }
            }
        }
    }

    func stopAllAndAwaitCleanup(timeout: TimeInterval = 2) async {
        terminating = true
        desktopResources.stop()
        wakeTask?.cancel()
        for task in pendingDesktops.values { task.cancel() }
        pendingDesktops.removeAll()
        pendingFullSwitches.removeAll()
        discardEncoderProbes(except: [])
        for read in catalogReads.values { read.cancel() }
        catalogReads.removeAll()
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
        let online = Set(list.filter { $0.state == .device }.map(\.id))
        let retained = self.generation == generation ? online : []
        for root in sessions.values where isBound(root) && !retained.contains(root.device.id) {
            if let request = DesktopReturn(root) { waitForDesktop(request) }
        }
        discardEncoderProbes(except: retained)
        pendingFullSwitches = pendingFullSwitches.filter { retained.contains($0.key) }
        for id in Set(appLists.keys).union(catalogReads.keys).subtracting(retained) {
            invalidateCatalog(on: id)
        }
        self.generation = generation
        self.devices = list
        for model in appManagers.objectEnumerator()?.allObjects as? [AppManagerModel] ?? [] where !model.isConnected {
            model.close()
            appManagers.removeObject(forKey: model.device.id as NSString)
        }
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

    /// Only show status feedback when this request produced a result. The modal
    /// confirmation can run a nested event loop and change the list of windows.
    @discardableResult
    func requestWirelessSwitch(_ device: ADBDevice, confirm: ([MirrorSession]) -> Bool) async -> Bool {
        let mirrors = sessions(for: device)
        let expectedGeneration = generation
        func canSwitch() -> Bool {
            !terminating && !isSwitchingWireless && !device.isWifi && isOnline(device)
                && !packageOperations.contains(device.id) && generation == expectedGeneration
                && !mirrors.contains(where: { $0.phase == .stopping })
        }
        guard canSwitch(), mirrors.isEmpty || confirm(mirrors), canSwitch(),
              Set(sessions(for: device).map(\.id)) == Set(mirrors.map(\.id)) else { return false }
        if let alias = sessions.values.first(where: { wirelessAliases[$0.device.serial] == device.serial }) {
            statusMessage = "已在无线投屏：\(alias.device.mirrorTitle)"
            return true
        }
        switchingSerial = device.serial
        defer { switchingSerial = nil }
        for mirror in mirrors { mirror.stop() }
        for mirror in mirrors { await mirror.cleanupTask?.value }
        guard !terminating, expectedGeneration == generation, isOnline(device) else { return false }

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
        return true
    }
}
