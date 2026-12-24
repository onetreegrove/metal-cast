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
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("bak"))
        }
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
        a.stop()
        b.sendControlMessage(back)
        #expect(try await sockets[4].readExact(back.serialize().count, timeout: 2) == back.serialize())
    }

    @Test("MuMu feedback is video-only and excludes session and codec configuration packets")
    func readOnlyFeedback() async throws {
        let mirror = ScrcpyConnection(port: 0, audioEnabled: false, controlEnabled: false, muMuFeedback: true)
        defer { mirror.stop() }
        let port = try await mirror.startListening()
        let peer = ADBSocketConnection(endpoint: try ADBServerEndpoint(host: "127.0.0.1", port: port))
        defer { peer.close() }
        try await peer.connect(timeout: 2)
        var packets = Data(repeating: 0, count: 80)
        for type: UInt8 in [0x80, 0x40, 0x20, 0x00] {
            packets.append(type)
            packets.append(Data(repeating: 0, count: 10))
            packets.append(1)
            if type != 0x80 { packets.append(42) }
        }
        try await peer.writeAll(packets)
        #expect(try await peer.readExact(2, timeout: 2) == Data([1, 1]))
        mirror.setMuMuCapturePaused(true)
        mirror.setMuMuCapturePaused(false)
        #expect(try await peer.readExact(2, timeout: 2) == Data([2, 3]))
        #expect(!mirror.inputAllowed && !mirror.playbackControl.ready)
    }

    @Test("Wireless mode acknowledges audio and video separately and excludes fragmented reports")
    func wirelessFeedback() async throws {
        let mirror = ScrcpyConnection(port: 0, audioEnabled: true, controlEnabled: false, feedback: .wireless)
        defer { mirror.stop() }
        let port = try await mirror.startListening()
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
        let video = ADBSocketConnection(endpoint: endpoint)
        let audio = ADBSocketConnection(endpoint: endpoint)
        defer { video.close(); audio.close() }
        try await video.connect(timeout: 2)
        try await audio.connect(timeout: 2)
        try await video.writeAll(Data(repeating: 0, count: 80) + Data([0x80, 0x4d, 0x43, 1, 1]))
        try await video.writeAll(Data([24, 1, 24, 0, 0x16, 0xe3, 0x60]))
        mirror.setMuMuCapturePaused(true)
        try await video.writeAll(Data([0x40]) + Data(repeating: 0, count: 10) + Data([1, 42]))
        try await video.writeAll(Data([0x21, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 1, 42]))
        #expect(try await video.readExact(9, timeout: 2) == Data([1, 1, 2, 3, 4, 5, 6, 7, 8]))
        let report = try #require(mirror.wirelessReport)
        #expect(report.peakAckMs == 280 && report.outstanding == 1)
        #expect(report.fpsLimit == 24 && report.bitrate == 1_500_000)
        mirror.onAudioData = { data in #expect(data == Data([1, 2, 3, 4])) }
        mirror.onOpusData = { _ in Issue.record("PCM forwarded to Opus decoder") }
        try await audio.writeAll(Data([0, 114, 97, 119]) + Data(repeating: 0, count: 11) + Data([4, 1, 2, 3, 4]))
        #expect(try await video.readExact(1, timeout: 2) == Data([4]))
        #expect(mirror.audioCodec == .pcm)
        #expect(!mirror.inputAllowed && !mirror.playbackControl.ready)
    }

    @Test("Wireless audio routes only complete Opus media packets to the decoder")
    func wirelessOpus() async throws {
        let mirror = ScrcpyConnection(port: 0, audioEnabled: true, controlEnabled: false, feedback: .wireless)
        defer { mirror.stop() }
        let port = try await mirror.startListening()
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
        let video = ADBSocketConnection(endpoint: endpoint)
        let audio = ADBSocketConnection(endpoint: endpoint)
        defer { video.close(); audio.close() }
        try await confirmation("Exactly one compressed packet") { received in
            mirror.onAudioData = { _ in Issue.record("Opus forwarded to PCM player") }
            mirror.onOpusData = { data in
                #expect(data == Data([0xfc, 0xff, 0xfe]))
                received()
            }
            try await video.connect(timeout: 2)
            try await audio.connect(timeout: 2)
            try await audio.writeAll(Data("op".utf8))
            try await audio.writeAll(Data("us".utf8) + Data([0x40]) + Data(repeating: 0, count: 10) + Data([1, 42]))
            try await audio.writeAll(Data(repeating: 0, count: 11) + Data([3, 0xfc, 0xff]))
            try await audio.writeAll(Data([0xfe]))
            #expect(try await video.readExact(1, timeout: 2) == Data([4]))
        }
        #expect(mirror.audioCodec == .opus)
    }

    @Test("Wireless drag coalescing preserves final coordinates, contacts and gesture boundaries")
    func wirelessDrag() {
        func touch(_ x: Int32, _ action: ControlMessage.TouchAction = .move, id: UInt64 = 1,
                   width: UInt16 = 720) -> ControlMessage {
            .injectTouch(action: action, pointerId: id, position: .init(x: x, y: 20),
                         resolution: .init(width: width, height: 1600))
        }
        var buffer = WirelessDragBuffer()
        let now = DispatchTime.now()
        func offer(_ message: ControlMessage, manual: Bool = true) -> Data? {
            buffer.offer(message, manual: manual, now: now, congested: true)
        }
        #expect(offer(touch(0, .down)) == touch(0, .down).serialize())
        #expect(offer(touch(1)) == touch(1).serialize())
        for x: Int32 in 2...500 { #expect(offer(touch(x)) == nil) }
        #expect(offer(touch(501, .up)) == touch(500).serialize() + touch(501, .up).serialize())
        #expect(buffer.deadline == nil)
        #expect(offer(touch(1)) == touch(1).serialize())
        #expect(offer(touch(2)) == nil)
        #expect(offer(touch(3, id: 2)) == touch(2).serialize() + touch(3, id: 2).serialize())
        #expect(offer(touch(4, id: 2)) == nil)
        #expect(offer(touch(5, id: 2, width: 800)) == touch(4, id: 2).serialize() + touch(5, id: 2, width: 800).serialize())
        #expect(offer(touch(6, id: 2, width: 800)) == nil)
        #expect(offer(.getClipboard) == touch(6, id: 2, width: 800).serialize() + ControlMessage.getClipboard.serialize())
        for x: Int32 in 1...5 { #expect(offer(touch(x), manual: false) == touch(x).serialize()) }
        #expect(offer(touch(7)) == touch(7).serialize())
        #expect(offer(touch(8)) == nil)
        #expect(buffer.drain(now: now + .milliseconds(20), congested: true) == nil)
        #expect(buffer.drain(now: now + .milliseconds(34), congested: true) == touch(8).serialize())
        #expect(buffer.drain(now: now + .milliseconds(70), congested: true) == nil)
    }

    @Test("Wireless drag delivers its last move over the socket even before finger up",
          arguments: [ScrcpyConnection.Feedback.wireless, .muMu])
    func wirelessDragSocket(_ mode: ScrcpyConnection.Feedback) async throws {
        let mirror = ScrcpyConnection(port: 0, audioEnabled: false, feedback: mode)
        defer { mirror.stop() }
        let port = try await mirror.startListening()
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
        let video = ADBSocketConnection(endpoint: endpoint)
        let control = ADBSocketConnection(endpoint: endpoint)
        defer { video.close(); control.close() }
        try await video.connect(timeout: 2)
        try await control.connect(timeout: 2)
        for _ in 0..<100 where !mirror.playbackControl.ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(mirror.playbackControl.ready)
        func touch(_ action: ControlMessage.TouchAction, _ x: Int32) -> ControlMessage {
            .injectTouch(action: action, pointerId: 1, position: .init(x: x, y: 20),
                         resolution: .init(width: 720, height: 1600))
        }
        let first = [touch(.down, 1), touch(.move, 2), touch(.move, 3)]
        for event in first { mirror.sendControlMessage(event, coalesceMove: true) }
        let expected = first.reduce(into: Data()) { $0.append($1.serialize()) }
        #expect(try await control.readExact(expected.count, timeout: 2) == expected)
        let up = touch(.up, 3)
        mirror.sendControlMessage(up, coalesceMove: true)
        #expect(try await control.readExact(up.serialize().count, timeout: 2) == up.serialize())
    }

    @Test("Control reaches the loopback peer while video processing is blocked")
    func videoBackpressure() async throws {
        let mirror = ScrcpyConnection(port: 0, audioEnabled: false)
        defer { mirror.stop() }
        let port = try await mirror.startListening()
        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
        let video = ADBSocketConnection(endpoint: endpoint)
        let control = ADBSocketConnection(endpoint: endpoint)
        defer { video.close(); control.close() }
        let entered = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        defer { resume.signal() }
        mirror.onVideoPacket = { _, _ in
            entered.continuation.yield(())
            _ = resume.wait(timeout: .now() + 4)
        }
        try await video.connect(timeout: 2)
        try await control.connect(timeout: 2)
        for _ in 0..<100 where !mirror.playbackControl.ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(mirror.playbackControl.ready)
        // 80-byte header, 8-byte PTS, big-endian length 1, one payload byte.
        try await video.writeAll(Data(repeating: 0, count: 91) + Data([1, 42]))
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            entered.continuation.finish()
        }
        defer { timeout.cancel() }
        var frames = entered.stream.makeAsyncIterator()
        let blocked = await frames.next() != nil
        try #require(blocked)
        let back = ControlMessage.injectKeycode(action: .down, keycode: 4)
        mirror.sendControlMessage(back)
        #expect(try await control.readExact(back.serialize().count, timeout: 1) == back.serialize())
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

extension RegressionTests {
    @Test func videoPacketClock() {
        #expect(ScrcpyConnection.presentationTimeUs(0) == 0)
        #expect(ScrcpyConnection.presentationTimeUs((1 << 61) | 123456) == 123456)
        #expect(ScrcpyConnection.presentationTimeUs(1 << 62) == nil)
        #expect(ScrcpyConnection.presentationTimeUs(1 << 63) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] == "1"))
    func offlineModeFailsClosed() async throws {
        #expect(throws: ADBFileError.self) { try ADBProcessRunner().resolveExecutableAdbURL() }
        let connection = ADBSocketConnection(endpoint: try ADBServerEndpoint(port: 1))
        await #expect(throws: ADBFileError.self) { try await connection.connect() }
    }
}
