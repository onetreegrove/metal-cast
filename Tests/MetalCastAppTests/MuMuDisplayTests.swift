import AppKit
import Metal
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("MuMu independent application displays")
struct MuMuDisplayTests {
    @Test func sessionHistoryBoundsIdleWindowsAndSwitches() {
        var series = StreamHistory()
        series.add(.init(fps: 90, bitrateMbps: 40, decodeLatencyMs: 150))
        for _ in 0..<59 { series.add(.init()) }
        series.add(.init(fps: 20, bitrateMbps: 2.2, decodeLatencyMs: 4))
        #expect(series.samples.count == 60)
        #expect(series.summary.contains("1/60") && series.summary.contains("20.0 fps"))
        #expect(series.summary.contains("2.20 Mbps") && series.summary.contains("4.0 ms"))
        series = StreamHistory()
        #expect(series.summary.contains("等待新画面"))
    }

    @Test("MuMu passes regular frames directly and retains only the newest two in a burst")
    func burstDelivery() {
        let start = DispatchTime.now()
        var delivery = MuMuFrameDelivery<Int>()
        #expect(delivery.offer(0, now: start, interactive: false) == 0)
        #expect(delivery.deadline == nil)
        let next = start + .milliseconds(33)
        #expect(delivery.offer(1, now: next, interactive: false) == 1)
        for i in 2...5 {
            #expect(delivery.offer(i, now: next + .milliseconds(2), interactive: false) == nil)
        }
        #expect(delivery.deadline == next + .milliseconds(25))
        #expect(delivery.drain(now: next + .milliseconds(20), interactive: false) == nil)
        #expect(delivery.drain(now: next + .milliseconds(27), interactive: false) == 4)
        #expect(delivery.drain(now: next + .milliseconds(52), interactive: false) == 5)
        #expect(delivery.deadline == nil)
        #expect(delivery.offer(6, now: next + .milliseconds(150), interactive: false) == 6)
    }

    @Test("Input and late wakeups skip stale MuMu frames")
    func immediateDelivery() {
        let zero = DispatchTime.now()
        var delivery = MuMuFrameDelivery<Int>()
        _ = delivery.offer(1, now: zero, interactive: false)
        _ = delivery.offer(2, now: zero, interactive: false)
        #expect(delivery.offer(3, now: zero, interactive: true) == 3)
        #expect(delivery.deadline == nil)
        for i in 4...5 { _ = delivery.offer(i, now: zero, interactive: false) }
        #expect(delivery.drain(now: zero + .milliseconds(27), interactive: true) == 5)
        #expect(delivery.deadline == nil)
        for i in 6...7 { _ = delivery.offer(i, now: zero + .milliseconds(30), interactive: false) }
        #expect(delivery.drain(now: zero + .milliseconds(120), interactive: false) == 7)
        #expect(delivery.deadline == nil)
    }

    @Test("MuMu ceilings preserve lower user limits, resolution, audio and read-only mode")
    func runtimeBudget() throws {
        let settings = MirrorLaunchOptions(selectedResolution: 0, selectedFps: 60, selectedBitrate: 16_000_000,
                                           isAudioEnabled: false, readOnlyMode: true)
        let safe = settings.muMuBudget
        #expect(safe.selectedFps == 30 && safe.selectedBitrate == 4_000_000)
        #expect(safe.selectedResolution == 0 && !safe.isAudioEnabled && safe.readOnlyMode)
        #expect(settings.selectedFps == 60 && settings.selectedBitrate == 16_000_000)
        let low = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 10, selectedBitrate: 600_000)
        #expect(low.muMuBudget == low)
        #expect(MirrorLaunchOptions().muMuBudget.selectedFps == 30)
        let custom = try #require(MirrorSession.resolveServerPath(muMu: true))
        #expect(custom.hasSuffix("/mumu-server.jar") && custom != MirrorSession.resolveServerPath())
    }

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
        input.setConnection(nil)
        input.sendHome()
        #expect(input.connection == nil && homeCount == 1)
        input.setConnection(desktop)
        input.sendHome()
        input.setConnection(readOnly) { homeCount += 1 }
        input.sendHome()
        #expect(homeCount == 1)
    }

    @Test("Transient focus gaps retain the app, persistent loss restores the launcher")
    func missingFocus() {
        var policy = MuMuDisplayPolicy()
        #expect(policy.observe(84) == 84)
        #expect(policy.observe(nil) == nil)
        #expect(policy.observe(nil) == nil)
        #expect(policy.observe(84) == 84)
        #expect(policy.observe(nil) == nil)
        #expect(policy.observe(nil) == nil)
        #expect(policy.observe(nil) == 0)
        #expect(!policy.canOpen)
        #expect(policy.observe(91) == 91)
        #expect(policy.observe(0) == 0)
    }

    @Test("Repeated focus events cannot bypass backoff and a new screen can start immediately")
    func retryBudget() throws {
        var policy = MuMuDisplayPolicy()
        var time = ContinuousClock.now
        #expect(policy.observe(84) == 84 && policy.canOpen)
        for _ in 0..<3 {
            let delay = policy.failed(now: time)
            let interval = try #require(delay)
            #expect(policy.observe(84) == 84)
            #expect(!policy.canOpen(at: time))
            time += interval
            #expect(policy.canOpen(at: time))
        }
        #expect(policy.failed(now: time) == nil)
        #expect(!policy.canOpen(at: time + .seconds(600)))
        #expect(policy.observe(85) == 85 && policy.canOpen)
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

extension MuMuDisplayTests {
    /// Time the handoff without opening an app, sending input or changing foreground focus.
    @Test("Read-only attach to the current MuMu app screen",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MUMU_READONLY_TRANSPORT"] != nil &&
                       ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1"))
    func readOnlyHandoff() async throws {
        _ = NSApplication.shared
        let id = try #require(ProcessInfo.processInfo.environment["METALCAST_MUMU_READONLY_TRANSPORT"])
        let adb = ADBManager.shared
        let devices = try await adb.getDevices()
        let device = try #require(devices.first { $0.transportId == id && $0.state == .device })
        try #require(try await adb.hasMuMuCloner(device))
        let target = try #require(try await adb.focusedMuMuDisplay(device))
        try #require(target > 0)
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { mirror in
            await mirror.launch(presentWindow: false, powerOn: false)
        }
        manager.applyDeviceList([device], generation: 1)
        manager.options = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 15, selectedBitrate: 4_000_000,
                                              isAudioEnabled: false, stayAwake: false, clipboardSyncEnabled: false,
                                              readOnlyMode: true, keyMapEnabled: false)
        manager.startOrFocus(device: device)
        do {
            let mirror = try #require(manager.session(for: device))
            let startup = ContinuousClock.now
            let deadline = startup + .seconds(40)
            while mirror.isCurrent && !mirror.isStreaming && .now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(mirror.isStreaming)
            let start = ContinuousClock.now
            print("[MuMu] Desktop startup \(startup.duration(to: start))")
            let handoff = start + .seconds(20)
            while mirror.isCurrent && mirror.displayID != target && .now < handoff {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(mirror.displayID == target)
            print("[MuMu] Desktop to foreground \(start.duration(to: .now))")
            #expect(!mirror.canControl && mirror.activeMTKView?.inputController.connection == nil)
            #expect(try await adb.focusedMuMuDisplay(device) == target)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(manager.sessions.isEmpty)
    }
}

extension MuMuDisplayTests {
    @Test("A new focus cancels a slow display, binds input with video and reuses the desktop upload",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func simulatedHandoff() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let executable = dir.appendingPathComponent("adb")
        let script = #"""
        #!/bin/sh
        cd "${0%/*}" || exit 1
        case "$*" in
          *get-serialno*) echo simulated ;;
          *"pm path"*) echo package:/system/priv-app/nemu-cloner/nemu-cloner.apk ;;
          *list_encoders*) echo 'List of video encoders:'
            echo '--video-codec=h264 --video-encoder=simulated' ;;
          *" push "*) echo "$*" >> uploads ;;
          *"reverse --remove"*) echo "$*" >> removed ;;
          *"reverse localabstract:"*) for arg do case "$arg" in tcp:*) echo "${arg#tcp:}" > port ;; esac; done ;;
          *video_codec=*) id=0
            for arg do case "$arg" in display_id=*) id=${arg#display_id=} ;; esac; done
            echo "$*" >> launches
            cp port "port-$id"
            exec sleep 30 ;;
          *logcat*) while :; do echo changed; sleep 0.2; done ;;
          *mTopFocusedDisplayId*) id=$(cat focus)
            echo "mTopFocusedDisplayId=$id"
            echo "mBaseDisplayInfo=DisplayInfo{HDMI, displayId $id, state ON, type EXTERNAL, DeviceProductInfo{name=mumuscreen061, ...}}" ;;
        esac
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: executable.path))
        let device = ADBDevice(serial: "simulated", state: .device, model: "MuMu", transportId: "99")
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults, appService: adb) { mirror in
            await mirror.launch(presentWindow: false, powerOn: false,
                                allowHeadless: MTLCreateSystemDefaultDevice() == nil)
        }
        manager.applyDeviceList([device], generation: 1)
        manager.options = MirrorLaunchOptions(isAudioEnabled: false, stayAwake: false, clipboardSyncEnabled: false,
                                              keyMapEnabled: false)
        func focus(_ id: Int) throws {
            try String(id).write(to: dir.appendingPathComponent("focus"), atomically: true, encoding: .utf8)
        }
        func read(_ name: String) -> String {
            (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        try focus(0)
        manager.startOrFocus(device: device)
        var peers = [ADBSocketConnection]()
        defer { peers.forEach { $0.close() } }
        do {
            let mirror = try #require(manager.session(for: device))
            func wait(_ condition: () -> Bool) async throws {
                let limit = ContinuousClock.now + .seconds(5)
                while !condition(), mirror.isCurrent, .now < limit { try await Task.sleep(for: .milliseconds(20)) }
                try #require(condition(), "\(mirror.statusMessage) \(manager.failures)")
            }
            func sendFrame(_ id: Int) async throws -> ADBSocketConnection {
                try await wait { !read("port-\(id)").isEmpty }
                let port = try #require(UInt16(read("port-\(id)").trimmingCharacters(in: .whitespacesAndNewlines)))
                let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: port)
                let video = ADBSocketConnection(endpoint: endpoint)
                let control = ADBSocketConnection(endpoint: endpoint)
                peers += [video, control]
                try await video.connect(timeout: 2)
                let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("MetalCastMediaTests/Fixtures/1.h264")
                let frame = try Data(contentsOf: fixture)
                var packet = Data(repeating: 0, count: 88)
                withUnsafeBytes(of: UInt32(frame.count).bigEndian) { packet.append(contentsOf: $0) }
                try await video.writeAll(packet + frame)
                return control
            }
            let desktop = try await sendFrame(0)
            try await desktop.connect(timeout: 2)
            try await wait { mirror.canControl }
            let input = try #require(mirror.activeMTKView?.inputController)
            let original = try #require(input.connection)
            try focus(84)
            try await wait { !read("port-84").isEmpty }
            // Exactly one frame acknowledgement, then suspend the primary encoder.
            #expect(try await peers[0].readExact(2, timeout: 2) == Data([1, 2]))
            #expect(!mirror.canControl && input.connection == nil)
            // Never send a frame for 84. The next launch must beat the 8-second deadline.
            try focus(85)
            let app = try await sendFrame(85)
            try await Task.sleep(for: .milliseconds(250))
            #expect(!mirror.canControl && input.connection == nil)
            try await app.connect(timeout: 2)
            try await wait { mirror.displayID == 85 && mirror.canControl }
            #expect(input.connection !== original)
            let back = ControlMessage.injectKeycode(action: .down, keycode: 4)
            #expect(input.connection?.hasRecentMuMuInput == false)
            input.sendControlMessage(back)
            #expect(try await app.readExact(back.serialize().count, timeout: 2) == back.serialize())
            #expect(input.connection?.hasRecentMuMuInput == true)
            try focus(0)
            try await wait { mirror.displayID == 0 && input.connection === original }
            #expect(try await peers[0].readExact(1, timeout: 2) == Data([3]))
            let source = ADBManager.mirrorServerPath(id: mirror.id)
            #expect(read("uploads").contains("mumu-server.jar"))
            #expect(read("launches").split(separator: "\n").allSatisfy {
                $0.contains("max_fps=30") && $0.contains("video_bit_rate=4000000")
            })
            #expect(read("uploads").split(separator: "\n").filter { $0.contains(source) }.count == 1)
            #expect(read("launches").split(separator: "\n").filter { $0.contains("cp " + source) }.count == 3)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(read("removed").split(separator: "\n").count == 3)
        #expect(manager.sessions.isEmpty)
    }
}
