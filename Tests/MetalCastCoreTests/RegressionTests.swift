import Foundation
import Testing
@testable import MetalCastCore

@Suite("File recovery and mirroring")
struct RegressionTests {
    @Test("Truncated, grown or replaced source fails before staging", arguments: [3, 1024, 2048])
    func changedUpload(size: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("file")
        try Data(repeating: 1, count: 1024).write(to: url)
        let analysis = ADBTransferPlanner.analyzeUploadConflicts(localURLs: [url], existingRemoteNames: [],
                                                                   parentPhysicalPath: "/storage/emulated/0")
        let item = try #require(analysis.nonConflicts.first).renamed(to: "file (2)")
        try Data(repeating: 2, count: size).write(to: url, options: .atomic)
        #expect(throws: ADBFileError.self) { try item.verifySource() }
        let server = try await MockADBTCPServer { conn in
            Issue.record("A changed upload must not open a staging connection")
            conn.close()
        }
        defer { server.stop() }
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: server.port)
        let sid = ADBFileSessionID(endpoint: endpoint, serverGeneration: 1, transportId: "1", serial: "A")
        let service = ADBFileService(endpoint: endpoint, ledgerURL: directory.appendingPathComponent("ledger.json"))
        await service.registerSessionForTesting(sessionId: sid, physicalRoot: "/storage/emulated/0",
            capabilities: .init(hasShellV2: true, hasStatV2: true, hasLsV2: true, commitMode: .mvNoClobberNoTarget))
        let events = await service.events
        let ids = try await service.enqueueUpload(sessionId: sid, targetComponents: [], items: [item])
        for await event in events {
            guard case .taskUpdated(let snap) = event, snap.id == ids.first,
                  ![.queued, .transferring, .committing].contains(snap.state) else { continue }
            #expect(snap.state == .failed)
            #expect(snap.bytesTransferred == 0)
            #expect(await service.ledgerEntries().isEmpty)
            return
        }
        Issue.record("No terminal upload state")
    }

    @Test("Cold start converts interrupted commits to verification, never cleanup")
    func interruptedCommit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let endpoint = try ADBServerEndpoint()
        let entry = ADBLedgerEntry(taskId: UUID(), endpoint: endpoint, serial: "A", transportId: "1",
            serverGeneration: 1, targetParentPhysicalPath: "/storage/emulated/0/Download",
            tempDirName: ".metalcast-tmp-test", finalTargetName: "file", state: .committing)
        try await ADBLedgerStore(fileURL: url).upsert(entry)
        let service = ADBFileService(endpoint: endpoint, ledgerURL: url)
        #expect(await service.actionableLedgerEntries().first?.state == .pendingConfirmation)
        do {
            try await service.retryLedgerCleanup(entryId: entry.id)
            Issue.record("Unverified commit was allowed to be cleaned")
        } catch ADBFileError.operationUnconfirmed { }
    }

    @Test("A second window cannot overwrite a changed or deleted script")
    func staleScriptDraft() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScriptStore(directory: dir)
        let original = AutoScriptDocument(name: "first", task: ClickTask(steps: [.key(code: 4)]))
        try store.save(original)
        try store.verifyUnchanged(original)
        var changed = original
        changed.name = "edited"
        try store.save(changed)
        #expect(throws: ScriptError.self) { try store.verifyUnchanged(original) }
        try store.remove(original.id)
        #expect(throws: ScriptError.self) { try store.verifyUnchanged(changed) }
    }

    @Test("Concurrent mirrors use independent loopback ports, streams and control channels")
    func independentConnections() async throws {
        let a = ScrcpyConnection(port: 0, audioEnabled: false)
        let b = ScrcpyConnection(port: 0, audioEnabled: true)
        defer { a.stop(); b.stop() }
        async let first = a.startListening(deferChannelTimeout: true)
        async let second = b.startListening()
        let (portA, portB) = try await (first, second)
        try #require(portA != 0 && portB != 0 && portA != portB)
        a.armChannelTimeout()
        let sockets = try [portA, portB, portB, portA, portB].map {
            ADBSocketConnection(endpoint: try ADBServerEndpoint(host: "127.0.0.1", port: $0))
        }
        defer { sockets.forEach { $0.close() } }
        for socket in sockets { try await socket.connect(timeout: 2) }
        for _ in 0..<100 {
            if a.playbackControl.ready && b.playbackControl.ready { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(a.playbackControl.ready && b.playbackControl.ready)
        let back = ControlMessage.injectKeycode(action: .down, keycode: 4)
        let home = ControlMessage.injectKeycode(action: .down, keycode: 3)
        a.sendControlMessage(back)
        b.sendControlMessage(home)
        #expect(try await sockets[3].readExact(back.serialize().count, timeout: 2) == back.serialize())
        #expect(try await sockets[4].readExact(home.serialize().count, timeout: 2) == home.serialize())
        let app = try #require(AndroidApp(packageName: "com.demo.notes", name: "Notes", isSystem: false))
        a.sendControlMessage(.startApp(app, forceStop: true))
        let restart = Data([16, 15]) + Data("+com.demo.notes".utf8)
        #expect(try await sockets[3].readExact(restart.count, timeout: 2) == restart)
        a.stop()
        b.sendControlMessage(back)
        #expect(try await sockets[4].readExact(back.serialize().count, timeout: 2) == back.serialize())
    }

    @Test("Video lookahead only suppresses output for a complete following picture")
    func desktopFrameLookahead() {
        let prefix = Data([1, 2, 3])
        func next(_ flags: UInt8, size: UInt8 = 2) -> Bool {
            let header = Data([flags]) + Data(repeating: 0, count: 10) + Data([size])
            return ScrcpyConnection.hasNextPicture(in: prefix + header + Data([10, 11]), offset: prefix.count)
        }
        #expect(next(0) && next(0x20))
        #expect(!next(0x40) && !next(0x80))
        #expect(!next(0, size: 0) && !next(0, size: 3))
        #expect(!ScrcpyConnection.hasNextPicture(in: prefix, offset: 0))
    }

    @Test("A stalled desktop decoder cannot hold a down/up pair behind a video frame")
    func desktopControlWhileVideoBlocked() async throws {
        let stream = ScrcpyConnection(port: 0, audioEnabled: false, independentVideo: true)
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        stream.onVideoData = { _ in
            entered.signal()
            _ = resume.wait(timeout: .now() + 4)
        }
        defer { resume.signal(); stream.stop() }
        let port = try await stream.startListening()
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
        let video = ADBSocketConnection(endpoint: endpoint)
        let control = ADBSocketConnection(endpoint: endpoint)
        defer { video.close(); control.close() }
        try await video.connect(timeout: 2)
        try await control.connect(timeout: 2)
        for _ in 0..<100 where !stream.playbackControl.ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(stream.playbackControl.ready)
        // Initial device header, frame flags, big-endian length and one byte.
        try await video.writeAll(Data(repeating: 0, count: 91) + Data([1, 42]))
        let blocked = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: entered.wait(timeout: .now() + 2) == .success)
            }
        }
        try #require(blocked)
        var expected = Data()
        for action in [ControlMessage.TouchAction.down, .up] {
            let message = ControlMessage.injectTouch(action: action, pointerId: UInt64.max - 1,
                position: .init(x: 24, y: 35), resolution: .init(width: 320, height: 480))
            expected.append(message.serialize())
            stream.sendControlMessage(message)
        }
        let received = try await control.readExact(expected.count, timeout: 1)
        #expect(received == expected)
    }

    @Test("Local listener keeps video and control working when the device refuses audio")
    func audioFallback() async throws {
        let port = UInt16.random(in: 32000...48000)
        let connection = ScrcpyConnection(port: port)
        defer { connection.stop() }
        final class State: @unchecked Sendable {
            let lock = NSLock()
            var audioFailed = false
            var controlReady = false
            var ready: Bool { lock.withLock { audioFailed && controlReady } }
        }
        let state = State()
        connection.onAudioUnavailable = { state.lock.withLock { state.audioFailed = true } }
        connection.onControlReady = { state.lock.withLock { state.controlReady = true } }
        try await connection.startListening()
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
        let sockets = (0..<3).map { _ in ADBSocketConnection(endpoint: endpoint) }
        defer { sockets.forEach { $0.close() } }
        for socket in sockets { try await socket.connect(timeout: 2) }
        try await sockets[1].writeAll(Data([0, 0, 0, 0]))
        for _ in 0..<100 {
            if state.ready { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(state.ready)
        let message = ControlMessage.setScreenPower(on: false)
        connection.sendControlMessage(message)
        let data = try await sockets[2].readExact(message.serialize().count, timeout: 2)
        #expect(data == message.serialize())
    }
}
