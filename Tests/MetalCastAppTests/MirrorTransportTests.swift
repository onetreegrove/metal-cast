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
        let seconds = min(3600, max(1, Int(env["METALCAST_WIRELESS_SECONDS"] ?? "") ?? 60))
        let recover = env["METALCAST_SOAK_RECOVERY"] == "1"
        if recover { try #require(env["METALCAST_CONTROL_SERIALS"] != nil) }
        let screenOff = env["METALCAST_SOAK_SCREEN_OFF"] == "1"
        let audio = env["METALCAST_SOAK_OUTPUT_AUDIO"] == "1"
        let adb = ADBManager.shared
        let devices = try await adb.getDevices().filter { ids.contains($0.transportId ?? "") && $0.state == .device }
        try #require(!devices.isEmpty && devices.count == ids.count)
        if let expected = env["METALCAST_CONTROL_SERIALS"] {
            let serials = expected.split(separator: ",").map(String.init)
            try #require(ids.count == serials.count && Set(ids).count == ids.count)
            for (id, serial) in zip(ids, serials) {
                try #require(devices.contains { $0.transportId == id && $0.serial == serial })
            }
        }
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
                let startup = ContinuousClock.now
                manager.startOrFocus(device: device)
                var session = try #require(manager.session(for: device))
                let deadline = ContinuousClock.now + .seconds(35)
                while session.isCurrent && !session.isStreaming && .now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try #require(session.isStreaming && session.options.isAudioEnabled == audio &&
                             !session.options.clipboardAllowed && session.options.screenOffOnStart == screenOff)
                try #require(muMu ? session.usesMuMuPacing : session.usesWirelessPacing)
                print("[Soak] stream=\(session.feedback) ready=\(startup.duration(to: .now))")
                if audio { session.setAudioMuted(true) }
                if recover && !muMu {
                    let keep = manager.wirelessKeepAlive
                    keep.enable(session)
                    let identityDeadline = ContinuousClock.now + .seconds(15)
                    while !keep.identityConfirmed(for: session) && .now < identityDeadline {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    try #require(keep.identityConfirmed(for: session))
                    // Enter the production stream-loss path without toggling the
                    // device network, disconnecting adb or disturbing other windows.
                    for attempt in 1...2 {
                        let old = session
                        let began = ContinuousClock.now
                        try #require(manager.recoverStream(old))
                        let limit = began + .seconds(45)
                        while .now < limit {
                            if let next = manager.session(for: device), next !== old, next.isStreaming {
                                session = next
                                break
                            }
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        try #require(session !== old && session.isCurrent && keep.identityConfirmed(for: session))
                        try #require(!session.options.clipboardAllowed && session.options.selectedFps <= 30)
                        try #require(session.options.selectedBitrate <= 2_000_000)
                        print("[Soak] verified wireless restart \(attempt) in \(began.duration(to: .now))")
                    }
                }
                sessions.append(session)
            }
            let start = ContinuousClock.now
            let cpuStart = clock()
            var nextSample = start
            var nextGroupChange = start
            var groupChanges = 0
            var sent = 0
            while ContinuousClock.now < start + .seconds(seconds) {
                let sample = ContinuousClock.now >= nextSample
                if sessions.count > 1 && .now >= nextGroupChange && sessions.allSatisfy(\.canControl) {
                    // Exercise local leader handoff without sending any touches or keys.
                    if manager.groupControlEnabled {
                        manager.setGroupControlEnabled(false)
                        try #require(!manager.syncManualInput && manager.groupControlLeaderID == nil)
                    } else {
                        let leader = sessions[(groupChanges / 2) % sessions.count]
                        manager.toggleGroupControl(leader: leader)
                        manager.setManualInputSync(true)
                        try #require(manager.syncManualInput && manager.groupControlLeaderID == leader.id)
                    }
                    groupChanges += 1
                    nextGroupChange = .now + .seconds(10)
                }
                for session in sessions {
                    try #require(session.isCurrent && session.isStreaming,
                                 "Disconnected at \(start.duration(to: .now)) after \(sent) messages")
                    if session.canControl, let connection = session.activeMTKView?.inputController.connection {
                        connection.sendControlMessage(.injectText(text: ""))
                        sent += 1
                    }
                    if sample {
                        let s = session.liveTelemetry
                        let elapsed = start.duration(to: .now).components.seconds
                        var usage = rusage()
                        getrusage(RUSAGE_SELF, &usage)
                        let cpu = Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC)
                        print("[Soak] \(elapsed)s \(session.feedback) display=\(session.displayID) fps=\(s.fps) Mbps=\(s.bitrateMbps) decode=\(s.decodeLatencyMs) ack=\(session.connection?.wirelessReport?.peakAckMs ?? 0) sent=\(sent) peakRSS=\(usage.ru_maxrss) cpuSeconds=\(cpu)")
                    }
                }
                if sample { nextSample = .now + .seconds(1) }
                try await Task.sleep(for: .milliseconds(16))
            }
            if screenOff {
                for session in sessions { session.connection?.sendControlMessage(.setScreenPower(on: true)) }
                try await Task.sleep(for: .milliseconds(300))
            }
            manager.setGroupControlEnabled(false)
            #expect(sent > seconds * 20 * sessions.count)
            if sessions.count > 1 { #expect(groupChanges > 0) }
            print("[Soak] completed \(seconds)s sent=\(sent) groupChanges=\(groupChanges)")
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
