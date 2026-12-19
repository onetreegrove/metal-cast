import Foundation
import Testing

@testable import MetalCastCore

@Suite("AutoClick and macro playback")
struct AutoClickTests {
    private let point = NormPoint(x: 0.5, y: 0.8)

    private final class Sink: ScriptSink {
        var active: UUID?, held = Set<Int>(), released: [Int] = [], log: [TouchEvent] = []
        func open() throws -> UUID {
            let id = UUID()
            active = id
            return id
        }
        func submit(_ events: [TouchEvent], run: UUID, before: Double) -> BatchResult {
            guard run == active else { return .unavailable }
            for e in events {
                if e.kind == .down { #expect(held.insert(e.finger!).inserted) }
                if e.kind == .move { #expect(held.contains(e.finger!)) }
                if e.kind == .up { #expect(held.remove(e.finger!) != nil) }
            }
            log += events
            return .sent
        }
        func close(_ run: UUID, resolution: ControlMessage.Size?) {
            #expect(run == active)
            released += held.sorted()
            held = []
            active = nil
        }
    }

    @Test("Stall does not replay expired taps")
    func stallDoesNotReplayExpiredTaps() throws {
        var ms = 0.0
        let sink = Sink()
        let runner = ScriptRunner(sink: sink, now: { ms })
        let script = try ClickTask(steps: Array(repeating: .tap(pos: point, press: 10), count: 5), stepGap: 10).compile(
            orientation: .portrait)
        try runner.start(script, options: .init())
        ms = 510
        runner.tick()
        #expect(sink.log.filter { $0.kind == .down }.count == 1)
        #expect(sink.released == [0])
        #expect(sink.held.isEmpty)
        runner.stop()
        runner.stop()
    }

    @Test("Coincident key and tap expire together")
    func coincidentKeyAndTapExpireTogether() throws {
        let script = try ClickTask(steps: [.wait(ms: 10), .key(code: 4), .tap(pos: point, press: 5),
            .wait(ms: 10), .key(code: 3), .wait(ms: 100)], stepGap: 0).compile(orientation: .portrait)
        for late in [false, true] {
            var ms = 0.0
            let sink = Sink()
            let runner = ScriptRunner(sink: sink, now: { ms })
            try runner.start(script, options: .init())
            if !late {
                for wake in [10.1, 10.2, 15.1] { ms = wake; runner.tick() }
            }
            ms = 40
            runner.tick()
            runner.tick()
            #expect(sink.log.map(\.kind) == (late ? [.key] : [.key, .down, .up, .key]))
            #expect(sink.log.compactMap(\.keycode) == (late ? [3] : [4, 3]))
        }
    }

    @Test("Late swipe start and missed final move preserve endpoint")
    func lateSwipeStartAndMissedFinalMovePreserveEndpoint() throws {
        let end = NormPoint(x: 1, y: 0)
        let script = try ClickTask(steps: [.wait(ms: 100), .swipe(from: point, to: end, duration: 24)], stepGap: 0)
            .compile(orientation: .portrait)
        var ms = 0.0
        let sink = Sink()
        let runner = ScriptRunner(sink: sink, now: { ms })
        var options = RunOptions()
        options.stop = .rounds(count: 1)
        try runner.start(script, options: options)
        for wake in [109, 109.1, 124.1, 124.2] { ms = wake; runner.tick() }
        #expect(sink.log.map(\.kind) == [.down, .move, .up])
        #expect(sink.log.last?.pos == end)
        #expect(runner.snapshot.skipped == 0)
        #expect(sink.released.isEmpty)
        #expect(!runner.snapshot.active)
    }

    @Test("Missed nested tap is not coalesced as motion")
    func missedNestedTapIsNotCoalescedAsMotion() throws {
        let events = [TouchEvent(t: 0, kind: .down, finger: 0, pos: point),
                      TouchEvent(t: 8, kind: .move, finger: 0, pos: point),
                      TouchEvent(t: 12, kind: .down, finger: 1, pos: point),
                      TouchEvent(t: 15, kind: .up, finger: 1, pos: point),
                      TouchEvent(t: 100, kind: .up, finger: 0, pos: point)]
        var ms = 0.0
        let sink = Sink()
        let runner = ScriptRunner(sink: sink, now: { ms })
        try runner.start(.init(events: events, duration: 120, orientation: .portrait), options: .init())
        ms = 25
        runner.tick()
        runner.tick()
        #expect(sink.log.filter { $0.kind == .down }.count == 1)
        #expect(sink.released == [0])
    }

    @Test("Rotated cleanup uses new resolution and last submitted point")
    func rotatedCleanupUsesNewResolutionAndLastSubmittedPoint() throws {
        let gate = PlaybackControl()
        var writes: [Data] = []
        gate.connected(write: { data, done in writes.append(data); done() })
        let run = try gate.open()
        let old = ControlMessage.Size(width: 100, height: 200)
        let new = ControlMessage.Size(width: 200, height: 100)
        let moves: [ControlMessage] = [
            .injectTouch(action: .down, pointerId: 60, position: .init(x: 10, y: 10), resolution: old),
            .injectTouch(action: .move, pointerId: 60, position: .init(x: 25, y: 100), resolution: old),
            .injectTouch(action: .down, pointerId: 61, position: .init(x: 90, y: 199), resolution: old),
        ]
        #expect(gate.submit(moves, run: run, before: .infinity) == .sent)
        gate.close(run, resolution: new)
        let expected: [ControlMessage] = [
            .injectTouch(action: .up, pointerId: 60, position: .init(x: 50, y: 50), resolution: new),
            .injectTouch(action: .up, pointerId: 61, position: .init(x: 180, y: 99), resolution: new),
        ]
        #expect(writes.last == expected.reduce(into: Data()) { $0.append($1.serialize()) })
        #expect(gate.submit(moves, run: run, before: .infinity) == .unavailable)
        gate.close(run)
        #expect(writes.count == 2)
    }

    @Test("Oversized text preserves recorded prefix and releases held finger")
    func oversizedTextPreservesRecordedPrefixAndReleasesHeldFinger() throws {
        for text in [ControlMessage.injectText(text: String(repeating: "a", count: 301)),
                     .setClipboard(text: String(repeating: "字", count: 87_377), paste: true)] {
            let rec = MacroRecorder(orientation: .portrait, game: false, text: true)
            rec.capture(.injectKeycode(action: .down, keycode: 4), source: .user, at: 0)
            rec.capture(.injectTouch(action: .down, pointerId: 1, position: .init(x: 5, y: 10),
                                     resolution: .init(width: 10, height: 20)), source: .user, at: 5)
            rec.capture(text, source: .user, at: 10)
            #expect(rec.failure != nil)
            rec.capture(.injectText(text: "later"), source: .user, at: 11)
            let script = try rec.finish(at: 20)
            #expect(script.events.map(\.kind) == [.key, .down, .up])
            #expect(script.events.map(\.t) == [0, 5, 20])
        }
    }

    @Test("Busy runner waits for completion or expiry without polling")
    func busyRunnerWaitsForCompletionOrExpiryWithoutPolling() throws {
        final class Blocked: ScriptSink {
            let pending = DispatchGroup()
            let closed: DispatchSemaphore
            var attempts = 0, sent = 0
            init(_ closed: DispatchSemaphore) { self.closed = closed; pending.enter() }
            func open() throws -> UUID { UUID() }
            func submit(_ events: [TouchEvent], run: UUID, before: Double) -> BatchResult {
                attempts += 1
                if pending.wait(timeout: .now()) == .timedOut { return .busy(pending) }
                sent += 1
                return .sent
            }
            func close(_ run: UUID, resolution: ControlMessage.Size?) { closed.signal() }
        }
        let script = try ClickTask(steps: [.key(code: 4)], stepGap: 300).compile(orientation: .portrait)
        var options = RunOptions()
        options.stop = .rounds(count: 1)
        for unblock in [false, true] {
            let closed = DispatchSemaphore(value: 0)
            let sink = Blocked(closed)
            let runner = ScriptRunner(sink: sink)
            try runner.start(script, options: options)
            if unblock { sink.pending.leave() }
            #expect(closed.wait(timeout: .now() + 3) == .success)
            if !unblock { sink.pending.leave() }
            #expect(!runner.snapshot.active)
            #expect(sink.attempts == (unblock ? 2 : 1))
            #expect(sink.sent == (unblock ? 1 : 0))
        }
    }

    @Test("Pause discards whole gesture and preserves gap")
    func pauseDiscardsWholeGestureAndPreservesGap() throws {
        for step in [
            ClickStep.longPress(pos: point, press: 100), .swipe(from: point, to: point, duration: 100),
            .multiTap(points: [point, point], press: 100),
        ] {
            var ms = 0.0
            let sink = Sink()
            let runner = ScriptRunner(sink: sink, now: { ms })
            let script = try ClickTask(steps: [step, .key(code: 4)], stepGap: 20).compile(orientation: .portrait)
            try runner.start(script, options: .init())
            ms = 10
            runner.pause()
            #expect(!sink.released.isEmpty)
            ms = 1000
            try runner.resume()
            ms += 19
            runner.tick()
            #expect(sink.log.last?.keycode == nil)
            ms += 1
            runner.tick()
            #expect(sink.log.last?.keycode == 4)
            runner.stop()
        }
    }

    @Test("Control generation and cleanup")
    func controlGenerationAndCleanup() throws {
        let gate = PlaybackControl()
        let queue = DispatchQueue(label: "delayed submit")
        let done = DispatchSemaphore(value: 0)
        var writes: [Data] = []
        #expect(throws: (any Error).self) { try gate.open() }
        gate.connected(
            write: { data, done in
                writes.append(data)
                done()
            })
        let id = try gate.open()
        let pos = ControlMessage.Point(x: 12, y: 34)
        let size = ControlMessage.Size(width: 100, height: 200)
        let down = ControlMessage.injectTouch(action: .down, pointerId: 60, position: pos, resolution: size)
        #expect(gate.submit([down], run: id, before: .infinity) == .sent)
        queue.suspend()
        queue.async {
            #expect(gate.submit([down], run: id, before: .infinity) == .unavailable)
            done.signal()
        }
        gate.close(id)
        gate.close(id)
        let next = try gate.open()
        queue.resume()
        #expect(done.wait(timeout: .now() + 1) == .success)
        gate.close(next)
        #expect(
            writes == [
                down.serialize(),
                ControlMessage.injectTouch(action: .up, pointerId: 60, position: pos, resolution: size).serialize(),
            ])
        gate.disconnected()
        #expect(throws: (any Error).self) { try gate.open() }
    }

    @Test("Document example and round count")
    func documentExampleAndRoundCount() throws {
        let json = #"""
            {"schemaVersion":1,"id":"6E1C54A8-DB77-4FD4-95DB-A956443CE878","name":"每日签到","kind":"clickTask",
             "clickTask":{"stepGap":300,"steps":[{"tap":{"pos":{"x":0.5,"y":0.82},"press":40}},{"wait":{"ms":1500}},{"swipe":{"from":{"x":0.5,"y":0.8},"to":{"x":0.5,"y":0.3},"duration":300,"curve":"easeInOut"}},{"key":{"code":4}}]},
             "run":{"stop":{"rounds":{"count":20}},"roundGap":2000,"speed":1,"posJitter":0.008,"timeJitter":30,"maxRuntime":14400,"startAdvance":0},
             "createdAt":"2026-12-04T10:00:00Z","updatedAt":"2026-12-04T10:00:00Z"}
            """#
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("example")
        let store = ScriptStore(directory: dir)
        try Data(json.utf8).write(to: file)
        let doc = try store.read(file)
        try store.save(doc)
        #expect(try store.load().documents == [doc])
        let script = try doc.script(orientation: .portrait)
        let sink = Sink()
        var ms = 0.0
        let runner = ScriptRunner(sink: sink, now: { ms })
        try runner.start(script, options: doc.run, seed: 42)
        while runner.snapshot.active && ms < 110_000 {
            ms += 1
            runner.tick()
        }
        #expect(runner.snapshot.state == .finished("已完成 20 轮"))
        #expect(runner.snapshot.downs == 40)
        #expect(sink.log.filter { $0.keycode == 4 }.count == 20)
    }

    @Test("Validation and text privacy")
    func validationAndTextPrivacy() throws {
        #expect(throws: (any Error).self) { try ClickTask(steps: [.wait(ms: -1)]).compile(orientation: .portrait) }
        #expect(throws: (any Error).self) {
            try ClickTask(steps: [.swipe(from: point, to: point, duration: Int.max)]).compile(orientation: .portrait)
        }
        for enabled in [false, true] {
            let rec = MacroRecorder(orientation: .portrait, game: enabled, text: enabled)
            rec.capture(.injectKeycode(action: .down, keycode: 3), source: .user, at: 5)
            rec.capture(.injectKeycode(action: .down, keycode: 4), source: .gameMap, at: 10)
            rec.capture(.injectText(text: "hello"), source: .user, at: 15)
            rec.capture(.setClipboard(text: "中文", paste: true), source: .user, at: 20)
            rec.capture(.setClipboard(text: "secret", paste: false), source: .user, at: 22)
            rec.capture(.injectText(text: "replay"), source: .autoClick(UUID()), at: 24)
            let script = try rec.finish(at: 30)
            #expect(script.events.compactMap(\.textMode) == (enabled ? [.inject, .paste] : []))
            #expect(script.events.count == (enabled ? 4 : 1))
            var invalid = AutoScriptDocument(name: "test", macro: script)
            invalid.run.speed = 0
            #expect(throws: (any Error).self) { try invalid.script(orientation: .portrait) }
        }
    }

    @Test("Backpressure and non-blocking close")
    func backpressureAndNonBlockingClose() throws {
        let gate = PlaybackControl()
        var writes: [Data] = []
        var callbacks: [() -> Void] = []
        gate.connected(write: { data, done in
            writes.append(data)
            callbacks.append(done)
        })
        let id = try gate.open()
        #expect(gate.submit([.injectText(text: "a")], run: id, before: 0) == .expired)
        let pos = ControlMessage.Point(x: 10, y: 20)
        let size = ControlMessage.Size(width: 100, height: 200)
        let down = ControlMessage.injectTouch(action: .down, pointerId: 60, position: pos, resolution: size)
        #expect(gate.submit([down], run: id, before: .infinity) == .sent)
        guard case .busy = gate.submit([.injectText(text: "c")], run: id, before: .infinity) else {
            Issue.record("An in-flight write must apply backpressure")
            return
        }
        gate.close(id)
        #expect(gate.ready)
        #expect(gate.submit([.injectText(text: "stale")], run: id, before: .infinity) == .unavailable)
        #expect(callbacks.count == 2)
        #expect(
            writes.last ==
            ControlMessage.injectTouch(action: .up, pointerId: 60, position: pos, resolution: size).serialize())

        let next = try gate.open()
        guard case .busy = gate.submit([.injectText(text: "d")], run: next, before: .infinity) else {
            Issue.record("Prior in-flight release must still apply backpressure to the next run")
            return
        }
        callbacks.forEach { $0() }
        callbacks.removeAll()
        #expect(gate.submit([.injectText(text: "d")], run: next, before: .infinity) == .sent)
        gate.close(next)
        callbacks.forEach { $0() }
    }

    @Test("Pause before scheduled start requires explicit resume")
    func pauseBeforeScheduledStartRequiresExplicitResume() throws {
        let sink = Sink()
        var ms = 0.0
        let origin = Date()
        let runner = ScriptRunner(sink: sink, now: { ms }, wall: { origin.addingTimeInterval(ms / 1000) })
        let script = try ClickTask(steps: [.tap(pos: point)]).compile(orientation: .portrait)
        var options = RunOptions()
        options.startAt = origin.addingTimeInterval(1)
        try runner.start(script, options: options)
        runner.pause()
        #expect(runner.snapshot.state == .paused)
        ms = 2000
        runner.tick()
        #expect(runner.snapshot.elapsed == 0)
        #expect(sink.log.isEmpty)
        #expect(sink.active == nil)
        try runner.resume()
        #expect(sink.log.count == 1)
        runner.stop()
    }

    @Test("Large recording round trip")
    func largeRecordingRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = MacroRecorder(orientation: .portrait, game: false, text: false)
        for i in 0..<50_000 {
            for down in [true, false] {
                recorder.capture(.injectTouch(action: down ? .down : .up, pointerId: 1,
                    position: .init(x: 50, y: 200), resolution: .init(width: 1080, height: 1920)),
                    source: .user, at: 100 * i + (down ? 0 : 40))
            }
        }
        #expect(recorder.failure == nil)
        let doc = AutoScriptDocument(name: "long", macro: try recorder.finish(at: 5_000_000))
        let store = ScriptStore(directory: directory)
        try store.save(doc)
        let restored = try store.read(directory.appendingPathComponent(doc.id.uuidString + ".json"))
        #expect(restored.macro?.events.count == 100_000)
        #expect(restored.macro?.events.last?.kind == .up)
    }

    @Test("Timer start and cap includes paused time")
    func timerStartAndCapIncludesPausedTime() throws {
        let sink = Sink()
        var ms = 0.0
        var date = Date(timeIntervalSince1970: 10)
        let runner = ScriptRunner(sink: sink, now: { ms }, wall: { date })
        let script = try ClickTask(steps: [.longPress(pos: point, press: 4000)]).compile(orientation: .portrait)
        var options = RunOptions()
        options.startAt = date.addingTimeInterval(60)
        options.startAdvance = 100
        options.maxRuntime = 1
        try runner.start(script, options: options)
        ms = 59900
        #expect(runner.snapshot.state == .waiting)
        date = date.addingTimeInterval(60)
        runner.tick()
        #expect(sink.log.count == 1)
        runner.pause()
        ms += 1001
        runner.tick()
        #expect(!runner.snapshot.active)
        try runner.resume()
        #expect(sink.released == [0])
    }

    @Test("Endpoint delivered at zero gap round boundary")
    func endpointDeliveredAtZeroGapRoundBoundary() throws {
        let sink = Sink()
        var ms = 0.0
        let runner = ScriptRunner(sink: sink, now: { ms })
        let destination = NormPoint(x: 0.2, y: 0.3)
        let script = try ClickTask(steps: [.swipe(from: point, to: destination, duration: 24)], stepGap: 0).compile(
            orientation: .portrait)
        var options = RunOptions()
        options.stop = .rounds(count: 1)
        try runner.start(script, options: options)
        for time in [8.1, 16.1, 24.1, 24.2] {
            ms = time
            runner.tick()
        }
        #expect(sink.log.last?.pos == destination)
        #expect(sink.log.last?.kind == .up)
        #expect(sink.released.isEmpty)
    }

    @Test("Local timer precision",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_TIMER_BENCH"] == "1"))
    func localTimerPrecision() throws {
        final class TimingSink: ScriptSink {
            var times: [Double] = []
            let finished: DispatchSemaphore
            init(_ finished: DispatchSemaphore) { self.finished = finished }
            func open() throws -> UUID { UUID() }
            func submit(_ events: [TouchEvent], run: UUID, before: Double) -> BatchResult {
                times.append(ScriptRunner.monotonicMS() - Double(events[0].t))
                return .sent
            }
            func close(_ run: UUID, resolution: ControlMessage.Size?) {
                finished.signal()
            }
        }
        let done = DispatchSemaphore(value: 0)
        let sink = TimingSink(done)
        let runner = ScriptRunner(sink: sink)
        let script = try ClickTask(steps: Array(repeating: .key(code: 4), count: 2000), stepGap: 10).compile(
            orientation: .portrait)
        var options = RunOptions()
        options.stop = .rounds(count: 1)
        try runner.start(script, options: options)
        #expect(done.wait(timeout: .now() + 25) == .success)
        let progress = runner.snapshot
        #expect(!progress.active)
        let offsets = sink.times.map { abs($0 - progress.firstRoundStartMS) }.sorted()
        #expect(offsets.count + progress.skipped == 2000)
        #expect(!offsets.isEmpty)
        guard !offsets.isEmpty else { return }
        print(
            String(
                format: "Local 10ms × 2000: p50 %.3f ms, p99 %.3f ms, skipped %d", offsets[offsets.count / 2],
                offsets[offsets.count * 99 / 100], progress.skipped))
    }

    @Test("Jitter preserves pairs and swipes")
    func jitterPreservesPairsAndSwipes() throws {
        var options = RunOptions()
        options.stop = .rounds(count: 2)
        options.posJitter = 0.05
        options.timeJitter = 100
        let script = try ClickTask(
            steps: [.multiTap(points: [point, point], press: 3), .swipe(from: point, to: point, duration: 16)],
            stepGap: 20
        ).compile(orientation: .portrait)
        func record() throws -> [TouchEvent] {
            let sink = Sink()
            var ms = 0.0
            let runner = ScriptRunner(sink: sink, now: { ms })
            try runner.start(script, options: options, seed: 123)
            while runner.snapshot.active, ms < 500 {
                ms += 0.5
                runner.tick()
            }
            #expect(runner.snapshot.downs == 6)
            #expect(sink.released.isEmpty)
            return sink.log
        }
        let events = try record()
        #expect(try record() == events)
        #expect(events[0].pos == events[2].pos)
        #expect(events[1].pos == events[3].pos)
        #expect(events[0].pos != point)
        #expect(events[4].pos == point)
        #expect(events[6].pos == point)
    }

    @Test("Text timeline edits do not merge wire messages")
    func textTimelineEditsDoNotMergeWireMessages() throws {
        let rec = MacroRecorder(orientation: .landscape, game: false, text: true)
        rec.capture(.injectText(text: "a"), source: .user, at: 40)
        rec.capture(.injectText(text: "b"), source: .user, at: 80)
        rec.capture(.setClipboard(text: "中文", paste: true), source: .user, at: 120)
        rec.capture(.injectKeycode(action: .down, keycode: 67), source: .user, at: 130)
        var script = try rec.finish(at: 200)
        #expect(script.timelineRanges == [0..<2, 2..<3, 3..<4])
        #expect(script.events.map(\.t) == [0, 40, 80, 90])
        try script.changeGap(before: 2..<3, to: 200)
        #expect(script.events.map(\.t) == [0, 40, 240, 250])
        let translated = try script.asClickTask().compile(orientation: .landscape)
        #expect(translated.events == script.events)
        #expect(translated.duration == script.duration)
    }

    @Test("Boundary pixels and recorder release")
    func boundaryPixelsAndRecorderRelease() throws {
        let rec = MacroRecorder(orientation: .portrait, game: true, text: false)
        let size = ControlMessage.Size(width: 1000, height: 1000)
        let pid: UInt64 = 12
        for (time, x) in [(0, 800), (10, 900), (11, 901), (12, 902)] {
            rec.capture(
                .injectTouch(
                    action: time == 0 ? .down : .move, pointerId: pid, position: .init(x: Int32(x), y: 999),
                    resolution: size), source: .gameMap, at: time)
        }
        let script = try rec.finish(at: 30)
        #expect(script.events.map(\.kind) == [.down, .move, .move, .up])
        #expect(script.events.map(\.t) == [0, 10, 12, 30])
        var event = script.events[0]
        event.pos = NormPoint(x: 1, y: 1)
        guard case .injectTouch(.down, 60, let p, let res) = event.messages(width: 100, height: 200).first else {
            Issue.record("missing mapped touch")
            return
        }
        #expect(p.x == 99)
        #expect(p.y == 199)
        #expect(res.height == 200)
    }

    @Test("Scheduled wait holds power assertion and upgrades")
    func scheduledWaitHoldsPowerAssertionAndUpgrades() throws {
        final class Token: NSObject {
            let options: ProcessInfo.ActivityOptions
            var ended = false
            init(_ options: ProcessInfo.ActivityOptions) { self.options = options }
        }
        var tokens: [Token] = []
        let power = PowerActivity(
            begin: { opts, _ in
                let token = Token(opts)
                tokens.append(token)
                return token
            },
            end: { obj in
                (obj as? Token)?.ended = true
            }
        )
        let sink = Sink()
        var ms = 0.0
        var date = Date(timeIntervalSince1970: 10)
        let runner = ScriptRunner(sink: sink, now: { ms }, wall: { date }, power: power)
        let script = try ClickTask(steps: [.tap(pos: point, press: 20)]).compile(orientation: .portrait)
        var options = RunOptions()
        options.startAt = date.addingTimeInterval(60)

        try runner.start(script, options: options)
        #expect(runner.snapshot.state == .waiting)
        #expect(tokens.filter { !$0.ended }.count == 1)
        #expect(tokens[0].options.contains(.userInitiated))
        #expect(tokens[0].options.contains(.idleSystemSleepDisabled))
        #expect(!tokens[0].options.contains(.latencyCritical))

        ms = 55_000
        date = date.addingTimeInterval(55)
        runner.tick()
        #expect(runner.snapshot.state == .waiting)
        #expect(sink.log.isEmpty)
        #expect(tokens.count == 2)
        #expect(tokens[0].ended)
        #expect(!tokens[1].ended)
        #expect(tokens[1].options.contains(.latencyCritical))

        ms = 60_000
        date = date.addingTimeInterval(5)
        runner.tick()
        #expect(runner.snapshot.state == .running)
        #expect(tokens.count == 2)
        #expect(!tokens[1].ended)

        runner.stop()
        #expect(tokens.allSatisfy { $0.ended })

        date = Date(timeIntervalSince1970: 100)
        options.startAt = date.addingTimeInterval(60)
        try runner.start(script, options: options)
        #expect(runner.snapshot.state == .waiting)
        #expect(tokens.filter { !$0.ended }.count == 1)
        runner.stop()
        #expect(tokens.allSatisfy { $0.ended })
    }

    @Test("Scheduled date precision and ISO8601 round trip")
    func scheduledDatePrecisionAndISO8601RoundTrip() throws {
        #expect(
            RunOptions.wholeSecond(Date(timeIntervalSince1970: 1_800_000_000.75)) ==
            Date(timeIntervalSince1970: 1_800_000_000))
        #expect(
            RunOptions.defaultScheduledTime(after: 60, from: Date(timeIntervalSince1970: 1_800_000_027.4)) ==
            Date(timeIntervalSince1970: 1_800_000_120))
        #expect(
            RunOptions.defaultScheduledTime(after: 60, from: Date(timeIntervalSince1970: 1_800_000_000)) ==
            Date(timeIntervalSince1970: 1_800_000_060))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScriptStore(directory: dir)
        var doc = AutoScriptDocument(
            name: "定时精度", task: ClickTask(steps: [.tap(pos: point, press: 20)]))
        doc.run.startAt = RunOptions.wholeSecond(Date(timeIntervalSince1970: 1_800_000_123.75))
        doc.run.stop = .until(time: RunOptions.wholeSecond(Date(timeIntervalSince1970: 1_800_003_600.9)))
        try store.save(doc)
        let loaded = try store.read(dir.appendingPathComponent(doc.id.uuidString + ".json"))
        #expect(loaded.run.startAt == doc.run.startAt)
        #expect(loaded.run.stop == doc.run.stop)
    }
}
