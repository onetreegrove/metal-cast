import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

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
          *get-serialno*) echo encoder-test ;;
          *"pm path"*) if [ -e mumu ]; then echo package:/system/priv-app/nemu-cloner/nemu-cloner.apk; fi ;;
          *list_encoders=true)
            if [ -e slow ]; then sleep 0.2; fi
            if [ -e unknown ]; then echo "malformed output"; exit 0; fi
            echo '[server] INFO: List of video encoders:'
            echo '    --video-codec=h264 --video-encoder=OMX.google.h264.encoder'
            if [ "$2" = 8 ]; then echo '    --video-codec=h265 --video-encoder=c2.android.hevc.encoder'; fi
            ;;
          *video_codec=h265*) echo '[server] ERROR: Capture/encoding error: java.lang.IllegalArgumentException: null' >&2; exit 1 ;;
          *video_codec=h264*) echo '[server] ERROR: MediaCodec$CodecException: ERROR_INSUFFICIENT_RESOURCE' >&2; exit 1 ;;
          *" push "*) if [ -f stalled ]; then exec /bin/sleep 4; fi; exit 0 ;;
          *" shell rm "*|*" reverse "*) exit 0 ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let service = ADBManager(runner: ADBProcessRunner(customAdbPath: adb.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: service) { mirror in
            if render { await mirror.launch(presentWindow: false, powerOn: false) }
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
            let start = ContinuousClock.now
            await mirror.launch(presentWindow: false, powerOn: false, pushTimeout: 0.1)
            await mirror.cleanupTask?.value
            #expect(ContinuousClock.now - start < .seconds(3))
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
