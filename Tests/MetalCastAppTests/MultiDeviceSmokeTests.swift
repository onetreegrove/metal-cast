import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

/// Opt in with the two transport IDs from the current adb devices -l output.
/// Never sends input, saves frames, shows a window, or enables audio / clipboard sync.
@Suite("Live multi-device mirroring")
@MainActor
struct MultiDeviceSmokeTests {
    @Test("Two independent Android streams and one control channel",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MIRROR_TRANSPORTS"] != nil))
    func livePair() async throws {
        _ = NSApplication.shared
        let ids = try #require(ProcessInfo.processInfo.environment["METALCAST_MIRROR_TRANSPORTS"])
            .split(separator: ",").map(String.init)
        try #require(ids.count == 2 && Set(ids).count == 2)
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { session in
            await session.launch(presentWindow: false, powerOn: false)
        }
        await manager.refreshDevices(includeWirelessScan: false)
        let pair = try ids.map { id in
            try #require(manager.devices.first { $0.transportId == id && $0.state == .device })
        }
        for (index, device) in pair.enumerated() {
            manager.selectedDevice = device
            manager.options = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 30, selectedBitrate: 4_000_000,
                                                  isAudioEnabled: false, stayAwake: false, clipboardSyncEnabled: false,
                                                  readOnlyMode: index == 0, keyMapEnabled: false)
            manager.startOrFocus(device: device)
        }

        do {
            let a = try #require(manager.session(for: pair[0]))
            let b = try #require(manager.session(for: pair[1]))
            let deadline = ContinuousClock.now + .seconds(22)
            while manager.sessions.count == 2 && !(a.isStreaming && b.isStreaming) && ContinuousClock.now < deadline {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try #require(a.isStreaming && b.isStreaming, "Startup errors: \(Array(manager.failures.values))")
            let first = try #require(a.workspace)
            let second = try #require(b.workspace)
            #expect(first !== second)
            #expect(first.window?.isVisible == false && second.window?.isVisible == false)
            #expect(first.mtkView.inputController.connection == nil)
            #expect(second.mtkView.inputController.connection === b.connection)
            #expect(b.connection?.playbackControl.ready == true)
            #expect(manager.clipboard.ownerID == nil)
            try await Task.sleep(nanoseconds: 1_200_000_000)
            for mirror in [a, b] {
                let stats = mirror.liveTelemetry
                print("[MirrorSmoke] \(stats.width)x\(stats.height) · \(stats.fps) fps · \(stats.decodeLatencyMs) ms")
                #expect(stats.width > 0 && stats.height > 0 && stats.elapsedSeconds > 0)
            }
            let elapsed = b.liveTelemetry.elapsedSeconds
            a.stop()
            try await Task.sleep(nanoseconds: 1_500_000_000)
            #expect(manager.session(for: pair[0]) == nil)
            #expect(b.isStreaming && b.liveTelemetry.elapsedSeconds > elapsed)
            #expect(b.connection?.playbackControl.ready == true)
            #expect(manager.clipboard.ownerID == nil)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 8)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 8)
        #expect(manager.sessions.isEmpty)
    }
}
