import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
struct WirelessVideoTests {
    @Test func wirelessLimits() {
        let low = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 12, selectedBitrate: 250_000,
                                      isAudioEnabled: false, readOnlyMode: true)
        #expect(low.wirelessBudget == low)
        #expect(MirrorLaunchOptions().wirelessBudget.selectedFps == 60)
        for serial in ["usb.123", "emulator-5554", "127.0.0.1:5555", "[::1]:5555", "localhost:5555"] {
            #expect(!ADBDevice(serial: serial, state: .device).isRemoteVideoTransport)
        }
        for serial in ["192.0.2.1:5555", "[2001:db8::1]:35000", "adb-device._adb-tls-connect._tcp"] {
            #expect(ADBDevice(serial: serial, state: .device).isRemoteVideoTransport)
        }
    }

    @Test("Receive a wireless pacing report on a selected Android phone without sending input",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_WIRELESS_VIDEO_TRANSPORT"] != nil &&
                       ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1"))
    func liveWireless() async throws {
        _ = NSApplication.shared
        let transport = try #require(ProcessInfo.processInfo.environment["METALCAST_WIRELESS_VIDEO_TRANSPORT"])
        let adb = ADBManager.shared
        let device = try #require(try await adb.getDevices().first { $0.transportId == transport && $0.state == .device })
        try #require(try await adb.supportsWirelessVideo(device))
        try #require(try await !adb.hasMuMuCloner(device))
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { mirror in
            await mirror.launch(presentWindow: false, powerOn: false)
        }
        manager.applyDeviceList([device], generation: 1)
        manager.selectedDevice = device
        manager.options = MirrorLaunchOptions(selectedFps: 0, selectedBitrate: 8_000_000, selectedCodec: "h265",
            isAudioEnabled: false, stayAwake: false, clipboardSyncEnabled: false, readOnlyMode: true, keyMapEnabled: false)
        try #require(manager.preferences.load(for: device).readOnlyMode)
        manager.startOrFocus(device: device)
        do {
            let session = try #require(manager.session(for: device))
            let deadline = ContinuousClock.now + .seconds(30)
            while session.isCurrent && !session.isStreaming && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(session.isStreaming && session.usesWirelessPacing && !session.canControl)
            let seconds = Int(ProcessInfo.processInfo.environment["METALCAST_WIRELESS_SECONDS"] ?? "") ?? 35
            for second in 1...min(max(1, seconds), 600) {
                try await Task.sleep(for: .seconds(1))
                try #require(session.isStreaming && session.isCurrent, "Disconnected after \(second)s: \(session.statusMessage)")
                let report = try #require(session.connection?.wirelessReport)
                let stats = session.liveTelemetry
                print("[Wireless] \(second)s decode=\(stats.decodeLatencyMs) \(stats.codecName) \(stats.width)x\(stats.height) fps=\(stats.fps) Mbps=\(stats.bitrateMbps) \(report)")
                #expect(report.outstanding <= 5 && report.fpsLimit <= 60 && report.bitrate <= 8_000_000)
            }
            #expect(session.isStreaming && session.hasReceivedFirstFrame)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(manager.sessions.isEmpty)
    }
}
