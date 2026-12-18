import AppKit
import Testing
@testable import MetalCastApp
@testable import MetalCastCore

@MainActor
@Suite("Remote desktop")
struct RemoteDesktopTests {
    private let phone = ADBDevice(serial: "desktop", state: .device, transportId: "42")
    private let first = AndroidApp(packageName: "app.first", name: "First", isSystem: false)!
    private let second = AndroidApp(packageName: "app.second", name: "Second", isSystem: true)!
    private let work = AndroidApp(packageName: "app.first", name: "Work", isSystem: false, space: .work(user: 10, parent: 0))!

    @Test("Fully covered content pauses, but even narrow gaps remain live")
    func occlusion() {
        let video = CGRect(x: 10, y: 10, width: 80, height: 80)
        let left = CGRect(x: 0, y: 0, width: 50, height: 100)
        let top = CGRect(x: 40, y: 0, width: 80, height: 50)
        let bottom = CGRect(x: 50, y: 50, width: 45, height: 45)
        #expect(!DesktopVisibility.covered(video, by: []))
        #expect(!DesktopVisibility.covered(video, by: [left, top]))
        #expect(!DesktopVisibility.covered(video, by: [left, top, bottom.offsetBy(dx: 1, dy: 0)]))
        #expect(!DesktopVisibility.covered(video, by: [bottom.offsetBy(dx: 0, dy: 1), top, left]))
        #expect(DesktopVisibility.covered(video, by: [left, top, bottom]))
        #expect(DesktopVisibility.covered(video, by: [bottom, left, top]))
        #expect(DesktopVisibility.covered(video, by: [video]))
    }

    @Test("Short occlusions preserve references and suspended streams only resume at a key frame")
    func desktopDecode() {
        let gate = DesktopVideoGate()
        let start = ContinuousClock.now
        func permits(_ milliseconds: Int, key: Bool = false, config: Bool = false) -> Bool {
            gate.accepts(config: config, keyFrame: key, now: start + .milliseconds(milliseconds))
        }
        #expect(!gate.setSuspended(true, now: start))
        #expect(permits(499))
        #expect(!gate.setSuspended(false, now: start + .milliseconds(500)))
        #expect(permits(700))
        #expect(!gate.setSuspended(true, now: start + .seconds(1)))
        #expect(!gate.setSuspended(true, now: start + .milliseconds(1400)))
        #expect(permits(1500, config: true))
        #expect(!permits(1500, key: true))
        #expect(!permits(1600))
        #expect(gate.setSuspended(false, now: start + .seconds(2)))
        #expect(!gate.setSuspended(false, now: start + .seconds(2)))
        #expect(!permits(2001))
        #expect(permits(2002, config: true))
        #expect(!permits(2003))
        #expect(permits(2004, key: true))
        #expect(permits(2005))
        #expect(!gate.setSuspended(true, now: start + .seconds(3)))
        #expect(!gate.setSuspended(false, now: start + .seconds(5)))
        // A second suspension can swallow the first wake-up's key frame.
        #expect(!gate.setSuspended(true, now: start + .seconds(6)))
        #expect(!permits(6600))
        #expect(gate.setSuspended(false, now: start + .seconds(7)))
        #expect(!gate.setSuspended(true, now: start + .seconds(7)))
        #expect(!permits(7700, key: true))
        #expect(gate.setSuspended(false, now: start + .seconds(8)))
        #expect(!permits(8100))
        #expect(permits(8200, key: true))
    }

    @Test("Only a desktop server advertising encoder v1 receives rate commands")
    func desktopEncoderProtocol() throws {
        let server = try #require(ScrcpyServer.bundled())
        let stock = server.stock.path
        let desktop = server.desktop.path
        #expect(stock.hasSuffix("/scrcpy-server"))
        #expect(desktop.hasSuffix("/desktop-server.jar"))
        let encoder = DesktopEncoder()
        var packets = [Data]()
        let send: @MainActor (ControlMessage) -> Void = { packets.append($0.serialize()) }
        encoder.update(.minimized, needsKeyFrame: false, send: send)
        encoder.update(.foreground, needsKeyFrame: true, send: send)
        #expect(packets == [Data([17])])
        #expect(!encoder.receive("[server] INFO: MetalCast desktop enc"))
        #expect(encoder.receive("oder v1 ready\n[server] INFO: New display"))
        #expect(encoder.supported)
        for (index, state) in [DesktopVisibility.foreground, .background, .occluded, .minimized].enumerated() {
            let command = ControlMessage.desktopVideo(state.encoderMode)
            #expect(command.serialize() == Data([UInt8(0x80 + index)]))
            #expect(!AppProjection(app: first).permits(command))
        }
        encoder.update(.background, needsKeyFrame: true, send: send)
        #expect(packets == [Data([17]), Data([0x81])])
        #expect(encoder.receive("[server] WARN: MetalCast desktop encoder v1 disabled\n"))
        encoder.update(.foreground, needsKeyFrame: true, send: send)
        #expect(packets.last == Data([17]) && !encoder.supported)
    }

    @Test("Desktop motion coalesces hover and drag bursts without crossing button boundaries")
    func desktopMotionOrdering() async throws {
        let motion = DesktopMotion()
        var sent = [Int]()
        let now = ContinuousClock.now + .seconds(1)
        for i in 0..<40 { motion.submit(.hover, now: now) { sent.append(i) } }
        #expect(sent == [0])
        motion.finish()
        sent.append(100) // down
        for i in 101...130 { motion.submit(.drag, now: now) { sent.append(i) } }
        motion.finish()
        sent.append(200) // up
        #expect(sent == [0, 100, 101, 130, 200])
        motion.submit(.hover) { sent.append(300) }
        motion.submit(.hover) { sent.append(301) }
        // Other AppKit suites share the main actor. Wait for delivery, not a
        // specific scheduling order between two sleeping tasks.
        let deadline = ContinuousClock.now + .seconds(3)
        while sent.last != 301 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(sent == [0, 100, 101, 130, 200, 300, 301])
    }

    @Test("Quick focus changes cancel downgrades and waking triggers exactly one refresh")
    func desktopEncoderPacing() async {
        let encoder = DesktopEncoder()
        _ = encoder.receive("[server] INFO: MetalCast desktop encoder v1 ready\n")
        var packets = [Data]()
        let send: @MainActor (ControlMessage) -> Void = { packets.append($0.serialize()) }
        encoder.update(.background, needsKeyFrame: false, send: send)
        encoder.update(.foreground, needsKeyFrame: false, send: send)
        encoder.update(.occluded, needsKeyFrame: false, send: send)
        encoder.update(.minimized, needsKeyFrame: false, send: send)
        #expect(packets.isEmpty)
        await encoder.pending?.value
        #expect(packets == [Data([0x83])])
        encoder.update(.background, needsKeyFrame: true, send: send)
        encoder.update(.foreground, needsKeyFrame: false, send: send)
        encoder.update(.foreground, needsKeyFrame: false, send: send)
        #expect(packets == [Data([0x83]), Data([0x81]), Data([0x80])])
        encoder.update(.minimized, needsKeyFrame: false, send: send)
        let pending = encoder.pending
        encoder.cancel()
        await pending?.value
        #expect(packets.count == 3)
    }

    @Test("Activity polling backs off while idle or hidden")
    func desktopPolling() {
        #expect(DesktopVisibility.pollInterval(visible: true, idle: .seconds(5)) == .seconds(1))
        #expect(DesktopVisibility.pollInterval(visible: true, idle: .seconds(6)) == .seconds(4))
        #expect(DesktopVisibility.pollInterval(visible: false, idle: .zero) == .seconds(12))
    }

    @Test("Only explicit desktop displays use scrcpy flex resize packets")
    func protocolOptions() {
        let desktop = VirtualDisplaySpec(width: 1920, height: 1080, dpi: 240, flexible: true)
        let args = ADBManager.buildServerArgs(serial: phone.serial, appDisplay: true, virtualDisplay: desktop)
        for arg in ["new_display=1920x1080/240", "flex_display=true", "vd_system_decorations=false",
                    "vd_destroy_content=true", "display_ime_policy=local", "audio=false", "power_on=false",
                    "clipboard_autosync=false", "control=true"] {
            #expect(args.contains(arg))
        }
        let whole = ADBManager.buildServerArgs(serial: phone.serial, virtualDisplay: desktop)
        #expect(!whole.contains("flex_display=true"))
        let message = ControlMessage.resizeDisplay(.init(width: 1920, height: 1080))
        #expect(message.serialize() == Data([21, 0x07, 0x80, 0x04, 0x38]))
        #expect(ControlMessage.resizeDisplay(.init(width: 0, height: 720)).serialize().isEmpty)
        #expect(!AppProjection(app: first).permits(message))
        #expect(ControlMessage.resetVideo.serialize() == Data([17]))
        #expect(!AppProjection(app: first).permits(.resetVideo))
    }

    @Test("Desktop server is staged once and copied to a private classpath per pane")
    func stagedServer() {
        let host = UUID()
        for pane in [UUID(), UUID()] {
            let args = ADBManager.buildServerArgs(serial: phone.serial, transportId: "42",
                                                  desktopServer: (host, pane), appDisplay: true)
            let path = ADBManager.mirrorServerPath(id: pane)
            #expect(args.starts(with: ["-t", "42", "shell", "cp", ADBManager.mirrorServerPath(id: host),
                                       path, "&&", "CLASSPATH=" + path, "app_process"]))
        }
    }

    @Test("A single lookup resolves orientation and a device-bound personal launcher, with safe fallback")
    func desktopLaunchInfo() throws {
        let response = """
        LAUNCHER
          name=app.first.Main$Inner
          packageName=app.first
          screenOrientation=6 configChanges=0x10
        """
        let info = DesktopLaunchInfo(output: response, app: first, device: phone)
        #expect(info.orientation == .landscape)
        #expect(info.launcher(for: first, on: phone)?.component == "app.first/app.first.Main$Inner")
        #expect(info.launcher(for: second, on: phone) == nil)
        #expect(info.launcher(for: work, on: phone) == nil)
        let peer = ADBDevice(serial: phone.serial, state: .device, transportId: "99")
        #expect(info.launcher(for: first, on: peer) == nil)
        for invalid in ["screenOrientation=6", "INFO\nname=.Bad arg\npackageName=app.first",
                        "LAUNCHER\nname=.Main\npackageName=app.second", "INVALID\nname=.Main\npackageName=app.first"] {
            let fallback = DesktopLaunchInfo(output: invalid, app: first, device: phone)
            #expect(fallback.launcher(for: first, on: phone) == nil)
        }
        let saved = DesktopSessionWindow(appID: "u7:app.first", minimized: false, name: "First", isSystem: false)
        #expect(saved.cachedApp(user: 7)?.space == .personal(7))
        #expect(saved.cachedApp(user: 0) == nil && saved.cachedApp(user: 1) == nil)
        #expect(DesktopSessionWindow(appID: first.id, minimized: false).cachedApp(user: 0) == nil)
    }

    @Test("Landscape defaults, arbitrary aspect ratios, pixel alignment and long-edge cap")
    func size() {
        let desktop = DesktopConfiguration(longEdge: 1920, dpi: 240)
        let options = desktop.applying(to: AppMirrorOptions())
        #expect(options.displaySettings.oriented == DisplaySize(width: 1920, height: 1080))
        #expect(options.displaySettings.source == .virtual && options.displaySettings.dpi == 240)
        #expect(options.layout?.dock == .bottom && options.layout?.toolbar == .shown)
        #expect(desktop.resolution(for: .init(width: 2560, height: 1440)) == DisplaySize(width: 1920, height: 1080))
        #expect(desktop.resolution(for: .init(width: 805, height: 607)) == DisplaySize(width: 800, height: 600))
        #expect(desktop.resolution(for: .init(width: 1080, height: 2160)) == DisplaySize(width: 960, height: 1920))
        #expect(desktop.resolution(for: .zero) == nil)
        #expect(!DesktopConfiguration(longEdge: 0).isValid)
        #expect(!DesktopConfiguration(dpi: 0).isValid)
    }

    @Test("Only counts for this user cross the ADB boundary, with user changes rejected")
    func desktopBadges() throws {
        let script = """
        am() { echo 7; }
        cmd() {
            [ "$*" = "notification list" ] || return 1
            printf '%s\\n' '7|app.first|31|private-tag|123' '0|app.second|1|private|8' '7|app.first|82|hidden|123' '17|app.second|2|null|12'
        }
        \(ADBManager.desktopBadgeCommand(user: 7))
        """
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = ["-c", script]
        task.standardOutput = output
        try task.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        #expect(task.terminationStatus == 0)
        #expect(text.split(whereSeparator: \.isWhitespace) == ["7", "2", "app.first", "7"])
        #expect(try ADBManager.parseDesktopBadges(text, user: 7) == ["app.first": 2])
        #expect(try ADBManager.parseDesktopBadges("7\n7", user: 7).isEmpty)
        #expect(throws: ADBError.self) { try ADBManager.parseDesktopBadges(text, user: 0) }
        #expect(throws: ADBError.self) { try ADBManager.parseDesktopBadges("7\n1 app.first\n0", user: 7) }
        #expect(throws: ADBError.self) { try ADBManager.parseDesktopBadges("7", user: 7) }
    }

    @Test("Dock favorites and appearance persist for one device and user, events never persist")
    func desktopPreferences() async throws {
        let suite = "MetalCast.DesktopPreferences.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let peer = ADBDevice(serial: "other", state: .device, transportId: "55")
        manager.applyDeviceList([phone, peer], generation: 1)
        try #require(manager.startDesktop(on: phone) && manager.startDesktop(on: peer))
        let root = try #require(manager.desktop(for: phone))
        let other = try #require(manager.desktop(for: peer))
        let desktop = DesktopWorkspace(root: root, owner: manager, user: 0)
        desktop.setWindowShape(.landscape, for: first)
        desktop.setWindowShape(.portrait, for: work)
        #expect(desktop.windowShape(for: work) == .automatic)
        desktop.pin(first)
        desktop.pin(work)
        desktop.pin(second)
        #expect(desktop.pinned == [first.id, second.id])
        desktop.movePin(second.id, by: -1)
        desktop.movePin(first.id, by: 1)
        #expect(desktop.pinned == [second.id, first.id] && desktop.dockApps.isEmpty)
        desktop.showIcons = false
        desktop.backdrop = .dusk
        desktop.magnify = false
        desktop.record("Warning", "Local only", symbol: "bell")
        #expect(desktop.unread && desktop.events.count == 2)
        desktop.clear(desktop.events.first?.id)
        #expect(!desktop.unread && desktop.events.count == 1)
        desktop.quiet = true
        for i in 0..<50 { desktop.record("Activity", "\(i)", symbol: "macwindow") }
        #expect(desktop.events.count == 40 && desktop.events.last?.detail == "10")
        desktop.quiet = false
        #expect(!desktop.unread)
        let restored = DesktopWorkspace(root: root, owner: manager, user: 0)
        #expect(restored.pinned == desktop.pinned && restored.events.count == 1)
        #expect(restored.backdrop == .dusk && !restored.showIcons && !restored.magnify)
        #expect(restored.windowShape(for: first) == .landscape && restored.windowShape(for: second) == .automatic)
        restored.pin(first)
        #expect(restored.pinned == [second.id])
        for isolated in [DesktopWorkspace(root: root, owner: manager, user: 1),
                         DesktopWorkspace(root: other, owner: manager, user: 0)] {
            #expect(isolated.windowShape(for: first) == .automatic)
            #expect(isolated.pinned.isEmpty && isolated.backdrop == .coast && isolated.magnify && isolated.showIcons)
        }
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("App frames survive a fresh desktop and stay scoped to device, Android user and orientation")
    func savedDesktopFrames() async throws {
        let suite = "MetalCast.SavedFrames.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let peer = ADBDevice(serial: "other", state: .device, transportId: "55")
        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([phone, peer], generation: 1)
        try #require(manager.startDesktop(on: phone))
        let root = try #require(manager.desktop(for: phone))
        let workspace = DesktopWorkspace(root: root, owner: manager, user: 0)
        let portrait = DesktopWindowPlacement(frame: CGRect(x: 58, y: 82, width: 227, height: 432))
        let wide = DesktopWindowPlacement(frame: CGRect(x: 32, y: 20, width: 642, height: 392), maximized: true)
        let free = DesktopWindowPlacement(frame: CGRect(x: 85, y: 127, width: 520, height: 420), snappedRight: false)
        workspace.savePlacement(portrait, for: first, aspect: 9.0 / 16)
        workspace.savePlacement(wide, for: first, aspect: 16.0 / 9)
        workspace.savePlacement(free, for: second, aspect: nil)
        workspace.savePlacement(.init(frame: .zero), for: first, aspect: 9.0 / 16)
        workspace.savePlacement(free, for: work, aspect: nil)
        await manager.stopAllAndAwaitCleanup()
        let nextManager = SessionManager(defaults: try #require(UserDefaults(suiteName: suite))) { _ in }
        nextManager.applyDeviceList([phone, peer], generation: 1)
        try #require(nextManager.startDesktop(on: phone) && nextManager.startDesktop(on: peer))
        let nextRoot = try #require(nextManager.desktop(for: phone))
        let otherRoot = try #require(nextManager.desktop(for: peer))
        let restored = DesktopWorkspace(root: nextRoot, owner: nextManager, user: 0)
        #expect(restored.windowPlacement(for: first, aspect: 9.0 / 16) == portrait)
        #expect(restored.windowPlacement(for: first, aspect: 16.0 / 9) == wide)
        #expect(restored.windowPlacement(for: first, aspect: nil) == nil)
        #expect(restored.windowPlacement(for: second, aspect: nil) == free)
        #expect(restored.windowPlacement(for: work, aspect: nil) == nil)
        let otherDevice = DesktopWorkspace(root: otherRoot, owner: nextManager, user: 0)
        let otherUser = DesktopWorkspace(root: nextRoot, owner: nextManager, user: 7)
        let samePackage = try #require(AndroidApp(packageName: first.packageName, name: "First", isSystem: false, space: .personal(7)))
        #expect(otherDevice.windowPlacement(for: first, aspect: 9.0 / 16) == nil)
        #expect(otherUser.windowPlacement(for: samePackage, aspect: 9.0 / 16) == nil)
        await nextManager.stopAllAndAwaitCleanup()
    }

    @Test("Desktop sessions keep stacking across interruptions and isolate accounts, devices and opt-out")
    func savedDesktopSession() async throws {
        let suite = "MetalCast.DesktopSession.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let peer = ADBDevice(serial: "other", state: .device, transportId: "55")
        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([phone, peer], generation: 1)
        try #require(manager.startDesktop(on: phone) && manager.startDesktop(on: peer))
        let root = try #require(manager.desktop(for: phone))
        let other = try #require(manager.desktop(for: peer))
        func reload() -> DesktopWorkspace { DesktopWorkspace(root: root, owner: manager, user: 0) }
        let front = DesktopSessionWindow(appID: second.id, minimized: false)
        let back = DesktopSessionWindow(appID: first.id, minimized: true)
        let original = reload()
        #expect(original.reopenWindows && original.pendingWindows.isEmpty)
        original.saveSession([front, back, front])
        let restored = reload()
        #expect(restored.pendingWindows == [front, back])
        #expect(DesktopWorkspace(root: root, owner: manager, user: 7).pendingWindows.isEmpty)
        #expect(DesktopWorkspace(root: other, owner: manager, user: 0).pendingWindows.isEmpty)
        // Closing while loading must preserve the queue. A manual open/close
        // must remove that app from the queue even before its turn.
        restored.saveSession([])
        #expect(reload().pendingWindows == [front, back])
        restored.cancelPendingOpen(second)
        restored.saveSession([])
        #expect(reload().pendingWindows == [back])
        restored.cancelPendingOpen(first)
        restored.saveSession([])
        #expect(reload().pendingWindows.isEmpty)
        restored.saveSession([front, back])
        let disabled = reload()
        disabled.reopenWindows = false
        disabled.saveSession([back])
        #expect(disabled.pendingWindows.isEmpty && !reload().reopenWindows)
        #expect(reload().pendingWindows.isEmpty)
        #expect(DesktopWorkspace(root: other, owner: manager, user: 0).reopenWindows)
        disabled.reopenWindows = true
        #expect(reload().pendingWindows.isEmpty)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Out-of-order pane attachment keeps saved stacking and respects explicit focus",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func concurrentRestoreOrder() async throws {
        _ = NSApplication.shared
        let suite = "MetalCast.RestoreOrder.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for manual in [false, true] {
            let manager = SessionManager(defaults: defaults) { _ in }
            manager.applyDeviceList([phone], generation: 1)
            try #require(manager.startDesktop(on: phone))
            let root = try #require(manager.desktop(for: phone))
            let workspace = DesktopWorkspace(root: root, owner: manager, user: 0)
            let canvas = DesktopCanvas(root: root, workspace: workspace)
            canvas.setFrameSize(.init(width: 960, height: 600))
            func prepare(_ app: AndroidApp) -> MirrorSession {
                let pane = MirrorSession(device: phone, generation: 1, options: .init(),
                                         projection: .init(app: app, screen: .desktop(.init(mode: .windows))),
                                         initiallyMuted: true, owner: manager)
                pane.desktopParent = root
                root.desktopChildren.append(pane)
                canvas.prepare(pane, restoring: .init(appID: app.id, minimized: false))
                return pane
            }
            let front = prepare(first), back = prepare(second)
            canvas.attach(back, video: MirrorMTKView(frame: .zero))
            #expect(root.activePane === back)
            if !manual {
                canvas.saveSession()
                let replay = DesktopWorkspace(root: root, owner: manager, user: 0)
                #expect(replay.pendingWindows.map(\.appID) == [first.id, second.id])
            } else {
                canvas.activate(back)
            }
            canvas.attach(front, video: MirrorMTKView(frame: .zero))
            let expected = manual ? back : front
            #expect(root.activePane === expected)
            #expect(canvas.subviews.last === canvas.pane(for: expected))
            canvas.saveSession()
            let saved = DesktopWorkspace(root: root, owner: manager, user: 0)
            #expect(saved.pendingWindows.map(\.appID) == (manual ? [second.id, first.id] : [first.id, second.id]))
            let other = manual ? front : back
            let above = try #require(canvas.pane(for: expected))
            let below = try #require(canvas.pane(for: other))
            above.place(below.frame)
            canvas.updateVisibility()
            #expect(expected.desktopVisibility == .foreground && other.desktopVisibility == .occluded)
            above.place(below.frame.offsetBy(dx: 10, dy: 0))
            canvas.updateVisibility()
            #expect(other.desktopVisibility == .background)
            canvas.minimize(other)
            #expect(other.desktopVisibility == .minimized && expected.desktopVisibility == .foreground)
            canvas.toggleDesktop()
            #expect(expected.desktopVisibility == .minimized && root.desktopPollInterval == .seconds(12))
            canvas.toggleDesktop()
            #expect(expected.desktopVisibility == .foreground && other.desktopVisibility == .minimized)
            #expect(root.desktopPollInterval == .seconds(1))
            await manager.stopAllAndAwaitCleanup()
        }
    }

    @Test("A failed stream releases a restore slot and three panes share one server upload",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func boundedRestore() async throws {
        _ = NSApplication.shared
        let suite = "MetalCast.BoundedRestore.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let exe = dir.appendingPathComponent("mock-adb")
        // Fail the inventory read and then each stream's reverse tunnel. The
        // saved targets must still be attempted without a full catalog.
        let script = """
        #!/bin/sh
        shift 2
        echo "$*" >> "\(dir.path)/commands"
        case "$*" in
          "-t 42 shell am get-current-user") echo 0 ;;
          "-t 42 push "*|"-t 42 shell rm "*) exit 0 ;;
          *list_encoders=true) echo '    --video-codec=h264 --video-encoder=OMX.google.h264.encoder' ;;
          *"screenOrientation="*) echo 'screenOrientation=1' ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: adb) { _ in }
        manager.applyDeviceList([phone], generation: 1)
        try #require(manager.startDesktop(on: phone))
        let root = try #require(manager.desktop(for: phone))
        // Switching the version must not change an already reserved desktop
        // or the classpath shared by its concurrently restoring children.
        let original = try #require(root.server)
        #expect(original.version == .current)
        manager.useLegacyScrcpy = true
        let nextManager = SessionManager(defaults: defaults, appService: adb) { _ in }
        #expect(nextManager.scrcpyServer?.version == .legacy)
        let packages = ["app.a", "app.b", "app.c"]
        let workspace = DesktopWorkspace(root: root, owner: manager, user: 0)
        workspace.saveSession(packages.map { .init(appID: $0, minimized: false, name: $0, isSystem: false) })
        var peak = 0
        var attempts: [String] = []
        let observer = root.$desktopChildren.sink { panes in
            peak = max(peak, panes.filter { $0.phase == .starting }.count)
            for pane in panes {
                #expect(pane.server == original)
                if let id = pane.projection?.app.id, !attempts.contains(id) { attempts.append(id) }
            }
        }
        await root.launch(presentWindow: false)
        observer.cancel()
        #expect(peak == 2 && attempts == packages)
        #expect(root.canControl && root.desktopPanes.isEmpty)
        await manager.stopAllAndAwaitCleanup()
        let path = ADBManager.mirrorServerPath(id: root.id)
        let commands = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
        #expect(commands.filter { $0.contains(" push ") && $0.hasSuffix(path) }.count == 1)
        #expect(commands.contains { $0.hasSuffix("push " + original.desktop.path + " " + path) })
        #expect(commands.contains { $0.contains("Server 5.1 list_encoders=true") })
        #expect(commands.filter { $0.contains(" rm -f ") && $0.hasSuffix(path) }.count == 1)
    }

    @Test("Clamping, maximize and snap leave the user's preferred window frame intact")
    func preferredWindowFrame() {
        let large = CGRect(x: 6, y: 6, width: 1130, height: 680)
        let small = CGRect(x: 6, y: 6, width: 548, height: 272)
        let frame = CGRect(x: 783, y: 73, width: 290, height: 544)
        let ratio: CGFloat = 9.0 / 16
        var placement = DesktopWindowPlacement(frame: frame)
        #expect(small.contains(placement.displayedFrame(aspect: ratio, in: small)))
        #expect(placement.displayedFrame(aspect: ratio, in: large) == frame)
        placement.maximized = true
        #expect(placement.displayedFrame(aspect: ratio, in: large).height == large.height)
        placement.maximized = false
        #expect(placement.displayedFrame(aspect: ratio, in: large) == frame)
        placement.snappedRight = true
        #expect(placement.displayedFrame(aspect: ratio, in: small).minX > small.midX)
        #expect(placement.frame == frame)
        var occupied = [CGRect]()
        for _ in 0..<4 {
            let next = DesktopGeometry.initialFrame(aspect: ratio, in: large, occupied: occupied)
            #expect(large.contains(next) && !occupied.contains(next))
            occupied.append(next)
        }
    }

    @Test("App switcher contains only launchable apps in the current Android user and one screen")
    func launcher() throws {
        let hidden = try #require(AndroidApp(packageName: "app.hidden", name: "", isSystem: true, canLaunch: false))
        let catalog = AndroidAppCatalog(user: 0, apps: [first, second, work, hidden], launchWarning: nil, profile: .needsSetup)
        #expect(catalog.desktopApps() == [first, second])
        #expect(catalog.desktopApps(user: 10).isEmpty)
        let summary = """
        0
        Display #0 (activities from top to bottom):
          topResumedActivity=ActivityRecord{abc u0 app.main/.Main t1}
        Display #7 (activities from top to bottom):
          topResumedActivity=ActivityRecord{def u0 app.second/.Main t2}
          * Hist  #0: ActivityRecord{abc u0 app.first/.Main t3}
          * Hist  #1: ActivityRecord{123 u10 app.work/.Main t4}
        """
        let state = try DesktopActivities(summary: summary, display: 7, user: 0)
        #expect(state.foreground == "app.second")
        #expect(state.packages == ["app.first", "app.second"])
        #expect(throws: ADBError.self) { try DesktopActivities(summary: summary, display: 0, user: 0) }
        #expect(throws: ADBError.self) { try DesktopActivities(summary: summary, display: 1, user: 0) }
        #expect(throws: ADBError.self) { try DesktopActivities(summary: summary, display: 7, user: 10) }
        do {
            _ = try DesktopActivities(summary: "10\nDisplay #0 (activities from top to bottom):", display: 7, user: 0)
            Issue.record("A user switch must end the old desktop even if its display has disappeared")
        } catch ADBError.appUserChanged {}
    }

    @Test("Desktop reserves the device across app choices and reconnects, observes read-only protection and isolates other devices")
    func lifecycle() async throws {
        let suite = "MetalCast.DesktopTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let peer = ADBDevice(serial: "other", state: .device, transportId: "55")
        manager.applyDeviceList([phone, peer], generation: 1)
        let screen = AppProjection.Screen.desktop(.init(longEdge: 1920))
        let a = AppProjection(app: first, screen: screen)
        let b = AppProjection(app: second, screen: screen)
        #expect(MirrorSessionKey(phone, projection: a) == MirrorSessionKey(phone, projection: b))
        #expect(MirrorSessionKey(phone, projection: a) != MirrorSessionKey(phone, app: first))
        #expect(MirrorSessionKey(phone, projection: a) != MirrorSessionKey(phone))
        manager.startOrFocus(device: phone, projection: .init(app: work, screen: screen))
        #expect(manager.sessions.isEmpty)
        manager.preferences.setProtection(true, serial: phone.serial)
        manager.startOrFocus(device: phone, projection: a)
        #expect(manager.sessions.isEmpty)
        manager.preferences.setProtection(false, serial: phone.serial)
        manager.startOrFocus(device: phone, projection: a)
        let original = try #require(manager.desktop(for: phone))
        #expect(manager.mode(for: phone) == .desktop)
        #expect(!original.canStopProjectedApp && !original.options.clipboardAllowed && !original.options.isAudioEnabled)
        #expect(!original.options.screenOffOnStart && !original.options.keyMapEnabled)
        manager.startOrFocus(device: phone)
        manager.startOrFocus(device: phone, projection: AppProjection(app: second))
        #expect(manager.sessions.count == 1 && manager.session(for: phone, app: first) == nil)
        manager.startOrFocus(device: peer)
        manager.reconnectSingleSession(original)
        await original.cleanupTask?.value
        let restarted = try #require(manager.desktop(for: phone))
        #expect(restarted.id != original.id && restarted.projection?.screen == screen)
        #expect(restarted.options.encodingLimit == 1920)
        manager.appUserChanged(on: phone, refresh: false)
        await restarted.cleanupTask?.value
        #expect(manager.mode(for: phone) == .idle && manager.session(for: peer)?.isCurrent == true)
        await manager.stopAllAndAwaitCleanup()
    }
}

extension RemoteDesktopTests {
    @Test("A rejected app launch keeps the current desktop and its picker available",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func rejectedLaunch() async throws {
        _ = NSApplication.shared
        let suite = "MetalCast.DesktopTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let exe = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        cd "\(dir.path)" || exit 1
        shift 2
        echo "$*" >> commands
        case "$*" in
          "-t 42 get-serialno") echo desktop ;;
          "-t 42 shell am get-current-user") echo 0 ;;
          "-t 42 shell getprop ro.build.version.sdk") echo 34 ;;
          "-t 42 push "*|"-t 42 shell rm "*|"-t 42 reverse "*) exit 0 ;;
          *list_apps=true) echo 'List of apps:'; echo ' - Notes                 app.first'; echo ' * Clock                 app.second' ;;
          *list_encoders=true) echo '    --video-codec=h264 --video-encoder=OMX.google.h264.encoder' ;;
          *flex_display=true*)
              echo '[server] INFO: New display: 960x536/240 (id=14)'
              while [ ! -f finish ]; do sleep 0.05; done ;;
          "-t 42 shell pm list packages -3 "*) echo 'package:app.first versionCode:1' ;;
          "-t 42 shell pm list packages -s "*) echo 'package:app.second versionCode:2' ;;
          "-t 42 shell cmd package query-activities "*) echo 'app.first/.Main'; echo 'app.second/.Clock' ;;
          "-t 42 shell am start --user 0 --display 14 "*"app.first/"*) echo 'Starting: Intent' ;;
          "-t 42 shell am start --user 0 --display 14 "*"app.second/"*) echo 'Error: secondary display denied' >&2 ;;
          *"dumpsys activity activities"*)
              case "$*" in *"am get-current-user;"*) echo 0 ;; esac
              echo 'Display #14 (activities from top to bottom):'
              echo '  topResumedActivity=ActivityRecord{abc u0 app.first/.Main t9}' ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: adb) { _ in }
        manager.applyDeviceList([phone], generation: 1)
        do {
            let model = manager.appManager(for: phone)
            model.refresh()
            let deadline = ContinuousClock.now + .seconds(10)
            while model.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            let apps = try #require(model.catalog?.desktopApps())
            let a = try #require(apps.first { $0.id == first.id })
            let b = try #require(apps.first { $0.id == second.id })
            try #require(manager.startDesktop(on: phone, app: a, configuration: .init()))
            let mirror = try #require(manager.desktop(for: phone))
            await mirror.launch(presentWindow: false)
            let socket = try #require(mirror.connection)
            socket.onDeviceName?("Test", "h264", 960, 536)
            socket.onControlReady?()
            mirror.receiveFirstFrame()
            while !mirror.canControl && mirror.isCurrent && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(mirror.openDesktopApp(b))
            while !mirror.canControl && mirror.isCurrent && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(mirror.canControl && mirror.connection === socket && mirror.displayID == 14)
            #expect(mirror.foregroundApp == a && manager.recentAppIDs(for: phone) == [a.id])
            let commands = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
            #expect(commands.contains("app.second/.Clock") && commands.components(separatedBy: "flex_display=true").count == 2)
            #expect(!commands.contains("force-stop"))
            let controller = try #require(mirror.mirrorWindowController)
            controller.showDesktopApps()
            let sheet = try #require(controller.window?.attachedSheet)
            #expect(sheet.frame.width >= 470)
            controller.window?.endSheet(sheet)
        } catch {
            try? Data().write(to: dir.appendingPathComponent("finish"))
            await manager.stopAllAndAwaitCleanup()
            throw error
        }
        try Data().write(to: dir.appendingPathComponent("finish"))
        await manager.stopAllAndAwaitCleanup()
    }
}
extension RemoteDesktopTests {
    @Test("Only desktop windows send scrcpy mouse hover and secondary-button events")
    func pointerPackets() {
        let desktop = AppProjection(app: first, screen: .desktop(.init(mode: .windows)))
        let standard = AppProjection(app: first)
        for (action, code, pressure, button, held) in [
            (ControlMessage.MouseAction.hover, 7, 0, 0, 0), (.secondaryDown, 0, 255, 2, 2),
            (.secondaryDrag, 2, 255, 0, 2), (.secondaryUp, 1, 0, 2, 0)
        ] {
            let packet = ControlMessage.injectMouse(action: action, position: .init(x: 123, y: 42),
                                                    resolution: .init(width: 800, height: 600))
            #expect(desktop.permits(packet) && !standard.permits(packet))
            var expected = [UInt8](arrayLiteral: 2, UInt8(code))
            expected += Array(repeating: 255, count: 8)
            expected += [0, 0, 0, 123, 0, 0, 0, 42, 3, 32, 2, 88]
            expected += [UInt8(pressure), UInt8(pressure), 0, 0, 0, UInt8(button), 0, 0, 0, UInt8(held)]
            #expect(packet.serialize() == Data(expected))
        }
    }

    @Test("Launch hints, foreground requests and overrides resolve independently per pane")
    func appOrientation() throws {
        for raw in ["1", "7", "9", "12", "SCREEN_ORIENTATION_USER_PORTRAIT"] {
            #expect(DesktopOrientation(android: raw) == .portrait)
        }
        for raw in ["0", "6", "8", "11", "SCREEN_ORIENTATION_SENSOR_LANDSCAPE"] {
            #expect(DesktopOrientation(android: raw) == .landscape)
        }
        for raw in ["-1", "4", "14", "SCREEN_ORIENTATION_LOCKED", "SCREEN_ORIENTATION_UNSPECIFIED"] {
            #expect(DesktopOrientation(android: raw) == nil)
        }
        var sizing = DesktopPaneSizing(display: .init(), launch: .landscape, shape: .automatic)
        #expect(sizing.aspect == 16.0 / 9)
        sizing.requested = .portrait
        #expect(sizing.aspect == 9.0 / 16)
        sizing.shape = .landscape
        #expect(sizing.aspect == 16.0 / 9)
        sizing.shape = .free
        #expect(sizing.aspect == nil)
        let config = AppDisplaySettings(size: .init(width: 1080, height: 2400))
        let phone = DesktopPaneSizing(display: config, launch: nil, shape: .automatic)
        #expect(abs((phone.aspect ?? 0) - 0.45) < 0.001)
        let windows = DesktopConfiguration(mode: .windows)
        let resolution = try #require(windows.resolution(for: .init(width: 180, height: 320)))
        #expect(resolution.width == 544 && resolution.height == 968)
        #expect(windows.resolution(for: .init(width: 267, height: 476), paneAspect: 9.0 / 16) == resolution)
        #expect(windows.resolution(for: .init(width: 4096, height: 2304), paneAspect: 16.0 / 9) == .init(width: 2560, height: 1440))
        #expect(DesktopConfiguration().resolution(for: .init(width: 180, height: 320))?.width == 176)
    }

    @Test("A rotated page uses only the top activity's orientation on its own display")
    func foregroundOrientation() throws {
        let sample = """
        7
        Display #0 (activities from top to bottom):
          topResumedActivity=ActivityRecord{z u7 app.first/.Main t9}
          * Hist #0: ActivityRecord{z u7 app.first/.Main t9}
            requestedOrientation=SCREEN_ORIENTATION_LANDSCAPE
        Display #12 (activities from top to bottom):
          topResumedActivity=ActivityRecord{a u7 app.first/.Player t10}
          * Hist #1: ActivityRecord{a u7 app.first/.Player t10}
            overrideOrientation=SCREEN_ORIENTATION_UNSPECIFIED
            requestedOrientation=SCREEN_ORIENTATION_REVERSE_LANDSCAPE
          * Hist #0: ActivityRecord{b u7 app.first/.Main t10}
            requestedOrientation=SCREEN_ORIENTATION_PORTRAIT
        Display #13 (activities from top to bottom):
          topResumedActivity=ActivityRecord{c u7 app.second/.Reader t11}
          * Hist #0: ActivityRecord{c u7 app.second/.Reader t11}
            mRequestedOrientation=7
        Display #14 (activities from top to bottom):
          topResumedActivity=ActivityRecord{d u7 app.second/.Unknown t12}
          * Hist #0: ActivityRecord{e u7 app.second/.Old t12}
            requestedOrientation=SCREEN_ORIENTATION_PORTRAIT
        """
        let states = try DesktopActivities.snapshot(sample, displays: [0, 12, 13, 14], user: 7)
        #expect(states[0] == nil && states[12]?.requestedOrientation == .landscape)
        #expect(states[13]?.requestedOrientation == .portrait && states[14]?.requestedOrientation == nil)
    }

    @Test("Portrait and landscape panes fit, tile, rotate and resize without stretching the video")
    func proportionalLayout() throws {
        let phone: CGFloat = 9.0 / 16, wide: CGFloat = 16.0 / 9
        for area in [CGRect(x: 6, y: 6, width: 548, height: 272), CGRect(x: 6, y: 6, width: 1088, height: 564)] {
            for ratios: [CGFloat?] in [[phone, wide], [phone, phone], [wide, wide], [phone, nil, wide],
                                       [wide, phone, phone, wide, phone, phone]] {
                let frames = DesktopGeometry.arrange(ratios, in: area)
                try #require(frames.count == ratios.count)
                for (index, rect) in frames.enumerated() {
                    #expect(area.contains(rect))
                    #expect(!frames.prefix(index).contains { rect.intersects($0) })
                    if let ratio = ratios[index] {
                        #expect(abs((rect.width - 2) - ratio * (rect.height - 32)) <= 1)
                    }
                }
            }
            let mixed = DesktopGeometry.arrange([phone, wide], in: area)
            #expect(mixed[0].width < mixed[1].width)
            let rotated = DesktopGeometry.reoriented(mixed[1], aspect: phone, in: area)
            #expect(area.contains(rotated) && rotated.height > rotated.width)
            let bigger = DesktopGeometry.resized(rotated, delta: .init(width: 500, height: 10), aspect: phone, in: area)
            #expect(area.contains(bigger) && abs(bigger.width - 2 - (bigger.height - 32) * phone) <= 1)
        }
    }

    @Test("Tile two to six panes without overlap and constrain dragged frames")
    func layout() {
        let area = CGRect(x: 6, y: 6, width: 1188, height: 708)
        for count in 1...6 {
            let rects = (0..<count).map { DesktopGeometry.tile($0, count: count, in: area) }
            for (i, rect) in rects.enumerated() {
                #expect(area.contains(rect))
                #expect(!rects.prefix(i).contains(where: { rect.intersects($0) }))
            }
        }
        #expect(DesktopGeometry.fit(.init(x: -600, y: -400, width: 2000, height: 1200), in: area) == area)
        let tiny = DesktopGeometry.fit(.init(x: 2000, y: 3000, width: 1, height: 1), in: area)
        #expect(area.contains(tiny) && tiny.width >= 210 && tiny.height >= 142)
        #expect(tiny.maxX == area.maxX && tiny.maxY == area.maxY)
    }
}
extension RemoteDesktopTests {
    @Test("One activity snapshot binds windowing mode to each pane, excluding the physical display")
    func desktopModes() throws {
        let sample = """
        0
        Display #6 (activities from top to bottom):
          * Task{c1 #17 type=standard U=0 visible=true mode=freeform translucent=false sz=1}
            topResumedActivity=ActivityRecord{a u0 app.first/.Main t17}
        Display #8 (activities from top to bottom):
          * Task{c2 #22 type=standard U=0 visible=true mode=fullscreen translucent=false sz=1}
            topResumedActivity=ActivityRecord{b u0 app.second/.Main t22}
        Display #0 (activities from top to bottom):
            topResumedActivity=ActivityRecord{c u0 app.main/.Main t19}
        """
        let snapshot = try DesktopActivities.snapshot(sample, displays: [0, 6, 8, 13], user: 0)
        #expect(snapshot.count == 2 && snapshot[6]?.freeform == true && snapshot[8]?.freeform == false)
        #expect(snapshot[6]?.packages == ["app.first"] && snapshot[8]?.packages == ["app.second"])
    }
}
extension RemoteDesktopTests {
    @Test("A desktop can start without a catalog, foreground app, encoder or video display",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func emptyDesktop() async throws {
        _ = NSApplication.shared
        let suite = "MetalCast.EmptyDesktop.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let exe = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        shift 2
        echo "$*" >> "\(dir.path)/commands"
        case "$*" in
          "-t 42 shell am get-current-user") echo 7 ;;
          "-t 42 get-serialno") echo desktop ;;
          "-t 42 shell getprop ro.build.version.sdk") echo 34 ;;
          "-t 42 push "*|"-t 42 shell rm "*) exit 0 ;;
          *list_apps=true) echo 'List of apps:'; echo ' - Notes                 app.first'; echo ' * Clock                 app.second' ;;
          "-t 42 shell pm list packages -3 "*) echo 'package:app.first versionCode:1' ;;
          "-t 42 shell pm list packages -s "*) echo 'package:app.second versionCode:2' ;;
          "-t 42 shell cmd package query-activities "*) echo 'app.first/.Main'; echo 'app.second/.Clock' ;;
          *"screenOrientation="*) echo 'screenOrientation=6 configChanges=0x10' ;;
          *"cmd notification list"*) echo 7; echo '2 app.first'; echo '1 app.unknown'; echo 7 ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: adb) { _ in }
        manager.applyDeviceList([phone], generation: 1)
        manager.preferences.setProtection(true, serial: phone.serial)
        #expect(!manager.startDesktop(on: phone))
        manager.preferences.setProtection(false, serial: phone.serial)
        try #require(manager.startDesktop(on: phone))
        let root = try #require(manager.desktop(for: phone))
        defer { root.stop() }
        await root.launch(presentWindow: false)
        try #require(root.isCurrent && root.canControl && root.desktopUser == 7)
        #expect(root.desktopPanes.isEmpty && root.activePane == nil && root.desktopPackages.isEmpty)
        #expect(!root.isFullDevice && !root.canStopProjectedApp && root.desktopHost?.mode == .windows)
        #expect(root.displayID == nil && root.connection == nil && root.currentSocketName == nil)
        #expect(manager.mode(for: phone) == .desktop && manager.session(for: phone) == nil)
        #expect(manager.recentAppIDs(for: phone).isEmpty && manager.cachedCatalog(for: phone) == nil)
        #expect(!root.openDesktopApp(first) && !manager.startDesktop(on: phone))
        let controller = try #require(root.mirrorWindowController)
        let canvas = try #require(root.canvas)
        let content = try #require(controller.window?.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(canvas.subviews.count == 1 && canvas.subviews.first?.bounds.size == canvas.bounds.size)
        #expect(content.subviews.contains { !$0.isHidden && $0.frame.height == DesktopCanvas.dockHeight })
        #expect(content.subviews.contains { !$0.isHidden && $0.frame.height == DesktopCanvas.menuHeight })
        controller.window?.setContentSize(.init(width: 560, height: 400))
        content.layoutSubtreeIfNeeded()
        #expect(canvas.frame.height == 400 - DesktopCanvas.dockHeight - DesktopCanvas.menuHeight)
        controller.toolbarDidClickBack()
        controller.toolbarDidClickScreenshot()
        manager.startOrFocus(device: phone)
        #expect(manager.sessions.count == 1 && manager.session(for: phone) == nil)
        let commands = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
        #expect(commands == "-t 42 shell am get-current-user\n")
        let workspace = try #require(controller.desktopWorkspace)
        #expect(!workspace.phoneBadges && workspace.events.count == 1)
        let model = manager.appManager(for: phone)
        controller.showDesktopApps()
        #expect(workspace.panel == .launcher && controller.window?.attachedSheet == nil)
        let deadline = ContinuousClock.now + .seconds(8)
        while model.catalog == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let apps = try #require(model.catalog?.desktopApps(user: 7))
        try #require(apps.count == 2)
        #expect(await adb.desktopLaunchOrientation(apps[0], on: phone) == .landscape)
        #expect(!workspace.drop(DesktopAppDrag(desktop: UUID(), appID: apps[0].id)))
        #expect(!workspace.drop(workspace.drag(work)))
        #expect(workspace.drop(workspace.drag(apps[1])))
        #expect(workspace.drop(workspace.drag(apps[0]), beside: apps[1].id))
        #expect(workspace.dockApps == apps)
        #expect(workspace.drop(workspace.drag(apps[0]), beside: apps[1].id, after: true))
        #expect(workspace.dockApps == Array(apps.reversed()))
        workspace.phoneBadges = true
        while workspace.badges.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(workspace.badges == ["app.first": 2])
        workspace.phoneBadges = false
        #expect(workspace.badges.isEmpty)
        controller.showDesktopApps()
        #expect(workspace.panel == nil)
        for panel in [DesktopPanel.controls, .notifications, .overview] {
            workspace.toggle(panel)
            content.layoutSubtreeIfNeeded()
            #expect(content.subviews.last?.frame == canvas.frame)
            workspace.dismiss()
        }
        #expect(root.isCurrent && root.desktopPanes.isEmpty && root.displayID == nil)
        // A removed package and a different user's copy of an installed package
        // must never make it to the launch path.
        workspace.saveSession([.init(appID: "u7:app.removed", minimized: false),
                               .init(appID: first.id, minimized: false)])
        let stale = DesktopWorkspace(root: root, owner: manager, user: 7)
        await stale.resumeSession()
        #expect(!stale.isRestoring && stale.pendingWindows.isEmpty)
        #expect(stale.events.first?.title == "已跳过 2 个窗口")
        #expect(root.desktopPanes.isEmpty && root.canControl)
        #expect(manager.desktopCatalogIsFresh(on: phone, user: 7))
        #expect(!manager.desktopCatalogIsFresh(on: phone, user: 0))
        func inventoryReads() throws -> Int {
            try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
                .components(separatedBy: "list_apps=true").count - 1
        }
        let before = try inventoryReads()
        async let one = manager.catalog(for: phone, refresh: true)
        async let two = manager.catalog(for: phone, refresh: true)
        _ = try await (one, two)
        #expect(try inventoryReads() == before + 1)
        manager.useLegacyScrcpy = true
        #expect(!manager.desktopCatalogIsFresh(on: phone, user: 7))
        _ = try await manager.catalog(for: phone, refresh: false)
        #expect(try inventoryReads() == before + 2)
        let log = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
        #expect(log.contains("Server 5.1 list_apps=true"))
        #expect(log.contains("Server 4.1 list_apps=true"))
        #expect(log.contains("scrcpy-server-4.1 "))
        #expect(root.server?.version == .current && root.canControl)
        manager.applyDeviceList([], generation: 2)
        #expect(!manager.desktopCatalogIsFresh(on: phone, user: 7))
        await root.cleanupTask?.value
        #expect(manager.sessions.isEmpty && root.mirrorWindowController == nil)
    }
}
