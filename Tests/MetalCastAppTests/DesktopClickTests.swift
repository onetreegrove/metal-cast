import AppKit
import CoreVideo
import MetalCastCore
import Testing
@testable import MetalCastApp

#if DEBUG
extension AppProjectionSmokeTests {
    // The only click target is the offline fixture. Measure its actual black/white
    // transition rather than the next arbitrary frame or a network ping.
    @Test("Desktop click to corresponding decoded frame",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_TOUCH_TRANSPORT"] != nil))
    func liveDesktopClicks() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let transport = try #require(env["METALCAST_TOUCH_TRANSPORT"])
        try #require(env["METALCAST_MOCK_RENDERER"] == nil)
        let suite = "MetalCast.Click.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false, powerOn: false) }
        manager.useLegacyScrcpy = legacy
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == transport && $0.state == .device })
        let apps = try await manager.catalog(for: device, refresh: true).desktopApps()
        let probe = try #require(apps.first { $0.packageName == "com.justonetree.metalcast.touchprobe" })
        let single = env["METALCAST_TOUCH_SINGLE"] == "1"
        let presentDrag = env["METALCAST_TOUCH_PRESENT"] == "1" || env["METALCAST_TOUCH_BENCH"] == "1"
        try #require(!presentDrag || single)
        let clock = single ? nil : apps.first { $0.packageName == "com.android.deskclock" && $0.isSystem }
        try #require(single || clock != nil)
        let packages = Set([probe.packageName, clock?.packageName].compactMap { $0 })
        let before = try await displays(device)
        try #require(before.main != nil && before.used.isDisjoint(with: packages))

        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(25)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
            try #require(condition(), "Timed out during click setup \(manager.failures)")
        }

        do {
            try #require(manager.startDesktop(on: device, configuration: .init(longEdge: 1600, mode: .windows)))
            let root = try #require(manager.desktop(for: device))
            try await wait { root.canControl }
            let canvas = try #require(root.canvas)
            root.mirrorWindowController?.window?.setContentSize(presentDrag
                ? .init(width: 640, height: 425) : .init(width: 1100, height: 692))
            try #require(root.openDesktopApp(probe))
            try await wait { root.activePane?.canControl == true }
            let front = try #require(root.activePane)
            var other: MirrorSession?
            if let clock {
                try #require(root.openDesktopApp(clock))
                try await wait { root.activePane?.projection?.app.id == clock.id && root.activePane?.canControl == true }
                other = root.activePane
            }
            canvas.tile()
            canvas.activate(front)
            let view = try #require(canvas.pane(for: front)?.video)
            let window = try #require(view.window)
            let controller = try #require(front.mirrorWindowController)
            func white() -> Bool? {
                guard let frame = controller.latestTestFrame, CVPixelBufferGetPlaneCount(frame) == 2,
                      CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
                defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
                guard let pixels = CVPixelBufferGetBaseAddressOfPlane(frame, 0) else { return nil }
                let row = CVPixelBufferGetHeightOfPlane(frame, 0) / 2
                let center = row * CVPixelBufferGetBytesPerRowOfPlane(frame, 0) + CVPixelBufferGetWidthOfPlane(frame, 0) / 2
                return pixels.load(fromByteOffset: center, as: UInt8.self) > 128
            }
            try await wait { front.foregroundApp?.id == probe.id && white() != nil && (other == nil || other?.desktopEncoder.requested == .background) }
            let id = try #require(front.displayID)
            try await verifyDisplays(root.desktopPanes, transport: transport)
            let initial = try await displays(device)
            try #require(id > 0 && initial.displayIDs[probe.packageName] == id && initial.main == before.main)
            try await Task.sleep(for: .seconds(1))
            func event(_ type: NSEvent.EventType, _ number: Int, marker: Int? = nil) throws -> NSEvent {
                let rect = view.inputController.videoRect(in: view.bounds.size)
                let x = marker.map { rect.minX + (CGFloat($0) + 0.5) * rect.width / 256 } ?? rect.midX
                let point = NSPoint(x: x, y: rect.midY)
                return try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1, pressure: 1))
            }
            if env["METALCAST_TOUCH_BENCH"] == "1" {
                try #require(single)
                let observer = DesktopInteractionProbe()
                controller.observeTestPresentations { observer.record($0, at: $1) }
                defer { controller.observeTestPresentations(nil); window.orderOut(nil) }
                let screen = try #require(NSScreen.main)
                window.ignoresMouseEvents = true
                window.level = .floating
                // Dim the small non-activating panel during the alternating test.
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                window.alphaValue = 0.10
                window.setFrameOrigin(.init(x: screen.visibleFrame.maxX - window.frame.width - 10,
                                            y: screen.visibleFrame.minY + 10))
                window.orderFrontRegardless()
                try await Task.sleep(for: .seconds(1))
                try #require(window.occlusionState.contains(.visible))
                let connection = try #require(front.connection)
                let metrics = try #require(connection.desktopTiming)
                metrics.endPresentationInterval()
                // A blocked listener falls back after the handshake deadline.
                // Normal user input continues on ADB throughout negotiation.
                if env["METALCAST_EXPECT_DIRECT"] != nil {
                    let timeout = ContinuousClock.now + .seconds(4)
                    while metrics.report().direct == nil && ContinuousClock.now < timeout {
                        try await Task.sleep(for: .milliseconds(30))
                    }
                }
                let initialLink = metrics.report().direct
                print("[Bench] direct=\(String(describing: initialLink))")
                if let expected = env["METALCAST_EXPECT_DIRECT"] {
                    try #require(initialLink == (expected == "1"))
                }
                var press = [Double](), release = [Double]()
                for i in 0..<32 {
                    try #require(window.occlusionState.contains(.visible))
                    try #require(front.canControl && front.displayID == id && front.foregroundApp?.id == probe.id)
                    let original = try #require(white() as Bool?)
                    _ = observer.take()
                    let beforeFrames = front.receivedVideo.frames
                    let beforeDecoded = controller.testFrameID
                    let down = DesktopTiming.now
                    view.mouseDown(with: try event(.leftMouseDown, i))
                    try await Task.sleep(for: .milliseconds(45))
                    let up = DesktopTiming.now
                    view.mouseUp(with: try event(.leftMouseUp, i))
                    var shown: Int64?
                    while DesktopTiming.now - up < 1_200_000 && shown == nil {
                        try await Task.sleep(for: .milliseconds(4))
                        shown = observer.take().first { $0.time >= up && $0.white != original }?.time
                    }
                    if shown == nil {
                        let diag = metrics.report()
                        print("[Stall] tap=\(i) visible=\(window.occlusionState.contains(.visible)) decodedChange=\(white() == !original) received=\(front.receivedVideo.frames - beforeFrames) decoded=\(controller.testFrameID - beforeDecoded) direct=\(String(describing: diag.direct)) replies=\(String(describing: diag.rtt)) samples=\(diag.samples.count) shown=\(diag.visible.count)")
                    }
                    let stamp = try #require(shown)
                    press.append(Double(stamp - down) / 1000)
                    release.append(Double(stamp - up) / 1000)
                    try await Task.sleep(for: .milliseconds(110))
                }
                DesktopInteractionProbe.summary("down", press)
                DesktopInteractionProbe.summary("up", release)
                DesktopInteractionProbe.stages("up", metrics.report().visible.filter { $0.kind == .up })
                var lags = [Double]()
                for round in 0..<3 {
                    try #require(window.occlusionState.contains(.visible))
                    try #require(front.canControl && front.displayID == id && front.foregroundApp?.id == probe.id)
                    _ = observer.take()
                    let beforeFrames = front.receivedVideo.frames
                    let beforeDecoded = controller.testFrameID
                    var moves = [Int: Int64]()
                    view.mouseDown(with: try event(.leftMouseDown, 48, marker: 48))
                    let base = ContinuousClock.now
                    for pos in 49...208 {
                        try await Task.sleep(until: base + .microseconds((pos - 48) * 12_500), clock: .continuous)
                        moves[pos] = DesktopTiming.now
                        view.mouseDragged(with: try event(.leftMouseDragged, pos, marker: pos))
                        if round == 1 && pos == 109 && env["METALCAST_INTERRUPT_DIRECT"] == "1" {
                            connection.interruptDirectInputForTest()
                        }
                    }
                    try await Task.sleep(for: .milliseconds(45))
                    view.mouseUp(with: try event(.leftMouseUp, 209, marker: 208))
                    try await Task.sleep(for: .milliseconds(450))
                    var last = 48
                    var count = 0
                    for frame in observer.take() {
                        guard let sent = moves[frame.position], sent <= frame.time, frame.position != last else { continue }
                        try #require(frame.position > last)
                        last = frame.position
                        lags.append(Double(frame.time - sent) / 1000)
                        count += 1
                    }
                    print("[Bench] drag round=\(round) distinct=\(count) last=\(last)")
                    if last != 208 {
                        let diag = metrics.report()
                        print("[Stall] drag=\(round) visible=\(window.occlusionState.contains(.visible)) received=\(front.receivedVideo.frames - beforeFrames) decoded=\(controller.testFrameID - beforeDecoded) direct=\(String(describing: diag.direct)) replies=\(String(describing: diag.rtt)) samples=\(diag.samples.count) shown=\(diag.visible.count)")
                    }
                    try #require(last == 208 && count > 20)
                }
                DesktopInteractionProbe.summary("drag", lags)
                let report = metrics.report()
                DesktopInteractionProbe.stages("drag", report.visible.filter { $0.kind == .drag })
                print("[Bench] finalDirect=\(String(describing: report.direct))")
                if initialLink == true { try #require(report.direct == (env["METALCAST_INTERRUPT_DIRECT"] != "1")) }
                print("[Bench] lost=\(report.timeouts) rejected=\(report.rejected)")
                try #require(report.timeouts == 0 && report.rejected == 0)
                window.orderOut(nil)
                root.requestUserStop()
                await root.cleanupTask?.value
                try await Task.sleep(for: .seconds(2))
                let after = try await displays(device)
                try #require(after.main == before.main && after.used.isDisjoint(with: packages))
                return
            }
            if env["METALCAST_REFRESH_TEST"] == "1" {
                try #require(front.canControl && front.foregroundApp?.id == probe.id && front.displayID == id)
                let rect = view.inputController.videoRect(in: view.bounds.size)
                let trigger = CGPoint(x: rect.minX + rect.width * 0.2, y: rect.minY + rect.height * 0.2)
                try #require(view.inputController.handleMouseDown(at: trigger, in: view.bounds.size))
                view.inputController.handleMouseUp(at: trigger, in: view.bounds.size)
                try await Task.sleep(for: .seconds(1))
                let begin = ProcessInfo.processInfo.systemUptime
                let initialFrames = front.receivedVideo.frames
                let initialDecoded = controller.testFrameID
                try await Task.sleep(for: .seconds(6))
                let elapsed = ProcessInfo.processInfo.systemUptime - begin
                let fps = Double(front.receivedVideo.frames - initialFrames) / elapsed
                let decoded = Double(controller.testFrameID - initialDecoded) / elapsed
                print("[Refresh] display=\(id) limit=\(front.options.selectedFps) video_fps=\(fps) decoded_fps=\(decoded)")
                let minimum = Double(env["METALCAST_MIN_FPS"] ?? "0") ?? 0
                #expect(fps >= minimum && decoded >= minimum && front.displayID == id)
                try await Task.sleep(for: .seconds(2))
            }
            for switching in single ? [false] : [false, true] {
                var responses = [Int]()
                var downCost = [Double]()
                for i in 0..<16 {
                    if switching, let other {
                        canvas.activate(other)
                        try await Task.sleep(for: .milliseconds(850))
                        try #require(front.desktopEncoder.requested == .background)
                    }
                    try #require(front.canControl && front.displayID == id && front.foregroundApp?.id == probe.id)
                    let point = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                    for offset in (0..<6).reversed() {
                        view.inputController.desktopMouse(.hover, at: .init(x: point.x + CGFloat(offset), y: point.y), in: view.bounds.size)
                        try await Task.sleep(for: .milliseconds(12))
                    }
                    let old = try #require(white() as Bool?)
                    let down = try event(.leftMouseDown, i)
                    #expect(view.acceptsFirstMouse(for: down))
                    let begin = ProcessInfo.processInfo.systemUptime
                    view.mouseDown(with: down)
                    downCost.append((ProcessInfo.processInfo.systemUptime - begin) * 1000)
                    try await Task.sleep(for: .milliseconds(45))
                    view.mouseUp(with: try event(.leftMouseUp, i))
                    try #require(root.activePane === front)
                    while white() != !old && ProcessInfo.processInfo.systemUptime - begin < 1.5 {
                        try await Task.sleep(for: .milliseconds(3))
                    }
                    if white() == !old {
                        responses.append(Int((ProcessInfo.processInfo.systemUptime - begin) * 1000))
                    }
                    try await Task.sleep(for: .milliseconds(160))
                }
                let sorted = responses.sorted()
                print("[Clicks] switched=\(switching) success=\(sorted.count)/16 down_us=\(downCost.map { Int($0 * 1000) }.sorted()) response_ms=\(sorted)")
                #expect(sorted.count == 16)
            }
            // Send the next press before the previous response is necessarily
            // visible. Check every decoded transition, not just the final color.
            var color = try #require(white() as Bool?)
            var transitions = 0
            var nextPress = ContinuousClock.now
            var release: ContinuousClock.Instant?
            var sent = 0
            let deadline = nextPress + .seconds(5)
            while ContinuousClock.now < deadline {
                let now = ContinuousClock.now
                if let due = release, now >= due {
                    view.mouseUp(with: try event(.leftMouseUp, sent))
                    release = nil
                } else if sent < 12, release == nil, now >= nextPress {
                    try #require(front.canControl && front.displayID == id && front.foregroundApp?.id == probe.id)
                    sent += 1
                    view.mouseDown(with: try event(.leftMouseDown, sent))
                    release = now + .milliseconds(45)
                    nextPress = now + .milliseconds(150)
                }
                if let value = white(), value != color {
                    transitions += 1
                    color = value
                }
                if sent == 12 && release == nil && transitions == 12 { break }
                try await Task.sleep(for: .milliseconds(3))
            }
            print("[Clicks] burst sent=\(sent) transitions=\(transitions)")
            #expect(sent == 12 && transitions == 12 && release == nil)

            func dragMarker() -> Int? {
                guard let frame = controller.latestTestFrame, CVPixelBufferGetPlaneCount(frame) == 2,
                      CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
                defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
                guard let pixels = CVPixelBufferGetBaseAddressOfPlane(frame, 0) else { return nil }
                let row = CVPixelBufferGetHeightOfPlane(frame, 0) / 4 * CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
                let width = CVPixelBufferGetWidthOfPlane(frame, 0)
                var result = 0
                for i in 0..<8 {
                    let x = (2 * i + 1) * width / 16
                    if pixels.load(fromByteOffset: row + x, as: UInt8.self) > 128 { result |= 1 << i }
                }
                return result
            }
            // A unique code per input lets us match visible positions even if
            // Android or the renderer coalesced some intermediate moves.
            if presentDrag {
                // Keep the rapid tap test hidden. Show one isolated click and a drag.
                front.connection?.desktopTiming?.endPresentationInterval()
                let screen = try #require(NSScreen.main)
                window.ignoresMouseEvents = true
                window.level = .floating
                window.setFrameOrigin(.init(x: screen.visibleFrame.maxX - window.frame.width - 10,
                                            y: screen.visibleFrame.minY + 10))
                window.orderFrontRegardless()
            }
            try await Task.sleep(for: .seconds(1))
            try #require(front.canControl && front.displayID == id && front.foregroundApp?.id == probe.id)
            if presentDrag {
                let original = try #require(white() as Bool?)
                view.mouseDown(with: try event(.leftMouseDown, 47))
                try await Task.sleep(for: .milliseconds(45))
                view.mouseUp(with: try event(.leftMouseUp, 47))
                try await Task.sleep(for: .milliseconds(650))
                try #require(white() == !original)
                let shown = try #require(front.connection?.desktopTiming?.report().visible.last { $0.kind == .up })
                print("[Present] release_ms=\(shown.total) stages=\(shown)")
            }
            let start = ProcessInfo.processInfo.systemUptime
            var times = [Int: Double]()
            var samples = [Int]()
            var last = 48
            var reversed = 0
            var next = 49
            view.mouseDown(with: try event(.leftMouseDown, 48, marker: 48))
            while ProcessInfo.processInfo.systemUptime - start < 5 {
                let now = ProcessInfo.processInfo.systemUptime
                if next <= 208 && now - start >= Double(next - 48) / 80 {
                    times[next] = now
                    view.mouseDragged(with: try event(.leftMouseDragged, next, marker: next))
                    next += 1
                } else if next == 209 && now - start >= 2.05 {
                    view.mouseUp(with: try event(.leftMouseUp, next, marker: 208))
                    next += 1
                }
                if let position = dragMarker(), position != last, let submitted = times[position] {
                    if position < last { reversed += 1 }
                    samples.append(Int((now - submitted) * 1000))
                    last = position
                }
                if next == 210 && last == 208 { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            samples.sort()
            print("[Drag] positions=\(samples.count) last=\(last) reversed=\(reversed) response_ms=\(samples)")
            #expect(samples.count >= 10 && reversed == 0 && last == 208 && next == 210)
            try await Task.sleep(for: .milliseconds(350))
            let timing = try #require(front.connection?.desktopTiming?.report())
            if presentDrag {
                window.orderOut(nil)
                let frames = timing.visible.filter { $0.kind == .drag }.sorted { $0.total < $1.total }
                try #require(frames.count >= 4)
                let median = (frames[(frames.count - 1) / 2].total + frames[frames.count / 2].total) / 2
                print("[Present] drag=\(frames.count) p50=\(median) p95=\(frames[(frames.count * 95 - 1) / 100].total) max=\(frames[frames.count - 1].total)")
            }
            print("[Trace] enabled=\(timing.supported) ack=\(String(describing: timing.rtt)) lost=\(timing.timeouts) rejected=\(timing.rejected) merged=\(timing.merged)")
            for kind in [DesktopTiming.Kind.up, .drag] {
                let matched = timing.samples.filter { $0.kind == kind }.sorted { $0.total < $1.total }
                if let slow = matched.last {
                    let p95 = matched[(matched.count * 95 - 1) / 100]
                    print("[Trace] \(kind.rawValue) n=\(matched.count) p50=\(matched[matched.count / 2].total) p95=\(p95.total) max=\(slow.total) slow=\(slow)")
                }
                #expect(matched.count >= 4)
            }
            #expect(timing.supported && timing.rejected == 0 && timing.timeouts == 0)
            root.requestUserStop()
            await root.cleanupTask?.value
            try await Task.sleep(for: .seconds(2))
            let after = try await displays(device)
            #expect(after.main == before.main && after.used.isDisjoint(with: packages))
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 20)
            throw error
        }
    }
}
#endif
