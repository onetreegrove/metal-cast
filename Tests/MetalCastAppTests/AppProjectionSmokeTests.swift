import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

/// Opt-in Android 14 tests. Open only unused tools, never record frames or modify settings.
@MainActor
@Suite("Live app mirroring")
struct AppProjectionSmokeTests {
    private struct Displays {
        var main: String?
        var settingsDisplay: Int?
        var settingsInUse = false
        var used = Set<String>()
        var displayIDs = [String: Int]()
    }

    private func displays(_ device: ADBDevice) async throws -> Displays {
        let id = try #require(device.transportId)
        let output = try await ADBProcessRunner.shared.run(
            args: ["-t", id, "shell",
                   "dumpsys activity activities | grep -E '^Display #|topResumedActivity=|ActivityRecord.*(com.android.settings|com.android.deskclock|com.android.calendar|com.coloros.calculator|com.coloros.alarmclock)/'"],
            timeout: 12)
        try #require(output.exitCode == 0)
        var state = Displays()
        var current: Int?
        for line in output.stdout.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Display #") {
                current = Int(line.dropFirst("Display #".count).prefix(while: \.isNumber))
            }
            for package in ["com.android.settings", "com.android.deskclock", "com.android.calendar",
                            "com.coloros.calculator", "com.coloros.alarmclock"] where line.contains(package + "/") {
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
