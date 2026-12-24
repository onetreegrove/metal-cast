import Foundation
import Testing
@testable import MetalCastCore

@Suite("Upload ledger recovery")
struct ADBLedgerRecoveryTests {
    private func isolated(_ run: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await run(directory.appendingPathComponent("ledger.json"))
    }

    private func entry(_ state: ADBLedgerEntryState = .pendingConfirmation) throws -> ADBLedgerEntry {
        ADBLedgerEntry(taskId: UUID(), endpoint: try ADBServerEndpoint(port: 1), serial: "test", transportId: "1",
            serverGeneration: 1, targetParentPhysicalPath: "/sdcard/Download",
            tempDirName: ".metalcast-tmp-\(UUID())", finalTargetName: "demo.bin", state: state)
    }

    @Test("A truncated ledger keeps the last confirmed state and survives another write and restart")
    func truncatedLedger() async throws {
        try await isolated { url in
            let old = try entry()
            try await ADBLedgerStore(fileURL: url).upsert(old)
            let broken = Data(try Data(contentsOf: url).dropLast(3))
            try broken.write(to: url)
            let restored = ADBLedgerStore(fileURL: url)
            #expect(await restored.entry(id: old.id)?.state == .pendingConfirmation)
            let new = try entry(.cleanupPending)
            try await restored.upsert(new)
            let reopened = ADBLedgerStore(fileURL: url)
            #expect(await reopened.entry(id: old.id)?.state == .pendingConfirmation)
            #expect(await reopened.entry(id: new.id)?.state == .cleanupPending)
        }
    }

    @Test("A damaged ledger without a valid backup is never overwritten by an empty ledger")
    func unrepairableLedger() async throws {
        try await isolated { url in
            let raw = Data("{\"entries\":[".utf8)
            try raw.write(to: url)
            let store = ADBLedgerStore(fileURL: url)
            await #expect(throws: (any Error).self) { try await store.upsert(entry()) }
            await #expect(throws: (any Error).self) { try await store.persist() }
            #expect(try Data(contentsOf: url) == raw)
            #expect(await store.entries().isEmpty)
        }
    }

    @Test("Backup restores the current target name and state without resurrecting removed entries")
    func latestBackupAndRecovery() async throws {
        try await isolated { url in
            let backup = url.appendingPathExtension("bak")
            let store = ADBLedgerStore(fileURL: url)
            let committing = try entry(.created)
            let partial = try entry(.planned)
            let removed = try entry()
            for item in [committing, partial, removed] { try await store.upsert(item) }
            try await store.updateFinalTargetName(id: committing.id, finalTargetName: "demo (2).bin")
            try await store.updateState(id: committing.id, state: .committing)
            try await store.remove(id: removed.id)
            #expect(try Data(contentsOf: url) == Data(contentsOf: backup))
            let bad = Data("truncated".utf8)
            try bad.write(to: url)
            let recovered = ADBLedgerStore(fileURL: url)
            #expect(await !recovered.isWriteBlocked)
            #expect(await recovered.recoveryNotice != nil)
            #expect(await recovered.entry(id: committing.id)?.state == .pendingConfirmation)
            #expect(await recovered.entry(id: committing.id)?.finalTargetName == "demo (2).bin")
            #expect(await recovered.entry(id: partial.id)?.state == .cleanupPending)
            #expect(await recovered.entry(id: removed.id) == nil)
            let archives = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(),
                includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("ledger.json.corrupt-") }
            let archive = try #require(archives.first)
            #expect(try Data(contentsOf: archive) == bad)
            #expect(try Data(contentsOf: url) == Data(contentsOf: backup))
            try await recovered.remove(id: committing.id)
            try await recovered.remove(id: partial.id)
            try FileManager.default.removeItem(at: url)
            let reopened = ADBLedgerStore(fileURL: url)
            #expect(await reopened.entries().isEmpty)
            #expect(await !reopened.isWriteBlocked)
        }
    }

    @Test("A pre-backup ledger is protected on first launch, including when its primary later disappears")
    func legacyBackup() async throws {
        try await isolated { url in
            let old = try entry()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(ADBLedgerFile(entries: [old]))
            try data.write(to: url)
            let store = ADBLedgerStore(fileURL: url)
            #expect(await store.recoveryNotice == nil)
            #expect(try Data(contentsOf: url.appendingPathExtension("bak")) == data)
            try FileManager.default.removeItem(at: url)
            let recovered = ADBLedgerStore(fileURL: url)
            #expect(await recovered.entry(id: old.id)?.state == .pendingConfirmation)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("Both copies damaged or newer schema blocks writes and preserves all bytes")
    func unusableCopies() async throws {
        try await isolated { url in
            let backup = url.appendingPathExtension("bak")
            let item = try entry()
            try await ADBLedgerStore(fileURL: url).upsert(item)
            let good = try Data(contentsOf: backup)
            let newer = Data(#"{"schemaVersion":2,"entries":[]}"#.utf8)
            let broken = Data("invalid".utf8)
            for (primary, second) in [(newer, good), (broken, broken)] {
                try primary.write(to: url)
                try second.write(to: backup)
                let store = ADBLedgerStore(fileURL: url)
                #expect(await store.isWriteBlocked)
                #expect(await store.recoveryNotice != nil)
                await #expect(throws: ADBFileError.self) { try await store.upsert(item) }
                #expect(try Data(contentsOf: url) == primary)
                #expect(try Data(contentsOf: backup) == second)
            }
        }
    }

    @Test("An I/O error is not an empty ledger and an external modification is not overwritten")
    func unreadableAndReplaced() async throws {
        try await isolated { url in
            let backup = url.appendingPathExtension("bak")
            let store = ADBLedgerStore(fileURL: url)
            let item = try entry()
            try await store.upsert(item)
            let saved = try Data(contentsOf: backup)
            let changed = Data("changed externally".utf8)
            try changed.write(to: url)
            await #expect(throws: ADBFileError.self) { try await store.remove(id: item.id) }
            #expect(await store.entry(id: item.id) != nil)
            #expect(try Data(contentsOf: url) == changed)
            #expect(try Data(contentsOf: backup) == saved)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let blocked = ADBLedgerStore(fileURL: url)
            #expect(await blocked.isWriteBlocked)
            await #expect(throws: ADBFileError.self) { try await blocked.upsert(item) }
            #expect(try Data(contentsOf: backup) == saved)
            #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
        }
    }

    @Test("An unavailable backup rolls back memory and leaves the primary intact")
    func failedBackup() async throws {
        try await isolated { url in
            let backup = url.appendingPathExtension("bak")
            let store = ADBLedgerStore(fileURL: url)
            let item = try entry()
            try await store.upsert(item)
            let saved = try Data(contentsOf: url)
            try FileManager.default.removeItem(at: backup)
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
            await #expect(throws: (any Error).self) { try await store.updateState(id: item.id, state: .cleanupPending) }
            #expect(await store.entry(id: item.id)?.state == .pendingConfirmation)
            #expect(try Data(contentsOf: url) == saved)
        }
    }

    @Test("Blocked ledger refuses uploads and folder renames before sending ADB commands")
    func blockedService() async throws {
        try await isolated { url in
            try Data("bad".utf8).write(to: url)
            let server = try await MockADBTCPServer { conn in
                Issue.record("Blocked operation contacted ADB")
                conn.close()
            }
            defer { server.stop() }
            let endpoint = try ADBServerEndpoint(port: server.port)
            let id = ADBFileSessionID(endpoint: endpoint, serverGeneration: 1, transportId: "1", serial: "test")
            let service = ADBFileService(endpoint: endpoint, ledgerURL: url)
            await service.registerSessionForTesting(sessionId: id, physicalRoot: "/sdcard",
                capabilities: .init(features: ["shell_v2"], commitMode: .mvNoClobberNoTarget))
            let plan = ADBUploadPlanItem(localURL: url, targetFileName: "demo.bin", fileSize: 3)
            await #expect(throws: ADBFileError.self) {
                _ = try await service.enqueueUpload(sessionId: id, targetComponents: [], items: [plan])
            }
            let folder = ADBRemoteEntry(rawNameBytes: Data("test".utf8), displayName: "test", isLosslessUTF8: true,
                kind: .directory, size: nil, isSizeReliable: false, mtime: nil)
            await #expect(throws: ADBFileError.self) {
                try await service.changeName(sessionId: id, directory: [], source: folder, name: "new")
            }
            #expect(await !service.hasActiveWork())
        }
    }

    @Test("A healthy primary repairs a broken backup, while an unsupported backup remains untouched")
    func backupDamage() async throws {
        try await isolated { url in
            let backup = url.appendingPathExtension("bak")
            let old = try entry()
            try await ADBLedgerStore(fileURL: url).upsert(old)
            let good = try Data(contentsOf: url)
            let broken = Data("incomplete".utf8)
            try broken.write(to: backup)
            let repaired = ADBLedgerStore(fileURL: url)
            #expect(await !repaired.isWriteBlocked)
            #expect(try Data(contentsOf: backup) == good)
            let newer = Data(#"{"schemaVersion":3,"entries":[]}"#.utf8)
            try newer.write(to: backup)
            let blocked = ADBLedgerStore(fileURL: url)
            #expect(await blocked.isWriteBlocked)
            #expect(await blocked.entry(id: old.id)?.state == .pendingConfirmation)
            #expect(try Data(contentsOf: backup) == newer)
            #expect(try Data(contentsOf: url) == good)
        }
    }
}
