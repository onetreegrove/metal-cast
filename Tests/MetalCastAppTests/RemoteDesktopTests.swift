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

    @Test("Only explicit desktop displays use scrcpy 4.1 flex resize packets")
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
        #expect(content.subviews.contains { !$0.isHidden && $0.frame.height == DesktopCanvas.barHeight })
        controller.toolbarDidClickBack()
        controller.toolbarDidClickScreenshot()
        manager.startOrFocus(device: phone)
        #expect(manager.sessions.count == 1 && manager.session(for: phone) == nil)
        let commands = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
        #expect(commands == "-t 42 shell am get-current-user\n")
        manager.applyDeviceList([], generation: 2)
        await root.cleanupTask?.value
        #expect(manager.sessions.isEmpty && root.mirrorWindowController == nil)
    }
}
