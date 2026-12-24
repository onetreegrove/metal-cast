import Foundation

/// Atomically persists unfinished staging upload records (`~/Library/Application Support/MetalCast/file-transfer-ledger.json`).
public actor ADBLedgerStore {
    public let fileURL: URL
    private var ledger = ADBLedgerFile()
    private var persistedData: Data?
    private var blockedReason: String?
    public private(set) var recoveryNotice: String?
    public private(set) var canRetryWrite = false
    public var isWriteBlocked: Bool { blockedReason != nil }

    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()

    private static let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    private static let offlineLedgerURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("MetalCast-tests-\(UUID())").appendingPathComponent("file-transfer-ledger.json")

    public static func defaultLedgerURL() -> URL {
        if ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] == "1" { return offlineLedgerURL }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("MetalCast", isDirectory: true)
            .appendingPathComponent("file-transfer-ledger.json", isDirectory: false)
    }

    public init(fileURL: URL = defaultLedgerURL()) {
        self.fileURL = fileURL
        do {
            let primary = try Self.read(fileURL)
            let backupURL = fileURL.appendingPathExtension("bak")
            let decoded = try Self.decode(primary)
            persistedData = primary
            if let decoded { ledger = decoded }

            let backup = try Self.read(backupURL)
            guard primary != nil || backup != nil else { return }
            if decoded == nil {
                guard let recovered = try Self.decode(backup) else {
                    throw ADBFileError.operationUnconfirmed("上传账本损坏且没有可用备份，已保留原文件。")
                }
                if let primary { try Self.archive(primary, at: fileURL) }
                ledger = recovered
                recoveryNotice = "已从备份恢复上传账本。请在「清理账本」中核对未完成的任务。"
            } else if let backup, backup != primary, try Self.decode(backup) == nil {
                try Self.archive(backup, at: backupURL)
            }

            if Self.recoverUnfinished(&ledger) || decoded == nil {
                let data = try Self.encoder.encode(ledger)
                try Self.write(data, to: fileURL, replacing: primary)
                persistedData = data
            } else if let primary, backup != primary {
                // Seed the backup for an existing installation before its next upload.
                try primary.write(to: backupURL, options: .atomic)
            }
        } catch {
            let reason = "无法安全使用上传账本，已暂停上传和账本操作。\(error.localizedDescription) 请检查账本目录，修复后重新启动。"
            blockedReason = reason
            recoveryNotice = reason
        }
    }

    public func requireWritable() throws {
        if let blockedReason { throw ADBFileError.operationUnconfirmed(blockedReason) }
    }

    public func entries() -> [ADBLedgerEntry] {
        ledger.entries
    }

    public func entry(id: UUID) -> ADBLedgerEntry? {
        ledger.entries.first { $0.id == id }
    }

    public func upsert(_ entry: ADBLedgerEntry) throws {
        let previous = ledger.entries
        if let idx = ledger.entries.firstIndex(where: { $0.id == entry.id }) {
            ledger.entries[idx] = entry
        } else {
            ledger.entries.insert(entry, at: 0)
        }
        do {
            try persist()
        } catch {
            ledger.entries = previous
            throw error
        }
    }

    public func updateState(id: UUID, state: ADBLedgerEntryState, uploadIdentity: ADBUploadIdentity? = nil) throws {
        guard let idx = ledger.entries.firstIndex(where: { $0.id == id }) else { return }
        let previous = ledger.entries
        if let uploadIdentity { ledger.entries[idx].uploadIdentity = uploadIdentity }
        ledger.entries[idx].state = state
        ledger.entries[idx].updatedAt = Date()
        do {
            try persist()
        } catch {
            ledger.entries = previous
            throw error
        }
    }

    public func updateFinalTargetName(id: UUID, finalTargetName: String) throws {
        guard let idx = ledger.entries.firstIndex(where: { $0.id == id }) else { return }
        let previous = ledger.entries
        ledger.entries[idx].finalTargetName = finalTargetName
        ledger.entries[idx].updatedAt = Date()
        do {
            try persist()
        } catch {
            ledger.entries = previous
            throw error
        }
    }

    public func remove(id: UUID) throws {
        let previous = ledger.entries
        let before = ledger.entries.count
        ledger.entries.removeAll { $0.id == id }
        if ledger.entries.count != before {
            do {
                try persist()
            } catch {
                ledger.entries = previous
                throw error
            }
        }
    }

    public func markUnfinishedForTermination() throws {
        let previous = ledger.entries
        guard Self.recoverUnfinished(&ledger) else { return }
        do { try persist() }
        catch {
            ledger.entries = previous
            throw error
        }
    }

    private static func recoverUnfinished(_ ledger: inout ADBLedgerFile) -> Bool {
        var changed = false
        let now = Date()
        for idx in ledger.entries.indices {
            switch ledger.entries[idx].state {
            case .committing:
                ledger.entries[idx].state = .pendingConfirmation
                ledger.entries[idx].updatedAt = now
                changed = true
            case .planned, .created:
                ledger.entries[idx].state = .cleanupPending
                ledger.entries[idx].updatedAt = now
                changed = true
            case .pendingConfirmation, .cleanupPending:
                break
            }
        }
        return changed
    }

    /// Retry only a runtime write failure. Never replace a ledger changed by
    /// another process, or unlock an unreadable/unknown schema from startup.
    func retryWrite() throws {
        guard canRetryWrite else { return try requireWritable() }
        let backup = try Self.read(fileURL.appendingPathExtension("bak"))
        guard backup == nil || backup == persistedData else {
            throw ADBFileError.operationUnconfirmed("备份内容已变化，已保留文件。请退出应用后核对账本。")
        }
        var recovered = ledger
        _ = Self.recoverUnfinished(&recovered)
        let data = try Self.encoder.encode(recovered)
        try Self.write(data, to: fileURL, replacing: persistedData)
        ledger = recovered
        persistedData = data
        blockedReason = nil
        canRetryWrite = false
        recoveryNotice = ledger.entries.isEmpty ? nil : "账本已恢复写入。请在「清理账本」核对未完成的上传。"
    }

    public func persist() throws {
        try requireWritable()
        do {
            let data = try Self.encoder.encode(ledger)
            try Self.write(data, to: fileURL, replacing: persistedData)
            persistedData = data
        } catch {
            canRetryWrite = true
            let reason = "本机上传账本写入失败，已暂停上传和账本操作。请检查磁盘空间和权限，修复后重试写入并核对记录。\(error.localizedDescription)"
            blockedReason = reason
            recoveryNotice = reason
            throw ADBFileError.operationUnconfirmed(reason)
        }
    }

    private static func write(_ data: Data, to url: URL, replacing previous: Data?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A running instance must not overwrite a damaged or externally replaced ledger.
        guard try read(url) == previous else {
            throw ADBFileError.operationUnconfirmed("上传账本已在外部更改，请重启后核对恢复记录")
        }
        let backupURL = url.appendingPathExtension("bak")
        let previousBackup = try read(backupURL)
        // Stage the same snapshot in the backup first. The primary remains authoritative
        // until its atomic replacement succeeds, so callers never send an unrecorded command.
        try data.write(to: backupURL, options: .atomic)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            // During recovery the old primary may be corrupt. Restore only the actual backup.
            if let previousBackup { try? previousBackup.write(to: backupURL, options: .atomic) }
            else { try? FileManager.default.removeItem(at: backupURL) }
            throw error
        }
    }

    private static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private struct Header: Decodable { let schemaVersion: Int }

    private static func decode(_ data: Data?) throws -> ADBLedgerFile? {
        guard let data else { return nil }
        // Never replace a newer schema with an older application's backup.
        if let header = try? decoder.decode(Header.self, from: data), header.schemaVersion != 1 {
            throw ADBFileError.operationUnconfirmed("不支持的上传账本版本 \(header.schemaVersion)，请使用匹配的应用版本。")
        }
        guard let ledger = try? decoder.decode(ADBLedgerFile.self, from: data),
              Set(ledger.entries.map(\.id)).count == ledger.entries.count else { return nil }
        return ledger
    }

    private static func archive(_ bytes: Data, at url: URL) throws {
        try bytes.write(to: url.appendingPathExtension("corrupt-\(UUID())"), options: .withoutOverwriting)
    }
}
