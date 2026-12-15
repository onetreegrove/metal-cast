import Foundation

/// Atomically persists unfinished staging upload records (`~/Library/Application Support/MetalCast/file-transfer-ledger.json`).
public actor ADBLedgerStore {
    public let fileURL: URL
    private var ledger: ADBLedgerFile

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

    public static func defaultLedgerURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("MetalCast", isDirectory: true)
            .appendingPathComponent("file-transfer-ledger.json", isDirectory: false)
    }

    public init(fileURL: URL = defaultLedgerURL()) {
        self.fileURL = fileURL
        var loaded = Self.loadFromDisk(url: fileURL)
        if Self.recoverUnfinished(&loaded) {
            // Keep the conservative state in memory even if writing back fails.
            do { try Self.write(loaded, to: fileURL) }
            catch { print("无法写回上传恢复记录: \(error.localizedDescription)") }
        }
        self.ledger = loaded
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

    public func updateState(id: UUID, state: ADBLedgerEntryState) throws {
        guard let idx = ledger.entries.firstIndex(where: { $0.id == id }) else { return }
        let previous = ledger.entries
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

    public func persist() throws {
        try Self.write(ledger, to: fileURL)
    }

    private static func write(_ ledger: ADBLedgerFile, to fileURL: URL) throws {
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(ledger)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func loadFromDisk(url: URL) -> ADBLedgerFile {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(ADBLedgerFile.self, from: data) else {
            return ADBLedgerFile(schemaVersion: 1, entries: [])
        }
        return decoded
    }
}
