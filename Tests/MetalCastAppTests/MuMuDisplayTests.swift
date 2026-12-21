import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("MuMu independent application displays")
struct MuMuDisplayTests {
    @Test("A display-specific HOME action is dropped on rebind and disabled in read-only mode")
    func homeRouting() {
        let input = InputController()
        var homeCount = 0
        let app = ScrcpyConnection(audioEnabled: false)
        let desktop = ScrcpyConnection(audioEnabled: false)
        let readOnly = ScrcpyConnection(audioEnabled: false, controlEnabled: false)
        input.setConnection(app) { homeCount += 1 }
        input.sendHome()
        #expect(homeCount == 1)
        input.setConnection(desktop)
        input.sendHome()
        input.setConnection(readOnly) { homeCount += 1 }
        input.sendHome()
        #expect(homeCount == 1)
    }

    @Test("Focus checks follow completed launcher gestures, never letterbox clicks or cancelled touches")
    func gestureRouting() {
        let input = InputController()
        let view = CGSize(width: 600, height: 600)
        let center = CGPoint(x: 300, y: 300)
        var count = 0
        input.onManualRelease = { count += 1 }
        input.handleMouseDown(at: .zero, in: view)
        input.handleMouseUp(at: .zero, in: view)
        input.handleMouseDown(at: center, in: view)
        input.releaseManualTouch()
        input.handleMouseUp(at: center, in: view)
        #expect(count == 0)
        input.handleMouseDown(at: center, in: view)
        input.handleMouseUp(at: center, in: view)
        #expect(count == 1)
    }

    @Test("A launcher tap switches video and control together, and HOME restores the launcher",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MUMU_DISPLAY_TRANSPORT"] != nil &&
                       ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1"))
    func launcherRoundTrip() async throws {
        _ = NSApplication.shared
        let id = try #require(ProcessInfo.processInfo.environment["METALCAST_MUMU_DISPLAY_TRANSPORT"])
        let adb = ADBManager.shared
        let devices = try await adb.getDevices()
        let device = try #require(devices.first { $0.transportId == id && $0.state == .device })
        try #require(try await adb.hasMuMuCloner(device))
        try #require(try await adb.focusedMuMuDisplay(device) == 0)
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { mirror in
            await mirror.launch(presentWindow: false, powerOn: false)
        }
        manager.applyDeviceList([device], generation: 1)
        manager.options = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 30, selectedBitrate: 8_000_000,
                                              isAudioEnabled: false, stayAwake: false, clipboardSyncEnabled: false,
                                              keyMapEnabled: false)
        manager.startOrFocus(device: device)
        do {
            let mirror = try #require(manager.session(for: device))
            func wait(_ condition: () -> Bool) async throws {
                let deadline = ContinuousClock.now + .seconds(15)
                while !condition(), mirror.isCurrent, .now < deadline { try await Task.sleep(for: .milliseconds(50)) }
                try #require(condition(), "Display \(mirror.displayID), \(mirror.statusMessage)")
            }
            try await wait { mirror.canControl }
            let input = try #require(mirror.activeMTKView?.inputController)
            let desktop = try #require(input.connection)
            let size = input.deviceSize
            // Act only on the MuMu launcher icon in the current UI, never a fixed coordinate.
            let xml = try await ADBProcessRunner.shared.run(args: ["-t", id, "shell", "uiautomator dump /dev/stdout | cat"], timeout: 6).stdout
            let bounds = try #require(xml.firstMatch(of: #/bounds="\[0,0\]\[(\d+),(\d+)\]"/#))
            let icon = try #require(xml.firstMatch(of: #/<node [^>]*text="应用分身"[^>]*package="app.lawnchair"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/#))
            let view = CGSize(width: try #require(Int(bounds.1)), height: try #require(Int(bounds.2)))
            let point = CGPoint(x: try #require(Int(icon.1)) + (try #require(Int(icon.3))),
                                y: try #require(Int(icon.2)) + (try #require(Int(icon.4))))
            try #require(try await adb.focusedMuMuDisplay(device) == 0)
            let center = CGPoint(x: point.x / 2, y: point.y / 2)
            input.handleMouseDown(at: center, in: view)
            try await Task.sleep(for: .milliseconds(60))
            input.handleMouseUp(at: center, in: view)
            try await wait { mirror.displayID > 0 }
            let app = try #require(input.connection)
            print("[MuMu] desktop \(size) → display \(mirror.displayID) \(input.deviceSize)")
            #expect(app !== desktop && app.playbackControl.ready)
            #expect(try await adb.focusedMuMuDisplay(device) == mirror.displayID)
            // Check Android's actual touch target before lifting the finger on
            // the blank top margin of the cloner. A ready TCP socket alone is insufficient.
            let focused = try await ADBProcessRunner.shared.run(args: ["-t", id, "shell",
                "dumpsys window displays | grep mCurrentFocus"], timeout: 3).stdout
            try #require(focused.contains("com.netease.mumu.cloner/"))
            let appSize = input.deviceSize
            let margin = CGPoint(x: appSize.width / 2, y: 2)
            input.handleMouseDown(at: margin, in: appSize)
            let touch = try? await ADBProcessRunner.shared.run(args: ["-t", id, "shell",
                "dumpsys input | grep -A3 ' \(mirror.displayID): down=true'"], timeout: 3).stdout
            input.handleMouseUp(at: margin, in: appSize)
            #expect(touch?.contains("com.netease.mumu.cloner/") == true)
            input.sendHome()
            try await wait { mirror.displayID == 0 }
            #expect(try await adb.focusedMuMuDisplay(device) == 0)
            #expect(input.connection === desktop && input.deviceSize == size)
            #expect(mirror.canControl && !app.playbackControl.ready)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(manager.sessions.isEmpty)
    }
}
