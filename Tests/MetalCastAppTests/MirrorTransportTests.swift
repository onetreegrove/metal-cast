import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
struct MirrorTransportTests {
    /// Exercise the same control socket as a drag. Android's injectText loops
    /// over the supplied characters, so an empty string produces no key events.
    @Test("Sustain video and control traffic without touching the foreground app",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_CONTROL_TRANSPORTS"] != nil &&
                       ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1"))
    func controlSoak() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let ids = try #require(env["METALCAST_CONTROL_TRANSPORTS"]).split(separator: ",").map(String.init)
        let seconds = min(600, max(1, Int(env["METALCAST_WIRELESS_SECONDS"] ?? "") ?? 60))
        let screenOff = env["METALCAST_SOAK_SCREEN_OFF"] == "1"
        let audio = env["METALCAST_SOAK_OUTPUT_AUDIO"] == "1"
        let adb = ADBManager.shared
        let devices = try await adb.getDevices().filter { ids.contains($0.transportId ?? "") && $0.state == .device }
        try #require(!devices.isEmpty && devices.count == ids.count)
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { mirror in
            await mirror.launch(presentWindow: false, powerOn: false)
        }
        manager.applyDeviceList(devices, generation: 1)
        do {
            var sessions: [MirrorSession] = []
            for device in devices {
                let muMu = try await adb.hasMuMuCloner(device)
                manager.selectedDevice = device
                let options = MirrorLaunchOptions(selectedFps: muMu ? 30 : 60,
                    selectedBitrate: muMu ? 4_000_000 : 8_000_000, selectedCodec: muMu ? "h264" : "h265",
                    isAudioEnabled: audio, screenOffOnStart: screenOff, stayAwake: screenOff,
                    audioVolume: 0, audioSource: .output,
                    clipboardSyncEnabled: false, readOnlyMode: false, keyMapEnabled: false)
                manager.preferences.save(options, for: device)
                try #require(manager.preferences.load(for: device) == options)
                manager.startOrFocus(device: device)
                let session = try #require(manager.session(for: device))
                let deadline = ContinuousClock.now + .seconds(35)
                while session.isCurrent && !session.isStreaming && .now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try #require(session.isStreaming && session.options.isAudioEnabled == audio &&
                             !session.options.clipboardAllowed && session.options.screenOffOnStart == screenOff)
                try #require(muMu ? session.usesMuMuPacing : session.usesWirelessPacing)
                if audio { session.setAudioMuted(true) }
                sessions.append(session)
            }
            let start = ContinuousClock.now
            var tick = 0
            var sent = 0
            while ContinuousClock.now < start + .seconds(seconds) {
                for session in sessions {
                    try #require(session.isCurrent && session.isStreaming,
                                 "Disconnected at \(start.duration(to: .now)) after \(sent) messages")
                    if session.canControl, let connection = session.activeMTKView?.inputController.connection {
                        connection.sendControlMessage(.injectText(text: ""))
                        sent += 1
                    }
                    if tick % 60 == 0 {
                        let s = session.liveTelemetry
                        print("[Soak] \(tick / 60)s \(session.feedback) display=\(session.displayID) fps=\(s.fps) Mbps=\(s.bitrateMbps) decode=\(s.decodeLatencyMs) ack=\(session.connection?.wirelessReport?.peakAckMs ?? 0) sent=\(sent)")
                    }
                }
                tick += 1
                try await Task.sleep(for: .milliseconds(16))
            }
            if screenOff {
                for session in sessions { session.connection?.sendControlMessage(.setScreenPower(on: true)) }
                try await Task.sleep(for: .milliseconds(300))
            }
            #expect(sent > seconds * 20 * sessions.count)
            print("[Soak] completed \(seconds)s sent=\(sent)")
        } catch {
            if screenOff {
                for session in manager.orderedSessions { session.connection?.sendControlMessage(.setScreenPower(on: true)) }
                try? await Task.sleep(for: .milliseconds(300))
            }
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(manager.sessions.isEmpty)
    }
}
