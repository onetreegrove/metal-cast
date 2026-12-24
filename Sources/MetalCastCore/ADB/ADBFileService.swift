import Darwin
import Foundation

public protocol ADBFileServicing: Actor {
    func openSession(for device: ADBDevice) async throws -> ADBFileSessionSnapshot
    func listDirectory(sessionId: ADBFileSessionID, relativeComponents: [Data], requestId: UUID) -> AsyncThrowingStream<ADBDirectoryBatch, Error>
    func enqueueUpload(sessionId: ADBFileSessionID, targetComponents: [Data], items: [ADBUploadPlanItem]) async throws -> [UUID]
    func enqueueDownload(sessionId: ADBFileSessionID, sourceComponents: [Data], items: [ADBDownloadPlanItem], localDirectory: URL) async throws -> [UUID]
    func enqueueDelete(sessionId: ADBFileSessionID, directoryComponents: [Data], items: [ADBDeleteTarget]) async throws -> UUID
    func cancelTransfer(taskId: UUID) async
    func cancelWindowTasks(sessionId: ADBFileSessionID) async
    func retryLedgerCleanup(entryId: UUID) async throws
    func dismissLedgerEntry(entryId: UUID) async throws
    var events: AsyncStream<ADBFileTaskEvent> { get }
}

/// Core actor managing bound device sessions, per-device FIFO write queues,
/// global 2-slot transfer scheduling, throttled progress/rate events, and cleanup ledger recovery.
public actor ADBFileService: ADBFileServicing {
    public static let shared = ADBFileService()
    public static let maxGlobalTransferSlots = 2
    public static let progressThrottleInterval: TimeInterval = 0.1

    private struct BoundSession {
        let sessionId: ADBFileSessionID
        let deviceName: String
        let isWifi: Bool
        let physicalRoot: String
        var capabilities: ADBDeviceCapabilities
        var commitModeProbed: Bool = false
    }

    private enum TaskPayload {
        case upload(targetComponents: [Data], item: ADBUploadPlanItem)
        case download(sourceComponents: [Data], item: ADBDownloadPlanItem, localDirectory: URL)
        case delete(directoryComponents: [Data], items: [ADBDeleteTarget], root: String)
    }

    private struct ManagedTask {
        let createdAt = ContinuousClock.now
        var snapshot: ADBFileTaskSnapshot
        let payload: TaskPayload
        var runningTask: Task<Void, Never>?
        var lastProgressEmitTime: Date = .distantPast
        var rateWindowStartTime: Date = Date()
        var rateWindowStartBytes: UInt64 = 0
        var smoothedBytesPerSec: Double = 0
    }

    private let endpointOverride: ADBServerEndpoint?
    private let starter: ADBServerStarter
    private let transferIdleTimeout: TimeInterval
    private let syncClient: ADBSyncClient
    private let shellClient: ADBShellClient
    private let browser: ADBDirectoryBrowser
    public let ledgerStore: ADBLedgerStore

    private var tracker: ADBDeviceTracker?
    private var trackerTask: Task<Void, Never>?
    private var trackerStartTask: Task<ADBDeviceTracker, Error>?
    private var trackerStartEndpoint: ADBServerEndpoint?
    private var sessions: [ADBFileSessionID: BoundSession] = [:]
    private var tasks: [UUID: ManagedTask] = [:]
    private var deviceQueues: [String: [UUID]] = [:] // deviceQueueKey -> FIFO queued/running taskIds
    private var activeDeviceHeadTasks: [String: UUID] = [:]
    private var editingDirectories: Set<String> = []
    private var activeGlobalTransferTasks: Set<UUID> = []

    private var eventContinuations: [UUID: AsyncStream<ADBFileTaskEvent>.Continuation] = [:]

    public init(
        endpoint: ADBServerEndpoint? = nil,
        ledgerURL: URL = ADBLedgerStore.defaultLedgerURL(),
        starter: ADBServerStarter = .shared,
        transferIdleTimeout: TimeInterval = ADBSyncClient.transferIdleTimeout,
        shellClient: ADBShellClient = .init()
    ) {
        precondition(transferIdleTimeout.isFinite && transferIdleTimeout > 0)
        self.transferIdleTimeout = transferIdleTimeout
        self.endpointOverride = endpoint
        self.starter = starter
        self.syncClient = ADBSyncClient()
        self.shellClient = shellClient
        self.browser = ADBDirectoryBrowser(syncClient: self.syncClient, shellClient: self.shellClient)
        self.ledgerStore = ADBLedgerStore(fileURL: ledgerURL)
        Task.detached(priority: .utility) { ADBDownloadReceipt.recover(ledgerURL: ledgerURL) }
    }

    private final class StreamBox: @unchecked Sendable {
        var continuation: AsyncStream<ADBFileTaskEvent>.Continuation?
    }

    public var events: AsyncStream<ADBFileTaskEvent> {
        let box = StreamBox()
        let stream = AsyncStream<ADBFileTaskEvent> { continuation in
            box.continuation = continuation
        }
        let id = UUID()
        if let continuation = box.continuation {
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEventContinuation(id: id) }
            }
        }
        return stream
    }

    private func removeEventContinuation(id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private func emit(_ event: ADBFileTaskEvent) {
        for cont in eventContinuations.values {
            cont.yield(event)
        }
    }

    // MARK: - Device Tracking & Session Binding

    public func ensureTrackerStarted() async throws -> ADBDeviceTracker {
        let endpoint = try ADBServerEndpoint.resolve(explicit: endpointOverride)
        if let tracker, tracker.endpoint == endpoint, trackerTask != nil {
            return tracker
        }
        if let inFlight = trackerStartTask, trackerStartEndpoint == endpoint {
            return try await inFlight.value
        }

        if let staleStart = trackerStartTask {
            staleStart.cancel()
            trackerStartTask = nil
            trackerStartEndpoint = nil
        }

        let oldTask = trackerTask
        let oldTracker = tracker
        self.tracker = nil
        self.trackerTask = nil

        let starter = self.starter
        let setupTask = Task<ADBDeviceTracker, Error> {
            oldTask?.cancel()
            await oldTracker?.stop()
            try Task.checkCancellation()

            let newTracker = ADBDeviceTracker(endpoint: endpoint, starter: starter)
            let stream = await newTracker.events()
            await newTracker.start()
            if Task.isCancelled {
                await newTracker.stop()
                throw CancellationError()
            }
            self.installStartedTracker(newTracker, stream: stream)
            return newTracker
        }

        self.trackerStartTask = setupTask
        self.trackerStartEndpoint = endpoint
        defer {
            if self.trackerStartEndpoint == endpoint {
                self.trackerStartTask = nil
                self.trackerStartEndpoint = nil
            }
        }
        return try await setupTask.value
    }

    private func installStartedTracker(_ newTracker: ADBDeviceTracker, stream: AsyncStream<ADBDeviceTrackingEvent>) {
        trackerTask?.cancel()
        self.tracker = newTracker
        self.trackerTask = Task { [weak self] in
            for await event in stream {
                guard let self else { break }
                await self.handleTrackingEvent(event)
            }
        }
    }

    private func handleTrackingEvent(_ event: ADBDeviceTrackingEvent) async {
        switch event {
        case .disconnected(let gen, let reason):
            let invalidated = sessions.keys.filter { $0.serverGeneration <= gen }
            for sid in invalidated {
                await invalidateSession(sid, reason: reason)
            }
        case .snapshot(let gen, let devices, _):
            for sid in Array(sessions.keys) {
                let stillAlive = sid.serverGeneration == gen && devices.contains { dev in
                    dev.state == .device && dev.transportId == sid.transportId && dev.serial == sid.serial
                }
                if !stillAlive {
                    await invalidateSession(sid, reason: "设备已断开或 transport_id 已变更")
                }
            }
        }
    }

    private func invalidateSession(_ sessionId: ADBFileSessionID, reason: String) async {
        guard sessions.removeValue(forKey: sessionId) != nil else { return }
        browser.invalidateSession(sessionId)

        let qKey = deviceQueueKey(sessionId)
        for (taskId, managed) in tasks where managed.snapshot.sessionId == sessionId {
            if let running = managed.runningTask {
                if managed.snapshot.state == .queued ||
                    managed.snapshot.state == .transferring ||
                    (managed.snapshot.kind != .upload && managed.snapshot.state == .committing) {
                    running.cancel()
                }
            } else if activeDeviceHeadTasks[qKey] == taskId {
                continue
            } else if managed.snapshot.state == .queued {
                deviceQueues[qKey]?.removeAll { $0 == taskId }
                tasks[taskId]?.snapshot = updatingSnapshot(managed.snapshot, state: .failed, detail: "会话已失效: \(reason)")
                emit(.taskUpdated(tasks[taskId]!.snapshot))
            }
        }

        emit(.sessionInvalidated(sessionId, reason: reason))
    }

    public func openSession(for device: ADBDevice) async throws -> ADBFileSessionSnapshot {
        guard device.state == .device else {
            throw ADBFileError.sessionInvalidated
        }
        guard let transportId = device.transportId, !transportId.isEmpty else {
            throw ADBFileError.unsupportedDevice("设备缺少 transport_id，请升级或重新初始化 ADB 连接")
        }

        let activeTracker = try await ensureTrackerStarted()
        var (generation, devices) = try await activeTracker.waitForInitialSnapshot(
            timeout: ADBSocketConnection.defaultHandshakeTimeout
        )

        if !devices.contains(where: { $0.state == .device && $0.transportId == transportId && $0.serial == device.serial }) {
            let refreshed = try await activeTracker.refreshOnce()
            generation = refreshed.generation
            devices = refreshed.devices
        }

        guard devices.contains(where: { $0.state == .device && $0.transportId == transportId && $0.serial == device.serial }) else {
            throw ADBFileError.sessionInvalidated
        }

        let endpoint = activeTracker.endpoint
        let featConn = ADBSocketConnection(endpoint: endpoint)
        defer { featConn.close() }
        try await featConn.connect()
        let features = try await featConn.queryFeatures(transportId: transportId)

        guard features.contains("shell_v2") else {
            throw ADBFileError.unsupportedDevice("当前设备缺少 shell_v2 协议支持（需要 Android 7.0+）")
        }

        let rootConn = ADBSocketConnection(endpoint: endpoint)
        defer { rootConn.close() }
        try await rootConn.connect()
        let physicalRoot = try await shellClient.resolveSharedStorageRoot(
            connection: rootConn,
            transportId: transportId
        )

        // Probe Download folder availability; fall back to root if missing/unreadable.
        var initialComponents: [Data] = []
        let downloadProbeConn = ADBSocketConnection(endpoint: endpoint)
        defer { downloadProbeConn.close() }
        if (try? await downloadProbeConn.connect()) != nil {
            let downloadComps = [Data("Download".utf8)]
            if let probe = try? await shellClient.probeEmptyDirectory(
                connection: downloadProbeConn,
                transportId: transportId,
                physicalRoot: physicalRoot,
                components: downloadComps
            ), probe == .accessibleEmpty {
                initialComponents = downloadComps
            }
        }

        // Probe mv -nT / mv -n commit capability once per session; fall back to physicalRoot if initial dir is read-only.
        let probePath = (try? ADBPathUtils.buildRemotePath(physicalRoot: physicalRoot, components: initialComponents)) ?? physicalRoot
        var commitMode: ADBCommitMode = .unsupported
        var probed = false
        do {
            commitMode = try await shellClient.probeCommitCapability(
                endpoint: endpoint,
                transportId: transportId,
                parentPhysicalPath: probePath
            )
            probed = true
        } catch {
            if !initialComponents.isEmpty,
               let fallback = try? await shellClient.probeCommitCapability(
                   endpoint: endpoint,
                   transportId: transportId,
                   parentPhysicalPath: physicalRoot
               ) {
                commitMode = fallback
                probed = true
            }
        }

        let sessionId = ADBFileSessionID(
            endpoint: endpoint,
            serverGeneration: generation,
            transportId: transportId,
            serial: device.serial
        )
        guard await activeTracker.isSessionValid(sessionId) else {
            throw ADBFileError.sessionInvalidated
        }
        let caps = ADBDeviceCapabilities(features: features, commitMode: commitMode)
        let bound = BoundSession(
            sessionId: sessionId,
            deviceName: device.model ?? device.serial,
            isWifi: device.isWifi,
            physicalRoot: physicalRoot,
            capabilities: caps,
            commitModeProbed: probed
        )
        sessions[sessionId] = bound

        return ADBFileSessionSnapshot(
            sessionId: sessionId,
            deviceName: bound.deviceName,
            isWifi: bound.isWifi,
            physicalRoot: physicalRoot,
            capabilities: caps,
            commitModeProbed: probed,
            initialComponents: initialComponents
        )
    }

    /// Registers a pre-bound session directly (useful for integration tests against MockADBTCPServer).
    public func registerSessionForTesting(
        sessionId: ADBFileSessionID,
        deviceName: String = "Test Device",
        isWifi: Bool = false,
        physicalRoot: String,
        capabilities: ADBDeviceCapabilities
    ) {
        sessions[sessionId] = BoundSession(
            sessionId: sessionId,
            deviceName: deviceName,
            isWifi: isWifi,
            physicalRoot: physicalRoot,
            capabilities: capabilities
        )
    }

    // MARK: - Directory Browsing (Independent Channel)

    public func listDirectory(
        sessionId: ADBFileSessionID,
        relativeComponents: [Data],
        requestId: UUID = UUID()
    ) -> AsyncThrowingStream<ADBDirectoryBatch, Error> {
        guard let bound = sessions[sessionId] else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: ADBFileError.sessionInvalidated)
            }
        }
        return browser.listDirectory(
            sessionId: sessionId,
            physicalRoot: bound.physicalRoot,
            relativeComponents: relativeComponents,
            capabilities: bound.capabilities,
            requestId: requestId
        )
    }

    /// Serialize short edits with this transport's transfer queue, including across suspension points.
    public func changeName(sessionId: ADBFileSessionID, directory: [Data], source: ADBRemoteEntry?, name: String) async throws {
        guard let bound = sessions[sessionId] else { throw ADBFileError.sessionInvalidated }
        let command = try ADBShellClient.nameChangeScript(root: bound.physicalRoot, directory: directory,
                                                         source: source, name: name)
        let key = deviceQueueKey(sessionId)
        guard activeDeviceHeadTasks[key] == nil, deviceQueues[key]?.isEmpty != false,
              editingDirectories.insert(key).inserted else {
            throw ADBFileError.operationUnconfirmed("请等待此设备的文件任务完成后再操作")
        }
        defer {
            editingDirectories.remove(key)
            pumpDeviceQueue(for: key)
        }
        if let source {
            let parent = try ADBPathUtils.buildRemotePath(physicalRoot: bound.physicalRoot, components: directory)
            if source.kind == .directory {
                let folder = try ADBPathUtils.buildRemotePath(physicalRoot: bound.physicalRoot,
                                                             components: directory + [source.rawNameBytes])
                try await ledgerStore.requireWritable()
                let entries = await ledgerStore.entries()
                guard !entries.contains(where: {
                    $0.serial == sessionId.serial && $0.endpoint == sessionId.endpoint &&
                        ($0.targetParentPhysicalPath == folder || $0.targetParentPhysicalPath.hasPrefix(folder + "/"))
                }) else {
                    throw ADBFileError.operationUnconfirmed("请先在「传输记录」中处理该目录的清理账本")
                }
                guard sessions[sessionId] != nil else { throw ADBFileError.sessionInvalidated }
            }
            guard try await ensureCommitModeProbed(bound: bound, parentPhysicalPath: parent) == .mvNoClobberNoTarget else {
                throw ADBFileError.unsupportedDevice("设备缺少 mv -nT，无法安全重命名")
            }
            let path = try ADBPathUtils.buildSyncPathBytes(physicalRoot: bound.physicalRoot,
                                                         components: directory + [source.rawNameBytes])
            let stat = ADBSocketConnection(endpoint: sessionId.endpoint)
            defer { stat.close() }
            try await stat.connect()
            try await stat.openDeviceService(transportId: sessionId.transportId, service: "sync:", stage: "sync")
            _ = try await ADBTransferPlanner.verifyRemoteEntryIdentity(
                connection: stat, syncClient: syncClient, remotePathBytes: path,
                expected: source, useV2: bound.capabilities.hasStatV2
            )
            try? await syncClient.sendQuit(connection: stat)
        }

        let connection = ADBSocketConnection(endpoint: sessionId.endpoint)
        defer { connection.close() }
        try await connection.connect()
        try Task.checkCancellation()
        guard sessions[sessionId] != nil else { throw ADBFileError.sessionInvalidated }
        let result = try await shellClient.execute(connection: connection, transportId: sessionId.transportId, command: command)
        switch result.exitCode {
        case 0: return
        case 20: throw ADBFileError.pathChanged("请重新打开当前目录")
        case 21: throw ADBFileError.invalidFileName("已存在同名项目，请更换名称")
        case 22: throw ADBFileError.targetChanged("原项目类型已改变或已不存在")
        case 23: throw ADBFileError.permissionDenied("操作失败，请检查目录权限和名称")
        default: throw ADBFileError.operationUnconfirmed("请刷新目录检查结果")
        }
    }

    // MARK: - Enqueue Upload / Download / Delete

    public func enqueueUpload(
        sessionId: ADBFileSessionID,
        targetComponents: [Data],
        items: [ADBUploadPlanItem]
    ) async throws -> [UUID] {
        try await ledgerStore.requireWritable()
        guard let bound = sessions[sessionId] else {
            throw ADBFileError.sessionInvalidated
        }
        try ADBPathUtils.ensureNotRestricted(targetComponents)
        _ = try ADBPathUtils.buildRemotePath(physicalRoot: bound.physicalRoot, components: targetComponents)

        // Pre-validate all items atomically before mutating queues or emitting snapshots.
        for item in items {
            try ADBPathUtils.validateUploadFileName(item.targetFileName)
            try ADBPathUtils.validateUploadFileName(item.originalBaseName)
            _ = try ADBPathUtils.buildSyncPathBytes(
                physicalRoot: bound.physicalRoot, components: targetComponents + [Data(item.targetFileName.utf8)]
            )
        }

        var taskIds: [UUID] = []
        for item in items {
            let id = UUID()
            let snapshot = ADBFileTaskSnapshot(
                id: id,
                sessionId: sessionId,
                kind: .upload,
                displayName: item.targetFileName,
                totalBytes: item.fileSize,
                isSizeReliable: true,
                bytesTransferred: 0,
                bytesPerSecond: 0,
                state: .queued,
                detail: "等待设备写队列",
                directoryComponents: targetComponents
            )
            tasks[id] = ManagedTask(
                snapshot: snapshot,
                payload: .upload(targetComponents: targetComponents, item: item)
            )
            appendTaskToDeviceQueue(taskId: id, sessionId: sessionId)
            emit(.taskUpdated(snapshot))
            taskIds.append(id)
        }

        pumpDeviceQueue(for: deviceQueueKey(sessionId))
        return taskIds
    }

    public func enqueueDownload(
        sessionId: ADBFileSessionID,
        sourceComponents: [Data],
        items: [ADBDownloadPlanItem],
        localDirectory: URL
    ) async throws -> [UUID] {
        guard let bound = sessions[sessionId] else {
            throw ADBFileError.sessionInvalidated
        }
        try ADBPathUtils.ensureNotRestricted(sourceComponents)
        _ = try ADBPathUtils.buildRemotePath(physicalRoot: bound.physicalRoot, components: sourceComponents)

        // Pre-validate all items atomically (including local destination filenames) before mutating state.
        for item in items {
            let entry = item.remoteEntry
            guard entry.kind == .regular, !entry.isRestricted, entry.isLosslessUTF8 else {
                throw ADBFileError.invalidFileName("仅支持下载合法普通文件: \(entry.displayName)")
            }
            try ADBPathUtils.validateLocalFileName(item.targetFileName)
            try ADBPathUtils.validateLocalFileName(item.originalBaseName)
            let comps = sourceComponents + [entry.rawNameBytes]
            _ = try ADBPathUtils.buildSyncPathBytes(physicalRoot: bound.physicalRoot, components: comps)
        }

        var taskIds: [UUID] = []
        for item in items {
            let entry = item.remoteEntry
            let id = UUID()
            let snapshot = ADBFileTaskSnapshot(
                id: id,
                sessionId: sessionId,
                kind: .download,
                displayName: item.targetFileName,
                totalBytes: entry.isSizeReliable ? entry.size : nil,
                isSizeReliable: entry.isSizeReliable,
                bytesTransferred: 0,
                bytesPerSecond: 0,
                state: .queued,
                detail: "等待设备写队列",
                directoryComponents: sourceComponents
            )
            tasks[id] = ManagedTask(
                snapshot: snapshot,
                payload: .download(sourceComponents: sourceComponents, item: item, localDirectory: localDirectory)
            )
            appendTaskToDeviceQueue(taskId: id, sessionId: sessionId)
            emit(.taskUpdated(snapshot))
            taskIds.append(id)
        }

        pumpDeviceQueue(for: deviceQueueKey(sessionId))
        return taskIds
    }

    public func enqueueDelete(
        sessionId: ADBFileSessionID,
        directoryComponents: [Data],
        items: [ADBDeleteTarget]
    ) async throws -> UUID {
        guard let bound = sessions[sessionId] else {
            throw ADBFileError.sessionInvalidated
        }
        try ADBPathUtils.ensureNotRestricted(directoryComponents)
        _ = try ADBPathUtils.buildRemotePath(physicalRoot: bound.physicalRoot, components: directoryComponents)

        for target in items {
            guard target.remoteEntry.kind == .regular,
                  !target.remoteEntry.isRestricted,
                  target.remoteEntry.isLosslessUTF8 else {
                throw ADBFileError.invalidFileName("仅支持删除当前目录的合法普通文件: \(target.remoteEntry.displayName)")
            }
        }

        let id = UUID()
        let label = items.count == 1 ? items[0].remoteEntry.displayName : "删除 \(items.count) 个文件"
        let snapshot = ADBFileTaskSnapshot(
            id: id,
            sessionId: sessionId,
            kind: .delete,
            displayName: label,
            totalBytes: nil,
            isSizeReliable: false,
            bytesTransferred: 0,
            bytesPerSecond: 0,
            state: .queued,
            detail: "等待设备写队列",
            directoryComponents: directoryComponents
        )
        tasks[id] = ManagedTask(
            snapshot: snapshot,
            payload: .delete(directoryComponents: directoryComponents, items: items, root: bound.physicalRoot)
        )
        appendTaskToDeviceQueue(taskId: id, sessionId: sessionId)
        emit(.taskUpdated(snapshot))
        pumpDeviceQueue(for: deviceQueueKey(sessionId))
        return id
    }

    // MARK: - Task Control, Ledger & Termination

    public func cancelTransfer(taskId: UUID) async {
        guard let managed = tasks[taskId] else { return }
        let qKey = deviceQueueKey(managed.snapshot.sessionId)
        if let running = managed.runningTask {
            if managed.snapshot.state == .queued ||
                managed.snapshot.state == .transferring ||
                (managed.snapshot.kind != .upload && managed.snapshot.state == .committing) {
                running.cancel()
            }
            return
        }
        if activeDeviceHeadTasks[qKey] == taskId {
            return
        }
        if managed.snapshot.state == .queued {
            deviceQueues[qKey]?.removeAll { $0 == taskId }
            tasks[taskId]?.snapshot = updatingSnapshot(managed.snapshot, state: .cancelled, detail: "已从排队取消")
            emit(.taskUpdated(tasks[taskId]!.snapshot))
            pumpDeviceQueue(for: qKey)
        }
    }

    public func cancelWindowTasks(sessionId: ADBFileSessionID) async {
        let matchingIds = tasks.values
            .filter { $0.snapshot.sessionId == sessionId }
            .map(\.snapshot.id)
        for taskId in matchingIds {
            await cancelTransfer(taskId: taskId)
        }
    }

    public func retryTask(taskId: UUID, sessionId: ADBFileSessionID) async throws -> UUID? {
        guard let managed = tasks[taskId],
              managed.snapshot.state == .failed || managed.snapshot.state == .cancelled else {
            return nil
        }

        guard sessionId.serial == managed.snapshot.sessionId.serial,
              sessionId.endpoint == managed.snapshot.sessionId.endpoint else { throw ADBFileError.sessionInvalidated }
        switch managed.payload {
        case .upload(let targetComponents, let item):
            let refreshed = ADBUploadPlanItem(
                localURL: item.localURL, targetFileName: item.targetFileName, originalBaseName: item.originalBaseName,
                conflictResolution: item.conflictResolution, source: try ADBLocalFileSnapshot(item.localURL))
            let ids = try await enqueueUpload(sessionId: sessionId, targetComponents: targetComponents, items: [refreshed])
            return ids.first
        case .download(let sourceComponents, let item, let localDirectory):
            let ids = try await enqueueDownload(
                sessionId: sessionId,
                sourceComponents: sourceComponents,
                items: [item],
                localDirectory: localDirectory
            )
            return ids.first
        case .delete(let directoryComponents, let items, _):
            guard managed.snapshot.deleteResults == nil else {
                throw ADBFileError.operationUnconfirmed("请刷新原目录并重新选择需要删除的文件")
            }
            return try await enqueueDelete(sessionId: sessionId, directoryComponents: directoryComponents, items: items)
        }
    }

    public func clearFinishedTasks(sessionId: ADBFileSessionID? = nil, serial: String? = nil) async {
        let terminalStates: Set<ADBFileTaskState> = [.completed, .skipped, .cancelled, .failed]
        let toRemove = tasks.values
            .filter { task in
                guard terminalStates.contains(task.snapshot.state) else { return false }
                if let sessionId, let serial {
                    return task.snapshot.sessionId == sessionId || task.snapshot.sessionId.serial == serial
                }
                if let sessionId {
                    return task.snapshot.sessionId == sessionId
                }
                if let serial {
                    return task.snapshot.sessionId.serial == serial
                }
                return true
            }
            .map(\.snapshot.id)
        for id in toRemove {
            tasks.removeValue(forKey: id)
        }
    }

    private func isActiveInFlightLedgerEntry(_ entry: ADBLedgerEntry) -> Bool {
        guard [.planned, .created, .committing].contains(entry.state),
              let managed = tasks[entry.taskId] else {
            return false
        }
        return [.queued, .transferring, .committing].contains(managed.snapshot.state)
    }

    public func retryLedgerWrite() async throws {
        guard !hasActiveWork(), activeDeviceHeadTasks.isEmpty else {
            throw ADBFileError.operationUnconfirmed("请等待进行中的文件操作结束后重试。")
        }
        try await ledgerStore.retryWrite()
        await emitActionableLedger()
    }

    public func ledgerEntries() async -> [ADBLedgerEntry] {
        await ledgerStore.entries()
    }

    public func actionableLedgerEntries(serial: String? = nil) async -> [ADBLedgerEntry] {
        let all = await ledgerStore.entries()
        return all.filter { entry in
            !isActiveInFlightLedgerEntry(entry) && (serial == nil || entry.serial == serial)
        }
    }

    private func emitActionableLedger() async {
        emit(.ledgerUpdated(await actionableLedgerEntries()))
    }

    private func recoverySession(for entry: ADBLedgerEntry) throws -> BoundSession {
        let matches = sessions.values.filter {
            $0.sessionId.endpoint == entry.endpoint && $0.sessionId.serial == entry.serial
        }
        guard matches.count == 1, let bound = matches.first,
              entry.targetParentPhysicalPath == bound.physicalRoot ||
              entry.targetParentPhysicalPath.hasPrefix(bound.physicalRoot + "/") else {
            throw ADBFileError.sessionInvalidated
        }
        guard entry.tempDirName.hasPrefix(".metalcast-tmp-"), entry.tempPayloadName == "payload" else {
            throw ADBFileError.pathChanged("暂存记录路径异常，已停止操作")
        }
        _ = try ADBPathUtils.validateComponent(Data(entry.tempDirName.utf8))
        try ADBPathUtils.validateUploadFileName(entry.finalTargetName)
        return bound
    }

    private func cleanupStaging(_ entry: ADBLedgerEntry, session: ADBFileSessionID) async throws {
        guard sessions[session] != nil else { throw ADBFileError.sessionInvalidated }
        let conn = ADBSocketConnection(endpoint: session.endpoint)
        defer { conn.close() }
        try await conn.connect(timeout: 3)
        guard sessions[session] != nil else { throw ADBFileError.sessionInvalidated }
        try await shellClient.cleanupTempUploadDirectory(
            connection: conn, transportId: session.transportId,
            parentPhysicalPath: entry.targetParentPhysicalPath, tempDirName: entry.tempDirName,
            tempPayloadName: entry.tempPayloadName, timeout: 4
        )
    }

    public func retryLedgerCleanup(entryId: UUID) async throws {
        try await ledgerStore.requireWritable()
        guard let entry = await ledgerStore.entry(id: entryId) else { return }
        guard !isActiveInFlightLedgerEntry(entry) else {
            throw ADBFileError.operationUnconfirmed("该记录对应上传任务正在进行中，无法清理暂存目录")
        }
        guard entry.state != .pendingConfirmation, entry.state != .committing else {
            throw ADBFileError.operationUnconfirmed("该记录处于待确认状态，请先点击「核对结果」确认文件是否已提交，再决定清理")
        }
        let activeSession = try recoverySession(for: entry)
        try await cleanupStaging(entry, session: activeSession.sessionId)
        try await ledgerStore.remove(id: entryId)
        await emitActionableLedger()
    }

    public func dismissLedgerEntry(entryId: UUID) async throws {
        guard let entry = await ledgerStore.entry(id: entryId), !isActiveInFlightLedgerEntry(entry) else { return }
        try await ledgerStore.remove(id: entryId)
        if tasks[entry.taskId]?.snapshot.state == .pendingConfirmation {
            updateTaskTerminal(taskId: entry.taskId, state: .skipped, detail: "已忽略暂存记录，未确认上传结果")
        }
        await emitActionableLedger()
    }

    public func verifyPendingLedgerEntry(entryId: UUID) async throws -> ADBPendingVerifyResult? {
        try await ledgerStore.requireWritable()
        guard let entry = await ledgerStore.entry(id: entryId) else {
            return nil
        }
        guard !isActiveInFlightLedgerEntry(entry), entry.state == .pendingConfirmation else {
            throw ADBFileError.operationUnconfirmed("只有待确认的上传可以核对")
        }
        guard entry.uploadIdentity != nil else {
            throw ADBFileError.operationUnconfirmed("旧账本缺少上传内容校验信息，请手动核对原文件。记录已保留。")
        }
        let bound = try recoverySession(for: entry)
        let conn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
        defer { conn.close() }
        try await conn.connect()
        guard sessions[bound.sessionId] != nil else { throw ADBFileError.sessionInvalidated }
        let check = try await shellClient.verifyPendingUpload(
            connection: conn,
            transportId: bound.sessionId.transportId,
            parentPhysicalPath: entry.targetParentPhysicalPath,
            tempDirName: entry.tempDirName,
            tempPayloadName: entry.tempPayloadName,
            finalTargetName: entry.finalTargetName,
            identity: entry.uploadIdentity
        )
        guard sessions[bound.sessionId] != nil, await ledgerStore.entry(id: entryId) == entry else {
            throw ADBFileError.sessionInvalidated
        }
        do {
            if check.committed && check.tempDirCleaned {
                try await ledgerStore.remove(id: entryId)
            } else {
                try await ledgerStore.updateState(id: entryId, state: .cleanupPending)
            }
        } catch {
            await emitActionableLedger()
            let result = check.committed ? "远端文件内容一致" : "远端仍有暂存文件"
            throw ADBFileError.operationUnconfirmed("\(result)，但核对结果未能保存。\(error.localizedDescription)")
        }
        if check.committed {
            var updatedTask: ADBFileTaskSnapshot?
            if let managed = tasks[entry.taskId] {
                let updated = updatingSnapshot(
                    managed.snapshot,
                    state: .completed,
                    displayName: entry.finalTargetName,
                    bytesTransferred: managed.snapshot.totalBytes ?? managed.snapshot.bytesTransferred,
                    detail: check.tempDirCleaned ? "核对确认：文件已成功提交并清理暂存目录" : "核对确认：文件已提交，空暂存目录待清理"
                )
                tasks[entry.taskId]?.snapshot = updated
                updatedTask = updated
                emit(.taskUpdated(updated))
            }
            await emitActionableLedger()
            return ADBPendingVerifyResult(
                committed: true,
                tempDirCleaned: check.tempDirCleaned,
                finalTargetName: entry.finalTargetName,
                taskSnapshot: updatedTask
            )
        } else {
            var updatedTask: ADBFileTaskSnapshot?
            if let managed = tasks[entry.taskId] {
                let updated = updatingSnapshot(
                    managed.snapshot,
                    state: .failed,
                    displayName: entry.finalTargetName,
                    detail: "核对确认：目标尚未提交，可重试清理暂存目录后重新上传"
                )
                tasks[entry.taskId]?.snapshot = updated
                updatedTask = updated
                emit(.taskUpdated(updated))
            }
            await emitActionableLedger()
            return ADBPendingVerifyResult(
                committed: false,
                tempDirCleaned: false,
                finalTargetName: entry.finalTargetName,
                taskSnapshot: updatedTask
            )
        }
    }

    public func verifyPendingTask(taskId: UUID) async throws -> ADBFileTaskSnapshot? {
        guard let managed = tasks[taskId],
              managed.snapshot.state == .pendingConfirmation,
              let ledgerId = managed.snapshot.ledgerEntryId else {
            return nil
        }
        return try await verifyPendingLedgerEntry(entryId: ledgerId)?.taskSnapshot
    }

    public func verifyPendingDelete(taskId: UUID, sessionId: ADBFileSessionID) async throws -> [ADBDeleteItemResult] {
        guard let managed = tasks[taskId], managed.snapshot.state == .pendingConfirmation,
              case .delete(let directory, _, let root) = managed.payload,
              let results = managed.snapshot.deleteResults, let bound = sessions[sessionId],
              managed.snapshot.sessionId.serial == sessionId.serial,
              managed.snapshot.sessionId.endpoint == sessionId.endpoint, root == bound.physicalRoot else {
            throw ADBFileError.sessionInvalidated
        }

        // A sync LIST can also be empty on a missing or unreadable directory.
        // Verify the physical parent before accepting absence as evidence.
        let parent = try ADBPathUtils.buildRemotePath(physicalRoot: root, components: directory)
        let conn = ADBSocketConnection(endpoint: sessionId.endpoint)
        defer { conn.close() }
        try await conn.connect()
        let probe = try await shellClient.probeEmptyDirectory(
            connection: conn, transportId: sessionId.transportId, physicalRoot: parent, components: [])
        guard probe == .accessibleEmpty else {
            throw ADBFileError.operationUnconfirmed("原目录不可访问，仍需核对删除结果")
        }
        let present = Set(try await listRemoteEntryNames(bound: bound, components: directory))
        guard sessions[sessionId] != nil, tasks[taskId]?.snapshot.state == .pendingConfirmation else {
            throw ADBFileError.sessionInvalidated
        }
        let verified = results.map { item -> ADBDeleteItemResult in
            guard item.status == .pendingConfirmation else { return item }
            let exists = present.contains(item.rawNameBytes)
            return ADBDeleteItemResult(
                id: item.id, fileName: item.fileName, rawNameBytes: item.rawNameBytes,
                status: exists ? .targetChanged : .notFound,
                message: exists ? "原目录中仍存在同名条目，请核对后重新选择" : "已核对原目录，文件已不存在")
        }
        finishDelete(taskId: taskId, results: verified)
        return verified
    }

    private func finishDelete(taskId: UUID, results: [ADBDeleteItemResult]) {
        let pending = results.contains { $0.status == .pendingConfirmation }
        let deleted = results.filter { $0.status == .deleted }.count
        let absent = results.filter { $0.status == .notFound }.count
        let state: ADBFileTaskState = pending ? .pendingConfirmation
            : (deleted + absent == results.count ? .completed : .failed)
        let detail = "已删除 \(deleted) 项，已不存在 \(absent) 项，未完成 \(results.count - deleted - absent) 项"
        updateTaskTerminal(taskId: taskId, state: state, detail: detail, deleteResults: results)
    }

    public func hasActiveWork() -> Bool {
        !editingDirectories.isEmpty || tasks.values.contains {
            [.queued, .transferring, .committing].contains($0.snapshot.state)
        }
    }

    /// A new panel may recover old records to verify a pending result. Never replay operations.
    public func taskHistory(for sessionId: ADBFileSessionID) -> [ADBFileTaskSnapshot] {
        guard sessions[sessionId] != nil else { return [] }
        return tasks.values.filter {
            let owner = $0.snapshot.sessionId
            return owner == sessionId || (owner.endpoint == sessionId.endpoint && owner.serial == sessionId.serial &&
                (owner.serverGeneration != sessionId.serverGeneration || sessions[owner] == nil))
        }.sorted { $0.createdAt > $1.createdAt }.map(\.snapshot)
    }

    public func taskSnapshot(id: UUID) -> ADBFileTaskSnapshot? {
        tasks[id]?.snapshot
    }

    public func activeTransferSlotCount() -> Int {
        activeGlobalTransferTasks.count
    }

    public func prepareForAppTermination(timeout: TimeInterval = 5.0) async {
        let deadline = Date().addingTimeInterval(timeout)

        for (taskId, managed) in tasks {
            switch managed.snapshot.state {
            case .queued, .transferring:
                await cancelTransfer(taskId: taskId)
            case .committing where managed.snapshot.kind != .upload:
                await cancelTransfer(taskId: taskId)
            default:
                break
            }
        }

        // Wait up to budget for in-flight active head / committing / cleanup tasks to settle.
        while Date() < deadline && (!editingDirectories.isEmpty || !activeDeviceHeadTasks.isEmpty || tasks.values.contains(where: { $0.snapshot.state == .committing || $0.snapshot.state == .transferring })) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        do { try await ledgerStore.markUnfinishedForTermination() }
        catch { await emitActionableLedger() }
    }

    // MARK: - Per-Device FIFO + Global 2-Slot Scheduler

    private func deviceQueueKey(_ sessionId: ADBFileSessionID) -> String {
        "\(sessionId.endpoint.host):\(sessionId.endpoint.port)::\(sessionId.transportId)"
    }

    private func appendTaskToDeviceQueue(taskId: UUID, sessionId: ADBFileSessionID) {
        let key = deviceQueueKey(sessionId)
        deviceQueues[key, default: []].append(taskId)
    }

    private func pumpDeviceQueue(for qKey: String) {
        guard activeDeviceHeadTasks[qKey] == nil, !editingDirectories.contains(qKey) else { return }
        guard let queue = deviceQueues[qKey], let headTaskId = queue.first else { return }
        guard let managed = tasks[headTaskId], managed.snapshot.state == .queued else {
            deviceQueues[qKey]?.removeFirst()
            pumpDeviceQueue(for: qKey)
            return
        }

        // Deadlock-free lock ordering: only the head of each device's FIFO queue checks global 2-slot capacity.
        let needsTransferSlot = managed.snapshot.kind != .delete
        if needsTransferSlot && activeGlobalTransferTasks.count >= Self.maxGlobalTransferSlots {
            return
        }

        guard let bound = sessions[managed.snapshot.sessionId] else {
            deviceQueues[qKey]?.removeFirst()
            tasks[headTaskId]?.snapshot = updatingSnapshot(managed.snapshot, state: .failed, detail: "设备会话已失效")
            emit(.taskUpdated(tasks[headTaskId]!.snapshot))
            pumpDeviceQueue(for: qKey)
            return
        }

        activeDeviceHeadTasks[qKey] = headTaskId
        if needsTransferSlot {
            activeGlobalTransferTasks.insert(headTaskId)
            emit(.activeTransferSlotCountChanged(activeGlobalTransferTasks.count))
        }

        let runner = Task { [weak self] in
            guard let self else { return }
            await self.executeTask(taskId: headTaskId, bound: bound, queueKey: qKey)
        }
        tasks[headTaskId]?.runningTask = runner
    }

    private func finishHeadTask(taskId: UUID, queueKey: String) {
        if activeGlobalTransferTasks.remove(taskId) != nil {
            emit(.activeTransferSlotCountChanged(activeGlobalTransferTasks.count))
        }
        if activeDeviceHeadTasks[queueKey] == taskId {
            activeDeviceHeadTasks.removeValue(forKey: queueKey)
        }
        if var q = deviceQueues[queueKey], q.first == taskId {
            q.removeFirst()
            deviceQueues[queueKey] = q
        }
        tasks[taskId]?.runningTask = nil

        // Pump this device's next head task and any other waiting device head tasks.
        pumpDeviceQueue(for: queueKey)
        for otherKey in Array(deviceQueues.keys) where otherKey != queueKey {
            pumpDeviceQueue(for: otherKey)
        }
    }

    // MARK: - Task Execution

    private func executeTask(taskId: UUID, bound: BoundSession, queueKey: String) async {
        defer {
            finishHeadTask(taskId: taskId, queueKey: queueKey)
        }

        guard let managed = tasks[taskId] else { return }

        switch managed.payload {
        case .upload(let targetComponents, let item):
            await executeUpload(taskId: taskId, bound: bound, targetComponents: targetComponents, item: item)
        case .download(let sourceComponents, let item, let localDirectory):
            await executeDownload(taskId: taskId, bound: bound, sourceComponents: sourceComponents, item: item, localDirectory: localDirectory)
        case .delete(let directoryComponents, let items, _):
            await executeDelete(taskId: taskId, bound: bound, directoryComponents: directoryComponents, items: items)
        }
    }

    private func ensureCommitModeProbed(bound: BoundSession, parentPhysicalPath: String) async throws -> ADBCommitMode {
        if let current = sessions[bound.sessionId], current.commitModeProbed {
            return current.capabilities.commitMode
        }
        let mode = try await shellClient.probeCommitCapability(
            endpoint: bound.sessionId.endpoint,
            transportId: bound.sessionId.transportId,
            parentPhysicalPath: parentPhysicalPath
        )
        if var session = sessions[bound.sessionId] {
            session.capabilities = ADBDeviceCapabilities(
                hasShellV2: session.capabilities.hasShellV2,
                hasStatV2: session.capabilities.hasStatV2,
                hasLsV2: session.capabilities.hasLsV2,
                commitMode: mode
            )
            session.commitModeProbed = true
            sessions[bound.sessionId] = session
            emit(.sessionCapabilitiesUpdated(bound.sessionId, capabilities: session.capabilities, commitModeProbed: true))
        }
        return mode
    }

    private func executeUpload(
        taskId: UUID,
        bound: BoundSession,
        targetComponents: [Data],
        item: ADBUploadPlanItem
    ) async {
        let parentPhysicalPath: String
        do {
            parentPhysicalPath = try ADBPathUtils.buildRemotePath(
                physicalRoot: bound.physicalRoot,
                components: targetComponents
            )
        } catch {
            updateTaskTerminal(taskId: taskId, state: .failed, detail: error.localizedDescription)
            return
        }

        var ledgerEntry: ADBLedgerEntry?
        var mayHaveCreatedRemoteTempDir = false

        do {
            try Task.checkCancellation()
            try item.verifySource()
            let commitMode = try await ensureCommitModeProbed(bound: bound, parentPhysicalPath: parentPhysicalPath)
            guard commitMode != .unsupported else {
                throw ADBFileError.unsupportedDevice("当前设备缺少 mv -n，禁止安全上传")
            }

            try Task.checkCancellation()
            let tempDirName = ".metalcast-tmp-\(UUID().uuidString.lowercased())"
            let tempPayloadName = "payload"
            let tempFilePath = "\(parentPhysicalPath)/\(tempDirName)/\(tempPayloadName)"
            let sendSpecLen = Data("\(tempFilePath),33188".utf8).count
            guard sendSpecLen <= ADBPathUtils.syncMaxPathBytes else {
                throw ADBFileError.pathTooLong(sendSpecLen)
            }

            let entry = ADBLedgerEntry(
                taskId: taskId,
                endpoint: bound.sessionId.endpoint,
                serial: bound.sessionId.serial,
                transportId: bound.sessionId.transportId,
                serverGeneration: bound.sessionId.serverGeneration,
                targetParentPhysicalPath: parentPhysicalPath,
                tempDirName: tempDirName,
                tempPayloadName: tempPayloadName,
                finalTargetName: item.targetFileName,
                state: .planned
            )
            ledgerEntry = entry
            try await ledgerStore.upsert(entry)
            if let currentSnap = tasks[taskId]?.snapshot {
                tasks[taskId]?.snapshot = updatingSnapshot(currentSnap, ledgerEntryId: entry.id)
            }
            await emitActionableLedger()

            // Create hidden staging directory exclusively
            let mkdirConn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
            defer { mkdirConn.close() }
            try await mkdirConn.connect()
            try Task.checkCancellation()
            mayHaveCreatedRemoteTempDir = true
            do {
                try await shellClient.createTempUploadDirectory(
                    connection: mkdirConn,
                    transportId: bound.sessionId.transportId,
                    parentPhysicalPath: parentPhysicalPath,
                    tempDirName: tempDirName
                )
            } catch let error as ADBFileError {
                // An explicit precondition/mkdir rejection never grants ownership of an existing directory.
                switch error {
                case .pathChanged, .permissionDenied: mayHaveCreatedRemoteTempDir = false
                default: break
                }
                throw error
            }

            try Task.checkCancellation()
            try await ledgerStore.updateState(id: entry.id, state: .created)
            await emitActionableLedger()

            // Start streaming SEND
            updateTaskProgressState(taskId: taskId, state: .transferring, detail: "正在传输至暂存目录…")

            let syncConn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
            defer { syncConn.close() }
            try await syncConn.connect()
            try await syncConn.openDeviceService(
                transportId: bound.sessionId.transportId,
                service: "sync:",
                stage: "sync"
            )

            let identity = try await syncClient.sendFileWithIdentity(
                connection: syncConn,
                localFileURL: item.localURL,
                remoteTempPath: tempFilePath,
                mtime: item.mtime,
                plan: item,
                idleTimeout: transferIdleTimeout
            ) { bytesSent in
                Task { [weak self] in
                    await self?.recordProgress(taskId: taskId, bytesTransferred: bytesSent)
                }
            }
            try? await syncClient.sendQuit(connection: syncConn)
            syncConn.close()

            try Task.checkCancellation()
            try item.verifySource()
            let sent = identity.byteCount
            guard sent == item.fileSize else { throw ADBFileError.targetChanged("上传字节数不符") }
            // Commit phase
            try await ledgerStore.updateState(id: entry.id, state: .committing, uploadIdentity: identity)
            try Task.checkCancellation()
            updateTaskProgressState(taskId: taskId, state: .committing, detail: "正在提交…")

            var candidateName = item.targetFileName
            var triedNormalized: Set<String> = [ADBTransferPlanner.normalizeAndroidName(candidateName)]
            var conflictAttempts = 0
            var commitOutcome: ADBUploadCommitOutcome?

            while true {
                let commitConn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
                defer { commitConn.close() }
                try await commitConn.connect()

                guard sessions[bound.sessionId] != nil else { throw ADBFileError.sessionInvalidated }
                let outcome: ADBUploadCommitOutcome
                do {
                    outcome = try await shellClient.commitUploadedFile(
                        connection: commitConn,
                        transportId: bound.sessionId.transportId,
                        parentPhysicalPath: parentPhysicalPath,
                        tempDirName: tempDirName,
                        tempPayloadName: tempPayloadName,
                        destinationName: candidateName,
                        commitMode: commitMode,
                        timeout: min(ADBShellClient.defaultTimeout, transferIdleTimeout)
                    )
                } catch ADBFileError.operationUnconfirmed {
                    var detail = "未收到可靠的提交回执，请重连后核对结果"
                    do { try await ledgerStore.updateState(id: entry.id, state: .pendingConfirmation) }
                    catch { detail += "。\(error.localizedDescription)" }
                    updateTaskTerminal(taskId: taskId, state: .pendingConfirmation,
                        displayName: candidateName, bytesTransferred: sent, detail: detail)
                    await emitActionableLedger()
                    return
                }
                commitConn.close()
                guard outcome == .targetConflict, item.conflictResolution == .keepBoth else {
                    commitOutcome = outcome
                    break
                }

                // This attempt definitely did not commit. Only retry with a fresh, validated name.
                guard sessions[bound.sessionId] != nil else { throw ADBFileError.sessionInvalidated }
                conflictAttempts += 1
                guard conflictAttempts <= ADBTransferPlanner.maxRenameAttempt else {
                    throw ADBFileError.invalidFileName("同名文件过多，提交重试达到上限")
                }
                let existing = try await listRemoteEntryNames(bound: bound, components: targetComponents)
                let occupied = Set(existing.map {
                    ADBTransferPlanner.normalizeAndroidName(String(decoding: $0, as: UTF8.self))
                }).union(triedNormalized)
                candidateName = try ADBTransferPlanner.nextAvailableRenameCandidate(
                    originalName: item.originalBaseName,
                    occupiedNormalizedNames: occupied,
                    normalize: ADBTransferPlanner.normalizeAndroidName,
                    validateCandidate: { try ADBPathUtils.validateUploadFileName($0) }
                )
                _ = try ADBPathUtils.buildSyncPathBytes(
                    physicalRoot: bound.physicalRoot, components: targetComponents + [Data(candidateName.utf8)]
                )
                triedNormalized.insert(ADBTransferPlanner.normalizeAndroidName(candidateName))
                try await ledgerStore.updateFinalTargetName(id: entry.id, finalTargetName: candidateName)
                await emitActionableLedger()
            }

            switch commitOutcome {
            case .committedAndCleaned, .committedPendingDirCleanup:
                let cleaned = commitOutcome == .committedAndCleaned
                do {
                    if cleaned { try await ledgerStore.remove(id: entry.id) }
                    else { try await ledgerStore.updateState(id: entry.id, state: .cleanupPending) }
                } catch {
                    // The remote rename succeeded. Never enter the pre-commit cleanup path.
                    updateTaskTerminal(taskId: taskId, state: .pendingConfirmation,
                        displayName: candidateName, bytesTransferred: sent,
                        detail: "远端文件已提交，本机记录未保存。请勿重复上传。\(error.localizedDescription)")
                    await emitActionableLedger()
                    return
                }
                updateTaskTerminal(
                    taskId: taskId,
                    state: .completed,
                    displayName: candidateName,
                    bytesTransferred: sent,
                    detail: cleaned ? "已完成上传并清理临时目录" : "文件已提交（空暂存目录待清理）"
                )
                await emitActionableLedger()
            case .targetConflict:
                let cleaned = await cleanupTempDirOrMarkPending(bound: bound, entry: entry)
                updateTaskTerminal(taskId: taskId, state: .skipped,
                    detail: "目标已存在，按策略跳过" + (cleaned ? "" : "（远端暂存待清理）"))
            case .none:
                break
            }
        } catch {
            var cleaned = true
            if let entry = ledgerEntry {
                if mayHaveCreatedRemoteTempDir {
                    cleaned = await cleanupTempDirOrMarkPending(bound: bound, entry: entry)
                } else {
                    try? await ledgerStore.remove(id: entry.id)
                    await emitActionableLedger()
                }
            }
            let disconnected = sessions[bound.sessionId] == nil
            let cancelled = Task.isCancelled && !disconnected
            let detail = disconnected ? "设备已断开连接" : (cancelled ? "已取消上传" : error.localizedDescription)
            updateTaskTerminal(taskId: taskId, state: cancelled ? .cancelled : .failed,
                detail: detail + (cleaned ? "" : "（远端暂存待清理）"))
        }
    }

    private func cleanupTempDirOrMarkPending(bound: BoundSession, entry: ADBLedgerEntry) async -> Bool {
        let cleaned: Bool
        do {
            // A user's cancellation must not cancel cleanup, but a lost session must block it.
            try await Task.detached(priority: .utility) {
                try await self.cleanupStaging(entry, session: bound.sessionId)
            }.value
            try await ledgerStore.remove(id: entry.id)
            cleaned = true
        } catch {
            try? await ledgerStore.updateState(id: entry.id, state: .cleanupPending)
            cleaned = false
        }
        await emitActionableLedger()
        return cleaned
    }

    private func executeDownload(
        taskId: UUID,
        bound: BoundSession,
        sourceComponents: [Data],
        item: ADBDownloadPlanItem,
        localDirectory: URL
    ) async {
        var partURL: URL?
        var receipt: ADBDownloadReceipt?
        var fd: Int32 = -1

        func cleanupPart() -> String {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
            guard let partURL else { return "" }
            let cleaned = receipt?.cleanup() ?? (Darwin.unlink(partURL.path) == 0 || errno == ENOENT)
            return cleaned ? "" : "（临时文件待清理：\(partURL.path)）"
        }

        do {
            try Task.checkCancellation()
            let remoteComponents = sourceComponents + [item.remoteEntry.rawNameBytes]
            let remotePathBytes = try ADBPathUtils.buildSyncPathBytes(
                physicalRoot: bound.physicalRoot,
                components: remoteComponents
            )

            // Pre-transfer identity check
            let statConnBefore = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
            defer { statConnBefore.close() }
            try await statConnBefore.connect()
            try await statConnBefore.openDeviceService(transportId: bound.sessionId.transportId, service: "sync:", stage: "sync")
            let initialStat = try await ADBTransferPlanner.verifyRemoteEntryIdentity(
                connection: statConnBefore,
                syncClient: syncClient,
                remotePathBytes: remotePathBytes,
                expected: item.remoteEntry,
                useV2: bound.capabilities.hasStatV2
            )
            try? await syncClient.sendQuit(connection: statConnBefore)
            statConnBefore.close()

            try Task.checkCancellation()
            let (createdPartURL, openedFD) = try ADBMacFilePublisher.createExclusivePartFile(in: localDirectory)
            partURL = createdPartURL
            fd = openedFD
            let ownership = try ADBDownloadReceipt(part: createdPartURL, fd: fd, ledgerURL: ledgerStore.fileURL)
            receipt = ownership

            try Task.checkCancellation()
            updateTaskProgressState(taskId: taskId, state: .transferring, detail: "正在下载到临时文件…")

            let recvConn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
            defer { recvConn.close() }
            try await recvConn.connect()
            try await recvConn.openDeviceService(transportId: bound.sessionId.transportId, service: "sync:", stage: "sync")

            let bytesWritten = try await syncClient.receiveFile(
                connection: recvConn,
                remotePathBytes: remotePathBytes,
                destinationFD: fd,
                idleTimeout: transferIdleTimeout
            ) { bytesReceived in
                Task { [weak self] in
                    await self?.recordProgress(taskId: taskId, bytesTransferred: bytesReceived)
                }
            }
            try? await syncClient.sendQuit(connection: recvConn)
            recvConn.close()
            try Task.checkCancellation()

            updateTaskProgressState(taskId: taskId, state: .committing, detail: "正在校验并发布文件…")

            // Only verify byte count when size is reliable (stat_v2 / ls_v2) — never for v1!
            let expectedSize = item.remoteEntry.isSizeReliable
                ? item.remoteEntry.size
                : (initialStat.isSizeReliable ? initialStat.size : nil)
            if let expectedSize {
                guard bytesWritten == expectedSize else {
                    throw ADBFileError.targetChanged("下载字节数不一致（预期 \(expectedSize)，实收 \(bytesWritten)），请重新下载")
                }
            }

            // Post-DONE source identity recheck
            let statConnAfter = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
            defer { statConnAfter.close() }
            try await statConnAfter.connect()
            try await statConnAfter.openDeviceService(transportId: bound.sessionId.transportId, service: "sync:", stage: "sync")
            let verifiedStat = try await ADBTransferPlanner.verifyRemoteEntryIdentity(
                connection: statConnAfter,
                syncClient: syncClient,
                remotePathBytes: remotePathBytes,
                expected: item.remoteEntry,
                useV2: bound.capabilities.hasStatV2
            )
            try? await syncClient.sendQuit(connection: statConnAfter)
            statConnAfter.close()

            try Task.checkCancellation()
            guard sessions[bound.sessionId] != nil else { throw ADBFileError.sessionInvalidated }
            // LIST v1 can omit identity that both LST2 calls supply. Compare those results directly.
            guard initialStat == verifiedStat else {
                throw ADBFileError.targetChanged("下载期间源文件已变化，请刷新目录后重新下载")
            }

            // Restore mtime via futimens before closing fd
            ADBMacFilePublisher.applyModificationTime(fd: fd, mtime: verifiedStat.mtime ?? item.remoteEntry.mtime)
            let closeResult = Darwin.close(fd)
            fd = -1
            guard closeResult == 0 else {
                throw ADBFileError.protocolError(stage: "RECV", detail: "关闭临时文件失败，未发布下载文件")
            }

            try ownership.verify(byteCount: bytesWritten)
            if let finalURL = try ADBMacFilePublisher.publishExclusive(
                partURL: createdPartURL,
                targetDirectory: localDirectory,
                preferredName: item.targetFileName,
                conflictResolution: item.conflictResolution,
                originalBaseName: item.originalBaseName
            ) {
                updateTaskTerminal(
                    taskId: taskId,
                    state: .completed,
                    displayName: finalURL.lastPathComponent,
                    bytesTransferred: bytesWritten,
                    detail: "已保存到 \(finalURL.lastPathComponent)" + cleanupPart(),
                    localOutputURL: finalURL
                )
            } else {
                updateTaskTerminal(taskId: taskId, state: .skipped, detail: "目标文件已存在，按策略跳过" + cleanupPart())
            }
        } catch {
            let cleanupWarning = cleanupPart()
            let disconnected = sessions[bound.sessionId] == nil
            let cancelled = Task.isCancelled && !disconnected
            let detail = disconnected ? "设备已断开连接" : (cancelled ? "已取消下载" : error.localizedDescription)
            updateTaskTerminal(taskId: taskId, state: cancelled ? .cancelled : .failed, detail: detail + cleanupWarning)
        }
    }

    private func executeDelete(
        taskId: UUID,
        bound: BoundSession,
        directoryComponents: [Data],
        items: [ADBDeleteTarget]
    ) async {
        do {
            try Task.checkCancellation()
            let parentPhysicalPath = try ADBPathUtils.buildRemotePath(
                physicalRoot: bound.physicalRoot,
                components: directoryComponents
            )
            try Task.checkCancellation()
            updateTaskProgressState(taskId: taskId, state: .committing, detail: "正在逐项删除 (\(items.count))…")

            var results: [ADBDeleteItemResult] = []
            var abortedDisconnect = false

            for target in items {
                if abortedDisconnect || Task.isCancelled {
                    results.append(
                        ADBDeleteItemResult(
                            fileName: target.remoteEntry.displayName,
                            rawNameBytes: target.remoteEntry.rawNameBytes,
                            status: .notExecuted,
                            message: "未执行"
                        )
                    )
                    continue
                }

                let entry = target.remoteEntry
                let itemComponents = directoryComponents + [entry.rawNameBytes]
                do {
                    let syncPathBytes = try ADBPathUtils.buildSyncPathBytes(
                        physicalRoot: bound.physicalRoot,
                        components: itemComponents
                    )
                    let statConn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
                    defer { statConn.close() }
                    try await statConn.connect()
                    try await statConn.openDeviceService(transportId: bound.sessionId.transportId, service: "sync:", stage: "sync")
                    _ = try await ADBTransferPlanner.verifyRemoteEntryIdentity(
                        connection: statConn,
                        syncClient: syncClient,
                        remotePathBytes: syncPathBytes,
                        expected: entry,
                        useV2: bound.capabilities.hasStatV2
                    )
                    try? await syncClient.sendQuit(connection: statConn)
                    statConn.close()
                } catch ADBFileError.targetChanged(let msg) {
                    results.append(
                        ADBDeleteItemResult(
                            fileName: entry.displayName,
                            rawNameBytes: entry.rawNameBytes,
                            status: .targetChanged,
                            message: msg
                        )
                    )
                    continue
                } catch {
                    abortedDisconnect = true
                    results.append(
                        ADBDeleteItemResult(
                            fileName: entry.displayName,
                            rawNameBytes: entry.rawNameBytes,
                            status: .notExecuted,
                            message: "未执行（连接异常: \(error.localizedDescription)）"
                        )
                    )
                    continue
                }

                // Identity matched — establish connection first (connect failures have not sent delete command).
                let delConn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
                defer { delConn.close() }
                do {
                    try await delConn.connect()
                } catch {
                    abortedDisconnect = true
                    results.append(
                        ADBDeleteItemResult(
                            fileName: entry.displayName,
                            rawNameBytes: entry.rawNameBytes,
                            status: .notExecuted,
                            message: "未执行（连接异常: \(error.localizedDescription)）"
                        )
                    )
                    continue
                }

                // Connected — execute single-file non-recursive rm --
                do {
                    let status = try await shellClient.deleteSingleFile(
                        connection: delConn,
                        transportId: bound.sessionId.transportId,
                        parentPhysicalPath: parentPhysicalPath,
                        targetName: entry.displayName
                    )
                    results.append(
                        ADBDeleteItemResult(
                            fileName: entry.displayName,
                            rawNameBytes: entry.rawNameBytes,
                            status: status,
                            message: deleteStatusMessage(status)
                        )
                    )
                } catch ADBFileError.operationUnconfirmed {
                    abortedDisconnect = true
                    results.append(
                        ADBDeleteItemResult(
                            fileName: entry.displayName,
                            rawNameBytes: entry.rawNameBytes,
                            status: .pendingConfirmation,
                            message: "待确认（删除指令已发出但连接中断，请重连刷新核对）"
                        )
                    )
                } catch {
                    abortedDisconnect = true
                    results.append(
                        ADBDeleteItemResult(
                            fileName: entry.displayName,
                            rawNameBytes: entry.rawNameBytes,
                            status: .pendingConfirmation,
                            message: "待确认（连接中断: \(error.localizedDescription)）"
                        )
                    )
                }
            }

            finishDelete(taskId: taskId, results: results)
        } catch is CancellationError {
            updateTaskTerminal(taskId: taskId, state: .cancelled, detail: "已取消删除")
        } catch {
            updateTaskTerminal(taskId: taskId, state: .failed, detail: error.localizedDescription)
        }
    }

    private func deleteStatusMessage(_ status: ADBDeleteItemStatus) -> String {
        switch status {
        case .deleted: return "已删除"
        case .notFound: return "已不存在"
        case .notRegularFile: return "非普通文件（链接或目录），已拒绝"
        case .pathChanged: return "目录已变化"
        case .permissionDenied: return "权限不足或删除失败"
        case .targetChanged: return "目标已变化"
        case .pendingConfirmation: return "待确认"
        case .notExecuted: return "未执行"
        }
    }

    private func listRemoteEntryNames(bound: BoundSession, components: [Data]) async throws -> [Data] {
        let pathBytes = try ADBPathUtils.buildSyncPathBytes(physicalRoot: bound.physicalRoot, components: components)
        let conn = ADBSocketConnection(endpoint: bound.sessionId.endpoint)
        defer { conn.close() }
        try await conn.connect()
        try await conn.openDeviceService(transportId: bound.sessionId.transportId, service: "sync:", stage: "sync")

        final class NamesBox: @unchecked Sendable {
            var names: [Data] = []
        }
        let box = NamesBox()
        try await syncClient.listDirectory(
            connection: conn,
            pathBytes: pathBytes,
            directoryComponents: components,
            useV2: bound.capabilities.hasLsV2
        ) { batch in
            box.names.append(contentsOf: batch.map(\.rawNameBytes))
        }
        try? await syncClient.sendQuit(connection: conn)
        return box.names
    }

    // MARK: - Progress Throttling & Rate Calculation

    private func recordProgress(taskId: UUID, bytesTransferred: UInt64) {
        guard var managed = tasks[taskId], managed.snapshot.state == .transferring else { return }
        let monotonicBytes = max(managed.snapshot.bytesTransferred, bytesTransferred)
        let now = Date()
        let windowElapsed = now.timeIntervalSince(managed.rateWindowStartTime)
        var rate = managed.smoothedBytesPerSec

        if windowElapsed >= 0.25 {
            let deltaBytes = monotonicBytes >= managed.rateWindowStartBytes
                ? Double(monotonicBytes - managed.rateWindowStartBytes)
                : 0
            let instantRate = deltaBytes / windowElapsed
            rate = managed.smoothedBytesPerSec == 0 ? instantRate : (0.4 * instantRate + 0.6 * managed.smoothedBytesPerSec)
            if windowElapsed >= 1.0 {
                managed.rateWindowStartTime = now
                managed.rateWindowStartBytes = monotonicBytes
            }
            managed.smoothedBytesPerSec = rate
        }

        managed.snapshot = updatingSnapshot(
            managed.snapshot,
            bytesTransferred: monotonicBytes,
            bytesPerSecond: rate
        )

        let sinceLastEmit = now.timeIntervalSince(managed.lastProgressEmitTime)
        if sinceLastEmit >= Self.progressThrottleInterval {
            managed.lastProgressEmitTime = now
            tasks[taskId] = managed
            emit(.taskUpdated(managed.snapshot))
        } else {
            tasks[taskId] = managed
        }
    }

    private func updateTaskProgressState(taskId: UUID, state: ADBFileTaskState, detail: String) {
        guard var managed = tasks[taskId], !managed.snapshot.state.isTerminal else { return }
        let now = Date()
        managed.rateWindowStartTime = now
        managed.rateWindowStartBytes = managed.snapshot.bytesTransferred
        managed.lastProgressEmitTime = now
        managed.snapshot = updatingSnapshot(managed.snapshot, state: state, detail: detail)
        tasks[taskId] = managed
        emit(.taskUpdated(managed.snapshot))
    }

    private func updateTaskTerminal(
        taskId: UUID,
        state: ADBFileTaskState,
        displayName: String? = nil,
        bytesTransferred: UInt64? = nil,
        detail: String,
        localOutputURL: URL? = nil,
        deleteResults: [ADBDeleteItemResult]? = nil
    ) {
        guard var managed = tasks[taskId] else { return }
        managed.snapshot = updatingSnapshot(
            managed.snapshot,
            state: state,
            displayName: displayName,
            bytesTransferred: bytesTransferred,
            bytesPerSecond: 0,
            detail: detail,
            localOutputURL: localOutputURL,
            deleteResults: deleteResults
        )
        tasks[taskId] = managed
        emit(.taskUpdated(managed.snapshot))
    }

    private func updatingSnapshot(
        _ old: ADBFileTaskSnapshot,
        state: ADBFileTaskState? = nil,
        displayName: String? = nil,
        bytesTransferred: UInt64? = nil,
        bytesPerSecond: Double? = nil,
        detail: String? = nil,
        localOutputURL: URL? = nil,
        ledgerEntryId: UUID? = nil,
        deleteResults: [ADBDeleteItemResult]? = nil
    ) -> ADBFileTaskSnapshot {
        ADBFileTaskSnapshot(
            id: old.id,
            sessionId: old.sessionId,
            kind: old.kind,
            displayName: displayName ?? old.displayName,
            totalBytes: old.totalBytes,
            isSizeReliable: old.isSizeReliable,
            bytesTransferred: bytesTransferred ?? old.bytesTransferred,
            bytesPerSecond: bytesPerSecond ?? old.bytesPerSecond,
            state: state ?? old.state,
            detail: detail ?? old.detail,
            directoryComponents: old.directoryComponents,
            localOutputURL: localOutputURL ?? old.localOutputURL,
            ledgerEntryId: ledgerEntryId ?? old.ledgerEntryId,
            deleteResults: deleteResults ?? old.deleteResults
        )
    }
}
