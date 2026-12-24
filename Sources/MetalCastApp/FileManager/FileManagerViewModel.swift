import AppKit
import Foundation
import MetalCastCore

@MainActor
public final class FileManagerViewModel: ObservableObject {
    public enum SortColumn: String, CaseIterable, Sendable {
        case name, kind, size, mtime

        var title: String {
            switch self {
            case .name: return "名称"
            case .kind: return "类型"
            case .size: return "大小"
            case .mtime: return "修改时间"
            }
        }
    }

    public enum DrawerTab: String {
        case tasks, ledger
    }

    public enum ViewState: Equatable {
        case loading
        case normal
        case empty
        case permissionDenied(String)
        case disconnected(String)
        case unsupportedShellV2(String)
        case incompatibleEndpoint(String)
        case error(String)
    }

    public enum ConflictDirection {
        case upload(targetComponents: [Data], parentPhysicalPath: String, rejectedSummary: String?)
        case download(sourceComponents: [Data], localDirectory: URL)
    }

    public struct ConflictRowModel: Identifiable {
        public let id = UUID()
        public let originalName: String
        public let suggestedRename: String?
        public let renameError: String?
        public var resolution: ADBTransferConflictResolution
        public let uploadItem: ADBUploadPlanItem?
        public let downloadItem: ADBDownloadPlanItem?
    }

    public struct ConflictSheetState: Identifiable {
        public let id = UUID()
        let session: ADBFileSessionID
        public let direction: ConflictDirection
        public let destinationDisplayPath: String
        public let nonConflictUploads: [ADBUploadPlanItem]
        public let nonConflictDownloads: [ADBDownloadPlanItem]
        public var rows: [ConflictRowModel]
        public var applyAll: Bool = true
    }

    public struct DeleteConfirmSheetState: Identifiable {
        public let id = UUID()
        let session: ADBFileSessionID
        public let deviceName: String
        public let physicalDirectory: String
        public let directoryComponents: [Data]
        public let targets: [ADBDeleteTarget]
    }

    public struct DeleteReportSheetState: Identifiable {
        public let id = UUID()
        public let results: [ADBDeleteItemResult]
    }

    public struct NameSheet: Identifiable {
        public let id = UUID()
        let session: ADBFileSessionID
        let directory: [Data]
        let source: ADBRemoteEntry?
    }

    public enum ActiveSheet: Identifiable {
        case name(NameSheet)
        case conflict(ConflictSheetState)
        case deleteConfirm(DeleteConfirmSheetState)
        case deleteReport(DeleteReportSheetState)

        public var id: UUID {
            switch self {
            case .name(let s): return s.id
            case .conflict(let s): return s.id
            case .deleteConfirm(let s): return s.id
            case .deleteReport(let s): return s.id
            }
        }
    }

    public let boundDevice: ADBDevice
    @Published public var sessionSnapshot: ADBFileSessionSnapshot?
    @Published public var currentComponents: [Data] = [] {
        didSet {
            guard oldValue != currentComponents else { return }
            filterQuery = ""
            selectedEntryIds.removeAll()
            selectionAnchorId = nil
        }
    }
    @Published var filterQuery = "" {
        didSet {
            guard filterQuery != oldValue else { return }
            rebuildVisibleEntries()
        }
    }
    @Published private(set) var visibleEntries: [ADBRemoteEntry] = []
    @Published public var rawEntries: [ADBRemoteEntry] = [] {
        didSet { rebuildSortedEntries() }
    }
    @Published public private(set) var sortedEntries: [ADBRemoteEntry] = [] {
        didSet { rebuildVisibleEntries() }
    }
    @Published public var selectedEntryIds: Set<Data> = [] {
        didSet {
            rebuildSelectionFlags()
        }
    }
    @Published public var sortColumn: SortColumn = .name {
        didSet {
            rebuildSortedEntries()
        }
    }
    @Published public var sortAscending: Bool = true {
        didSet {
            rebuildSortedEntries()
        }
    }
    @Published public var viewState: ViewState = .loading
    @Published public private(set) var isOpeningSession: Bool = false

    var onIdle: (() -> Void)?
    private func checkIdle() {
        guard let onIdle, !hasActiveOrCommittingWork else { return }
        self.onIdle = nil
        onIdle()
    }

    @Published public var tasks: [ADBFileTaskSnapshot] = [] {
        didSet { checkIdle() }
    }
    @Published public var ledgerEntries: [ADBLedgerEntry] = []
    @Published public var globalActiveTransferSlots: Int = 0
    @Published public var isDrawerOpen: Bool = false
    @Published public var drawerTab: DrawerTab = .tasks
    @Published public var bannerMessage: String?
    @Published private(set) var ledgerNotice: String?
    @Published private(set) var ledgerBlocked = false

    @Published private(set) var canRetryLedgerWrite = false

    func retryLedgerWrite() async {
        do {
            try await fileService.retryLedgerWrite()
            bannerMessage = nil
            ledgerEntries = await fileService.actionableLedgerEntries(serial: boundDevice.serial)
            if !ledgerEntries.isEmpty {
                isDrawerOpen = true
                drawerTab = .ledger
            }
        } catch { bannerMessage = error.localizedDescription }
        await loadLedgerStatus()
    }

    func showLedgerFolder() {
        Task {
            let url = await fileService.ledgerStore.fileURL
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    func loadLedgerStatus() async {
        ledgerNotice = await fileService.ledgerStore.recoveryNotice
        ledgerBlocked = await fileService.ledgerStore.isWriteBlocked
        canRetryLedgerWrite = await fileService.ledgerStore.canRetryWrite
    }

    @Published public var activeSheet: ActiveSheet?
    @Published private(set) var editingName = false { didSet { checkIdle() } }

    private let fileService: ADBFileService
    private var eventStreamTask: Task<Void, Never>?
    private var browseTask: Task<Void, Never>?
    private var sortTask: Task<Void, Never>?
    private var sortRevision: UInt64 = 0
    private var sessionOpenTask: Task<Void, Never>?
    private var silentReloadDebounceTask: Task<Void, Never>?
    private var currentRequestId: UUID = UUID()
    private var hasOperableSelection: Bool = false
    private var selectionAnchorId: Data?
    private var isRefreshingForUpload: Bool = false
    private var lastListingFinishedFinal: Bool = false

    public init(device: ADBDevice, fileService: ADBFileService = .shared) {
        self.boundDevice = device
        self.fileService = fileService
        startObservingServiceEvents()
    }

    deinit {
        eventStreamTask?.cancel()
        sortTask?.cancel()
        browseTask?.cancel()
        sessionOpenTask?.cancel()
        silentReloadDebounceTask?.cancel()
    }

    public var currentPhysicalDirectory: String {
        guard let root = sessionSnapshot?.physicalRoot else { return "/sdcard" }
        return (try? ADBPathUtils.buildRemotePath(physicalRoot: root, components: currentComponents)) ?? root
    }

    private func rebuildSortedEntries() {
        sortTask?.cancel()
        sortTask = nil
        sortRevision &+= 1
        let revision = sortRevision
        let entries = rawEntries, column = sortColumn, ascending = sortAscending
        if entries.count <= 200 {
            sortedEntries = Self.sorted(entries, column, ascending)
            return
        }
        let request = currentRequestId
        let session = sessionSnapshot?.sessionId
        sortTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await Self.sortOffMain(entries, column, ascending)
            guard let self, !Task.isCancelled, revision == self.sortRevision,
                  request == self.currentRequestId, session == self.sessionSnapshot?.sessionId else { return }
            self.sortedEntries = result
            self.sortTask = nil
        }
    }

    func waitForSorting() async {
        while let pending = sortTask, !Task.isCancelled {
            let revision = sortRevision
            await pending.value
            if revision == sortRevision { break }
        }
    }

    private nonisolated static func sortOffMain(_ entries: [ADBRemoteEntry], _ column: SortColumn,
                                                _ ascending: Bool) async -> [ADBRemoteEntry] {
        sorted(entries, column, ascending)
    }

    private nonisolated static func sorted(_ entries: [ADBRemoteEntry], _ sortColumn: SortColumn,
                                           _ sortAscending: Bool) -> [ADBRemoteEntry] {
        entries.sorted { lhs, rhs in
            let lhsDir = lhs.kind == .directory ? 0 : 1
            let rhsDir = rhs.kind == .directory ? 0 : 1
            if lhsDir != rhsDir {
                return lhsDir < rhsDir
            }

            let cmp: ComparisonResult
            switch sortColumn {
            case .name:
                cmp = lhs.displayName.localizedStandardCompare(rhs.displayName)
            case .kind:
                cmp = entryKindLabel(lhs).localizedStandardCompare(entryKindLabel(rhs))
            case .size:
                let lSize = lhs.isSizeReliable ? lhs.size : nil
                let rSize = rhs.isSizeReliable ? rhs.size : nil
                switch (lSize, rSize) {
                case let (l?, r?) where l != r:
                    cmp = l < r ? .orderedAscending : .orderedDescending
                case (.some, .none):
                    cmp = .orderedDescending
                case (.none, .some):
                    cmp = .orderedAscending
                default:
                    cmp = lhs.displayName.localizedStandardCompare(rhs.displayName)
                }
            case .mtime:
                let lTime = lhs.mtime?.timeIntervalSince1970 ?? 0
                let rTime = rhs.mtime?.timeIntervalSince1970 ?? 0
                if lTime != rTime {
                    cmp = lTime < rTime ? .orderedAscending : .orderedDescending
                } else {
                    cmp = lhs.displayName.localizedStandardCompare(rhs.displayName)
                }
            }

            if cmp == .orderedSame {
                let tie = lhs.displayName.localizedStandardCompare(rhs.displayName)
                return sortAscending ? (tie == .orderedAscending) : (tie == .orderedDescending)
            }
            return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    private func rebuildVisibleEntries() {
        let term = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        visibleEntries = term.isEmpty ? sortedEntries : sortedEntries.filter {
            $0.displayName.localizedCaseInsensitiveContains(term)
        }
        // Filtering always uses the current query, even if it changed during the sort.
        guard !selectedEntryIds.isEmpty || selectionAnchorId != nil else {
            hasOperableSelection = false
            return
        }
        let ids = Set(visibleEntries.map(\.id))
        selectedEntryIds.formIntersection(ids)
        if let anchor = selectionAnchorId, !ids.contains(anchor) { selectionAnchorId = nil }
    }

    private func rebuildSelectionFlags() {
        hasOperableSelection = !selectedEntryIds.isEmpty && visibleEntries.contains {
            selectedEntryIds.contains($0.id) &&
            $0.kind == .regular &&
            !$0.isRestricted &&
            $0.isLosslessUTF8
        }
    }

    public var operableSelectedEntries: [ADBRemoteEntry] {
        visibleEntries.filter {
            selectedEntryIds.contains($0.id) &&
            $0.kind == .regular &&
            !$0.isRestricted &&
            $0.isLosslessUTF8
        }
    }

    public var canNavigateBack: Bool {
        !currentComponents.isEmpty && !isSessionBlocked
    }

    public var isSessionBlocked: Bool {
        switch viewState {
        case .disconnected, .unsupportedShellV2, .incompatibleEndpoint:
            return true
        default:
            return false
        }
    }

    public var canUpload: Bool {
        guard !ledgerBlocked, !isSessionBlocked, let snap = sessionSnapshot else { return false }
        switch viewState {
        case .normal, .empty:
            return !snap.commitModeProbed || snap.capabilities.commitMode != .unsupported
        default:
            return false
        }
    }

    public var canDownloadOrDeleteSelection: Bool {
        !isSessionBlocked && hasOperableSelection
    }

    public var hasActiveOrCommittingWork: Bool {
        editingName || tasks.contains { [.queued, .transferring, .committing].contains($0.state) }
    }

    public var attentionBadgeCount: Int {
        let active = tasks.filter {
            [.queued, .transferring, .committing, .pendingConfirmation].contains($0.state)
        }.count
        return active + ledgerEntries.count
    }

    // MARK: - Lifecycle & Events

    public func openInitialSession() async {
        if let existing = sessionOpenTask {
            await existing.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isOpeningSession = true
            defer {
                self.isOpeningSession = false
                self.sessionOpenTask = nil
            }

            self.sessionSnapshot = nil
            self.activeSheet = nil
            self.viewState = .loading
            self.bannerMessage = nil
            await self.loadLedgerStatus()
            self.ledgerEntries = await self.fileService.actionableLedgerEntries(serial: self.boundDevice.serial)
            self.globalActiveTransferSlots = await self.fileService.activeTransferSlotCount()
            if !self.ledgerEntries.isEmpty {
                self.isDrawerOpen = true
            }

            do {
                let snap = try await self.fileService.openSession(for: self.boundDevice)
                guard !Task.isCancelled else { return }
                self.sessionSnapshot = snap
                let history = await self.fileService.taskHistory(for: snap.sessionId)
                guard self.sessionSnapshot?.sessionId == snap.sessionId else { return }
                // Events received while awaiting the history can already hold a newer state.
                let observed = Set(self.tasks.map(\.id))
                self.tasks += history.filter { !observed.contains($0.id) }
                if self.attentionBadgeCount > 0 { self.isDrawerOpen = true }
                self.currentComponents = []
                await self.loadCurrentDirectory()
            } catch is CancellationError {
                return
            } catch let err as ADBFileError {
                self.applySessionOpenError(err)
            } catch {
                self.viewState = .error(error.localizedDescription)
            }
        }
        self.sessionOpenTask = task
        await task.value
    }

    public func reconnectAndVerify() async {
        if let existing = sessionOpenTask {
            await existing.value
            return
        }

        await SessionManager.shared.refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
        guard SessionManager.shared.devices.contains(where: { $0.id == boundDevice.id && $0.state == .device }) else {
            bannerMessage = "设备连接已变化，请重新选择已授权的设备。"
            return
        }
        await openInitialSession()
    }

    public func openIfNeeded() async {
        if sessionSnapshot == nil || isSessionBlocked || sessionOpenTask != nil {
            await openInitialSession()
        }
    }

    private func scheduleSilentDirectoryReload() {
        silentReloadDebounceTask?.cancel()
        silentReloadDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.isRefreshingForUpload {
                // Retry shortly so we never interrupt an in-flight upload conflict scan
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, !self.isRefreshingForUpload else { return }
            }
            await self.loadCurrentDirectory(silent: true)
        }
    }

    private func startObservingServiceEvents() {
        eventStreamTask?.cancel()
        let service = self.fileService
        eventStreamTask = Task { [weak self] in
            let stream = await service.events
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                self.handleServiceEvent(event)
            }
        }
    }

    private func handleServiceEvent(_ event: ADBFileTaskEvent) {
        switch event {
        case .taskUpdated(let snap):
            guard isTaskForThisDevice(snap) else { return }
            if let idx = tasks.firstIndex(where: { $0.id == snap.id }) {
                tasks[idx] = snap
            } else {
                tasks.insert(snap, at: 0)
                isDrawerOpen = true
            }

            if snap.kind == .upload && snap.state == .completed,
               snap.sessionId == sessionSnapshot?.sessionId,
               snap.directoryComponents == currentComponents {
                scheduleSilentDirectoryReload()
            }
            if snap.kind == .delete && [.completed, .failed, .pendingConfirmation].contains(snap.state),
               snap.sessionId == sessionSnapshot?.sessionId {
                if let results = snap.deleteResults {
                    if activeSheet == nil {
                        activeSheet = .deleteReport(DeleteReportSheetState(results: results))
                    } else {
                        bannerMessage = snap.detail
                    }
                }
                if snap.directoryComponents == currentComponents {
                    scheduleSilentDirectoryReload()
                }
            }

        case .activeTransferSlotCountChanged(let count):
            globalActiveTransferSlots = count

        case .ledgerUpdated(let entries):
            Task { [weak self] in await self?.loadLedgerStatus() }
            let filtered = entries.filter { $0.serial == boundDevice.serial }
            let wasEmpty = ledgerEntries.isEmpty
            ledgerEntries = filtered
            if !filtered.isEmpty && wasEmpty {
                isDrawerOpen = true
            }

        case .sessionCapabilitiesUpdated(let sid, let caps, let probed):
            guard let current = sessionSnapshot, current.sessionId == sid else { return }
            sessionSnapshot = ADBFileSessionSnapshot(
                sessionId: current.sessionId,
                deviceName: current.deviceName,
                isWifi: current.isWifi,
                physicalRoot: current.physicalRoot,
                capabilities: caps,
                commitModeProbed: probed,
                initialComponents: current.initialComponents
            )

        case .sessionInvalidated(let sid, let reason):
            guard sessionSnapshot?.sessionId == sid else { return }
            browseTask?.cancel()
            silentReloadDebounceTask?.cancel()
            sessionSnapshot = nil
            activeSheet = nil
            viewState = .disconnected(reason)
        }
    }

    private func isTaskForThisDevice(_ snap: ADBFileTaskSnapshot) -> Bool {
        if tasks.contains(where: { $0.id == snap.id }) { return true }
        if let sid = sessionSnapshot?.sessionId { return snap.sessionId == sid }
        return snap.sessionId.serial == boundDevice.serial && snap.sessionId.transportId == boundDevice.transportId
    }

    private func applySessionOpenError(_ err: ADBFileError) {
        switch err {
        case .incompatibleEndpoint(let detail):
            viewState = .incompatibleEndpoint(detail)
        case .unsupportedDevice(let detail):
            viewState = .unsupportedShellV2(detail)
        case .sessionInvalidated:
            viewState = .disconnected("设备已断线或未授权，请重新连接并核对设备")
        case .permissionDenied(let detail):
            viewState = .permissionDenied(detail)
        default:
            viewState = .error(err.localizedDescription)
        }
    }

    // MARK: - Browsing & Sorting

    public func toggleSort(column: SortColumn) {
        if sortColumn == column {
            sortAscending.toggle()
        } else {
            sortColumn = column
            sortAscending = true
        }
    }

    public func navigate(to components: [Data]) async {
        guard !isSessionBlocked else { return }
        if ADBPathUtils.isRestrictedComponents(components) {
            bannerMessage = "首版不支持访问 Android/data 与 Android/obb（restrictedPath）。"
            return
        }
        currentComponents = components
        selectedEntryIds.removeAll()
        await loadCurrentDirectory()
    }

    public func goBack() async {
        guard canNavigateBack else { return }
        await navigate(to: Array(currentComponents.dropLast()))
    }

    public func refresh() async {
        guard viewState != .loading && !isOpeningSession else { return }
        guard sessionSnapshot?.sessionId != nil else {
            await reconnectAndVerify()
            return
        }
        await loadCurrentDirectory()
    }

    public func activateEntry(_ entry: ADBRemoteEntry) async {
        if entry.isRestricted {
            bannerMessage = "已拦截：首版不支持访问 Android/\(entry.displayName)（restrictedPath）。"
            return
        }
        if entry.kind == .directory {
            await navigate(to: currentComponents + [entry.rawNameBytes])
        } else if entry.kind == .symlink {
            bannerMessage = "符号链接仅作展示，不允许进入或当作普通文件操作。"
        }
    }

    public func selectRow(_ entry: ADBRemoteEntry, additive: Bool) {
        selectRow(entry, modifiers: additive ? .command : [])
    }

    public func selectRow(_ entry: ADBRemoteEntry, modifiers: NSEvent.ModifierFlags) {
        guard entry.kind == .regular, !entry.isRestricted, entry.isLosslessUTF8,
              visibleEntries.contains(entry) else { return }
        if modifiers.contains(.shift),
           let anchorId = selectionAnchorId,
           let anchorIdx = visibleEntries.firstIndex(where: { $0.id == anchorId }),
           let targetIdx = visibleEntries.firstIndex(where: { $0.id == entry.id }) {
            let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
            let rangeIds = operableIDs.intersection(visibleEntries[range].map(\.id))
            if modifiers.contains(.command) {
                selectedEntryIds.formUnion(rangeIds)
            } else {
                selectedEntryIds = rangeIds
            }
        } else if modifiers.contains(.command) {
            if selectedEntryIds.contains(entry.id) {
                selectedEntryIds.remove(entry.id)
            } else {
                selectedEntryIds.insert(entry.id)
            }
            selectionAnchorId = entry.id
        } else {
            selectedEntryIds = [entry.id]
            selectionAnchorId = entry.id
        }
    }

    var operableIDs: Set<Data> {
        Set(visibleEntries.lazy.filter { $0.kind == .regular && !$0.isRestricted && $0.isLosslessUTF8 }.map(\.id))
    }

    public func selectAllOperable() {
        selectionAnchorId = nil
        selectedEntryIds = operableIDs
    }

    /// Show the first page immediately. Coalesce large local bursts but keep
    /// providing progress for slow transports. The final empty marker is not data.
    struct ListingBuffer {
        private var entries: [ADBRemoteEntry] = []
        private var lastCount: Int?
        private var nextUpdate: ContinuousClock.Instant?

        mutating func append(_ batch: [ADBRemoteEntry], final: Bool, silent: Bool,
                             now: ContinuousClock.Instant = .now) -> [ADBRemoteEntry]? {
            entries.append(contentsOf: batch)
            guard final || (!silent && !entries.isEmpty && now >= (nextUpdate ?? now)),
                  lastCount != entries.count else { return nil }
            lastCount = entries.count
            nextUpdate = now + .milliseconds(250)
            return entries
        }
    }

    public func loadCurrentDirectory(silent: Bool = false) async {
        guard let snap = sessionSnapshot else { return }
        browseTask?.cancel()
        let requestId = UUID()
        currentRequestId = requestId
        lastListingFinishedFinal = false
        if !silent {
            rawEntries = []
            selectedEntryIds.removeAll()
            selectionAnchorId = nil
            viewState = .loading
        }

        let comps = currentComponents
        let stream = await fileService.listDirectory(
            sessionId: snap.sessionId,
            relativeComponents: comps,
            requestId: requestId
        )

        guard !Task.isCancelled,
              self.currentRequestId == requestId,
              self.sessionSnapshot?.sessionId == snap.sessionId else {
            return
        }

        browseTask = Task { [weak self] in
            var buffer = ListingBuffer()
            do {
                for try await batch in stream {
                    guard let self,
                          !Task.isCancelled,
                          self.currentRequestId == batch.requestId,
                          self.sessionSnapshot?.sessionId == batch.sessionId else {
                        return
                    }
                    if let snapshot = buffer.append(batch.entries, final: batch.isFinal, silent: silent) {
                        self.rawEntries = snapshot
                        if !batch.isFinal { self.viewState = .normal }
                    }
                    if batch.isFinal {
                        await self.waitForSorting()
                        guard !Task.isCancelled, self.currentRequestId == requestId,
                              self.sessionSnapshot?.sessionId == snap.sessionId else { return }
                        self.lastListingFinishedFinal = true
                        self.viewState = self.rawEntries.isEmpty ? .empty : .normal
                    }
                }
            } catch is CancellationError {
                return
            } catch let err as ADBFileError {
                guard let self, self.currentRequestId == requestId else { return }
                switch err {
                case .permissionDenied(let msg):
                    self.viewState = .permissionDenied(msg)
                case .restrictedPath(let msg):
                    self.viewState = .permissionDenied(msg)
                case .sessionInvalidated:
                    self.sessionSnapshot = nil
                    self.activeSheet = nil
                    self.viewState = .disconnected("会话已失效，请重新连接并核对设备")
                case .unsupportedDevice(let msg):
                    self.viewState = .unsupportedShellV2(msg)
                case .incompatibleEndpoint(let msg):
                    self.viewState = .incompatibleEndpoint(msg)
                default:
                    self.viewState = .error(err.localizedDescription)
                }
            } catch {
                guard let self, self.currentRequestId == requestId else { return }
                self.viewState = .error(error.localizedDescription)
            }
        }
    }

    var canEditName: Bool {
        sessionSnapshot != nil && (viewState == .normal || viewState == .empty) &&
            !hasActiveOrCommittingWork && !isRefreshingForUpload
    }

    func beginNameEdit(_ entry: ADBRemoteEntry? = nil) {
        guard let session = sessionSnapshot, activeSheet == nil, canEditName else { return }
        if let entry {
            guard rawEntries.contains(entry), entry.isLosslessUTF8, !entry.isRestricted,
                  entry.kind == .regular || entry.kind == .directory else { return }
            if session.commitModeProbed && session.capabilities.commitMode != .mvNoClobberNoTarget {
                bannerMessage = "当前设备缺少 mv -nT，无法安全重命名。"
                return
            }
        }
        activeSheet = .name(NameSheet(session: session.sessionId, directory: currentComponents, source: entry))
    }

    func submitName(_ name: String, sheet: NameSheet) async {
        guard activeSheet?.id == sheet.id else { return }
        activeSheet = nil
        guard canEditName, sheet.session == sessionSnapshot?.sessionId, sheet.directory == currentComponents,
              sheet.source.map({ rawEntries.contains($0) }) ?? true else {
            bannerMessage = "目录或文件状态已变化，请刷新后重试。"
            return
        }
        editingName = true
        defer { editingName = false }
        do {
            try await fileService.changeName(sessionId: sheet.session, directory: sheet.directory, source: sheet.source, name: name)
            guard sheet.session == sessionSnapshot?.sessionId, sheet.directory == currentComponents else { return }
            filterQuery = ""
            bannerMessage = nil
            await loadCurrentDirectory()
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    // MARK: - Upload / Download / Delete Flows

    public func beginUpload() async {
        guard canUpload else { return }

        let panel = NSOpenPanel()
        panel.title = "选择要上传到手机的文件"
        panel.message = "上传目标目录: \(currentPhysicalDirectory)"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = false

        let destination = currentComponents
        let session = sessionSnapshot?.sessionId
        guard panel.runModal() == .OK, !panel.urls.isEmpty, destination == currentComponents,
              session == sessionSnapshot?.sessionId, canUpload else { return }
        await prepareUpload(panel.urls, destination: destination, canContinue: { true })
    }

    func uploadToDownloads(_ urls: [URL], canContinue: () -> Bool) async {
        await prepareUpload(urls, destination: [Data("Download".utf8)], canContinue: canContinue)
    }

    public func uploadDroppedURLs(_ urls: [URL]) async {
        guard canUpload else { return }
        let fileURLs = urls.filter { url in
            guard url.isFileURL else { return false }
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !fileURLs.isEmpty else {
            bannerMessage = "暂不支持直接拖放上传文件夹，请选择或拖入单个或多个文件。"
            return
        }
        let destination = currentComponents
        await prepareUpload(fileURLs, destination: destination, canContinue: { true })
    }

    private func prepareUpload(_ urls: [URL], destination: [Data], canContinue: () -> Bool) async {
        guard !isSessionBlocked, let snap = sessionSnapshot, activeSheet == nil, !isRefreshingForUpload else {
            bannerMessage = "设备会话已失效或当前不可上传，请重新连接后再试。"
            return
        }

        // Refresh current directory names completely before conflict analysis
        isRefreshingForUpload = true
        defer { isRefreshingForUpload = false }
        currentComponents = destination
        await loadCurrentDirectory()
        await browseTask?.value
        guard canContinue() else { return }
        guard currentComponents == destination, sessionSnapshot?.sessionId == snap.sessionId,
              activeSheet == nil, canUpload, lastListingFinishedFinal, case .normal = viewStateOrEmptyAsValid() else {
            if !isSessionBlocked {
                bannerMessage = "目录刷新未完成，无法安全进行同名冲突检查，请重试上传。"
            }
            return
        }

        let existingNames = rawEntries.map(\.displayName)
        let parentPhysical = currentPhysicalDirectory
        let analysis = ADBTransferPlanner.analyzeUploadConflicts(
            localURLs: urls,
            existingRemoteNames: existingNames,
            parentPhysicalPath: parentPhysical
        )

        var rejectedSummary: String? = nil
        if !analysis.rejected.isEmpty {
            let firstReason = analysis.rejected[0].reason
            rejectedSummary = "已前置拦截 \(analysis.rejected.count) 个不合规文件（\(firstReason)）"
            bannerMessage = rejectedSummary
        }

        if analysis.conflicts.isEmpty {
            if !analysis.nonConflicts.isEmpty {
                do {
                    _ = try await fileService.enqueueUpload(
                        sessionId: snap.sessionId,
                        targetComponents: currentComponents,
                        items: analysis.nonConflicts
                    )
                    isDrawerOpen = true
                    drawerTab = .tasks
                } catch {
                    bannerMessage = error.localizedDescription
                }
            }
        } else {
            let rows = analysis.conflicts.map { c in
                ConflictRowModel(
                    originalName: c.originalName,
                    suggestedRename: c.suggestedKeepBothName,
                    renameError: c.keepBothError,
                    resolution: c.suggestedKeepBothName != nil ? .keepBoth : .skip,
                    uploadItem: c.item,
                    downloadItem: nil
                )
            }
            activeSheet = .conflict(ConflictSheetState(
                session: snap.sessionId,
                direction: .upload(
                    targetComponents: currentComponents,
                    parentPhysicalPath: parentPhysical,
                    rejectedSummary: rejectedSummary
                ),
                destinationDisplayPath: parentPhysical,
                nonConflictUploads: analysis.nonConflicts,
                nonConflictDownloads: [],
                rows: rows,
                applyAll: true
            ))
        }
    }

    private func viewStateOrEmptyAsValid() -> ViewState {
        switch viewState {
        case .empty: return .normal
        default: return viewState
        }
    }

    public func beginDownload() async {
        guard canDownloadOrDeleteSelection else { return }
        let selected = operableSelectedEntries
        guard !selected.isEmpty, let expected = sessionSnapshot?.sessionId else { return }
        let directory = currentComponents

        let panel = NSOpenPanel()
        panel.title = "选择 Mac 保存目录"
        panel.message = "将检查 macOS APFS 大小写不敏感与 NFC/NFD 同名冲突"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        guard !isSessionBlocked, let snap = sessionSnapshot, snap.sessionId == expected,
              currentComponents == directory, selected == operableSelectedEntries else {
            bannerMessage = "目录或选择已变化，请重新选择下载文件。"
            return
        }

        do {
            let analysis = try ADBTransferPlanner.analyzeDownloadConflicts(
                entries: selected,
                localDirectory: destURL
            )
            if analysis.conflicts.isEmpty {
                _ = try await fileService.enqueueDownload(
                    sessionId: snap.sessionId,
                    sourceComponents: currentComponents,
                    items: analysis.nonConflicts,
                    localDirectory: destURL
                )
                isDrawerOpen = true
                drawerTab = .tasks
            } else {
                let rows = analysis.conflicts.map { c in
                    ConflictRowModel(
                        originalName: c.originalName,
                        suggestedRename: c.suggestedKeepBothName,
                        renameError: c.keepBothError,
                        resolution: c.suggestedKeepBothName != nil ? .keepBoth : .skip,
                        uploadItem: nil,
                        downloadItem: c.item
                    )
                }
                activeSheet = .conflict(ConflictSheetState(
                    session: snap.sessionId,
                    direction: .download(sourceComponents: currentComponents, localDirectory: destURL),
                    destinationDisplayPath: destURL.path,
                    nonConflictUploads: [],
                    nonConflictDownloads: analysis.nonConflicts,
                    rows: rows,
                    applyAll: true
                ))
            }
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    public func confirmConflictSheet(_ editedSheet: ConflictSheetState? = nil, globalResolution: ADBTransferConflictResolution?) async {
        let resolvedSheet: ConflictSheetState?
        if let editedSheet {
            resolvedSheet = editedSheet
        } else if case .conflict(let current) = activeSheet {
            resolvedSheet = current
        } else {
            resolvedSheet = nil
        }
        guard let sheet = resolvedSheet, case .conflict(let active) = activeSheet, active.id == sheet.id else { return }
        activeSheet = nil
        guard let snap = sessionSnapshot, !isSessionBlocked, snap.sessionId == sheet.session else {
            bannerMessage = "设备会话已变化，请重新选择文件。"
            return
        }

        switch sheet.direction {
        case .upload(let targetComponents, let parentPhysicalPath, _):
            guard canUpload, targetComponents == currentComponents, parentPhysicalPath == currentPhysicalDirectory else {
                bannerMessage = "上传目录已发生变化，请重新选择文件。"
                return
            }
            var finalItems = sheet.nonConflictUploads
            var occupied = Set(rawEntries.map { ADBTransferPlanner.normalizeAndroidName($0.displayName) })
            for item in finalItems {
                occupied.insert(ADBTransferPlanner.normalizeAndroidName(item.targetFileName))
            }

            for row in sheet.rows {
                guard let baseItem = row.uploadItem else { continue }
                let effective = sheet.applyAll ? (globalResolution ?? row.resolution) : row.resolution
                if effective == .skip { continue }

                do {
                    let candidate = try ADBTransferPlanner.nextAvailableRenameCandidate(
                        originalName: row.originalName,
                        occupiedNormalizedNames: occupied,
                        normalize: ADBTransferPlanner.normalizeAndroidName,
                        validateCandidate: { try ADBPathUtils.validateUploadFileName($0) }
                    )
                    let fullBytes = Data("\(parentPhysicalPath)/\(candidate)".utf8).count
                    guard fullBytes <= ADBPathUtils.syncMaxPathBytes else {
                        throw ADBFileError.pathTooLong(fullBytes)
                    }
                    occupied.insert(ADBTransferPlanner.normalizeAndroidName(candidate))
                    finalItems.append(
                        baseItem.renamed(to: candidate)
                    )
                } catch {
                    bannerMessage = "跳过无法重命名项「\(row.originalName)」: \(error.localizedDescription)"
                }
            }

            if !finalItems.isEmpty {
                do {
                    _ = try await fileService.enqueueUpload(
                        sessionId: snap.sessionId,
                        targetComponents: targetComponents,
                        items: finalItems
                    )
                    isDrawerOpen = true
                    drawerTab = .tasks
                } catch {
                    bannerMessage = error.localizedDescription
                }
            }

        case .download(let sourceComponents, let localDirectory):
            guard currentComponents == sourceComponents else {
                bannerMessage = "下载目录已发生变化，请重新选择文件。"
                return
            }
            var finalItems = sheet.nonConflictDownloads
            let existing: [String]
            do {
                existing = try FileManager.default.contentsOfDirectory(atPath: localDirectory.path)
            } catch {
                bannerMessage = "无法检查下载目标目录：\(error.localizedDescription)"
                return
            }
            var occupied = Set(existing.map(ADBTransferPlanner.normalizeMacAPFSName))
            for item in finalItems {
                occupied.insert(ADBTransferPlanner.normalizeMacAPFSName(item.targetFileName))
            }

            for row in sheet.rows {
                guard let baseItem = row.downloadItem else { continue }
                let effective = sheet.applyAll ? (globalResolution ?? row.resolution) : row.resolution
                if effective == .skip { continue }

                do {
                    let candidate = try ADBTransferPlanner.nextAvailableRenameCandidate(
                        originalName: row.originalName,
                        occupiedNormalizedNames: occupied,
                        normalize: ADBTransferPlanner.normalizeMacAPFSName
                    )
                    occupied.insert(ADBTransferPlanner.normalizeMacAPFSName(candidate))
                    finalItems.append(
                        ADBDownloadPlanItem(
                            remoteEntry: baseItem.remoteEntry,
                            targetFileName: candidate,
                            originalBaseName: row.originalName,
                            conflictResolution: .keepBoth
                        )
                    )
                } catch {
                    bannerMessage = "跳过无法重命名项「\(row.originalName)」: \(error.localizedDescription)"
                }
            }

            if !finalItems.isEmpty {
                do {
                    _ = try await fileService.enqueueDownload(
                        sessionId: snap.sessionId,
                        sourceComponents: sourceComponents,
                        items: finalItems,
                        localDirectory: localDirectory
                    )
                    isDrawerOpen = true
                    drawerTab = .tasks
                } catch {
                    bannerMessage = error.localizedDescription
                }
            }
        }
    }

    public func beginDelete() {
        guard canDownloadOrDeleteSelection, let session = sessionSnapshot?.sessionId else { return }
        let targets = operableSelectedEntries.map { ADBDeleteTarget(remoteEntry: $0) }
        guard !targets.isEmpty else { return }
        activeSheet = .deleteConfirm(DeleteConfirmSheetState(
            session: session,
            deviceName: boundDevice.model ?? boundDevice.serial,
            physicalDirectory: currentPhysicalDirectory,
            directoryComponents: currentComponents,
            targets: targets
        ))
    }

    public func confirmDelete() async {
        guard case .deleteConfirm(let sheet) = activeSheet else { return }
        activeSheet = nil
        let current = operableSelectedEntries.map { ADBDeleteTarget(remoteEntry: $0) }
        guard let snap = sessionSnapshot, !isSessionBlocked, sheet.session == snap.sessionId,
              sheet.directoryComponents == currentComponents, sheet.physicalDirectory == currentPhysicalDirectory,
              !current.isEmpty, sheet.targets == current else {
            bannerMessage = "当前目录或选择已变化，请重新确认要删除的文件。"
            return
        }
        do {
            _ = try await fileService.enqueueDelete(
                sessionId: snap.sessionId,
                directoryComponents: sheet.directoryComponents,
                items: sheet.targets
            )
            isDrawerOpen = true
            drawerTab = .tasks
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    // MARK: - Task & Ledger Actions

    public func cancelTask(id: UUID) async {
        await fileService.cancelTransfer(taskId: id)
    }

    public func retryTask(id: UUID) async {
        guard let sid = sessionSnapshot?.sessionId else {
            bannerMessage = "设备未处于有效连接会话，请先重新连接"
            return
        }
        do {
            _ = try await fileService.retryTask(taskId: id, sessionId: sid)
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    public func verifyPendingTask(id: UUID) async {
        do {
            let result = try await fileService.verifyPendingTask(taskId: id)
            ledgerEntries = await fileService.actionableLedgerEntries(serial: boundDevice.serial)
            if result == nil {
                bannerMessage = "关联暂存记录不存在，无法确认上传是否成功。请核对原目录。"
            }
        } catch {
            await loadLedgerStatus()
            bannerMessage = error.localizedDescription
        }
    }

    public func confirmPendingDeleteTask(id: UUID) async {
        guard let sid = sessionSnapshot?.sessionId, !isSessionBlocked else {
            bannerMessage = "请先重新连接原设备，删除结果仍待核对。"
            return
        }
        do {
            let results = try await fileService.verifyPendingDelete(taskId: id, sessionId: sid)
            if activeSheet == nil { activeSheet = .deleteReport(DeleteReportSheetState(results: results)) }
            scheduleSilentDirectoryReload()
        } catch { bannerMessage = error.localizedDescription }
    }

    public func verifyPendingLedgerEntry(id: UUID) async {
        do {
            guard let result = try await fileService.verifyPendingLedgerEntry(entryId: id) else { return }
            ledgerEntries = await fileService.actionableLedgerEntries(serial: boundDevice.serial)
            if result.committed {
                bannerMessage = result.tempDirCleaned
                    ? "核对确认：文件「\(result.finalTargetName)」已成功提交并清理暂存目录"
                    : "核对确认：文件「\(result.finalTargetName)」已提交，空暂存目录待清理"
                if result.taskSnapshot == nil {
                    scheduleSilentDirectoryReload()
                }
            } else {
                bannerMessage = "核对确认：目标「\(result.finalTargetName)」尚未提交，可重试清理暂存目录后重新上传"
            }
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    public func clearFinishedTasks() async {
        let terminal: Set<ADBFileTaskState> = [.completed, .skipped, .cancelled, .failed]
        tasks.removeAll { terminal.contains($0.state) }
        await fileService.clearFinishedTasks(serial: boundDevice.serial)
    }

    public func retryLedgerCleanup(id: UUID) async {
        do {
            try await fileService.retryLedgerCleanup(entryId: id)
            ledgerEntries = await fileService.actionableLedgerEntries(serial: boundDevice.serial)
        } catch {
            bannerMessage = error.localizedDescription
        }
    }

    public func dismissLedgerEntry(id: UUID) async {
        do { try await fileService.dismissLedgerEntry(entryId: id) }
        catch { await loadLedgerStatus(); bannerMessage = error.localizedDescription }
        ledgerEntries = await fileService.actionableLedgerEntries(serial: boundDevice.serial)
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Display Helpers

    public func entryKindLabel(_ entry: ADBRemoteEntry) -> String { Self.entryKindLabel(entry) }

    private nonisolated static func entryKindLabel(_ entry: ADBRemoteEntry) -> String {
        if entry.isRestricted { return "受限目录" }
        switch entry.kind {
        case .directory: return "文件夹"
        case .symlink: return "符号链接"
        case .regular:
            return entry.displayName.lowercased().hasSuffix(".apk") ? "APK 文件" : "普通文件"
        case .other:
            return "其他"
        }
    }

    public func formattedSize(_ entry: ADBRemoteEntry) -> String {
        if entry.kind == .directory || !entry.isSizeReliable {
            return "—"
        }
        guard let size = entry.size else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(size, UInt64(Int64.max))), countStyle: .file)
    }
}
