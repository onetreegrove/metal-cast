import AppKit
import MetalCastMedia
@testable import MetalCastCore
import Testing
@testable import MetalCastApp

/// Opt in with the transport ID of a MuMu device with the offline fixture and its native copy.
@MainActor
struct MuMuSmokeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["METALCAST_MUMU_TRANSPORT"] != nil))
    func liveMuMu() async throws {
        _ = NSApplication.shared
        let transport = try #require(ProcessInfo.processInfo.environment["METALCAST_MUMU_TRANSPORT"])
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false) }
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.transportId == transport && $0.state == .device })
        func shell(_ command: String) async throws -> String {
            let response = try await ADBProcessRunner.shared.run(args: ["-t", transport, "shell", command], timeout: 12)
            return response.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cloner = try await shell("pm path --user 0 com.netease.mumu.cloner")
        try #require(cloner == "package:/system/priv-app/nemu-cloner/nemu-cloner.apk")
        manager.selectedDevice = device
        manager.options = MirrorLaunchOptions(selectedResolution: 1080, selectedFps: 30, selectedBitrate: 4_000_000)
        let name = "com.justonetree.metalcast.probe"
        let catalog = try await manager.catalog(for: device, refresh: true)
        let main = try #require(catalog.apps.first { $0.packageName == name && $0.space == .personal(0) })
        try #require(catalog.profile == .muMu)
        let copy = try #require(catalog.apps.first { $0.packageName == name && $0.space.badge != nil })
        try #require(catalog.requiresMuMuManager(main) && !catalog.copiesIncomplete)
        await #expect(throws: ADBError.self) {
            try await manager.appService.validateRemoval(main, on: device, user: 0)
        }
        let model = AppManagerModel(device: device, session: manager)
        model.refresh(force: false)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.canChange)
        manager.appOptions.preferMuMuNativeDisplay = ProcessInfo.processInfo.environment["METALCAST_MUMU_VIRTUAL"] == nil
        func start(_ app: AndroidApp) async throws -> MirrorSession {
            model.launch(app)
            let stream = try #require(manager.session(for: device, app: app))
            let end = ContinuousClock.now + .seconds(80)
            while stream.isCurrent && !stream.canControl && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(100))
            }
            if !stream.isStreaming { await stream.cleanupTask?.value }
            try #require(stream.canControl, "Startup failed: \(manager.failures)")
            try await Task.sleep(for: .seconds(1))
            return stream
        }
        func pid(_ user: Int) async throws -> Int {
            let ps = try await shell("ps -A -ww -o USER,PID,NAME | grep -F '\(name)'")
            let matches = ps.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 3, fields[0].hasPrefix("u\(user)_"), fields[2] == name else { return nil }
                return Int(fields[1])
            }
            try #require(matches.count == 1, "Expected one probe process for user \(user)")
            return try #require(matches.first)
        }
        func hasMapping(_ socket: String) async throws -> Bool {
            let response = try await ADBProcessRunner.shared.run(args: ["-t", transport, "reverse", "--list"], timeout: 10)
            try #require(response.exitCode == 0)
            return response.stdout.split(whereSeparator: \.isWhitespace).contains("localabstract:\(socket)")
        }
        func hasServer(_ socket: String) async throws -> Bool {
            let id = socket.dropFirst("scrcpy_".count)
            try #require(socket.hasPrefix("scrcpy_") && id.count == 8 && id.allSatisfy(\.isHexDigit))
            let count = try await shell("ps -A -ww -o ARGS | grep '[c]om.genymobile.scrcpy.Server' | grep -cF 'scid=\(id)'")
            return try #require(Int(count)) > 0
        }
        func assertReleased(_ socket: String) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            repeat {
                let mapped = try await hasMapping(socket)
                let running = try await hasServer(socket)
                if !mapped && !running { return }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            Issue.record("Test socket or server survived shutdown: \(socket)")
        }
        func count(_ user: Int) async throws -> Int {
            let result = try await shell("logcat -d -s CloneProbe:I | grep -F 'UserHandle{\(user)} count=' | tail -1")
            return try #require(Int(result.components(separatedBy: "count=").last ?? ""))
        }
        func luma(_ stream: MirrorSession) throws -> Int {
            let renderer = try #require(stream.mirrorWindowController?.mtkView.delegate as? MetalRenderer)
            let frame = try #require(renderer.latestFrame())
            try #require(CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            let bytes = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, 0)).assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
            var low: UInt8 = 255, high: UInt8 = 0, sum = 0
            for y in stride(from: 0, to: CVPixelBufferGetHeight(frame), by: 2) {
                for x in stride(from: 0, to: CVPixelBufferGetWidth(frame), by: 2) {
                    let pixel = bytes[y * row + x]
                    low = min(low, pixel)
                    high = max(high, pixel)
                    sum += Int(pixel)
                }
            }
            print("MuMu display \(stream.displayID ?? -1) luma \(low)...\(high) checksum \(sum)")
            #expect(high - low > 50)
            return sum
        }
        func tap(_ stream: MirrorSession) async throws {
            let display = try #require(stream.displayID)
            let app = try #require(stream.projection?.app)
            let state = try await shell("dumpsys activity activities | grep -E '^Display #|topResumedActivity='")
            try #require(ADBManager.displayMatch(state, app: app, display: display) == .target)
            try #require(stream.canControl)
            let before = try await count(app.space.user)
            let original = try luma(stream)
            let input = try #require(stream.mirrorWindowController?.mtkView.inputController)
            let point = CGPoint(x: 360, y: 640)
            let size = CGSize(width: 720, height: 1280)
            input.handleMouseDown(at: point, in: size)
            try await Task.sleep(for: .milliseconds(90))
            input.handleMouseUp(at: point, in: size)
            try await Task.sleep(for: .seconds(1))
            #expect(try await count(app.space.user) == before + 1)
            #expect(try luma(stream) != original)
        }
        do {
            let activeCloner = try await shell("dumpsys activity activities | grep 'topResumedActivity=.*com.netease.mumu.cloner/'")
            if model.useMuMuScreen && activeCloner.isEmpty {
                let cloner = try #require(catalog.muMuCloner)
                let management = try await start(cloner)
                _ = try luma(management)
                management.stop()
                await management.cleanupTask?.value
            }
            let original = try await start(main)
            let clone = try await start(copy)
            try #require(clone.displayID != original.displayID && original.canControl)
            let mainDisplay = try #require(original.displayID)
            let oldDisplay = try #require(clone.displayID)
            let mainSocket = try #require(original.currentSocketName)
            let oldSocket = try #require(clone.currentSocketName)
            try #require(try await hasMapping(mainSocket))
            try #require(try await hasMapping(oldSocket))
            try #require(try await hasServer(oldSocket))
            let mainPID = try await pid(0)
            let oldPID = try await pid(copy.space.user)
            let previous = try await count(copy.space.user)
            try await tap(original)
            #expect(try await count(copy.space.user) == previous)
            let current = try await count(0)
            try await tap(clone)
            #expect(try await count(0) == current)
            clone.openConfirmedInstance(restart: true)
            try #require(!clone.canControl)
            let restartLimit = ContinuousClock.now + .seconds(80)
            while manager.session(for: device, app: copy)?.canControl != true && ContinuousClock.now < restartLimit {
                if manager.failures[device.id] != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let restarted = try #require(manager.session(for: device, app: copy), "Restart failed: \(manager.failures)")
            try #require(restarted.canControl && original.canControl && original.displayID != restarted.displayID)
            try await Task.sleep(for: .seconds(1))
            let newPID = try await pid(copy.space.user)
            let newDisplay = try #require(restarted.displayID)
            let newSocket = try #require(restarted.currentSocketName)
            try #require(manager.session(for: device, app: main) === original)
            #expect(try await pid(0) == mainPID)
            #expect(newPID != oldPID)
            #expect(original.displayID == mainDisplay && original.currentSocketName == mainSocket)
            #expect(try await hasMapping(mainSocket))
            let state = try await shell("dumpsys activity activities | grep -E '^Display #|topResumedActivity='")
            try #require(ADBManager.displayMatch(state, app: main, display: mainDisplay) == .target)
            try #require(ADBManager.displayMatch(state, app: copy, display: newDisplay) == .target)
            if model.useMuMuScreen {
                try #require(restarted !== clone && !clone.isCurrent && clone.connection == nil && newSocket != oldSocket)
                try await assertReleased(oldSocket)
            } else {
                #expect(restarted === clone && newDisplay == oldDisplay && newSocket == oldSocket)
            }
            #expect(try await hasMapping(newSocket))
            #expect(try await hasServer(newSocket))
            print("MuMu main PID \(mainPID) display \(mainDisplay), copy PID \(oldPID) -> \(newPID), display \(oldDisplay) -> \(newDisplay)")
            #expect(try await count(copy.space.user) == previous + 1)
            try await tap(restarted)
            #expect(try await count(0) == current)
            restarted.stop()
            await restarted.cleanupTask?.value
            try await assertReleased(newSocket)
            try await tap(original)
            if model.useMuMuScreen {
                let sibling = try await start(copy)
                let socket = try #require(sibling.currentSocketName)
                let before = try await pid(copy.space.user)
                sibling.openConfirmedInstance(restart: true)
                manager.stopSessions(for: device)
                await sibling.cleanupTask?.value
                await original.cleanupTask?.value
                try await Task.sleep(for: .milliseconds(400))
                try #require(manager.sessions.isEmpty)
                #expect(try await pid(copy.space.user) == before)
                try await assertReleased(socket)
                print("MuMu Stop All cancelled restart")
            } else {
                original.stop()
                await original.cleanupTask?.value
            }
            try await assertReleased(mainSocket)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(manager.sessions.isEmpty)
    }
}
