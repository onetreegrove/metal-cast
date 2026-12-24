import Foundation
import CryptoKit
import Testing
@testable import MetalCastCore

private struct FileSmokeTarget {
    let transport: String
    let serial: String

    init(_ env: [String: String]) throws {
        guard env["METALCAST_OFFLINE_TESTS"] != "1", env["METALCAST_REAL_DEVICE_TEST"] == "1",
              let transport = env["METALCAST_FILE_TRANSPORT"], let number = UInt64(transport),
              number > 0, String(number) == transport,
              let serial = env["METALCAST_FILE_SERIAL"], !serial.isEmpty,
              !serial.contains(where: \.isWhitespace) else {
            throw ADBFileError.unsupportedDevice("请显式设置 METALCAST_FILE_TRANSPORT 和 METALCAST_FILE_SERIAL")
        }
        self.transport = transport
        self.serial = serial
    }

    func select(using tracker: ADBDeviceTracker) async throws -> ADBDevice {
        let initial = try await tracker.waitForInitialSnapshot()
        return try select(initial.devices)
    }

    func select(_ devices: [ADBDevice]) throws -> ADBDevice {
        let matches = devices.filter { $0.transportId == transport }
        guard matches.count == 1, let device = matches.first, device.serial == serial, device.state == .device else {
            throw ADBFileError.unsupportedDevice("指定设备不在线、未授权或标识不匹配，已停止文件测试")
        }
        return device
    }
}

@Suite("ADBRealDeviceSmoke")
struct ADBRealDeviceSmokeTests {
    @Test("File smoke requires explicit matching serial and transport, independent of device order")
    func explicitDeviceOnly() throws {
        let env = ["METALCAST_REAL_DEVICE_TEST": "1", "METALCAST_FILE_TRANSPORT": "7", "METALCAST_FILE_SERIAL": "target"]
        for key in env.keys {
            var missing = env
            missing[key] = nil
            #expect(throws: ADBFileError.self) { try FileSmokeTarget(missing) }
        }
        for invalid in ["", "0", "-1", "7,8", " 7", "07"] {
            var bad = env
            bad["METALCAST_FILE_TRANSPORT"] = invalid
            #expect(throws: ADBFileError.self) { try FileSmokeTarget(bad) }
        }
        var offline = env
        offline["METALCAST_OFFLINE_TESTS"] = "1"
        #expect(throws: ADBFileError.self) { try FileSmokeTarget(offline) }
        let target = try FileSmokeTarget(env)
        let wanted = ADBDevice(serial: "target", state: .device, transportId: "7")
        let other = ADBDevice(serial: "other", state: .device, transportId: "8")
        let reused = ADBDevice(serial: "other", state: .device, transportId: "7")
        #expect(try target.select([other, wanted]) == wanted)
        #expect(try target.select([wanted, other]) == wanted)
        for devices in [[], [other], [reused], [wanted, reused],
                        [other, ADBDevice(serial: "target", state: .device, transportId: "8")],
                        [other, ADBDevice(serial: "target", state: .offline, transportId: "7")],
                        [other, ADBDevice(serial: "target", state: .unauthorized, transportId: "7")]] {
            #expect(throws: ADBFileError.self) { try target.select(devices) }
        }
    }

    @Test("Wait for the first live device snapshot before selecting the file smoke target")
    func delayedDeviceList() async throws {
        let server = try await MockADBTCPServer { conn in
            Task {
                defer { conn.close() }
                guard try await conn.readHostRequest() == "host:track-devices-l" else {
                    Issue.record("One-shot refresh raced the initial device list")
                    return
                }
                try await conn.send(Data("OKAY".utf8))
                try await Task.sleep(for: .milliseconds(80))
                try await conn.send(MockADBTCPServer.MockConnection.hostFrame(
                    "other device transport_id:8\ntarget device transport_id:7\n"))
                _ = try? await conn.readExact(1)
            }
        }
        defer { server.stop() }
        let tracker = ADBDeviceTracker(endpoint: try ADBServerEndpoint(port: server.port))
        let target = try FileSmokeTarget(["METALCAST_REAL_DEVICE_TEST": "1",
            "METALCAST_FILE_TRANSPORT": "7", "METALCAST_FILE_SERIAL": "target"])
        let device = try await target.select(using: tracker)
        await tracker.stop()
        #expect(device.serial == "target" && device.transportId == "7")
    }

    @Test(
        "Real Android device end-to-end browse, restricted block, actual collisions, byte comparison and cleanup",
        .enabled(if: ProcessInfo.processInfo.environment["METALCAST_REAL_DEVICE_TEST"] == "1" &&
                    ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1")
    )
    func endToEndRealDeviceSmoke() async throws {
        let target = try FileSmokeTarget(ProcessInfo.processInfo.environment)
        let endpoint = try ADBServerEndpoint.resolve()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("metalcast-realdev-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var keepDiagnostics = false
        defer {
            if keepDiagnostics {
                print("[FileSmoke] 请核对未清理的测试文件和账本：\(directory.path)")
            } else {
                do { try FileManager.default.removeItem(at: directory) }
                catch { Issue.record("测试目录清理失败：\(directory.path) \(error)") }
            }
        }

        let interrupt = ProcessInfo.processInfo.environment["METALCAST_FILE_INTERRUPT"] == "1"
        let shell = ADBShellClient { command, connection in
            // After mv, drop this socket before reading its exit code. Never
            // disconnect the ADB server, tracker or another device's projection.
            if interrupt, command.contains("mv -n"), command.contains("mc_verify_"),
               command.contains(" (2).bin") {
                connection.close()
            }
        }
        let service = ADBFileService(endpoint: endpoint, ledgerURL: directory.appendingPathComponent("ledger.json"),
                                     shellClient: shell)
        let tracker = try await service.ensureTrackerStarted()
        let device = try await target.select(using: tracker)
        let session = try await service.openSession(for: device)
        try #require(session.capabilities.hasShellV2 && session.physicalRoot.hasPrefix("/"))
        let run = FileSmokeRun(service: service, session: session.sessionId, directory: directory, root: session.physicalRoot)
        print("[FileSmoke] model=\(session.deviceName) transport=\(target.transport) prefix=\(run.prefix)")
        let android = try await run.list([Data("Android".utf8)])
        #expect(android.first { $0.displayName.lowercased() == "data" }?.isRestricted == true)
        await #expect(throws: ADBFileError.self) {
            _ = try await run.list([Data("Android".utf8), Data("data".utf8)])
        }

        let existing = try await run.list(run.download)
        try #require(!existing.contains { $0.displayName.lowercased().hasPrefix(run.prefix) })
        var failure: Error?
        do { try await run.roundTrip(interrupt: interrupt) } catch { failure = error }

        // Cleanup must also run after a failed assertion, task deadline, or cancellation.
        do {
            try await Task.detached { try await run.cleanup() }.value
        } catch {
            keepDiagnostics = true
            Issue.record("文件测试清理未完成，保留 \(run.prefix) 的诊断记录：\(error)")
            if failure == nil { throw error }
        }
        if let failure { throw failure }
    }
}

private struct FileSmokeRun: Sendable {
    let service: ADBFileService
    let session: ADBFileSessionID
    let directory: URL
    let root: String
    let download = [Data("Download".utf8)]
    let prefix = "mc_verify_" + UUID().uuidString.lowercased()
    var name: String { prefix + ".bin" }
    var secondName: String { prefix + " (2).bin" }

    func list(_ path: [Data]) async throws -> [ADBRemoteEntry] {
        var entries: [ADBRemoteEntry] = []
        var finished = false
        for try await batch in await service.listDirectory(sessionId: session, relativeComponents: path) {
            entries.append(contentsOf: batch.entries)
            finished = batch.isFinal
        }
        try #require(finished)
        return entries
    }

    func wait(_ id: UUID, for expected: ADBFileTaskState) async throws -> ADBFileTaskSnapshot {
        let result = try await service.waitForFileTask(id, timeout: .seconds(90))
        try #require(result.state == expected, "\(result.kind) \(result.displayName) \(result.state): \(result.detail)")
        return result
    }

    func roundTrip(interrupt: Bool) async throws {
        let names = [name, secondName]
        let count = ProcessInfo.processInfo.environment["METALCAST_FILE_LARGE"] == "1" ? 32 * 1024 * 1024 + 7 : 262_159
        let payloads = [Data((0..<200_003).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 7) }),
                        Data(repeating: 0xA5, count: count)]
        let output = directory.appendingPathComponent("downloaded")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for index in [0, 1, 2] {
            let source = directory.appendingPathComponent("source-\(index)")
            let bytes = payloads[min(index, 1)]
            try bytes.write(to: source)
            let item = ADBUploadPlanItem(localURL: source, targetFileName: name,
                conflictResolution: index == 1 ? .keepBoth : .skip, fileSize: UInt64(bytes.count))
            let ids = try await service.enqueueUpload(sessionId: session, targetComponents: download, items: [item])
            let id = try #require(ids.first)
            if index == 1 && interrupt {
                let pending = try await wait(id, for: .pendingConfirmation)
                let ledgerID = try #require(pending.ledgerEntryId)
                let stored = ADBLedgerStore(fileURL: directory.appendingPathComponent("ledger.json"))
                let record = try #require(await stored.entry(id: ledgerID))
                try #require(record.state == .pendingConfirmation && record.finalTargetName == secondName)
                try #require(record.uploadIdentity?.byteCount == UInt64(count))
                let result = try await service.verifyPendingTask(taskId: id)
                try #require(result?.state == .completed)
                print("[FileSmoke] 已中断提交连接，从磁盘读回待确认记录并经新连接核对成功")
            }
            let result = try await wait(id, for: index == 2 ? .skipped : .completed)
            if index < 2 {
                try #require(result.displayName == names[index] && result.bytesTransferred == UInt64(bytes.count))
            }
        }

        let entries = try await list(download).filter { $0.displayName.hasPrefix(prefix) }
        try #require(entries.count == 2)
        for index in [0, 1, 2] {
            let sourceIndex = min(index, 1)
            let entry = try #require(entries.first { $0.displayName == names[sourceIndex] })
            let item = ADBDownloadPlanItem(remoteEntry: entry, targetFileName: name,
                conflictResolution: index == 2 ? .skip : .keepBoth)
            let ids = try await service.enqueueDownload(sessionId: session, sourceComponents: download,
                items: [item], localDirectory: output)
            let result = try await wait(try #require(ids.first), for: index == 2 ? .skipped : .completed)
            if index < 2 {
                try #require(result.localOutputURL?.lastPathComponent == names[index])
            }
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: output.path)
        try #require(Set(files) == Set(names))
        for index in names.indices {
            let received = try Data(contentsOf: output.appendingPathComponent(names[index]))
            try #require(received == payloads[index], "第 \(index + 1) 份下载内容与原始文件不一致")
        }
        print("[FileSmoke] 双向同名保留和跳过、两个文件逐字节比对通过，第二个文件 \(count) 字节")
        // Recreate a lost acknowledgement without disrupting the shared ADB transport.
        // Use only the two files this isolated service just delivered and read back.
        let ledger = await service.ledgerStore
        var record = ADBLedgerEntry(taskId: UUID(), endpoint: session.endpoint, serial: session.serial,
            transportId: session.transportId, serverGeneration: session.serverGeneration,
            targetParentPhysicalPath: root + "/Download", tempDirName: ".metalcast-tmp-\(UUID())",
            finalTargetName: secondName, state: .pendingConfirmation)
        let id = record.id
        let digest = SHA256.hash(data: payloads[1]).map { String(format: "%02x", $0) }.joined()
        do {
            for (length, hash) in [(count - 1, digest), (count, String(repeating: "0", count: 64))] {
                record.uploadIdentity = .init(byteCount: UInt64(length), sha256: hash)
                try await ledger.upsert(record)
                await #expect(throws: ADBFileError.self) { try await service.verifyPendingLedgerEntry(entryId: id) }
                try #require(await ledger.entry(id: id)?.state == .pendingConfirmation)
            }
            record.uploadIdentity = .init(byteCount: UInt64(count), sha256: digest)
            try await ledger.upsert(record)
            let verified = try await service.verifyPendingLedgerEntry(entryId: id)
            try #require(verified?.committed == true)
            try #require(await ledger.entry(id: id) == nil)
            print("[FileSmoke] 大小错误、等长内容不同均保留记录，完整内容核对通过")
        } catch {
            try await ledger.remove(id: id)
            throw error
        }
    }

    func cleanup() async throws {
        if await service.hasActiveWork() { await service.prepareForAppTermination(timeout: 12) }
        try #require(await !service.hasActiveWork())
        // Only completed uploads from this isolated service grant ownership. Never guess after a lost commit.
        let uploads = await service.taskHistory(for: session).filter {
            $0.kind == .upload && $0.state == .completed && $0.directoryComponents == download &&
            $0.displayName.hasPrefix(prefix)
        }
        if !uploads.isEmpty {
            let entries = try await list(download)
            let owned = entries.filter { entry in
                entry.kind == .regular && uploads.contains {
                    entry.rawNameBytes == Data($0.displayName.utf8) &&
                    (!entry.isSizeReliable || entry.size == $0.bytesTransferred)
                }
            }
            if !owned.isEmpty {
                let id = try await service.enqueueDelete(sessionId: session, directoryComponents: download,
                    items: owned.map { ADBDeleteTarget(remoteEntry: $0) })
                let result = try await wait(id, for: .completed)
                let deleted = try #require(result.deleteResults)
                try #require(deleted.count == owned.count && deleted.allSatisfy { $0.status == .deleted })
            }
        }
        let leftovers = try await list(download).filter { $0.displayName.hasPrefix(prefix) }
        try #require(leftovers.isEmpty && uploads.count <= 2)
        try #require(await service.ledgerEntries().isEmpty)
        print("[FileSmoke] 测试文件已清理，账本为空")
    }
}
