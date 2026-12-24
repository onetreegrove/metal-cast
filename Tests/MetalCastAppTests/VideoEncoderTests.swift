import AppKit
import AVFoundation
import Metal
import MetalCastCore
import Testing
@testable import MetalCastApp

private var canTestOffscreenStream: Bool {
    MTLCreateSystemDefaultDevice() != nil || ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"
}

@MainActor
@Suite("Video encoder negotiation")
struct VideoEncoderTests {
    @Test("Query video encoders only on explicitly selected transports",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_ENCODER_TRANSPORTS"] != nil))
    func liveEncoderProbe() async throws {
        let ids = try #require(ProcessInfo.processInfo.environment["METALCAST_ENCODER_TRANSPORTS"])
        let devices = try await ADBManager.shared.getDevices()
        let suite = "MetalCast.EncoderProbe.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Use live inventories, but stop at codec selection. Never open a device display.
        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList(devices, generation: 1)
        for id in ids.split(separator: ",").map(String.init) {
            let device = try #require(devices.first { $0.transportId == id && $0.state == .device })
            let found = await manager.detectVideoEncoders(for: device)
            let supported = try #require(found)
            try #require(supported.h264 || supported.h265)
            manager.selectedDevice = device
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: device)
            let mirror = try #require(manager.session(for: device))
            let ready = await mirror.prepareVideoCodec()
            try #require(ready)
            #expect(mirror.options.selectedCodec == (supported.h265 ? "h265" : "h264"))
            print("[VideoEncoderProbe] \(device.mirrorTitle) H.264=\(supported.h264) H.265=\(supported.h265) full=\(mirror.liveTelemetry.codecName)")
            mirror.stop()
            await mirror.cleanupTask?.value
        }
    }

    private let phone = ADBDevice(serial: "encoder-test", state: .device, transportId: "7")
    private let peer = ADBDevice(serial: "other", state: .device, transportId: "8")

    private func withManager(
        render: Bool = false,
        clipboard: ClipboardManager? = nil,
        _ test: (SessionManager, URL) async throws -> Void
    ) async throws {
        let suite = "MetalCast.EncoderTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let adb = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        cd "\(dir.path)" || exit 1
        shift 2
        echo "$*" >> commands
        case "$*" in
          *get-serialno*) if [ -f wifi ]; then echo 192.0.2.17:5555; elif [ "$2" = 8 ]; then echo other; else echo encoder-test; fi ;;
          *ro.serialno*) cat hardware ;;
          *get-current-user*) cat user ;;
          *ro.build.version.sdk*) cat sdk ;;
          *"pm path"*) if [ -e mumu ]; then echo package:/system/priv-app/nemu-cloner/nemu-cloner.apk; fi ;;
          *list_encoders=true)
            if [ -e slow ]; then sleep 0.2; fi
            if [ -e unknown ]; then echo "malformed output"; exit 0; fi
            echo '[server] INFO: List of video encoders:'
            echo '    --video-codec=h264 --video-encoder=OMX.google.h264.encoder'
            if [ "$2" = 8 ]; then echo '    --video-codec=h265 --video-encoder=c2.android.hevc.encoder'; fi
            ;;
          *"reverse localabstract:"*)
            for arg do case "$arg" in tcp:*) echo "${arg#tcp:}" >> ports ;; esac; done ;;
          *video_codec=h265*) echo '[server] ERROR: Capture/encoding error: java.lang.IllegalArgumentException: null' >&2; exit 1 ;;
          *video_codec=h264*) if [ -f stream ]; then exec sleep 30; fi; echo '[server] ERROR: MediaCodec$CodecException: ERROR_INSUFFICIENT_RESOURCE' >&2; exit 1 ;;
          *" push "*) if [ -f stalled ]; then echo $$ > push.pid; exec /bin/sleep 30; fi; exit 0 ;;
          *" shell rm "*|*" reverse "*) exit 0 ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let service = ADBManager(runner: ADBProcessRunner(customAdbPath: adb.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, clipboard: clipboard, appService: service) { mirror in
            if render {
                await mirror.launch(presentWindow: false, powerOn: false,
                                    allowHeadless: MTLCreateSystemDefaultDevice() == nil)
            }
        }
        manager.applyDeviceList([phone, peer], generation: 1)
        do {
            try await test(manager, dir)
        } catch {
            await manager.stopAllAndAwaitCleanup()
            throw error
        }
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Inventory ignores audio and does not mistake malformed results for missing encoders")
    func inventory() throws {
        let output = """
        [server] INFO: List of video encoders:
          --video-codec=h264 --video-encoder=OMX.google.h264.encoder (hybrid)
          --video-codec=vp9 --video-encoder=OMX.google.vp9.encoder
        [server] INFO: List of audio encoders:
          --audio-codec=aac --audio-encoder=c2.android.hevc.encoder
        """
        let found = try #require(VideoEncoders(listing: output))
        #expect(found.h264 && !found.h265 && found.resolved("h265") == "h264")
        #expect(MirrorQualityPreset.smooth.summary(for: found).hasSuffix("H.264"))
        #expect(VideoEncoders(listing: "[server] INFO: List of video encoders:") == nil)
        #expect(VideoEncoders(h264: false, h265: false).resolved("h264") == nil)
        #expect(VideoEncoders(h264: false, h265: true).resolved("h264") == "h265")
    }

    @Test("Concurrent probes share a transport, invalidations discard results and preserve peer devices")
    func probeLifetime() async throws {
        try await withManager { manager, dir in
            let slow = dir.appendingPathComponent("slow")
            try Data().write(to: slow)
            let one = Task { await manager.detectVideoEncoders(for: phone) }
            let two = Task { await manager.detectVideoEncoders(for: phone) }
            let results = await [one.value, two.value]
            #expect(results == [.init(h264: true, h265: false), .init(h264: true, h265: false)])
            await manager.detectVideoEncoders(for: phone)
            let log = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
            #expect(log.components(separatedBy: "list_encoders=true").count == 2)
            #expect(log.contains("-t 7 shell rm -f /data/local/tmp/metalcast-"))
            let old = Task { await manager.detectVideoEncoders(for: peer) }
            let limit = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < limit {
                let commands = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
                if commands.contains("-t 8 shell CLASSPATH=") { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            manager.applyDeviceList([phone], generation: 1)
            #expect(await old.value == nil)
            #expect(manager.videoEncoders[phone.id] != nil && manager.videoEncoders[peer.id] == nil)
            manager.applyDeviceList([phone, peer], generation: 2)
            #expect(manager.videoEncoders.isEmpty)
            try FileManager.default.removeItem(at: slow)
            await manager.detectVideoEncoders(for: peer)
            #expect(manager.videoEncoders[peer.id]?.h265 == true)
        }
    }

    @Test("Preflight chooses H.264 without changing the saved preset or lowering other settings")
    func preflight() async throws {
        try await withManager { manager, _ in
            manager.options.applyPreset(.smooth)
            let original = manager.options
            manager.startOrFocus(device: phone)
            let mirror = try #require(manager.session(for: phone))
            #expect(await mirror.prepareVideoCodec())
            #expect(mirror.options.selectedCodec == "h264" && mirror.liveTelemetry.codecName == "H.264")
            #expect(mirror.options.selectedResolution == 0 && mirror.options.selectedFps == 120)
            #expect(mirror.options.selectedBitrate == 32_000_000 && manager.options == original)
            #expect(mirror.codecNotice != nil)
        }
    }

    @Test("MuMu detection resolves the first launch before codec fallback and preserves explicit choices")
    func muMuPreflight() async throws {
        try await withManager { manager, dir in
            try Data().write(to: dir.appendingPathComponent("mumu"))
            manager.globalDefaultFullOptions.applyPreset(.smooth)
            manager.options.invertScroll = true
            manager.startOrFocus(device: phone)
            let first = try #require(manager.session(for: phone))
            #expect(first.options.selectedCodec == "h265")
            #expect(await first.prepareVideoCodec())
            #expect(first.usesMuMuPacing && first.codecNotice == nil)
            #expect(first.options.selectedCodec == "h264" && first.options.invertScroll)
            #expect(manager.options.selectedFps == 30 && manager.globalDefaultFullOptions.selectedFps == 120)
            first.stop()
            await first.cleanupTask?.value

            let multiple = try #require(manager.preferences.library().profiles.first { $0.name == "MuMu 多开" })
            manager.preferences.saveLink(.init(profileID: multiple.id), serial: phone.serial)
            manager.applyDeviceList([phone], generation: 2)
            await manager.identifyForSettings(phone)
            #expect(manager.options.selectedFps == 15)
            manager.startOrFocus(device: phone)
            let second = try #require(manager.session(for: phone))
            #expect(await second.prepareVideoCodec())
            #expect(second.options.selectedFps == 15 && !second.options.isAudioEnabled)
            #expect(manager.preferences.deviceLink(phone.serial).profileID == multiple.id)
        }
    }

    @Test("Wireless preflight keeps settings, prioritizes MuMu, and only retries stock once")
    func wirelessPreflight() async throws {
        try await withManager { manager, dir in
            let wifi = ADBDevice(serial: "192.0.2.17:5555", state: .device, transportId: "7")
            try Data().write(to: dir.appendingPathComponent("wifi"))
            let sdk = dir.appendingPathComponent("sdk")
            try Data("28".utf8).write(to: sdk)
            manager.applyDeviceList([wifi], generation: 2)
            manager.selectedDevice = wifi
            manager.options.applyPreset(.smooth)
            let original = manager.options
            manager.startOrFocus(device: wifi)
            let legacy = try #require(manager.session(for: wifi))
            #expect(await legacy.prepareVideoCodec())
            #expect(legacy.feedback == .none && legacy.options.selectedFps == 120)
            legacy.stop()
            await legacy.cleanupTask?.value

            try Data("33".utf8).write(to: sdk)
            manager.startOrFocus(device: wifi)
            let first = try #require(manager.session(for: wifi))
            #expect(await first.prepareVideoCodec())
            #expect(first.usesWirelessPacing && !first.usesMuMuPacing)
            #expect(first.options.selectedFps == 60 && first.options.selectedBitrate == 8_000_000)
            #expect(first.options.selectedResolution == original.selectedResolution && manager.options == original)
            first.serverFailed("GL capture unavailable")
            await first.cleanupTask?.value
            let retry = try #require(manager.session(for: wifi))
            #expect(await retry.prepareVideoCodec())
            #expect(retry.wirelessFallback && retry.feedback == .none)
            #expect(retry.options == first.options)
            retry.serverFailed("failed")
            await retry.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
            try Data().write(to: dir.appendingPathComponent("mumu"))
            manager.startOrFocus(device: wifi)
            let emulator = try #require(manager.session(for: wifi))
            #expect(await emulator.prepareVideoCodec())
            #expect(emulator.feedback == .muMu && !emulator.usesWirelessPacing)
        }
    }

    @Test("Unknown inventory allows the requested codec and does not poison subsequent probes")
    func unknownInventory() async throws {
        try await withManager { manager, dir in
            let flag = dir.appendingPathComponent("unknown")
            try Data().write(to: flag)
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: phone)
            let mirror = try #require(manager.session(for: phone))
            #expect(await mirror.prepareVideoCodec())
            #expect(manager.videoEncoders.isEmpty && mirror.options.selectedCodec == "h265")
            try FileManager.default.removeItem(at: flag)
            let next = await manager.detectVideoEncoders(for: phone)
            #expect(next?.h265 == false)
        }
    }

    @Test("A split fatal log retries once with H.264 and leaves peer devices and defaults alone")
    func retryFullDevice() async throws {
        try await withManager { manager, _ in
            manager.selectedDevice = peer
            manager.options.applyPreset(.smooth)
            let before = manager.options
            manager.startOrFocus(device: phone)
            let other = try #require(manager.session(for: phone))
            manager.startOrFocus(device: peer)
            let first = try #require(manager.session(for: peer))
            #expect(await first.prepareVideoCodec())
            first.receiveServerLog("[server] ERROR: Capture/encoding error: java.lang.IllegalArg")
            first.receiveServerLog("umentException: null\n[server] INFO: Applying video encoder constraints\n")
            #expect(first.isCurrent && !first.restartPending)
            first.serverFailed("服务已退出")
            #expect(first.restartPending)
            await first.cleanupTask?.value
            let retry = try #require(manager.session(for: peer))
            #expect(retry.id != first.id && retry.retryReason == .configuration)
            #expect(await retry.prepareVideoCodec())
            var expected = first.options
            expected.selectedCodec = "h264"
            #expect(retry.options == expected)
            #expect(retry.liveTelemetry.codecName == "H.264")
            #expect(retry.options.selectedFps == 120 && manager.options == before)
            #expect(retry.codecNotice == VideoEncoderFailure.configuration.fallbackNotice)
            #expect(other.isCurrent && manager.failures.isEmpty)
            first.serverFailed("旧进程的延迟退出")
            retry.receiveServerLog("[server] ERROR: MediaCodec$CodecException: ERROR_INSUFFICIENT_RESOURCE")
            retry.serverFailed("服务已退出")
            await retry.cleanupTask?.value
            #expect(manager.session(for: peer) == nil && other.isCurrent)
            #expect(manager.failures[peer.id]?.contains("H.264 编码资源不足") == true)
        }
    }

    @Test("Diagnostics distinguish missing codecs, parameter rejection, resource exhaustion and unrelated logs")
    func diagnostics() {
        #expect(VideoEncoderFailure.classify("[server] ERROR: Could not create default video encoder for h265") == .missing)
        #expect(VideoEncoderFailure.classify("Failed to initialize video/hevc, error 0xfffffffe (NAME_NOT_FOUND)") == .missing)
        #expect(VideoEncoderFailure.classify("Capture/encoding error: java.lang.IllegalArgumentException: null") == .configuration)
        #expect(VideoEncoderFailure.classify("MediaCodec$CodecException: ERROR_INSUFFICIENT_RESOURCE") == .resources)
        #expect(VideoEncoderFailure.classify("[server] ERROR: Video encoder failed") == .encoding)
        #expect(VideoEncoderFailure.classify("[server] ERROR: Audio encoding failed\nandroid.media.MediaCodec$CodecException: ERROR_INSUFFICIENT_RESOURCE") == nil)
        #expect(VideoEncoderFailure.classify("[server] INFO: Applying video encoder constraints") == nil)
    }

    @MainActor
    private final class MockStreams {
        let manager: SessionManager
        let dir: URL
        var sockets = [ADBSocketConnection]()

        init(_ manager: SessionManager, _ dir: URL) {
            self.manager = manager
            self.dir = dir
        }

        func close() { sockets.forEach { $0.close() } }

        func wait(_ ready: @MainActor () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !ready(), .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(ready(), "Session state: \(manager.failures)")
        }

        func ports() -> [UInt16] {
            let list = try? String(contentsOf: dir.appendingPathComponent("ports"), encoding: .utf8)
            return list?.split(separator: "\n").compactMap { UInt16($0) } ?? []
        }

        func attach(_ device: ADBDevice, at index: Int) async throws -> MirrorSession {
            try await wait { ports().count > index }
            let mirror = try #require(manager.session(for: device))
            let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: ports()[index])
            let video = ADBSocketConnection(endpoint: endpoint)
            let control = ADBSocketConnection(endpoint: endpoint)
            sockets += [video, control]
            try await video.connect(timeout: 2)
            if !mirror.options.readOnlyMode { try await control.connect(timeout: 2) }
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("MetalCastMediaTests/Fixtures/1.h264")
            let frame = try Data(contentsOf: fixture)
            var packet = Data(repeating: 0, count: 88)
            withUnsafeBytes(of: UInt32(frame.count).bigEndian) { packet.append(contentsOf: $0) }
            try await video.writeAll(packet + frame)
            try await wait { mirror.isStreaming && (mirror.options.readOnlyMode || mirror.canControl) }
            return mirror
        }
    }

    @Test("Clipboard traffic follows the key window, including when only one stream remains",
          .enabled(if: canTestOffscreenStream))
    func clipboardWindowFocus() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardManager(pasteboard: board)
        try await withManager(render: true, clipboard: clipboard) { manager, dir in
            try Data().write(to: dir.appendingPathComponent("stream"))
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            let profile = MirrorLaunchOptions(isAudioEnabled: false, stayAwake: false,
                                              clipboardSyncEnabled: true, keyMapEnabled: false)
            for device in [phone, peer] { manager.preferences.save(profile, for: device) }
            func copy(_ text: String) {
                board.clearContents()
                board.setString(text, forType: .string)
            }
            func expectNext(_ message: ControlMessage, on socket: ADBSocketConnection) async throws {
                let bytes = message.serialize()
                let received = try await socket.readExact(bytes.count, timeout: 2)
                #expect(received == bytes)
            }
            let gained = Notification(name: NSWindow.didBecomeKeyNotification)
            let lost = Notification(name: NSWindow.didResignKeyNotification)
            manager.startOrFocus(device: phone)
            let a = try await streams.attach(phone, at: 0)
            let first = try #require(a.workspace)
            let connection = try #require(a.connection)
            let control = streams.sockets[1]
            #expect(manager.clipboardOwnerID == nil && clipboard.ownerID == nil)
            copy("before focus")
            first.windowDidBecomeKey(gained)
            try #require(a.ownsClipboard && clipboard.ownerID == a.id)
            clipboard.checkMacClipboard()
            copy("focused")
            clipboard.checkMacClipboard()
            try await expectNext(.setClipboard(text: "focused", paste: false), on: control)

            let oldVersion = clipboard.lease.current
            first.windowDidResignKey(lost)
            #expect(manager.clipboardOwnerID == nil && clipboard.ownerID == nil)
            copy("while inactive")
            clipboard.checkMacClipboard()
            clipboard.handleDeviceClipboard("background", from: a.id, version: clipboard.lease.current)
            #expect(board.string(forType: .string) == "while inactive")
            copy("just before refocus")
            first.windowDidBecomeKey(gained)
            clipboard.handleDeviceClipboard("delayed", from: a.id, version: oldVersion)
            #expect(board.string(forType: .string) == "just before refocus")
            clipboard.checkMacClipboard()
            // Only the explicit paste should reach the socket, with no queued auto-sync.
            first.mtkView.pasteText("manual")
            try await expectNext(.setClipboard(text: "manual", paste: true), on: control)
            copy("after refocus")
            clipboard.checkMacClipboard()
            try await expectNext(.setClipboard(text: "after refocus", paste: false), on: control)

            first.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification))
            #expect(!a.ownsClipboard && clipboard.ownerID == nil)
            first.windowDidBecomeKey(gained)
            #expect(a.ownsClipboard)
            first.applicationActivityChanged(isActive: false)
            #expect(!a.ownsClipboard && clipboard.ownerID == nil)
            copy("while another app was active")
            first.applicationActivityChanged(isActive: true)
            #expect(!a.ownsClipboard) // The offscreen window has not become key.
            first.windowDidBecomeKey(gained)
            clipboard.checkMacClipboard()

            manager.startOrFocus(device: peer)
            let b = try await streams.attach(peer, at: 1)
            let second = try #require(b.workspace)
            #expect(a.ownsClipboard && !b.ownsClipboard)
            second.windowDidBecomeKey(gained)
            first.windowDidResignKey(lost)
            #expect(b.ownsClipboard && clipboard.ownerID == b.id)
            copy("second only")
            clipboard.checkMacClipboard()
            try await expectNext(.setClipboard(text: "second only", paste: false), on: streams.sockets[3])
            second.windowDidResignKey(lost)
            b.stop()
            await b.cleanupTask?.value
            #expect(a.isStreaming && manager.clipboardOwnerID == nil && clipboard.ownerID == nil)
            copy("unfocused survivor")
            clipboard.checkMacClipboard()
            connection.sendControlMessage(.rotateDevice)
            try await expectNext(.rotateDevice, on: control)
        }
    }

    @Test("Focus cannot override read-only mode or disabled clipboard sync",
          .enabled(if: canTestOffscreenStream), arguments: [true, false])
    func clipboardPermissions(_ readOnly: Bool) async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try await withManager(render: true, clipboard: ClipboardManager(pasteboard: board)) { manager, dir in
            try Data().write(to: dir.appendingPathComponent("stream"))
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            let profile = MirrorLaunchOptions(isAudioEnabled: false, stayAwake: false,
                                              clipboardSyncEnabled: readOnly, readOnlyMode: readOnly, keyMapEnabled: false)
            manager.preferences.save(profile, for: phone)
            manager.startOrFocus(device: phone)
            let a = try await streams.attach(phone, at: 0)
            let workspace = try #require(a.workspace)
            workspace.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
            #expect(a.canControl == !readOnly)
            #expect(!a.ownsClipboard && manager.clipboard.ownerID == nil)
        }
    }

    @Test("Closing a window, losing its connection and quitting all seal a playable recording",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"),
          arguments: ["window", "disconnect", "quit"])
    func recordingTermination(_ scenario: String) async throws {
        _ = NSApplication.shared
        try await withManager(render: true) { manager, dir in
            try Data().write(to: dir.appendingPathComponent("stream"))
            manager.screenshotDirectoryPath = dir.path
            try #require(manager.hasValidCustomScreenshotDirectory)
            manager.preferences.save(MirrorLaunchOptions(selectedCodec: "h264", isAudioEnabled: false,
                stayAwake: false, clipboardSyncEnabled: false, keyMapEnabled: false), for: phone)
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            manager.startOrFocus(device: phone)
            let mirror = try await streams.attach(phone, at: 0)
            let feed = try #require(mirror.connection?.onVideoPacket)
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("MetalCastMediaTests/Fixtures/1.h264")
            let frame = try Data(contentsOf: fixture)
            mirror.toggleVideoRecording()
            try #require(mirror.isRecordingVideo)
            for timestamp in [2_000_000, 2_040_000, 2_080_000, 0, 40_000, 80_000] {
                feed(frame, Int64(timestamp))
            }
            switch scenario {
            case "window":
                let workspace = try #require(mirror.workspace)
                workspace.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            case "disconnect": streams.sockets[0].close()
            default: await manager.stopAllAndAwaitCleanup()
            }
            try await streams.wait { manager.sessions.isEmpty && !manager.hasPendingRecordings }
            let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "mp4" }
            try #require(files.count == 1 && !files[0].lastPathComponent.hasPrefix("."))
            let asset = AVURLAsset(url: files[0])
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            try #require(reader.startReading())
            var frames = 0
            while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
            #expect(reader.status == .completed && frames == 6)
        }
    }

    @Test func gestureEdges() throws {
        let target = ControlMessage.Size(width: 65535, height: 2)
        let mapped = try #require(GroupInputRouter.map(.init(x: .max, y: -1),
            from: .init(width: 2, height: 1), to: target))
        #expect(mapped.x == 65534 && mapped.y == 0)
        #expect(GroupInputRouter.map(.init(x: 0, y: 0), from: .init(width: 0, height: 1), to: target) == nil)
    }

    @Test("Touch sync is opt-in, normalized and releases before control stops",
          .enabled(if: canTestOffscreenStream))
    func groupGesture() async throws {
        _ = NSApplication.shared
        try await withManager(render: true) { manager, dir in
            try Data().write(to: dir.appendingPathComponent("stream"))
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            for (index, device) in [phone, peer].enumerated() {
                manager.preferences.save(MirrorLaunchOptions(isAudioEnabled: false, stayAwake: false,
                    clipboardSyncEnabled: false, keyMapEnabled: false), for: device)
                manager.startOrFocus(device: device)
                _ = try await streams.attach(device, at: index)
            }
            let a = try #require(manager.session(for: phone))
            let b = try #require(manager.session(for: peer))
            let leader = try #require(a.activeMTKView?.inputController)
            let follower = try #require(b.activeMTKView?.inputController)
            let link = try #require(follower.connection)
            manager.toggleGroupControl(leader: a)
            #expect(!manager.syncManualInput)
            let touch = ControlMessage.injectTouch(action: .down, pointerId: 1,
                position: .init(x: 50, y: 200), resolution: .init(width: 101, height: 201))
            follower.deviceSize = CGSize(width: 301, height: 401)
            leader.sendControlMessage(touch)
            manager.setManualInputSync(true)
            leader.sendText("private")
            leader.sendUnicodeText("private")
            leader.send(touch, source: .gameMap)
            leader.sendKeycode(19)
            leader.sendControlMessage(.injectScroll(position: .init(x: 50, y: 200),
                resolution: .init(width: 101, height: 201), hScroll: 1, vScroll: -1))
            leader.sendControlMessage(touch)
            manager.setGroupControlEnabled(false)
            #expect(!manager.syncManualInput)
            let size = ControlMessage.Size(width: 301, height: 401)
            let point = ControlMessage.Point(x: 150, y: 400)
            let expected: [ControlMessage] = [
                .injectKeycode(action: .down, keycode: 19), .injectKeycode(action: .up, keycode: 19),
                .injectScroll(position: point, resolution: size, hScroll: 1, vScroll: -1),
                .injectTouch(action: .down, pointerId: GroupInputRouter.pointer, position: point, resolution: size),
                .injectTouch(action: .up, pointerId: GroupInputRouter.pointer, position: point, resolution: size),
                .rotateDevice
            ]
            link.sendControlMessage(.rotateDevice)
            let bytes = expected.reduce(Data()) { $0 + $1.serialize() }
            #expect(try await streams.sockets[3].readExact(bytes.count, timeout: 3) == bytes)
            manager.toggleGroupControl(leader: a)
            manager.setManualInputSync(true)
            manager.toggleGroupControl(leader: b)
            #expect(!manager.syncManualInput)
        }
    }

    @Test("Closing group control from the launcher stops broadcasts from both windows",
          .enabled(if: canTestOffscreenStream), arguments: [false, true])
    func closeGroupControl(_ firstReadOnly: Bool) async throws {
        _ = NSApplication.shared
        try await withManager(render: true) { manager, dir in
            try Data().write(to: dir.appendingPathComponent("stream"))
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            var profile = MirrorLaunchOptions(isAudioEnabled: false, stayAwake: false,
                                              clipboardSyncEnabled: false, keyMapEnabled: false)
            for (index, device) in [phone, peer].enumerated() {
                profile.readOnlyMode = firstReadOnly && index == 0
                manager.preferences.save(profile, for: device)
                manager.startOrFocus(device: device)
                _ = try await streams.attach(device, at: index)
            }
            let a = try #require(manager.session(for: phone))
            let b = try #require(manager.session(for: peer))
            try #require(manager.orderedSessions.first === a)

            manager.setGroupControlEnabled(true)
            if firstReadOnly {
                #expect(!a.canControl && manager.groupControlLeaderID == b.id)
                manager.setGroupControlEnabled(false)
                #expect(!manager.groupControlEnabled)
                return
            }
            #expect(manager.groupControlLeaderID == a.id)
            manager.toggleGroupControl(leader: b)
            manager.setGroupControlEnabled(true)
            try #require(manager.groupControlLeaderID == b.id)
            manager.broadcastGroupAction(.back, from: b)
            let back = ControlMessage.injectKeycode(action: .down, keycode: 4).serialize()
                + ControlMessage.injectKeycode(action: .up, keycode: 4).serialize()
            #expect(try await streams.sockets[1].readExact(back.count, timeout: 2) == back)

            manager.setGroupControlEnabled(false)
            manager.setGroupControlEnabled(false)
            #expect(!manager.groupControlEnabled && manager.groupControlLeaderID == nil)
            manager.broadcastGroupAction(.back, from: a)
            manager.broadcastGroupAction(.back, from: b)
            // A direct message on each ordered socket must arrive first, with no stray broadcast.
            let marker = ControlMessage.rotateDevice
            for (mirror, socket) in [(a, streams.sockets[1]), (b, streams.sockets[3])] {
                let connection = try #require(mirror.connection)
                connection.sendControlMessage(marker)
                #expect(try await socket.readExact(1, timeout: 2) == marker.serialize())
            }
            manager.toggleGroupControl(leader: b)
            manager.toggleGroupControl(leader: b)
            #expect(!manager.groupControlEnabled)
            manager.toggleGroupControl(leader: b)
            b.stop()
            await b.cleanupTask?.value
            #expect(!manager.groupControlEnabled && a.canControl)
        }
    }

    @Test("Wireless keep-alive is explicit and bound to the device, foreground user and permissions",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"),
          arguments: ["repeated", "fallback", "offline", "changedDevice", "changedUser", "readOnly", "close", "generation", "automation"])
    func continuousRecovery(_ scenario: String) async throws {
        _ = NSApplication.shared
        try await withManager(render: true) { manager, dir in
            let wifi = ADBDevice(serial: "192.0.2.17:5555", state: .device, transportId: "7")
            func write(_ key: String, _ value: String) throws {
                try Data(value.utf8).write(to: dir.appendingPathComponent(key))
            }
            try write("wifi", "")
            try write("stream", "")
            try write("sdk", "33")
            try write("hardware", "fixtureDevice")
            try write("user", "0")
            manager.applyDeviceList([wifi], generation: 3)
            let options = MirrorLaunchOptions(isAudioEnabled: false, stayAwake: false,
                clipboardSyncEnabled: false, keyMapEnabled: false)
            manager.preferences.save(options, for: wifi)
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            manager.startOrFocus(device: wifi)
            let first = try await streams.attach(wifi, at: 0)
            let keep = manager.wirelessKeepAlive
            #expect(!keep.isEnabled(for: first))
            keep.enable(first)
            try await streams.wait { keep.identityConfirmed(for: first) }
            if scenario == "automation" { first.setAutoClickActive(true) }
            streams.sockets[0].close()
            try await streams.wait { manager.sessions.isEmpty }
            if scenario == "automation" {
                #expect(!keep.isEnabled(for: first))
                return
            }
            #expect(keep.pendingSerials == [wifi.serial])
            switch scenario {
            case "offline":
                let offline = ADBDevice(serial: wifi.serial, state: .offline, transportId: "7")
                manager.applyDeviceList([offline], generation: 3)
                #expect(!manager.canRemoveConnection(offline))
                keep.cancel(wifi.serial)
                #expect(manager.canRemoveConnection(offline))
            case "fallback":
                try await streams.wait { streams.ports().count == 2 }
                let startup = try #require(manager.session(for: wifi))
                startup.serverFailed("首帧前连接中断")
                await startup.cleanupTask?.value
                try #require(keep.pendingSerials == [wifi.serial])
                let resumed = try await streams.attach(wifi, at: 2)
                #expect(resumed.wirelessFallback && keep.isEnabled(for: resumed))
                resumed.requestUserStop()
                await resumed.cleanupTask?.value
                return
            case "close": keep.cancelWindow(wifi)
            case "generation": manager.applyDeviceList([wifi], generation: 4)
            case "readOnly": manager.preferences.setProtection(true, serial: wifi.serial)
            case "changedDevice": try write("hardware", "otherDevice")
            case "changedUser": try write("user", "10")
            default:
                let other = ADBDevice(serial: wifi.serial, state: .device, transportId: "8")
                manager.applyDeviceList([other], generation: 3)
                let second = try await streams.attach(other, at: 1)
                try #require(keep.isEnabled(for: second))
                #expect(second.recoveryScreenOff == false)
                streams.sockets[2].close()
                let third = try await streams.attach(other, at: 2)
                #expect(keep.isEnabled(for: third))
                third.requestUserStop()
                await third.cleanupTask?.value
                #expect(!keep.isEnabled(for: third) && keep.pendingSerials.isEmpty)
                return
            }
            try await streams.wait { keep.pendingSerials.isEmpty }
            #expect(manager.sessions.isEmpty && streams.ports().count == 1)
        }
    }

    @Test func keepAliveBackoff() {
        #expect((0...7).map { WirelessKeepAlive.retryDelay($0) } == [1, 2, 4, 8, 16, 30, 30, 30])
        #expect(WirelessIdentity(serial: "unknown", user: 0) == nil)
        #expect(WirelessIdentity(serial: "000000", user: 0) == nil)
    }

    @Test("A lost Wi-Fi stream reopens once on its original transport with bounded settings",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"),
          arguments: ["wireless", "muMu", "stop", "generation", "automation", "permissions"])
    func streamRecovery(_ scenario: String) async throws {
        _ = NSApplication.shared
        try await withManager(render: true) { manager, dir in
            let wifi = ADBDevice(serial: "192.0.2.17:5555", state: .device, transportId: "7")
            for flag in ["wifi", "stream"] + (scenario == "muMu" ? ["mumu"] : []) {
                try Data().write(to: dir.appendingPathComponent(flag))
            }
            try Data("33".utf8).write(to: dir.appendingPathComponent("sdk"))
            manager.applyDeviceList([wifi], generation: 3)
            let profile = MirrorLaunchOptions(selectedFps: 60, selectedBitrate: 8_000_000,
                isAudioEnabled: false, stayAwake: false, clipboardSyncEnabled: false, keyMapEnabled: false)
            manager.preferences.save(profile, for: wifi)
            let streams = MockStreams(manager, dir)
            defer { streams.close() }
            manager.startOrFocus(device: wifi)
            let first = try await streams.attach(wifi, at: 0)
            #expect(first.recoveryScreenOff == nil)
            if scenario == "automation" {
                first.setAutoClickActive(true)
                streams.sockets[0].close()
                try await streams.wait { manager.sessions.isEmpty }
                #expect(streams.ports().count == 1)
                return
            }
            if ["generation", "stop", "permissions"].contains(scenario) {
                try #require(manager.recoverStream(first))
                if scenario == "generation" { manager.applyDeviceList([wifi], generation: 4) }
                else if scenario == "permissions" { manager.preferences.setProtection(true, serial: wifi.serial) }
                else { first.requestUserStop() }
                await first.cleanupTask?.value
                #expect(manager.sessions.isEmpty && streams.ports().count == 1)
                return
            }
            let original = try #require(first.connection)
            streams.sockets[0].close()
            let second = try await streams.attach(wifi, at: 1)
            #expect(original.disconnectReason == .video)
            #expect(second.id != first.id && second.feedback == first.feedback)
            #expect(second.recoveryScreenOff == false)
            #expect(second.options.selectedFps == 30 && second.options.selectedBitrate == 2_000_000)
            #expect(manager.preferences.load(for: wifi) == profile)
            streams.sockets[3].close()
            try await streams.wait { manager.sessions.isEmpty }
            #expect(manager.failures[wifi.id]?.contains("控制通道") == true)
            #expect(streams.ports().count == 2)
        }
    }

    @Test("A recovered scrcpy warning cannot override a later disconnect or restart the session")
    func recoveredWarning() async throws {
        try await withManager { manager, _ in
            manager.selectedDevice = peer
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: peer)
            let mirror = try #require(manager.session(for: peer))
            mirror.receiveServerLog("[server] ERROR: Capture/encoding error: java.lang.IllegalArgumentException: null")
            mirror.receiveFirstFrame()
            mirror.serverFailed("连接已中断")
            await mirror.cleanupTask?.value
            #expect(manager.sessions.isEmpty && manager.failures[peer.id] == "连接已中断")
        }
    }

    @Test("A new ADB generation invalidates a pending retry even if the device ID is unchanged")
    func disconnectedRetry() async throws {
        try await withManager { manager, _ in
            manager.selectedDevice = peer
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: peer)
            let mirror = try #require(manager.session(for: peer))
            mirror.receiveServerLog("[server] ERROR: Could not create default video encoder for h265")
            mirror.serverFailed("连接已中断")
            #expect(mirror.restartPending)
            manager.applyDeviceList([phone, peer], generation: 2)
            await mirror.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
        }
    }

    @Test("Audio and user cancellation cannot trigger video fallback")
    func unrelatedFailures() async throws {
        try await withManager { manager, _ in
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: phone)
            let full = try #require(manager.session(for: phone))
            full.receiveServerLog("[server] ERROR: Audio encoder unavailable\n[server] INFO: Using video encoder h265")
            full.serverFailed("连接中断")
            await full.cleanupTask?.value
            #expect(manager.failures[phone.id] == "连接中断")
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: phone)
            let stopped = try #require(manager.session(for: phone))
            stopped.receiveServerLog("[server] ERROR: Could not create default video encoder for h265")
            stopped.serverFailed("连接中断")
            #expect(stopped.restartPending)
            manager.stopSessions(for: phone)
            await stopped.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
        }
    }

    @Test func stalledPushReleasesSessionAndCleansUp() async throws {
        try await withManager { manager, dir in
            _ = await manager.detectVideoEncoders(for: phone)
            try Data().write(to: dir.appendingPathComponent("stalled"))
            manager.startOrFocus(device: phone)
            let mirror = try #require(manager.session(for: phone))
            await mirror.launch(presentWindow: false, powerOn: false, pushTimeout: 0.5)
            await mirror.cleanupTask?.value
            // MainActor window setup and other suites can delay this task. Check
            // that the timed-out push itself is gone, independent of UI timing.
            let text = try String(contentsOf: dir.appendingPathComponent("push.pid"))
            let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            try #require(pid > 0)
            let deadline = ContinuousClock.now + .seconds(2)
            while kill(pid, 0) == 0 && .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
            #expect(manager.session(for: phone) == nil)
            #expect(manager.failures[phone.id]?.contains("超时") == true)
            let calls = try String(contentsOf: dir.appendingPathComponent("commands"))
            #expect(calls.contains("shell rm -f \(ADBManager.mirrorServerPath(id: mirror.id))"))
            manager.startOrFocus(device: phone)
            #expect(manager.session(for: phone)?.isCurrent == true)
        }
    }

    @Test("End-to-end mock adb exits after reporting an encoder error, without a visible window",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func mockRenderer() async throws {
        _ = NSApplication.shared
        try await withManager(render: true) { manager, dir in
            manager.selectedDevice = peer
            manager.options.isAudioEnabled = false
            manager.options.clipboardSyncEnabled = false
            manager.options.readOnlyMode = true
            manager.options.applyPreset(.smooth)
            manager.startOrFocus(device: peer)
            let limit = ContinuousClock.now + .seconds(10)
            while !manager.sessions.isEmpty && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(25)) }
            let log = try String(contentsOf: dir.appendingPathComponent("commands"), encoding: .utf8)
            let servers = log.split(separator: "\n").filter { $0.contains("video_codec=") }
            try #require(servers.count == 2, "\(log) \(manager.failures)")
            #expect(servers[0].contains("video_codec=h265") && servers[1].contains("video_codec=h264"))
            #expect(servers.allSatisfy { $0.contains("max_fps=120") && $0.contains("video_bit_rate=32000000") && $0.contains("control=false") })
            #expect(manager.failures[peer.id]?.contains("H.264 编码资源不足") == true)
            #expect(manager.sessions.isEmpty)
        }
    }
}
