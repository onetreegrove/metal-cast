import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

/// Opt-in Android 14 tests. Open only unused tools, never record frames or modify settings.
@MainActor
@Suite("Live app mirroring")
struct AppProjectionSmokeTests {
    var legacy: Bool { ProcessInfo.processInfo.environment["METALCAST_TEST_SCRCPY"] == "4.1" }

    func verifyDisplays(_ mirrors: [MirrorSession], transport: String) async throws {
        let result = try await ADBProcessRunner.shared.run(
            args: ["-t", transport, "shell", "dumpsys display | grep 'DisplayDeviceInfo{'"], timeout: 10)
        try #require(result.exitCode == 0)
        let names = result.stdout.split(separator: "\n").compactMap { $0.split(separator: "\"").dropFirst().first }
        for mirror in mirrors {
            let server = try #require(mirror.server)
            try #require(server.version == (legacy ? .legacy : .current))
            let name = "MetalCast-\(mirror.id.uuidString.prefix(13))"
            #expect(names.contains(Substring(name)) == !legacy)
        }
        if legacy { #expect(names.filter { $0 == "scrcpy" }.count >= mirrors.count) }
        print("[Desktop] verified scrcpy \(legacy ? "4.1" : "5.1") display names, count \(mirrors.count)")
    }

    struct Displays {
        var main: String?
        var settingsDisplay: Int?
        var settingsInUse = false
        var used = Set<String>()
        var displayIDs = [String: Int]()
    }

    func displays(_ device: ADBDevice) async throws -> Displays {
        let id = try #require(device.transportId)
        let output = try await ADBProcessRunner.shared.run(
            args: ["-t", id, "shell",
                   "dumpsys activity activities | grep -E '^Display #|topResumedActivity=|ActivityRecord.*(com.android.settings|com.android.deskclock|com.android.calendar|com.coloros.calculator|com.coloros.alarmclock|com.justonetree.metalcast.touchprobe)/'"],
            timeout: 12)
        try #require(output.exitCode == 0)
        var state = Displays()
        var current: Int?
        for line in output.stdout.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Display #") {
                current = Int(line.dropFirst("Display #".count).prefix(while: \.isNumber))
            }
            for package in ["com.android.settings", "com.android.deskclock", "com.android.calendar",
                            "com.coloros.calculator", "com.coloros.alarmclock", "com.justonetree.metalcast.touchprobe"] where line.contains(package + "/") {
                state.used.insert(package)
                if line.contains("topResumedActivity=") { state.displayIDs[package] = current }
            }
            let settings = line.contains("com.android.settings/")
            if settings { state.settingsInUse = true }
            if line.contains("topResumedActivity=") {
                if current == 0 { state.main = String(line) }
                if settings { state.settingsDisplay = current }
            }
        }
        return state
    }

    @Test("Launch Settings on two independent displays and control only the virtual displays",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_APP_TRANSPORTS"] != nil))
    func liveAppPair() async throws {
        _ = NSApplication.shared
        let ids = try #require(ProcessInfo.processInfo.environment["METALCAST_APP_TRANSPORTS"])
            .split(separator: ",").map(String.init)
        try #require(ids.count == 2 && Set(ids).count == 2)
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false) }
        await manager.refreshDevices(includeWirelessScan: false)
        let pair = try ids.map { id in
            try #require(manager.devices.first { $0.transportId == id && $0.state == .device })
        }
        var apps: [AndroidApp] = []
        for device in pair {
            manager.selectedDevice = device
            let list = try await manager.catalog(for: device, refresh: true).apps.filter(\.canLaunch)
            let cached = try await manager.catalog(for: device, refresh: false).apps.filter(\.canLaunch)
            #expect(cached == list)
            let app = try #require(list.first { $0.id == "com.android.settings" && $0.isSystem })
            apps.append(app)
            print("[AppSmoke] \(device.mirrorTitle) · \(list.count) launchable apps")
        }
        var main: [String] = []
        for device in pair {
            let state = try await displays(device)
            try #require(!state.settingsInUse, "Settings is already open, refusing to move it")
            main.append(try #require(state.main))
        }
        do {
            let useNativeSize = ProcessInfo.processInfo.environment["METALCAST_APP_NATIVE"] == "1"
            for (device, app) in zip(pair, apps) {
                manager.selectedDevice = device
                manager.options = MirrorLaunchOptions(selectedResolution: useNativeSize ? 0 : 720,
                                                      selectedFps: 30, selectedBitrate: 4_000_000)
                manager.appOptions = AppMirrorOptions(selectedResolution: useNativeSize ? 0 : 720,
                                                      selectedFps: 30, selectedBitrate: 4_000_000)
                manager.startOrFocus(device: device, projection: AppProjection(app: app))
            }
            let mirrors = try pair.map { try #require(manager.sessions(for: $0).first) }
            let deadline = ContinuousClock.now + .seconds(45)
            while manager.sessions.count == 2 && !mirrors.allSatisfy(\.isStreaming) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(80))
            }
            try #require(mirrors[0].isStreaming && mirrors[1].isStreaming, "Startup errors: \(Array(manager.failures.values))")
            try await Task.sleep(for: .seconds(2))
            for (index, mirror) in mirrors.enumerated() {
                let state = try await displays(mirror.device)
                let display = try #require(state.settingsDisplay)
                try #require(display > 0 && state.main == main[index])
                try #require(mirror.connection?.playbackControl.ready == true && mirror.canControl)
                let controller = try #require(mirror.mirrorWindowController)
                #expect(controller.window?.title.contains(apps[index].name) == true)
                #expect(!controller.isAudioEnabled && manager.clipboard.ownerID == nil)
                let input = controller.mtkView.inputController
                try #require(input.connection === mirror.connection && input.projection?.app == apps[index])
                let stats = mirror.liveTelemetry
                try #require(stats.width > 0 && stats.height > 0)
                if !useNativeSize { #expect(stats.width == 720 && stats.height == 1280) }
                print("[AppSmoke] \(mirror.device.mirrorTitle) · display \(display) · \(stats.width)x\(stats.height) · main unchanged")
                // Scroll and move keyboard focus, never click a setting or submit a value.
                let size = CGSize(width: stats.width, height: stats.height)
                input.handleScroll(at: CGPoint(x: size.width / 2, y: size.height / 2), in: size,
                                   deltaX: 0, deltaY: -40)
                input.sendKeycode(20)
                let before = stats.elapsedSeconds
                let responseDeadline = ContinuousClock.now + .seconds(5)
                while (mirror.liveTelemetry.elapsedSeconds <= before || mirror.liveTelemetry.fps == 0)
                        && ContinuousClock.now < responseDeadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
                #expect(mirror.liveTelemetry.elapsedSeconds > before && mirror.liveTelemetry.fps > 0)
                let after = try await displays(mirror.device)
                #expect(after.main == main[index] && after.settingsDisplay == display)
                #expect(manager.recentAppIDs(for: mirror.device) == [apps[index].id])
                if index == 0 {
                    mirror.stop()
                    await mirror.cleanupTask?.value
                    try #require(mirrors[1].isStreaming && manager.sessions.count == 1)
                }
            }
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 12)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 12)
        #expect(manager.sessions.isEmpty)
        for (index, device) in pair.enumerated() {
            let after = try await displays(device)
            #expect(!after.settingsInUse && after.main == main[index])
        }
    }

    @Test("Concurrent app windows stay on separate displays of a single phone",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_APP_WINDOWS"] != nil))
    func liveSameDeviceWindows() async throws {
        _ = NSApplication.shared
        let ids = try #require(ProcessInfo.processInfo.environment["METALCAST_APP_WINDOWS"])
            .split(separator: ",").map(String.init)
        try #require(!ids.isEmpty)
        for id in ids { try await verifyWindows(transport: id) }
    }

    private func verifyWindows(transport: String) async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false) }
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == transport && $0.state == .device })
        let running = try await ADBProcessRunner.shared.run(
            args: ["-t", transport, "shell", "ps -A -o ARGS | grep '[c]om.genymobile.scrcpy.Server' | wc -l"],
            timeout: 12)
        try #require(running.exitCode == 0 && running.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0",
                     "Use an idle device without other scrcpy sessions for this multi-window test")
        manager.selectedDevice = device
        let catalog = try await manager.catalog(for: device, refresh: true)
        let tools = device.model == "PFTM20" ? ["com.coloros.calculator", "com.coloros.alarmclock"]
                                            : ["com.android.deskclock", "com.android.calendar"]
        let packages = ["com.android.settings"] + tools
        let apps = try packages.map { id in
            // ColorOS ships Calculator and Clock as removable user apps on PFTM20.
            try #require(catalog.apps.first { $0.id == id && $0.canLaunch }, "Missing launcher for \(id)")
        }
        try #require(apps[0].isSystem)
        print("[AppWindows] \(device.mirrorTitle) · \(catalog.apps.count) packages · \(catalog.apps.filter(\.canLaunch).count) launchers")
        manager.options = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 30, selectedBitrate: 4_000_000)
        let before = try await displays(device)
        try #require(before.main != nil && before.used.isDisjoint(with: packages))
        do {
            var streams = [MirrorSession]()
            for app in apps {
                manager.startOrFocus(device: device, projection: AppProjection(app: app))
                let mirror = try #require(manager.session(for: device, app: app))
                streams.append(mirror)
                let deadline = ContinuousClock.now + .seconds(40)
                while mirror.isCurrent && !mirror.isStreaming && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(80))
                }
                try #require(mirror.isStreaming, "Startup failed: \(Array(manager.failures.values))")
                try #require(mirror.connection?.playbackControl.ready == true)
                try #require(mirror.mirrorWindowController?.mtkView.inputController.connection === mirror.connection)
            }
            try await Task.sleep(for: .seconds(2))
            let during = try await displays(device)
            let ids = try packages.map { try #require(during.displayIDs[$0]) }
            try #require(Set(ids).count == 3 && !ids.contains(0) && during.main == before.main)
            try #require(streams.filter(\.isStreaming).count == 3)
            #expect(manager.mode(for: device) == .applications)
            #expect(manager.clipboard.ownerID == nil)
            print("[AppWindows] \(device.mirrorTitle) · distinct displays \(ids) · all three streams decoded")
            streams[1].stop()
            await streams[1].cleanupTask?.value
            try #require(streams[0].isStreaming && streams[2].isStreaming)
            var check = try await displays(device)
            let releaseDeadline = ContinuousClock.now + .seconds(5)
            while check.displayIDs[packages[1]] != nil && ContinuousClock.now < releaseDeadline {
                try await Task.sleep(for: .milliseconds(200))
                check = try await displays(device)
            }
            print("[AppWindows] after close · \(check.displayIDs) · main unchanged \(check.main == before.main)")
            try #require(check.main == before.main)
            try #require(check.displayIDs[packages[0]] == ids[0])
            try #require(check.displayIDs[packages[1]] == nil)
            try #require(check.displayIDs[packages[2]] == ids[2])
            // Only use the verified Settings display. No taps, submissions, or saved frames.
            let input = try #require(streams[0].mirrorWindowController?.mtkView.inputController)
            let previous = streams[0].liveTelemetry.elapsedSeconds
            input.handleScroll(at: CGPoint(x: 360, y: 640), in: CGSize(width: 720, height: 1280), deltaX: 0, deltaY: -40)
            let deadline = ContinuousClock.now + .seconds(5)
            while (streams[0].liveTelemetry.elapsedSeconds <= previous || streams[0].liveTelemetry.fps == 0)
                    && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(streams[0].liveTelemetry.fps > 0 && streams[0].liveTelemetry.elapsedSeconds > previous)
            #expect(streams[2].isStreaming && streams[2].connection?.playbackControl.ready == true)
            manager.stopSessions(for: device)
            for stream in streams { await stream.cleanupTask?.value }
            #expect(manager.mode(for: device) == .idle)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 15)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 15)
        var after = try await displays(device)
        let deadline = ContinuousClock.now + .seconds(5)
        while !after.used.isDisjoint(with: packages) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            after = try await displays(device)
        }
        #expect(after.main == before.main && after.used.isDisjoint(with: packages))
        print("[AppWindows] \(device.mirrorTitle) · peer teardown and main activity checked")
    }
}

extension AppProjectionSmokeTests {
    @Test("Resize a live desktop, switch Settings → Clock → Settings and release only its display",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_DESKTOP_TRANSPORT"] != nil))
    func liveRemoteDesktop() async throws {
        _ = NSApplication.shared
        let id = try #require(ProcessInfo.processInfo.environment["METALCAST_DESKTOP_TRANSPORT"])
        let suite = "MetalCast.DesktopTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false, powerOn: false) }
        manager.useLegacyScrcpy = legacy
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == id && $0.state == .device })
        let apps = try await manager.catalog(for: device, refresh: true).desktopApps()
        let settings = try #require(apps.first { $0.packageName == "com.android.settings" && $0.isSystem })
        let clock = try #require(apps.first { $0.packageName == "com.android.deskclock" && $0.isSystem })
        let before = try await displays(device)
        let packages = Set([settings.packageName, clock.packageName])
        try #require(before.main != nil && before.used.isDisjoint(with: packages), "Use a test device with idle Settings and Clock")
        do {
            let native = ProcessInfo.processInfo.environment["METALCAST_DESKTOP_NATIVE"] == "1"
            let config = DesktopConfiguration(longEdge: 1920, mode: native ? .native : .shared)
            try #require(manager.startDesktop(on: device, app: settings, configuration: config))
            let mirror = try #require(manager.desktop(for: device))
            let deadline = ContinuousClock.now + .seconds(40)
            while !mirror.canControl && mirror.isCurrent && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(80))
            }
            if !mirror.isCurrent { await mirror.cleanupTask?.value }
            try #require(mirror.canControl, "Desktop startup failed: \(manager.failures)")
            try await verifyDisplays([mirror], transport: id)
            let display = try #require(mirror.displayID)
            let controller = try #require(mirror.mirrorWindowController)
            let window = try #require(controller.window)
            let connection = try #require(mirror.connection)
            let input = controller.mtkView.inputController
            let initial = try await displays(device)
            try #require(display > 0 && initial.settingsDisplay == display && initial.main == before.main)
            try #require(input.deviceSize.width > input.deviceSize.height)
            print("[Desktop] display \(display), initial \(input.deviceSize)")
            for frame in [CGSize(width: 800, height: 640), CGSize(width: 880, height: 480)] {
                window.setContentSize(frame)
                let target = try #require(controller.desktopResolution())
                let limit = ContinuousClock.now + .seconds(10)
                while (abs(Int(input.deviceSize.width) - target.width) > 8 ||
                       abs(Int(input.deviceSize.height) - target.height) > 8 || mirror.liveTelemetry.fps == 0)
                        && mirror.isCurrent && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(100))
                }
                print("[Desktop] window \(frame), expected \(target.title), received \(input.deviceSize)")
                try #require(mirror.isStreaming && window.frame.size == frame)
                try #require(abs(Int(input.deviceSize.width) - target.width) <= 8)
                try #require(abs(Int(input.deviceSize.height) - target.height) <= 8)
                try #require(mirror.liveTelemetry.fps > 0)
                let view = controller.mtkView.bounds.size
                let point = try #require(input.mapPoint(.init(x: view.width / 2, y: view.height / 2), in: view))
                #expect(abs(Int(point.x) - Int(input.deviceSize.width / 2)) <= 1)
                #expect(abs(Int(point.y) - Int(input.deviceSize.height / 2)) <= 1)
            }
            let unknown = try #require(AndroidApp(packageName: "com.example.notinstalled", name: "", isSystem: false))
            #expect(!mirror.openDesktopApp(unknown))
            for app in [clock, settings] {
                try #require(mirror.openDesktopApp(app))
                #expect(!mirror.openDesktopApp(app))
                let limit = ContinuousClock.now + .seconds(12)
                while !mirror.canControl && mirror.isCurrent && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(80))
                }
                let state = try await displays(device)
                try #require(state.main == before.main && state.displayIDs[app.packageName] == display)
                try #require(mirror.canControl && mirror.projection?.app == app)
                while mirror.desktopActivities?.foreground != app.packageName && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(80))
                }
                #expect(mirror.desktopActivities?.foreground == app.packageName)
                #expect(input.projection?.app == app)
                #expect(manager.sessions.count == 1 && manager.desktop(for: device) === mirror)
                #expect(mirror.connection === connection && controller.window === window)
                #expect(!mirror.canStopProjectedApp && manager.clipboardOwnerID == nil)
                if native {
                    print("[Desktop] Android freeform response: \(String(describing: mirror.desktopActivities?.freeform))")
                }
                print("[Desktop] switched to \(app.packageName) on #\(display), main unchanged")
            }
            if device.isWifi {
                let end = ContinuousClock.now + .seconds(5)
                while (mirror.desktopNetwork.target == nil || mirror.desktopNetwork.link.rtt == nil) && ContinuousClock.now < end {
                    try await Task.sleep(for: .milliseconds(100))
                }
                #expect(mirror.desktopNetwork.link.rtt != nil && mirror.desktopNetwork.target != nil)
            }
            let frame = window.frame
            connection.stop()
            let retryDeadline = ContinuousClock.now + .seconds(24)
            while ContinuousClock.now < retryDeadline {
                if let replacement = manager.desktop(for: device), replacement !== mirror && replacement.canControl { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let replacement = try #require(manager.desktop(for: device))
            try #require(replacement !== mirror && replacement.canControl && replacement.displayID != display)
            #expect(replacement.projection?.app.id == settings.id && replacement.projection?.desktop == config)
            #expect(replacement.mirrorWindowController?.window?.frame == frame)
            #expect(replacement.server?.version == mirror.server?.version)
            replacement.requestUserStop()
            await replacement.cleanupTask?.value
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 15)
            throw error
        }
        #expect(manager.sessions.isEmpty)
        var after = try await displays(device)
        let deadline = ContinuousClock.now + .seconds(5)
        while !after.used.isDisjoint(with: packages) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
            after = try await displays(device)
        }
        #expect(after.main == before.main && after.used.isDisjoint(with: packages))
    }
}
extension AppProjectionSmokeTests {
    @Test("Empty desktop, independent live windows, minimize, restore, close and reopen",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_PANES_TRANSPORT"] != nil))
    func liveDesktopPanes() async throws {
        _ = NSApplication.shared
        let id = try #require(ProcessInfo.processInfo.environment["METALCAST_PANES_TRANSPORT"])
        let suite = "MetalCast.Panes.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func newManager() -> SessionManager {
            SessionManager(defaults: defaults) { await $0.launch(presentWindow: false, powerOn: false) }
        }
        var manager = newManager()
        manager.useLegacyScrcpy = legacy
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == id && $0.state == .device })
        let apps = try await manager.catalog(for: device, refresh: true).desktopApps()
        let settings = try #require(apps.first { $0.packageName == "com.android.settings" && $0.isSystem })
        let clock = try #require(apps.first { $0.packageName == "com.android.deskclock" && $0.isSystem })
        let before = try await displays(device)
        let packages = Set([settings.packageName, clock.packageName])
        try #require(before.main != nil && before.used.isDisjoint(with: packages))
        let helper = try #require(manager.scrcpyServer).stock
            .deletingLastPathComponent().appendingPathComponent("desktop-icons.jar")
        let icons = try await manager.appService.desktopIcons([settings, clock], on: device, helper: helper.path)
        #expect(Set(icons.keys) == packages)
        #expect(icons.values.allSatisfy { NSImage(data: $0)?.size.width == 96 })
        print("[Panes] \(icons.count) application icons")
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(32)
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            try #require(condition(), "Timed out waiting for desktop. \(manager.failures)")
        }
        do {
            try #require(manager.startDesktop(on: device, configuration: .init(longEdge: 1600, mode: .windows)))
            let root = try #require(manager.desktop(for: device))
            try await waitUntil { root.canControl }
            let canvas = try #require(root.canvas)
            let window = try #require(root.mirrorWindowController?.window)
            window.setContentSize(.init(width: 1100, height: 692))
            #expect(root.activePane == nil && root.desktopPanes.isEmpty && root.projection == nil)
            #expect(root.displayID == nil && root.connection == nil && manager.session(for: device) == nil)
            #expect(manager.mode(for: device) == .desktop && root.desktopUser == settings.space.user)
            #expect(root.mirrorWindowController?.mtkView == nil && root.mirrorWindowController?.rendererReady == false)
            print("[Desktop] empty desktop ready, no app display")
            try #require(root.openDesktopApp(settings))
            let primary = try #require(root.desktopChildren.first)
            try await waitUntil { primary.canControl }
            let a = try #require(canvas.pane(for: primary))
            func click(_ title: String, on pane: DesktopPane) throws {
                let button = try #require(pane.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip?.hasPrefix(title) == true })
                let point = pane.convert(CGPoint(x: button.frame.midX, y: button.frame.midY), to: canvas)
                try #require(pane.hitTest(point) === button)
                button.performClick(nil)
            }
            let workspace = try #require(root.mirrorWindowController?.desktopWorkspace)
            let original = a.frame
            #expect(a.video.frame.height > a.video.frame.width)
            #expect(a.video.inputController.deviceSize.height > a.video.inputController.deviceSize.width)
            try click("最大化", on: a)
            #expect(primary.isPaneMaximized && a.frame.width > original.width)
            try click("最小化", on: a)
            #expect(primary.isPaneMinimized && a.isHidden && root.activePane == nil && primary.canControl)
            primary.activateDesktopPane()
            #expect(primary.isPaneMaximized && !primary.isPaneMinimized && !a.isHidden && root.activePane === primary)
            try click("还原", on: a)
            #expect(a.frame == original && !primary.isPaneMaximized)
            canvas.tile()
            let beforeLaunch = a.frame
            let beforeResolution = primary.mirrorWindowController?.desktopResolution()
            // Both test tools accept any orientation. Exercise the landscape override from launch.
            workspace.setWindowShape(.landscape, for: clock)
            try #require(root.openDesktopApp(clock))
            let child = try #require(root.desktopChildren.last)
            try await waitUntil { child.canControl && root.canControl }
            let b = try #require(canvas.pane(for: child))
            try #require(a.video.window === window && b.video.window === window)
            try #require(primary.desktopEncoder.supported && child.desktopEncoder.supported)
            try await verifyDisplays([primary, child], transport: id)
            #expect(manager.videoEncoders[device.id] != nil)
            #expect(a.frame == beforeLaunch && primary.mirrorWindowController?.desktopResolution() == beforeResolution)
            #expect(root.activePane === child)
            // Tiling must be an explicit, one-shot operation even if used before opening another app.
            canvas.tile()
            try #require(!a.frame.intersects(b.frame))
            let state = try await displays(device)
            let first = try #require(primary.displayID), second = try #require(child.displayID)
            #expect(first > 0 && second > 0 && first != second && state.main == before.main)
            #expect(state.displayIDs[settings.packageName] == first && state.displayIDs[clock.packageName] == second)
            print("[Panes] #\(first) and #\(second), tiled \(a.frame) \(b.frame)")
            try #require(root.openDesktopApp(settings))
            #expect(root.activePane === primary && root.desktopChildren.count == 2 && manager.sessions.count == 1)
            #expect(child.desktopVisibility == .background && primary.desktopVisibility == .foreground)
            let start = b.frame
            try await waitUntil { child.desktopEncoder.requested == .background }
            if device.isWifi {
                let network = root.desktopNetwork
                try await waitUntil {
                    network.confirmedRate(for: child.id) != nil && network.confirmedRate(for: primary.id) != nil
                }
                let foreground = try #require(network.confirmedRate(for: primary.id))
                let background = try #require(network.confirmedRate(for: child.id))
                try #require(background < foreground)
                network.recordRTT(330)
                try await waitUntil {
                    network.confirmedRate(for: primary.id) == foreground / 2 &&
                    network.confirmedRate(for: child.id) == background / 2
                }
                #expect(primary.displayID == first && child.displayID == second)
                print("[Network] foreground \(foreground) and background \(background) halved together")
                for _ in 0..<50 { network.recordRTT(8) }
                try await waitUntil { network.target == foreground }
            }
            try #require(a.video.frame.height > a.video.frame.width && b.video.frame.width > b.video.frame.height)
            try await waitUntil {
                let left = a.video.inputController.deviceSize, right = b.video.inputController.deviceSize
                return left.height > left.width && right.width > right.height && right.height > 0
            }
            print("[Panes] portrait \(a.video.inputController.deviceSize) and landscape \(b.video.inputController.deviceSize)")
            func drag(_ point: CGPoint, _ dx: CGFloat, _ dy: CGFloat) throws {
                let pos = canvas.convert(point, to: nil)
                let hit = canvas.hitTest(canvas.convert(point, to: canvas.superview))
                try #require(hit === b)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                    let location = type == .leftMouseDown ? pos : CGPoint(x: pos.x + dx, y: pos.y - dy)
                    let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    if type == .leftMouseDown { b.mouseDown(with: event) }
                    else if type == .leftMouseDragged { b.mouseDragged(with: event) }
                    else { b.mouseUp(with: event) }
                }
            }
            try drag(.init(x: start.maxX - 9, y: start.maxY - 9), -96, -120)
            let resized = b.frame
            #expect(resized.width < start.width && resized.height == start.height - 120)
            #expect(abs(b.video.frame.width / b.video.frame.height - 16.0 / 9) < 0.01)
            try drag(.init(x: b.frame.midX, y: b.frame.minY + 12), -160, 45)
            #expect(b.frame == resized.offsetBy(dx: -160, dy: 45))
            #expect(root.activePane === child && canvas.subviews.last === b)
            let target = try #require(child.mirrorWindowController?.desktopResolution())
            try await waitUntil {
                let size = b.video.inputController.deviceSize
                return abs(Int(size.width) - target.width) <= 8 && abs(Int(size.height) - target.height) <= 8
            }
            print("[Panes] dragged to \(b.frame), video \(b.video.inputController.deviceSize)")
            b.video.inputController.desktopMouse(.hover, at: CGPoint(x: 30, y: 40), in: b.video.bounds.size)
            canvas.zoom(child)
            #expect(b.frame.width > start.width)
            canvas.zoom(child)
            #expect(b.frame.size == resized.size)
            canvas.tile()
            #expect(b.frame == start && !a.frame.intersects(b.frame))
            let tiledPrimary = a.frame
            workspace.setWindowShape(.automatic, for: clock)
            try await waitUntil {
                let size = b.video.inputController.deviceSize
                return size.height > size.width && b.video.frame.height > b.video.frame.width
            }
            #expect(child.displayID == second && primary.displayID == first && a.frame == tiledPrimary)
            // Simulate an explicit orientation request from an activity on the same display.
            canvas.updateOrientation(for: child, requested: .landscape)
            #expect(b.frame == start && !a.frame.intersects(b.frame))
            canvas.updateOrientation(for: child, requested: nil)
            #expect(b.video.frame.height > b.video.frame.width)
            workspace.setWindowShape(.landscape, for: clock)
            try await waitUntil { b.video.inputController.deviceSize.width > b.video.inputController.deviceSize.height }
            #expect(b.frame == start && !a.frame.intersects(b.frame))
            workspace.pin(clock)
            #expect(workspace.dockApps == [clock, settings] && workspace.unread)
            workspace.toggle(.overview)
            #expect(workspace.panel == .overview && window.firstResponder !== b.video)
            let preview = await child.mirrorWindowController?.desktopThumbnail()
            #expect(preview != nil && (preview?.width ?? 0) <= 320 && (preview?.height ?? 0) <= 320)
            workspace.focus(child)
            #expect(workspace.panel == nil && root.activePane === child)
            canvas.cycle()
            #expect(root.activePane === primary)
            canvas.cycle()
            #expect(root.activePane === child)
            canvas.snap(primary, right: true)
            canvas.snap(child, right: false)
            #expect(a.frame.minX > canvas.bounds.midX && b.frame.maxX < canvas.bounds.midX)
            #expect(a.video.frame.height > a.video.frame.width && b.video.frame.width > b.video.frame.height)
            canvas.tile()
            canvas.toggleDesktop()
            #expect(canvas.showingDesktop && root.activePane == nil && a.isHidden && b.isHidden)
            canvas.toggleDesktop()
            #expect(!canvas.showingDesktop && root.activePane === child && !a.isHidden && !b.isHidden)
            #expect(b.frame == start && !a.frame.intersects(b.frame))
            let primaryController = try #require(primary.mirrorWindowController)
            let childController = try #require(child.mirrorWindowController)
            // A narrow visible strip keeps the decoder alive even under pressure.
            b.place(a.frame.offsetBy(dx: 12, dy: 0))
            canvas.updateVisibility()
            root.applyDesktopPressure(.critical)
            #expect(primary.desktopVisibility == .background && !primary.desktopDecoderReleased)
            #expect(child.desktopVisibility == .foreground && !child.desktopDecoderReleased)
            root.applyDesktopPressure(.normal)
            b.place(a.frame)
            canvas.updateVisibility()
            try #require(primary.desktopVisibility == .occluded && !primary.desktopDecoderReleased)
            root.applyDesktopPressure(.warning)
            try await waitUntil { primary.desktopDecoderReleased }
            #expect(!primaryController.hasDesktopFrame && primary.desktopSnapshot.image != nil)
            #expect(!child.desktopDecoderReleased && childController.hasDesktopFrame)
            root.applyDesktopPressure(.critical)
            #expect(primary.desktopSnapshot.image == nil && !child.desktopDecoderReleased)
            root.applyDesktopPressure(.normal)
            canvas.tile()
            try await waitUntil { primaryController.hasDesktopFrame }
            #expect(!primary.desktopDecoderReleased && primary.canControl && primary.displayID == first)
            #expect(primaryController.mtkView.autoResizeDrawable && b.frame == start && a.frame == tiledPrimary)
            // Reclaim immediately while a downgrade is still pending, then
            // recover without relying on the sender having skipped any frame.
            canvas.minimize(primary)
            root.applyDesktopPressure(.critical)
            #expect(primary.desktopDecoderReleased && !primaryController.hasDesktopFrame)
            root.applyDesktopPressure(.normal)
            canvas.activate(primary)
            try await waitUntil { primaryController.hasDesktopFrame }
            canvas.activate(child)
            print("[Panes] warning and critical pressure reclaimed only hidden displays, restored original display")
            #if DEBUG
            if ProcessInfo.processInfo.environment["METALCAST_PROFILE_DESKTOP"] == "1" {
                // Same content and resolution for each sample. Only scroll the
                // idle Settings list on the test display, never tap a control.
                func measure(_ state: DesktopVisibility) async throws -> Double {
                    try await waitUntil { primary.desktopEncoder.requested == state }
                    try await Task.sleep(for: .seconds(1))
                    try #require(primary.desktopVisibility == state && primary.displayID == first && primary.canControl)
                    let rect = a.video.bounds
                    let before = primary.receivedVideo
                    let start = ContinuousClock.now
                    for i in 0..<300 {
                        a.video.inputController.handleScroll(
                            at: CGPoint(x: rect.midX, y: rect.height * 0.67), in: rect.size,
                            deltaX: 0, deltaY: (i / 30) % 2 == 0 ? -6 : 6, hasPreciseDeltas: true)
                        try await Task.sleep(until: start + .nanoseconds((i + 1) * 1_000_000_000 / 60), clock: .continuous)
                    }
                    let after = primary.receivedVideo
                    let duration = start.duration(to: .now).components
                    let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                    let fps = Double(after.frames - before.frames) / seconds
                    let kbps = Double(after.bytes - before.bytes) * 0.008 / seconds
                    print("[Encoder] \(state) \(fps) fps, \(kbps) kbps, \(a.video.inputController.deviceSize)")
                    return fps
                }
                canvas.activate(primary)
                let foreground = try await measure(.foreground)
                canvas.activate(child)
                let background = try await measure(.background)
                b.place(a.frame)
                canvas.updateVisibility()
                let covered = try await measure(.occluded)
                canvas.minimize(primary)
                let minimized = try await measure(.minimized)
                canvas.activate(primary)
                canvas.tile()
                let restored = try await measure(.foreground)
                #expect(background <= 21 && covered <= 4 && minimized <= 2)
                #expect(foreground > covered && restored > covered && primary.displayID == first)
                canvas.activate(child)
            }
            #endif
            try click("最小化", on: b)
            #expect(root.activePane === primary && b.isHidden && a.frame == tiledPrimary)
            canvas.toggleDesktop()
            canvas.toggleDesktop()
            #expect(root.activePane === primary && b.isHidden && !a.isHidden)
            try click("最小化", on: a)
            #expect(root.activePane == nil && root.desktopPanes.count == 2)
            #expect(root.desktopPollInterval == .seconds(12))
            #expect(primary.desktopVisibility == .minimized && child.desktopVisibility == .minimized)
            // A suspended Android input surface need not emit any frames, even
            // after an encoder reset. Verify recovery without requiring traffic.
            try await waitUntil {
                child.desktopEncoder.requested == .minimized && primary.desktopEncoder.requested == .minimized
            }
            try await waitUntil { primary.desktopDecoderReleased && child.desktopDecoderReleased }
            #expect(!childController.hasDesktopFrame && !primaryController.hasDesktopFrame)
            #expect(!b.video.autoResizeDrawable && b.video.drawableSize == CGSize(width: 1, height: 1))
            let savedPreview = try #require(await childController.desktopThumbnail())
            #expect(savedPreview === child.desktopSnapshot.image)
            #expect(max(savedPreview.width, savedPreview.height) <= 320)
            let paused = child.frameProgress
            let transport = try #require(child.connection)
            try await Task.sleep(for: .milliseconds(400))
            #expect(child.frameProgress.decoded == paused.decoded)
            let wake = ContinuousClock.now
            try #require(root.openDesktopApp(clock))
            #expect(root.desktopPollInterval == .seconds(1) && child.desktopVisibility == .foreground)
            try await waitUntil { child.frameProgress.decoded != paused.decoded && childController.hasDesktopFrame }
            #expect(!child.desktopDecoderReleased && b.video.autoResizeDrawable && b.video.drawableSize.width > 1)
            #expect(child.displayID == second && child.connection === transport && child.canControl)
            #expect(child.desktopEncoder.requested == .foreground && child.desktopEncoder.supported)
            try await waitUntil { !child.needsDesktopPasteCheck }
            print("[Panes] decoder paused while minimized, woke #\(second) in \(wake.duration(to: .now)) including foreground check")
            #expect(!b.isHidden && a.isHidden && root.activePane === child && b.frame == start)
            primary.activateDesktopPane()
            #expect(a.frame == tiledPrimary && b.frame == start)
            try drag(.init(x: b.frame.maxX - 9, y: b.frame.maxY - 9), -96, -120)
            try drag(.init(x: b.frame.midX, y: b.frame.minY + 12), -60, 64)
            let savedClock = b.frame
            #expect(workspace.windowPlacement(for: clock, aspect: b.aspect)?.frame == savedClock)
            #expect(a.frame == tiledPrimary)
            primary.activateDesktopPane()
            canvas.move(a, to: a.frame.offsetBy(dx: 59, dy: -16), resizingFrom: nil)
            let savedSettings = a.frame
            #expect(b.frame == savedClock && savedSettings != tiledPrimary)
            try click("关闭", on: a)
            await primary.cleanupTask?.value
            try #require(root.activePane === child && root.isCurrent && child.canControl)
            #expect(primary.connection == nil && child.displayID == second && root.desktopChildren.count == 1)
            #expect(b.frame == savedClock)
            print("[Desktop] closed first app, second still on #\(second)")
            try click("关闭", on: b)
            await child.cleanupTask?.value
            #expect(root.activePane == nil && root.desktopChildren.isEmpty && root.isStreaming && root.canControl)
            #expect(manager.desktop(for: device) === root && root.canvas === canvas && canvas.window === window)
            let empty = try await displays(device)
            #expect(empty.main == before.main && empty.used.isDisjoint(with: packages))
            #expect(workspace.dockApps == [clock] && workspace.events.first?.detail == "已关闭窗口")
            workspace.toggle(.notifications)
            #expect(!workspace.unread && workspace.panel == .notifications)
            workspace.dismiss()
            print("[Desktop] closed last app, desktop and pinned Dock item retained")
            try #require(root.openDesktopApp(settings))
            let reopened = try #require(root.desktopChildren.first)
            try await waitUntil { reopened.canControl }
            #expect(root.activePane === reopened && reopened !== primary && root.canvas === canvas)
            #expect(reopened.mirrorWindowController?.mtkView.window === window)
            let restoredSettings = try #require(canvas.pane(for: reopened))
            #expect(restoredSettings.frame == savedSettings)
            try #require(root.openDesktopApp(clock))
            let reopenedClock = try #require(root.desktopChildren.last)
            try await waitUntil { reopenedClock.canControl }
            let restoredClock = try #require(canvas.pane(for: reopenedClock))
            #expect(restoredClock.frame == savedClock && restoredSettings.frame == savedSettings)
            print("[Desktop] restored independent frames \(restoredSettings.frame), \(restoredClock.frame)")
            window.setContentSize(.init(width: 560, height: 400))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(canvas.bounds.contains(restoredSettings.frame) && canvas.bounds.contains(restoredClock.frame))
            window.setContentSize(.init(width: 1100, height: 692))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(restoredClock.frame == savedClock && restoredSettings.frame == savedSettings)
            // Bring the first launch to the front so neither launch order nor
            // Dock order is a substitute for capturing the actual view stack.
            canvas.snap(reopened, right: false)
            canvas.zoom(reopenedClock)
            canvas.activate(reopened)
            window.center()
            let desktopFrame = window.frame
            let snapped = restoredSettings.frame, maximized = restoredClock.frame
            try #require(canvas.subviews.last === restoredSettings && snapped.intersects(maximized))
            canvas.toggleDesktop() // temporary, unlike explicitly minimizing a window
            #expect(canvas.showingDesktop && root.activePane == nil)
            root.requestUserStop()
            await root.cleanupTask?.value
            #expect(root.desktopChildren.isEmpty && child.connection == nil && manager.sessions.isEmpty)

            func resumeDesktop() async throws -> (MirrorSession, DesktopCanvas, DesktopWorkspace) {
                try #require(manager.startDesktop(on: device, configuration: .init(longEdge: 1600, mode: .windows)))
                let host = try #require(manager.desktop(for: device))
                try await waitUntil { host.canControl }
                let controller = try #require(host.mirrorWindowController)
                let window = try #require(controller.window)
                window.contentView?.layoutSubtreeIfNeeded()
                #expect(window.frame == desktopFrame)
                return (host, try #require(host.canvas), try #require(controller.desktopWorkspace))
            }
            // An interrupted parallel restore must preserve both pending streams.
            let (interrupted, _, _) = try await resumeDesktop()
            try await waitUntil { interrupted.desktopPanes.count == 2 }
            #expect(interrupted.desktopPanes.map { $0.projection?.app.id } == [settings.id, clock.id])
            interrupted.requestUserStop()
            await interrupted.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
            // Cold start with only the persisted session, no in-memory catalog.
            manager = newManager()
            await manager.refreshDevices(includeWirelessScan: false)
            try #require(manager.cachedCatalog(for: device) == nil)
            let restoreStart = ContinuousClock.now
            let (nextRoot, nextCanvas, nextWorkspace) = try await resumeDesktop()
            try await waitUntil { nextRoot.desktopPanes.count == 2 && nextRoot.desktopPanes.allSatisfy { $0.canControl } }
            print("[Desktop] cold restore of both panes \(restoreStart.duration(to: .now))")
            try await verifyDisplays(nextRoot.desktopPanes, transport: id)
            let nextClock = try #require(nextWorkspace.pane(for: clock))
            let nextSettings = try #require(nextWorkspace.pane(for: settings))
            let zoomed = try #require(nextCanvas.pane(for: nextClock))
            let front = try #require(nextCanvas.pane(for: nextSettings))
            #expect(nextClock.isPaneMaximized && !nextClock.isPaneMinimized && !zoomed.isHidden)
            #expect(front.frame == snapped && zoomed.frame == maximized)
            #expect(nextCanvas.subviews.compactMap { $0 as? DesktopPane } == [zoomed, front])
            #expect(nextRoot.activePane === nextSettings && nextCanvas.window?.firstResponder === front.video)
            nextCanvas.zoom(nextClock)
            #expect(zoomed.frame == savedClock)
            print("[Desktop] restored both apps automatically with matching frames, stacking and focus")
            nextCanvas.minimize(nextClock)
            nextSettings.requestUserStop()
            // Exit while the closed app is still being cleaned up.
            nextRoot.requestUserStop()
            await nextRoot.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
            let (lastRoot, lastCanvas, lastWorkspace) = try await resumeDesktop()
            try await waitUntil { !lastWorkspace.isRestoring && lastWorkspace.pane(for: clock)?.canControl == true }
            let minimized = try #require(lastWorkspace.pane(for: clock))
            let hidden = try #require(lastCanvas.pane(for: minimized))
            #expect(lastRoot.desktopPanes.count == 1 && lastRoot.activePane == nil)
            #expect(minimized.isPaneMinimized && hidden.isHidden && lastWorkspace.pane(for: settings) == nil)
            try #require(lastRoot.openDesktopApp(clock))
            #expect(lastRoot.activePane === minimized && !hidden.isHidden && hidden.frame == savedClock)
            print("[Desktop] restored only the minimized Clock and reused its display on activation")
            minimized.requestUserStop()
            await minimized.cleanupTask?.value
            lastRoot.requestUserStop()
            await lastRoot.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
            let cleared = DesktopWorkspace(root: lastRoot, owner: manager, user: lastWorkspace.user)
            #expect(cleared.pendingWindows.isEmpty && cleared.pinned == [clock.id])
            var after = try await displays(device)
            let limit = ContinuousClock.now + .seconds(6)
            while !after.used.isDisjoint(with: packages) && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(200))
                after = try await displays(device)
            }
            #expect(after.main == before.main && after.used.isDisjoint(with: packages))
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 15)
            throw error
        }
    }
}

extension AppProjectionSmokeTests {
    @Test("Independent software downgrade, sleep, dropped sockets and verified desktop rebinding",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_RECOVERY_TRANSPORT"] != nil))
    func liveDesktopRecovery() async throws {
        _ = NSApplication.shared
        let id = try #require(ProcessInfo.processInfo.environment["METALCAST_RECOVERY_TRANSPORT"])
        let suite = "MetalCast.Recovery.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false, powerOn: false) }
        manager.useLegacyScrcpy = legacy
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == id && $0.state == .device })
        let apps = try await manager.catalog(for: device, refresh: true).desktopApps()
        let settings = try #require(apps.first { $0.packageName == "com.android.settings" && $0.isSystem })
        let clock = try #require(apps.first { $0.packageName == "com.android.deskclock" && $0.isSystem })
        let before = try await displays(device)
        let packages: Set = [settings.packageName, clock.packageName]
        try #require(before.main != nil && before.used.isDisjoint(with: packages))
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(25)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            try #require(condition(), "Desktop recovery timed out. \(manager.failures)")
        }
        do {
            try #require(manager.startDesktop(on: device, configuration: .init(longEdge: 1280, mode: .windows)))
            let root = try #require(manager.desktop(for: device))
            try await waitUntil { root.canControl }
            let canvas = try #require(root.canvas)
            try #require(root.openDesktopApp(settings))
            try await waitUntil { root.activePane?.canControl == true }
            let peer = try #require(root.activePane)
            let peerDisplay = try #require(peer.displayID)
            canvas.minimize(peer)
            try #require(root.openDesktopApp(clock))
            try await waitUntil { root.activePane?.canControl == true && root.desktopBootID != nil }
            let pane = try #require(root.activePane)
            let display = try #require(pane.displayID)
            let view = try #require(canvas.pane(for: pane))
            let rect = view.frame
            let socket = try #require(pane.connection)
            let late = try #require(socket.onDisconnected)
            print("[Recovery] initial decoder \(pane.decoderLabel), sibling \(peer.decoderLabel)")
            try #require(pane.decoderMode == .hardware)
            let now = ContinuousClock.now
            pane.recoverDecoder("模拟硬解码器故障")
            try await waitUntil { pane.decoderMode != nil && (pane.frameProgress.decoded ?? now) > now }
            print("[Recovery] replacement decoder \(pane.decoderLabel), \(pane.desktopVisibility)")
            try #require(pane.decoderMode == .software)
            try await waitUntil { pane.desktopEncoder.requested == .background }
            #expect(pane.connection === socket && pane.displayID == display && pane.canControl)
            #expect(peer.displayID == peerDisplay && peer.isPaneMinimized && !peer.softwareOnly)
            print("[Recovery] software output on original display \(display), sibling unchanged")
            manager.systemWillSleep()
            manager.systemDidWake()
            manager.systemDidWake()
            try await Task.sleep(for: .seconds(8))
            try #require(pane.canControl && pane.connection === socket && peer.isPaneMinimized)
            print("[Recovery] healthy sockets survived simulated wake")
            manager.systemWillSleep()
            // Close the real client sockets. scrcpy then exits and the adb process callback fires.
            socket.stop()
            try await waitUntil { root.activePane?.recoveringDesktop == true }
            let new = try #require(root.activePane)
            try await Task.sleep(for: .milliseconds(1300))
            #expect(new.connection == nil && new.desktopRetry.attempt == 1 && new !== pane)
            manager.systemDidWake()
            try await waitUntil { new.canControl }
            late()
            try await Task.sleep(for: .milliseconds(300))
            #expect(new.isCurrent && new.decoderMode == .hardware && new.displayID != display)
            #expect(canvas.pane(for: new) === view && view.frame == rect && root.activePane === new)
            #expect(peer.canControl && peer.displayID == peerDisplay && peer.isPaneMinimized)
            try await verifyDisplays([peer, new], transport: id)
            print("[Recovery] socket closed during simulated sleep, new display \(new.displayID ?? -1), frame and sibling preserved")
            new.serverFailed("模拟重复断流")
            try await waitUntil { root.activePane?.recoveringDesktop == true }
            let closing = try #require(root.activePane)
            #expect(closing.desktopRetry.attempt == 2)
            closing.requestUserStop()
            await closing.cleanupTask?.value
            #expect(root.desktopChildren.count == 1 && canvas.pane(for: closing) == nil)
            // Simulate a changed tracker generation only after all old reverse
            // sockets have actually been removed. Keep the physical ADB server up.
            manager.systemWillSleep()
            peer.serverFailed("模拟休眠时断开")
            try await waitUntil { root.desktopPanes.first?.recoveringDesktop == true }
            try await manager.appService.removeMirrorServer(from: device, id: root.id)
            let list = manager.devices
            let generation = (manager.generation ?? 0) + 1
            manager.applyDeviceList([], generation: generation)
            await root.cleanupTask?.value
            try #require(manager.pendingDesktops[device.serial] != nil)
            manager.applyDeviceList(list, generation: generation)
            manager.systemDidWake()
            try await waitUntil { manager.desktop(for: device)?.desktopPanes.first?.canControl == true }
            let rebound = try #require(manager.desktop(for: device))
            #expect(rebound !== root && rebound.generation == generation && manager.pendingDesktops.isEmpty)
            #expect(rebound.desktopPanes.count == 1 && rebound.desktopPanes.first?.isPaneMinimized == true)
            #expect(rebound.desktopPanes.first?.projection?.app.id == settings.id)
            print("[Recovery] new ADB generation verified, closed app stayed closed, minimized sibling restored")
            await manager.stopAllAndAwaitCleanup(timeout: 15)
            #expect(manager.sessions.isEmpty)
            try await Task.sleep(for: .seconds(1))
            let after = try await displays(device)
            #expect(after.main == before.main && after.used.isDisjoint(with: packages))
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 15)
            throw error
        }
    }
}

extension AppProjectionSmokeTests {
    @Test("Desktop network echo, live bitrate changes and repeated stream disposal",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_NETWORK_TRANSPORT"] != nil))
    func liveDesktopNetwork() async throws {
        _ = NSApplication.shared
        let id = try #require(ProcessInfo.processInfo.environment["METALCAST_NETWORK_TRANSPORT"])
        let suite = "MetalCast.Network.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false, powerOn: false) }
        manager.useLegacyScrcpy = legacy
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == id && $0.state == .device && $0.isWifi })
        let apps = try await manager.catalog(for: device, refresh: true).desktopApps()
        let clock = try #require(apps.first { $0.packageName == "com.android.deskclock" && $0.isSystem })
        let before = try await displays(device)
        try #require(before.main != nil && !before.used.contains(clock.packageName))
        func wait(_ reason: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(16)
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            if !condition(), let root = manager.desktop(for: device) {
                let link = root.desktopNetwork
                print("[Network] \(link.state) \(link.link) target \(String(describing: link.target))")
                if let pane = root.activePane {
                    print("[Network] active \(pane.desktopVisibility) \(pane.decoderLabel) \(pane.desktopEncoder.requested)")
                }
            }
            try #require(condition(), "Timed out waiting for \(reason). \(manager.failures)")
        }
        do {
            try #require(manager.startDesktop(on: device, configuration: .init(longEdge: 1280, mode: .windows)))
            let root = try #require(manager.desktop(for: device))
            let network = root.desktopNetwork
            try await wait("empty desktop") { root.canControl }
            let canvas = try #require(root.canvas)
            for iteration in 0..<3 {
                try #require(root.openDesktopApp(clock))
                try await wait("Android network acknowledgement") {
                    root.activePane?.canControl == true && network.target != nil && network.link.rtt != nil
                }
                let pane = try #require(root.activePane)
                let display = try #require(pane.displayID)
                let baseline = try #require(network.target)
                try #require(network.link.percent == 100 && pane.desktopEncoder.supportsNetwork)
                print("[Network] round \(iteration), display \(display), \(network.summary), target \(baseline)")
                if iteration == 0 {
                    // Feed the policy a deterministic stall. The command, encoder
                    // change and returned budget must cross the actual ADB sockets.
                    network.recordRTT(320)
                    try await wait("half budget") { network.target == baseline / 2 }
                    #expect(pane.displayID == display && root.activePane === pane && pane.canControl)
                    print("[Network] reduced to \(network.target ?? 0) on the same display")
                    network.recordRTT(320)
                    try await wait("severe congestion frame cap") {
                        pane.desktopEncoder.requested == .background && network.link.limitFrames &&
                        (network.target ?? baseline) < baseline / 4
                    }
                    #expect(pane.desktopVisibility == .foreground && pane.displayID == display)
                    print("[Network] severe congestion target \(network.target ?? 0), foreground capped at 20 fps")
                    for _ in 0..<60 { network.recordRTT(8) }
                    try await wait("full budget") { network.target == baseline && !network.link.limitFrames }
                    canvas.minimize(pane)
                    try await Task.sleep(for: .seconds(3))
                    #expect(network.state == .idle && network.target == nil && pane.desktopDecoderReleased)
                    canvas.activate(pane)
                    try await wait("resumed probes") {
                        network.target != nil && network.link.rtt != nil && !pane.desktopDecoderReleased
                    }
                    let resumed = try #require(network.target)
                    #expect(resumed > 0 && resumed <= baseline)
                    print("[Network] resumed \(network.summary), target \(resumed)")
                    // The live link may itself be congested. Verify full restoration
                    // only after giving the policy deterministic healthy samples.
                    for _ in 0..<60 { network.recordRTT(8) }
                    try await wait("restored after resume") { network.target == baseline }
                    #expect(pane.displayID == display && pane.isCurrent)
                }
                pane.requestUserStop()
                await pane.cleanupTask?.value
                #expect(root.desktopChildren.isEmpty && network.target == nil)
            }
            let soak = ProcessInfo.processInfo.environment["METALCAST_NETWORK_SOAK"] == "1"
            if soak {
                try #require(root.openDesktopApp(clock))
                try await wait("soak stream") { root.activePane?.canControl == true && network.target != nil }
                let active = try #require(root.activePane)
                try await Task.sleep(for: .seconds(121))
                #expect(root.activePane === active && active.isCurrent && network.link.rtt != nil)
                active.requestUserStop()
                await active.cleanupTask?.value
            }
            try await Task.sleep(for: .seconds(3))
            let held = manager.desktopResources.overdue(now: .now + .seconds(91))
            #expect(held.isEmpty && manager.desktopResources.warning == nil)
            let usage = try #require(manager.desktopResources.usage)
            print("[Network] after disposal \(usage) overdue \(held), extended \(soak)")
            root.requestUserStop()
            await root.cleanupTask?.value
            try await Task.sleep(for: .seconds(1))
            #expect(manager.desktopResources.overdue(now: .now + .seconds(91)).isEmpty)
            let after = try await displays(device)
            #expect(after.main == before.main && !after.used.contains(clock.packageName))
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 15)
            throw error
        }
    }
}
