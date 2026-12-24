import Foundation
import Testing
@testable import MetalCastCore

extension ADBFileService {
    /// Snapshot polling also works when the task finishes before the waiter subscribes.
    func waitForFileTask(_ id: UUID, timeout: Duration = .seconds(5)) async throws -> ADBFileTaskSnapshot {
        let deadline = ContinuousClock.now + timeout
        do {
            while let snapshot = taskSnapshot(id: id) {
                if snapshot.state.isTerminal {
                    return snapshot
                }
                guard ContinuousClock.now < deadline else {
                    throw ADBFileError.protocolError(stage: "test", detail: "\(snapshot.kind) \(snapshot.displayName) 等待超时，状态 \(snapshot.state)")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw ADBFileError.protocolError(stage: "test", detail: "找不到任务 \(id)")
        } catch {
            await cancelTransfer(taskId: id)
            throw error
        }
    }
}

@Suite("ADBTransferIntegrity", .serialized)
struct ADBTransferIntegrityTests {
    private actor Requests {
        var counts: [String: Int] = [:]
        func record(_ key: String) -> Int {
            counts[key, default: 0] += 1
            return counts[key]!
        }
    }

    private typealias Connection = MockADBTCPServer.MockConnection

    private func withService(
        beforeCommit: @escaping @Sendable (URL) throws -> Void = { _ in },
        respond: @escaping @Sendable (Connection, String, Int) async throws -> Void,
        check: (ADBFileService, ADBFileSessionID, URL, Requests) async throws -> Void
    ) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let requests = Requests()
        let server = try await MockADBTCPServer { conn in
            Task {
                defer { conn.close() }
                guard try await conn.readHostRequest() == "host:transport-id:7" else { return }
                try await conn.send(Data("OKAY".utf8))
                let command = try await conn.readHostRequest()
                try await conn.send(Data("OKAY".utf8))
                let key: String
                if command == "sync:" {
                    let header = try await conn.readExact(8)
                    key = String(decoding: header.prefix(4), as: UTF8.self)
                    _ = try await conn.readExact(Int(header.readUInt32LE(at: 4)))
                    if key == "SEND" {
                        while true {
                            let frame = try await conn.readExact(8)
                            if frame.starts(with: "DONE".utf8) { break }
                            guard frame.starts(with: "DATA".utf8) else { return }
                            _ = try await conn.readExact(Int(frame.readUInt32LE(at: 4)))
                        }
                    }
                } else if command.contains(".metalcast-probe-") {
                    key = "probe"
                } else if command.contains("mv -nT") {
                    key = "commit"
                } else if command.contains("mkdir --") {
                    key = "mkdir"
                } else if command.contains("rmdir --") {
                    key = "cleanup"
                } else {
                    Issue.record("Unexpected service \(command)")
                    return
                }
                if key == "commit" { try beforeCommit(dir) }
                try await respond(conn, key, requests.record(key))
            }
        }
        defer { server.stop() }
        let endpoint = try ADBServerEndpoint(port: server.port)
        let service = ADBFileService(endpoint: endpoint, ledgerURL: dir.appendingPathComponent("ledger.json"),
                                     transferIdleTimeout: 0.5)
        let id = ADBFileSessionID(endpoint: endpoint, serverGeneration: 1, transportId: "7", serial: "test")
        await service.registerSessionForTesting(sessionId: id, physicalRoot: "/sdcard",
            capabilities: .init(hasShellV2: true, hasStatV2: true, hasLsV2: true, commitMode: .mvNoClobberNoTarget))
        try await check(service, id, dir, requests)
    }

    private static func exitFrame(_ code: UInt8) -> Data { Data([3, 1, 0, 0, 0, code]) }

    private static func packet(_ tag: String, _ bytes: [UInt8] = []) -> Data {
        var data = Data(tag.utf8)
        data.appendUInt32LE(UInt32(bytes.count))
        data.append(contentsOf: bytes)
        return data
    }

    private func upload(_ dir: URL, resolution: ADBTransferConflictResolution = .keepBoth) throws -> ADBUploadPlanItem {
        let url = dir.appendingPathComponent("file.bin")
        try Data([1, 2, 3]).write(to: url)
        return ADBUploadPlanItem(localURL: url, targetFileName: "file.bin", conflictResolution: resolution, fileSize: 3)
    }

    private func download(_ resolution: ADBTransferConflictResolution = .keepBoth) -> ADBDownloadPlanItem {
        // A LIST v1 row has no inode. The two LST2 checks must still agree.
        let entry = ADBRemoteEntry(rawNameBytes: Data("file.bin".utf8), displayName: "file.bin",
            isLosslessUTF8: true, kind: .regular, size: nil, isSizeReliable: false, mtime: nil)
        return ADBDownloadPlanItem(remoteEntry: entry, targetFileName: entry.displayName, conflictResolution: resolution)
    }

    @Test("Exclusive mkdir failure must never delete someone else's staging directory")
    func rejectedMkdir() async throws {
        try await withService { conn, key, _ in
            try await conn.send(Self.exitFrame(key == "mkdir" ? 25 : 0))
        } check: { service, id, dir, requests in
            let ids = try await service.enqueueUpload(sessionId: id, targetComponents: [], items: [upload(dir)])
            let result = try await service.waitForFileTask(ids[0])
            #expect(result.state == .failed)
            #expect(await requests.counts == ["probe": 1, "mkdir": 1])
            #expect(await service.ledgerEntries().isEmpty)
        }
    }

    @Test("A replacement with identical size between LST2 checks must not be published")
    func changedWhileDownloading() async throws {
        try await withService { conn, key, attempt in
            switch key {
            case "LST2": try await conn.send(ADBFileServiceIntegrationTests.makeStatV2(size: 3, ino: UInt64(attempt)))
            case "RECV": try await conn.send(Self.packet("DATA", [1, 2, 3]) + Self.packet("DONE"))
            default: Issue.record("Unexpected \(key)")
            }
        } check: { service, id, dir, _ in
            let ids = try await service.enqueueDownload(sessionId: id, sourceComponents: [], items: [download()], localDirectory: dir)
            let result = try await service.waitForFileTask(ids[0])
            #expect(result.state == .failed)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }

    @Test("Missing SEND ack times out, cleanup is retryable, and the next queued upload can finish")
    func stalledSend() async throws {
        try await withService { conn, key, attempt in
            switch key {
            case "SEND" where attempt == 1: try await Task.sleep(for: .seconds(2))
            case "SEND": try await conn.send(Self.packet("OKAY"))
            case "cleanup" where attempt == 1: try await conn.send(Self.exitFrame(27))
            default: try await conn.send(Self.exitFrame(0))
            }
        } check: { service, id, dir, requests in
            let item = try upload(dir)
            let ids = try await service.enqueueUpload(sessionId: id, targetComponents: [], items: [item, item])
            let failed = try await service.waitForFileTask(ids[0])
            #expect(failed.state == .failed && failed.detail.contains("超时") && failed.detail.contains("待清理"))
            let next = try await service.waitForFileTask(ids[1])
            #expect(next.state == .completed)
            #expect(await service.activeTransferSlotCount() == 0)
            let pending = try #require(await service.ledgerEntries().first)
            #expect(pending.state == .cleanupPending && pending.taskId == ids[0])
            try await service.retryLedgerCleanup(entryId: pending.id)
            #expect(await service.ledgerEntries().isEmpty)
            #expect(await requests.counts["cleanup"] == 2)
            #expect(await requests.counts["commit"] == 1)
        }
    }

    @Test("Commit timeout must not move again or delete the uncertain payload")
    func stalledCommit() async throws {
        try await withService { conn, key, _ in
            switch key {
            case "SEND": try await conn.send(Self.packet("OKAY"))
            case "commit": try await Task.sleep(for: .seconds(2))
            default: try await conn.send(Self.exitFrame(0))
            }
        } check: { service, id, dir, requests in
            let ids = try await service.enqueueUpload(sessionId: id, targetComponents: [], items: [upload(dir)])
            let result = try await service.waitForFileTask(ids[0])
            #expect(result.state == .pendingConfirmation)
            let entry = try #require(await service.ledgerEntries().first)
            #expect(entry.state == .pendingConfirmation)
            await #expect(throws: ADBFileError.self) { try await service.retryLedgerCleanup(entryId: entry.id) }
            #expect(await requests.counts["cleanup"] == nil)
            #expect(await requests.counts["commit"] == 1)
        }
    }

    @Test("A remote commit survives failure to persist its local acknowledgement")
    func failedLocalAcknowledgement() async throws {
        try await withService(beforeCommit: { dir in
            let backup = dir.appendingPathComponent("ledger.json.bak")
            try FileManager.default.removeItem(at: backup)
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        }) { conn, key, _ in
            try await conn.send(key == "SEND" ? Self.packet("OKAY") : Self.exitFrame(0))
        } check: { service, id, dir, requests in
            let ids = try await service.enqueueUpload(sessionId: id, targetComponents: [], items: [upload(dir)])
            let result = try await service.waitForFileTask(ids[0])
            #expect(result.state == .pendingConfirmation)
            #expect(result.detail.contains("本机记录未保存"))
            #expect(await service.ledgerStore.isWriteBlocked)
            #expect(await requests.counts["cleanup"] == nil)
            #expect(await requests.counts["commit"] == 1)
            try FileManager.default.removeItem(at: dir.appendingPathComponent("ledger.json.bak"))
            let reopened = ADBLedgerStore(fileURL: dir.appendingPathComponent("ledger.json"))
            let entry = try #require(await reopened.entries().first)
            #expect(entry.state == .pendingConfirmation && entry.uploadIdentity?.byteCount == 3)
        }
    }

    @Test("A late upload collision with skip cleans only the staging file")
    func skipUploadConflict() async throws {
        try await withService { conn, key, _ in
            if key == "SEND" { try await conn.send(Self.packet("OKAY")) }
            else { try await conn.send(Self.exitFrame(key == "commit" ? 22 : 0)) }
        } check: { service, id, dir, requests in
            let ids = try await service.enqueueUpload(sessionId: id, targetComponents: [], items: [upload(dir, resolution: .skip)])
            let result = try await service.waitForFileTask(ids[0])
            #expect(result.state == .skipped)
            #expect(await service.ledgerEntries().isEmpty)
            #expect(await requests.counts == ["probe": 1, "mkdir": 1, "SEND": 1, "commit": 1, "cleanup": 1])
        }
    }

    enum Interruption: CaseIterable, Sendable {
        case disconnect, stall, cancel, short, emptyChunk, invalidDone
    }

    @Test("Interrupted RECV preserves existing bytes and unrelated .part files", arguments: Interruption.allCases)
    func interruptedDownload(_ reason: Interruption) async throws {
        try await withService { conn, key, _ in
            switch key {
            case "LST2": try await conn.send(ADBFileServiceIntegrationTests.makeStatV2(size: 3))
            case "RECV":
                try await conn.send(Self.packet("DATA", [1]))
                switch reason {
                case .disconnect: try await conn.send(Self.packet("DATA", [2, 3]).dropLast())
                case .stall, .cancel: try await Task.sleep(for: .seconds(2))
                case .short: try await conn.send(Self.packet("DONE"))
                case .emptyChunk: try await conn.send(Self.packet("DATA") + Self.packet("DATA", [2, 3]) + Self.packet("DONE"))
                case .invalidDone: try await conn.send(Self.packet("DATA", [2, 3]) + Self.packet("DONE", [1]))
                }
            default: Issue.record("Unexpected \(key)")
            }
        } check: { service, id, dir, requests in
            let original = dir.appendingPathComponent("file.bin")
            let other = dir.appendingPathComponent(".MetalCast-other.part")
            try Data([9]).write(to: original)
            try Data([8]).write(to: other)
            let ids = try await service.enqueueDownload(sessionId: id, sourceComponents: [], items: [download()], localDirectory: dir)
            if reason == .cancel {
                let deadline = ContinuousClock.now + .seconds(2)
                while await requests.counts["RECV"] == nil && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                try #require(await requests.counts["RECV"] == 1)
                do {
                    _ = try await service.waitForFileTask(ids[0], timeout: .milliseconds(50))
                    Issue.record("Expected test deadline")
                } catch ADBFileError.protocolError(let stage, _) {
                    #expect(stage == "test")
                }
            }
            let result = try await service.waitForFileTask(ids[0])
            #expect(result.state == (reason == .cancel ? .cancelled : .failed))
            if reason == .stall { #expect(result.detail.contains("超时")) }
            #expect(await service.activeTransferSlotCount() == 0)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == [other.lastPathComponent, "file.bin"])
            #expect(try Data(contentsOf: original) == Data([9]))
            #expect(try Data(contentsOf: other) == Data([8]))
        }
    }

    @Test("Slow but progressing downloads can exceed one idle interval, keep both and skip never overwrite")
    func downloadConflicts() async throws {
        try await withService { conn, key, attempt in
            switch key {
            case "LST2": try await conn.send(ADBFileServiceIntegrationTests.makeStatV2(size: 3))
            case "RECV":
                for byte: UInt8 in [1, 2, 3] {
                    if attempt == 1 { try await Task.sleep(for: .milliseconds(200)) }
                    try await conn.send(Self.packet("DATA", [byte]))
                }
                try await conn.send(Self.packet("DONE"))
            default: Issue.record("Unexpected \(key)")
            }
        } check: { service, id, dir, _ in
            let original = dir.appendingPathComponent("file.bin")
            try Data([9]).write(to: original)
            let ids = try await service.enqueueDownload(sessionId: id, sourceComponents: [],
                items: [download(), download(.skip)], localDirectory: dir)
            let kept = try await service.waitForFileTask(ids[0])
            let skipped = try await service.waitForFileTask(ids[1])
            #expect(kept.state == .completed && kept.displayName == "file (2).bin")
            #expect(skipped.state == .skipped && skipped.localOutputURL == nil)
            #expect(try Data(contentsOf: original) == Data([9]))
            #expect(try Data(contentsOf: dir.appendingPathComponent("file (2).bin")) == Data([1, 2, 3]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
        }
    }

    @Test("Recovery ignores active downloads, untracked files, and replacements at a recorded path")
    func abandonedDownloadRecovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = dir.appendingPathComponent("ledger.json")
        let (part, fd) = try ADBMacFilePublisher.createExclusivePartFile(in: dir)
        let (other, otherFD) = try ADBMacFilePublisher.createExclusivePartFile(in: dir)
        defer { close(fd); close(otherFD) }
        let control = dir.appendingPathComponent(".MetalCast-\(UUID()).part")
        try Data([7]).write(to: control)
        do {
            let active = try ADBDownloadReceipt(part: part, fd: fd, ledgerURL: ledger)
            let replaced = try ADBDownloadReceipt(part: other, fd: otherFD, ledgerURL: ledger)
            ADBDownloadReceipt.recover(ledgerURL: ledger)
            try active.verify(byteCount: 0)
            try replaced.verify(byteCount: 0)
            #expect(throws: ADBFileError.self) { try active.verify(byteCount: 1) }
            try FileManager.default.removeItem(at: other)
            try FileManager.default.createSymbolicLink(at: other, withDestinationURL: control)
            #expect(throws: ADBFileError.self) { try replaced.verify(byteCount: 0) }
            // Releasing both receipt locks without calling cleanup simulates process exit.
        }
        ADBDownloadReceipt.recover(ledgerURL: ledger)
        ADBDownloadReceipt.recover(ledgerURL: ledger)
        #expect(!FileManager.default.fileExists(atPath: part.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: other.path) == control.path)
        #expect(try Data(contentsOf: control) == Data([7]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
    }

    @Test("Retrying remote cleanup refuses ambiguous transports and changed roots")
    func ambiguousRecovery() async throws {
        try await withService { conn, _, _ in
            try await conn.send(Self.exitFrame(0))
        } check: { service, id, _, requests in
            func record(_ parent: String) async throws -> UUID {
                let entry = ADBLedgerEntry(taskId: UUID(), endpoint: id.endpoint, serial: id.serial, transportId: "1",
                    serverGeneration: 0, targetParentPhysicalPath: parent, tempDirName: ".metalcast-tmp-\(UUID())",
                    finalTargetName: "result", state: .cleanupPending)
                try await service.ledgerStore.upsert(entry)
                return entry.id
            }
            let changed = try await record("/sdcard-old/Download")
            await #expect(throws: ADBFileError.self) { try await service.retryLedgerCleanup(entryId: changed) }
            let uncertain = try await record("/sdcard/Download")
            let other = ADBFileSessionID(endpoint: id.endpoint, serverGeneration: 1, transportId: "8", serial: id.serial)
            await service.registerSessionForTesting(sessionId: other, physicalRoot: "/sdcard",
                capabilities: .init(features: ["shell_v2"], commitMode: .mvNoClobberNoTarget))
            await #expect(throws: ADBFileError.self) { try await service.retryLedgerCleanup(entryId: uncertain) }
            #expect(await requests.counts.isEmpty)
            #expect(await service.ledgerEntries().count == 2)
        }
    }
}
