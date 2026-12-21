import AppKit
import CoreImage
import MetalCastCore

struct TaskDisplayItem: Identifiable, Equatable {
    let id: String
    let packageName: String
    let userId: Int
    let name: String
    let badge: String?
    let initial: String
    let color: NSColor
    let component: String?
    let isRunning: Bool
    let isForeground: Bool
    let isPinned: Bool
    let isProtectedSystem: Bool
    let isStoppedRecent: Bool
    let relativeActiveText: String?
    let versionCode: String?
}

@MainActor
final class TaskSwitcherModel: ObservableObject {
    let device: ADBDevice
    @Published private(set) var isReadOnly: Bool
    @Published private(set) var isConnected: Bool
    private var generation: UInt64?
    private var bindingRevision: UInt64 = 0
    private var operation: Task<Void, Never>?

    var canQuery: Bool {
        guard let session else { return false }
        return isConnected && generation == session.generation && session.canManageApps(on: device)
    }

    private var canWrite: Bool { canQuery && !isReadOnly }

    private func acceptsWrite(_ revision: UInt64) -> Bool {
        canWrite && revision == bindingRevision && !Task.isCancelled
    }

    var iconService: ADBManager { scopedService(writing: false) }

    private func scopedService(writing: Bool) -> ADBManager {
        let revision = bindingRevision
        return adb.scoped { [weak self] target in
            guard let self, self.device.id == target.id, self.bindingRevision == revision else { return false }
            return writing ? self.canWrite : self.canQuery
        }
    }

    func syncPermissions() {
        guard let session else { return }
        let readOnly = session.preferences.load(for: device).readOnlyMode ||
            session.session(for: device)?.options.readOnlyMode == true
        guard readOnly != isReadOnly else { return }
        isReadOnly = readOnly
        operation?.cancel()
        operation = nil
        busyAppID = nil
        isCleaning = false
        optimisticStoppedAt.removeAll()
    }

    func syncBinding() {
        syncPermissions()
        guard let session else { return }
        let connected = session.canManageApps(on: device)
        guard generation != session.generation || isConnected != connected else { return }
        let resume = isVisible
        teardown()
        generation = session.generation
        isConnected = connected
        tasks = []
        catalogApps = []
        thumbnails = [:]
        thumbnailOrder = []
        optimisticStoppedAt = [:]
        lastObservedForegroundID = nil
        lastRefreshAt = nil
        if connected && resume { setVisible(true) }
    }

    private weak var session: SessionManager?
    private let adb: ADBManager
    private let defaults: UserDefaults

    @Published private(set) var tasks: [AndroidTask] = []
    @Published private(set) var catalogApps: [AndroidApp] = []
    @Published private(set) var pinnedIDs: [String] = []
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var isCleaning = false
    @Published private(set) var busyAppID: String?
    @Published private(set) var statusMessage: String?
    @Published var searchText = "" {
        didSet { selectedIndex = 0 }
    }
    @Published var stoppedExpanded = false
    @Published var selectedIndex = 0
    @Published private(set) var isVisible = false
    @Published var searchFocusRequest = UUID()

    var captureCurrentFrame: (() -> CVPixelBuffer?)?
    var onFeedback: ((String, String?) -> Void)?
    var onRequestClosePanel: (() -> Void)?
    var onSendSystemRecents: (() -> Void)?
    var onRevealInAppManager: ((TaskDisplayItem) -> Void)?
    var onDidCleanBackground: (() -> Void)?

    private var pollTask: Task<Void, Never>?
    private var catalogWarmTask: Task<Void, Never>?
    private var settledCaptureTask: Task<Void, Never>?
    private var lastObservedForegroundID: String?
    private var lastRefreshAt: ContinuousClock.Instant?
    private var needsFollowUpRefresh = false
    private var optimisticStoppedAt: [String: ContinuousClock.Instant] = [:]
    private var thumbnailOrder: [String] = []
    private let maxThumbnails = 24
    private nonisolated static let ciContext = CIContext()

    private var isBusy: Bool { busyAppID != nil || isCleaning }

    private static let palette: [NSColor] = [
        NSColor(calibratedRed: 0.06, green: 0.46, blue: 0.43, alpha: 1),
        NSColor(calibratedRed: 0.09, green: 0.64, blue: 0.29, alpha: 1),
        NSColor(calibratedRed: 0.49, green: 0.23, blue: 0.93, alpha: 1),
        NSColor(calibratedRed: 0.86, green: 0.15, blue: 0.47, alpha: 1),
        NSColor(calibratedRed: 0.15, green: 0.39, blue: 0.92, alpha: 1),
        NSColor(calibratedRed: 0.79, green: 0.54, blue: 0.02, alpha: 1),
        NSColor(calibratedRed: 0.92, green: 0.35, blue: 0.05, alpha: 1),
        NSColor(calibratedRed: 0.28, green: 0.33, blue: 0.41, alpha: 1)
    ]

    init(
        device: ADBDevice,
        isReadOnly: Bool,
        session: SessionManager,
        defaults: UserDefaults = .standard
    ) {
        self.device = device
        self.generation = session.generation
        self.isConnected = session.canManageApps(on: device)
        self.isReadOnly = isReadOnly
        self.session = session
        self.adb = session.appService
        self.defaults = defaults
        self.pinnedIDs = defaults.stringArray(forKey: MirrorLayoutKey.pinnedApps + "." + device.serial) ?? []
        self.catalogApps = session.cachedCatalog(for: device)?.apps ?? []
        session.registerTaskPanel(self)
    }

    var runningCount: Int {
        tasks.filter { !$0.isHome && $0.isRunning }.count
    }

    var pinnedItems: [TaskDisplayItem] {
        pinnedIDs.compactMap { id in
            if let task = tasks.first(where: { $0.id == id }) {
                return makeItem(from: task)
            }
            if let app = catalogApps.first(where: { $0.id == id }) {
                return makeItem(from: app)
            }
            guard let parsed = Self.parseAppID(id) else { return nil }
            return makeFallbackItem(id: id, packageName: parsed.packageName, userId: parsed.userId, isPinned: true)
        }
    }

    var runningItems: [TaskDisplayItem] {
        tasks.filter { !$0.isHome && $0.isRunning }.map(makeItem(from:))
    }

    var stoppedItems: [TaskDisplayItem] {
        tasks.filter { !$0.isHome && !$0.isRunning }.map(makeItem(from:))
    }

    var searchResults: [TaskDisplayItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var seen = Set<String>()
        var results: [TaskDisplayItem] = []

        for task in tasks where !task.isHome {
            let item = makeItem(from: task)
            if matches(item, query: query) {
                seen.insert(item.id)
                results.append(item)
            }
        }
        for app in catalogApps where app.canLaunch && !app.isHelper && !seen.contains(app.id) {
            let item = makeItem(from: app)
            if matches(item, query: query) {
                seen.insert(item.id)
                results.append(item)
            }
        }
        return Array(results.prefix(40))
    }

    var cleanableTasks: [AndroidTask] {
        let pinned = Set(pinnedIDs)
        return tasks.filter { task in
            task.isRunning && !task.isForeground && !task.isProtectedSystem && !pinned.contains(task.id)
        }
    }

    var navigableItems: [TaskDisplayItem] {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return searchResults
        }
        return runningItems + (stoppedExpanded ? stoppedItems : [])
    }

    // MARK: - Lifecycle

    func setVisible(_ visible: Bool) {
        guard !visible || canQuery, isVisible != visible else { return }
        isVisible = visible
        if visible {
            syncCatalogFromCache()
            warmCatalogIfNeeded()
            startPolling()
            requestSearchFocus()
        } else {
            stopPolling()
            settledCaptureTask?.cancel()
            settledCaptureTask = nil
        }
    }

    func requestSearchFocus() {
        searchFocusRequest = UUID()
    }

    func teardown() {
        bindingRevision &+= 1
        isVisible = false
        operation?.cancel()
        operation = nil
        busyAppID = nil
        isCleaning = false
        isRefreshing = false
        needsFollowUpRefresh = false
        stopPolling()
        settledCaptureTask?.cancel()
        settledCaptureTask = nil
        catalogWarmTask?.cancel()
        catalogWarmTask = nil
    }

    private func startPolling() {
        stopPolling()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isVisible else { break }
                await self.refreshNow(silent: true)
                do {
                    try await Task.sleep(for: .milliseconds(1800))
                } catch {
                    break
                }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func syncCatalogFromCache() {
        if let cached = session?.cachedCatalog(for: device)?.apps, !cached.isEmpty {
            catalogApps = cached
        }
    }

    private func warmCatalogIfNeeded() {
        guard catalogApps.isEmpty, catalogWarmTask == nil, let session else { return }
        let revision = bindingRevision
        catalogWarmTask = Task { @MainActor [weak self] in
            guard let self, self.canQuery, revision == self.bindingRevision else { return }
            defer { if revision == self.bindingRevision { self.catalogWarmTask = nil } }
            if let loaded = try? await session.catalog(for: self.device, refresh: false),
               self.canQuery, revision == self.bindingRevision, !Task.isCancelled {
                self.catalogApps = loaded.apps
            }
        }
    }

    // MARK: - Refresh & Thumbnails

    func refreshNow(silent: Bool = false, force: Bool = false) async {
        guard canQuery, !Task.isCancelled else { return }
        let revision = bindingRevision
        if isRefreshing {
            if force { needsFollowUpRefresh = true }
            return
        }
        isRefreshing = true
        defer { if revision == bindingRevision { isRefreshing = false } }
        repeat {
            needsFollowUpRefresh = false
            syncCatalogFromCache()
            do {
                var latest = try await scopedService(writing: false).listRecentTasks(on: device)
                guard canQuery, bindingRevision == revision, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                lastRefreshAt = now
                optimisticStoppedAt = optimisticStoppedAt.filter { now - $0.value < .seconds(2.5) }
                if !optimisticStoppedAt.isEmpty {
                    latest = latest.map { task in
                        guard optimisticStoppedAt[task.id] != nil, !task.isForeground else { return task }
                        return AndroidTask(
                            taskId: task.taskId,
                            userId: task.userId,
                            packageName: task.packageName,
                            component: task.component,
                            isRunning: false,
                            isForeground: false,
                            isHome: task.isHome,
                            lastActiveTime: task.lastActiveTime
                        )
                    }
                }
                tasks = latest
                if !silent {
                    statusMessage = nil
                }
                scheduleSettledThumbnailCaptureIfNeeded()
                clampSelection()
            } catch {
                guard canQuery, bindingRevision == revision, !Task.isCancelled else { return }
                if !silent {
                    statusMessage = "刷新失败：\(error.localizedDescription)"
                }
            }
        } while needsFollowUpRefresh && isVisible
    }

    private func scheduleSettledThumbnailCaptureIfNeeded() {
        let fgID = tasks.first(where: { $0.isForeground && !$0.isHome })?.id
        guard fgID != lastObservedForegroundID else { return }
        lastObservedForegroundID = fgID
        settledCaptureTask?.cancel()
        guard fgID != nil, isVisible else { return }
        settledCaptureTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1500))
            } catch { return }
            guard let self, self.isVisible,
                  self.tasks.first(where: { $0.isForeground && !$0.isHome })?.id == fgID else { return }
            self.captureForegroundThumbnailIfPossible()
        }
    }

    func captureForegroundThumbnailIfPossible() {
        // Skip capture when the panel is hidden or the cached foreground app may be stale.
        guard isVisible,
              let lastRefreshAt,
              ContinuousClock.now - lastRefreshAt < .seconds(4),
              let current = tasks.first(where: { $0.isForeground && !$0.isHome }),
              let pixelBuffer = captureCurrentFrame?() else { return }
        let appID = current.id
        nonisolated(unsafe) let buffer = pixelBuffer
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ciImage = CIImage(cvPixelBuffer: buffer)
            let extent = ciImage.extent
            guard extent.width > 0, extent.height > 0 else { return }
            let targetWidth: CGFloat = 128
            let scale = min(1.0, targetWidth / extent.width)
            let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cgImage = Self.ciContext.createCGImage(scaled, from: scaled.extent) else { return }
            Task { @MainActor [weak self] in
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                self?.storeThumbnail(image, for: appID)
            }
        }
    }

    private func storeThumbnail(_ image: NSImage, for id: String) {
        thumbnails[id] = image
        thumbnailOrder.removeAll { $0 == id }
        thumbnailOrder.append(id)
        while thumbnailOrder.count > maxThumbnails {
            let oldest = thumbnailOrder.removeFirst()
            thumbnails.removeValue(forKey: oldest)
        }
    }

    // MARK: - Actions

    func togglePin(_ id: String) {
        if let idx = pinnedIDs.firstIndex(of: id) {
            pinnedIDs.remove(at: idx)
        } else {
            pinnedIDs.append(id)
        }
        persistPins()
    }

    func movePin(_ id: String, by offset: Int) {
        guard let idx = pinnedIDs.firstIndex(of: id) else { return }
        let target = max(0, min(pinnedIDs.count - 1, idx + offset))
        guard target != idx else { return }
        pinnedIDs.remove(at: idx)
        pinnedIDs.insert(id, at: target)
        persistPins()
    }

    func reorderPin(from sourceID: String, to targetID: String) {
        guard sourceID != targetID,
              let fromIndex = pinnedIDs.firstIndex(of: sourceID),
              let toIndex = pinnedIDs.firstIndex(of: targetID) else { return }
        let moved = pinnedIDs.remove(at: fromIndex)
        pinnedIDs.insert(moved, at: toIndex)
        persistPins()
    }

    func activatePinned(at index: Int) {
        let items = pinnedItems
        guard items.indices.contains(index) else { return }
        switchOrLaunch(items[index])
    }

    private enum ItemAction {
        case details, activate, stop(soft: Bool), restart

        var failure: String {
            switch self {
            case .details: return "打开详情失败"
            case .activate: return "切换失败"
            case .stop: return "关闭失败"
            case .restart: return "重启失败"
            }
        }
    }

    func openAppDetails(_ item: TaskDisplayItem) { perform(.details, on: item) }

    private func persistPins() {
        let key = MirrorLayoutKey.pinnedApps + "." + device.serial
        if pinnedIDs.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(pinnedIDs, forKey: key)
        }
    }

    func switchOrLaunch(_ item: TaskDisplayItem) { perform(.activate, on: item) }
    func stop(_ item: TaskDisplayItem, soft: Bool = false) { perform(.stop(soft: soft), on: item) }
    func restart(_ item: TaskDisplayItem) { perform(.restart, on: item) }

    private func perform(_ action: ItemAction, on item: TaskDisplayItem) {
        guard canWrite, !isBusy else { return }
        switch action {
        case .details: break
        case .activate:
            captureForegroundThumbnailIfPossible()
            optimisticStoppedAt.removeValue(forKey: item.id)
        case .stop, .restart:
            guard !item.isProtectedSystem else { return }
            if item.isForeground { captureForegroundThumbnailIfPossible() }
            if case .stop = action {
                optimisticStoppedAt[item.id] = .now
                markStoppedOptimistically(item.id)
            }
        }
        busyAppID = item.id
        statusMessage = nil
        let revision = bindingRevision
        let service = scopedService(writing: true)
        operation = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, revision == self.bindingRevision else { return }
            defer { if !Task.isCancelled && revision == self.bindingRevision { self.busyAppID = nil } }
            guard self.canWrite else { return }
            do {
                let feedback: (String, String, Int)
                switch action {
                case .details:
                    try await service.openAppDetails(package: item.packageName, user: item.userId, on: self.device)
                    feedback = ("已打开 \(item.name) 应用详情", "info.circle", 300)
                case .activate:
                    try await service.switchOrLaunchApp(package: item.packageName, user: item.userId,
                                                        fallbackComponent: item.component, on: self.device)
                    feedback = ("已切到 \(item.name)", "square.stack", 280)
                case .stop(let soft):
                    try await service.stopApp(package: item.packageName, user: item.userId, soft: soft, on: self.device)
                    let label = soft ? "已温和停止" : "已关闭"
                    feedback = ("\(label) \(item.name)", "xmark.circle", 250)
                case .restart:
                    try await service.restartApp(package: item.packageName, user: item.userId,
                                                 fallbackComponent: item.component, on: self.device)
                    feedback = ("已重启 \(item.name)", "arrow.clockwise", 400)
                }
                guard self.acceptsWrite(revision) else { return }
                if case .activate = action { self.promoteForegroundOptimistically(item) }
                self.onFeedback?(feedback.0, feedback.1)
                try await Task.sleep(for: .milliseconds(feedback.2))
            } catch {
                guard self.acceptsWrite(revision) else { return }
                if case .stop = action { self.optimisticStoppedAt.removeValue(forKey: item.id) }
                self.statusMessage = "\(action.failure)：\(error.localizedDescription)"
            }
            guard self.acceptsWrite(revision) else { return }
            await self.refreshNow(silent: true, force: true)
        }
    }

    func cleanBackground(broadcast: Bool = true) {
        guard canWrite, !isBusy else { return }
        isCleaning = true
        statusMessage = nil
        let revision = bindingRevision
        let service = scopedService(writing: true)
        if broadcast { onDidCleanBackground?() }
        operation = Task { @MainActor [weak self] in
            guard let self, revision == self.bindingRevision, !Task.isCancelled else { return }
            defer { if revision == self.bindingRevision && !Task.isCancelled { self.isCleaning = false } }
            do {
                // Followers may never have shown their task tab. Use a fresh snapshot
                // and fail closed if Android cannot identify the foreground app.
                var current = try await service.listRecentTasks(on: self.device)
                try Task.checkCancellation()
                guard self.acceptsWrite(revision) else { return }
                self.tasks = current
                let targets = self.cleanableTasks
                var closed = 0
                for (index, task) in targets.enumerated() {
                    if index > 0 { current = try await service.listRecentTasks(on: self.device) }
                    try Task.checkCancellation()
                    guard self.acceptsWrite(revision) else { return }
                    guard current.contains(where: \.isForeground) else {
                        throw ADBError.commandFailed("无法确认当前前台应用，已停止清理")
                    }
                    guard !self.pinnedIDs.contains(task.id),
                          current.contains(where: { $0.id == task.id && $0.isRunning &&
                              !$0.isForeground && !$0.isProtectedSystem }) else { continue }
                    try await service.stopApp(package: task.packageName, user: task.userId, on: self.device)
                    guard self.acceptsWrite(revision) else { return }
                    self.optimisticStoppedAt[task.id] = .now
                    self.markStoppedOptimistically(task.id)
                    closed += 1
                }
                self.stoppedExpanded = true
                self.onFeedback?("已清理 \(closed) 个后台应用", "sparkles")
                await self.refreshNow(silent: true, force: true)
            } catch {
                guard !Task.isCancelled, revision == self.bindingRevision else { return }
                let message = "清理中止：\(error.localizedDescription)"
                self.statusMessage = message
                self.onFeedback?(message, "exclamationmark.triangle")
            }
        }
    }

    func copyPackageName(_ item: TaskDisplayItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.packageName, forType: .string)
        onFeedback?("已复制包名：\(item.packageName)", "doc.on.doc")
    }

    // MARK: - Keyboard Navigation

    func moveSelection(by delta: Int) {
        let items = navigableItems
        guard !items.isEmpty else { selectedIndex = 0; return }
        selectedIndex = max(0, min(items.count - 1, selectedIndex + delta))
    }

    func activateSelected() {
        let items = navigableItems
        guard items.indices.contains(selectedIndex) else { return }
        switchOrLaunch(items[selectedIndex])
    }

    func stopSelected() {
        let items = navigableItems
        guard items.indices.contains(selectedIndex) else { return }
        let item = items[selectedIndex]
        guard item.isRunning && !item.isProtectedSystem else { return }
        stop(item, soft: false)
    }

    private func clampSelection() {
        let count = navigableItems.count
        if count == 0 { selectedIndex = 0 }
        else if selectedIndex >= count { selectedIndex = count - 1 }
    }

    // MARK: - Optimistic Helpers

    private func promoteForegroundOptimistically(_ item: TaskDisplayItem) {
        var updated = tasks.map { task in
            AndroidTask(
                taskId: task.taskId,
                userId: task.userId,
                packageName: task.packageName,
                component: task.component,
                isRunning: task.isRunning || task.id == item.id,
                isForeground: task.id == item.id,
                isHome: task.isHome,
                lastActiveTime: task.lastActiveTime
            )
        }
        if !updated.contains(where: { $0.id == item.id }) {
            updated.insert(
                AndroidTask(
                    taskId: 0,
                    userId: item.userId,
                    packageName: item.packageName,
                    component: item.component,
                    isRunning: true,
                    isForeground: true,
                    isHome: false
                ),
                at: 0
            )
        }
        tasks = updated.sorted { lhs, rhs in
            if lhs.isForeground != rhs.isForeground { return lhs.isForeground }
            if lhs.isRunning != rhs.isRunning { return lhs.isRunning }
            return lhs.lastActiveTime > rhs.lastActiveTime
        }
    }

    private func markStoppedOptimistically(_ id: String) {
        tasks = tasks.map { task in
            guard task.id == id else { return task }
            return AndroidTask(
                taskId: task.taskId,
                userId: task.userId,
                packageName: task.packageName,
                component: task.component,
                isRunning: false,
                isForeground: false,
                isHome: task.isHome,
                lastActiveTime: task.lastActiveTime
            )
        }
    }

    // MARK: - Display Mapping

    private func makeItem(from task: AndroidTask) -> TaskDisplayItem {
        if let app = catalogApps.first(where: { $0.id == task.id }) {
            let alias = app.space.badge != nil ? session?.copyAlias(for: app, on: device) : nil
            let displayName = alias ?? app.name
            return TaskDisplayItem(
                id: task.id,
                packageName: task.packageName,
                userId: task.userId,
                name: displayName,
                badge: app.space.badge,
                initial: Self.initialCharacter(for: displayName),
                color: Self.color(for: task.id),
                component: task.component,
                isRunning: task.isRunning,
                isForeground: task.isForeground,
                isPinned: pinnedIDs.contains(task.id),
                isProtectedSystem: task.isProtectedSystem,
                isStoppedRecent: !task.isRunning,
                relativeActiveText: Self.formatInactive(task.inactiveSeconds),
                versionCode: app.versionCode
            )
        }
        let short = Self.fallbackName(for: task.packageName)
        let badge = task.userId > 0 ? "用户 \(task.userId)" : nil
        return TaskDisplayItem(
            id: task.id,
            packageName: task.packageName,
            userId: task.userId,
            name: short,
            badge: badge,
            initial: Self.initialCharacter(for: short),
            color: Self.color(for: task.id),
            component: task.component,
            isRunning: task.isRunning,
            isForeground: task.isForeground,
            isPinned: pinnedIDs.contains(task.id),
            isProtectedSystem: task.isProtectedSystem,
            isStoppedRecent: !task.isRunning,
            relativeActiveText: Self.formatInactive(task.inactiveSeconds),
            versionCode: nil
        )
    }

    private func makeItem(from app: AndroidApp) -> TaskDisplayItem {
        let alias = app.space.badge != nil ? session?.copyAlias(for: app, on: device) : nil
        let displayName = alias ?? app.name
        let task = tasks.first(where: { $0.id == app.id })
        return TaskDisplayItem(
            id: app.id,
            packageName: app.packageName,
            userId: app.space.user,
            name: displayName,
            badge: app.space.badge,
            initial: Self.initialCharacter(for: displayName),
            color: Self.color(for: app.id),
            component: task?.component,
            isRunning: task?.isRunning ?? false,
            isForeground: task?.isForeground ?? false,
            isPinned: pinnedIDs.contains(app.id),
            isProtectedSystem: task?.isProtectedSystem ?? (app.packageName == "com.android.systemui"),
            isStoppedRecent: task.map { !$0.isRunning } ?? false,
            relativeActiveText: Self.formatInactive(task?.inactiveSeconds),
            versionCode: app.versionCode
        )
    }

    private func makeFallbackItem(id: String, packageName: String, userId: Int, isPinned: Bool) -> TaskDisplayItem {
        let short = Self.fallbackName(for: packageName)
        return TaskDisplayItem(
            id: id,
            packageName: packageName,
            userId: userId,
            name: short,
            badge: userId > 0 ? "用户 \(userId)" : nil,
            initial: Self.initialCharacter(for: short),
            color: Self.color(for: id),
            component: nil,
            isRunning: false,
            isForeground: false,
            isPinned: isPinned,
            isProtectedSystem: packageName == "com.android.systemui",
            isStoppedRecent: false,
            relativeActiveText: nil,
            versionCode: nil
        )
    }

    static func formatInactive(_ seconds: Int?) -> String? {
        guard let seconds, seconds >= 0 else { return nil }
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前" }
        if seconds < 86_400 { return "\(seconds / 3600) 小时前" }
        return "\(seconds / 86_400) 天前"
    }

    private func matches(_ item: TaskDisplayItem, query: String) -> Bool {
        item.name.localizedCaseInsensitiveContains(query) ||
            item.packageName.localizedCaseInsensitiveContains(query) ||
            (item.badge?.localizedCaseInsensitiveContains(query) == true)
    }

    private static func parseAppID(_ id: String) -> (userId: Int, packageName: String)? {
        if id.hasPrefix("u"), let colon = id.firstIndex(of: ":"),
           let user = Int(id[id.index(after: id.startIndex)..<colon]) {
            let pkg = String(id[id.index(after: colon)...])
            return AndroidTask.isValidPackage(pkg) ? (user, pkg) : nil
        }
        return AndroidTask.isValidPackage(id) ? (0, id) : nil
    }

    static func fallbackName(for packageName: String) -> String {
        packageName.split(separator: ".").last.map(String.init) ?? packageName
    }

    private static func initialCharacter(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    private static func color(for seed: String) -> NSColor {
        var hash: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}
