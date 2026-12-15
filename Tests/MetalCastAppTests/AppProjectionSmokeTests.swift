import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

/// Opt-in Android 14 test. Opens Settings only if unused, never records frames or modifies settings.
@MainActor
@Suite("Live app mirroring")
struct AppProjectionSmokeTests {
    private struct Displays {
        var main: String?
        var settingsDisplay: Int?
        var settingsInUse = false
    }

    private func displays(_ device: ADBDevice) async throws -> Displays {
        let id = try #require(device.transportId)
        let output = try await ADBProcessRunner.shared.run(
            args: ["-t", id, "shell",
                   "dumpsys activity activities | grep -E '^Display #|topResumedActivity=|ActivityRecord.*com.android.settings/'"],
            timeout: 12)
        try #require(output.exitCode == 0)
        var state = Displays()
        var current: Int?
        for line in output.stdout.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Display #") {
                current = Int(line.dropFirst("Display #".count).prefix(while: \.isNumber))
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
            let list = try await manager.availableApps(on: device, refresh: true)
            let cached = try await manager.availableApps(on: device, refresh: false)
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
                manager.startOrFocus(device: device, projection: AppProjection(app: app))
            }
            let mirrors = try pair.map { try #require(manager.sessions[$0.id]) }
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
}
