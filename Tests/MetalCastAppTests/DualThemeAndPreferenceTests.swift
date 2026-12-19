import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Persistent preferences, dual theme, and single-window reconnect")
struct DualThemeAndPreferenceTests {
    private let a = ADBDevice(serial: "DEV-A", state: .device, model: "PhoneA", transportId: "10")
    private let b = ADBDevice(serial: "DEV-B", state: .device, model: "PhoneB", transportId: "11")

    @Test("Per-device full-device configs remain isolated across devices")
    func isolatedDeviceOptions() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)

        manager.selectedDevice = a
        manager.options.applyPreset(.balanced)
        manager.options.readOnlyMode = false
        manager.options.clipboardSyncEnabled = true

        manager.selectedDevice = b
        manager.options.applyPreset(.multiWindow)

        #expect(manager.preferences.load(for: a).selectedResolution == 1080)
        #expect(manager.preferences.load(for: b).selectedResolution == 720)

        manager.startOrFocus(device: a)
        manager.startOrFocus(device: b)
        let sessionA = try #require(manager.session(for: a))
        let sessionB = try #require(manager.session(for: b))
        #expect(sessionA.options.selectedResolution == 1080)
        #expect(sessionB.options.selectedResolution == 720)

        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Applying a quality preset never mutates privacy or audio switches")
    func presetPreservesSecurityFlags() {
        var opts = MirrorLaunchOptions()
        opts.readOnlyMode = true
        opts.clipboardSyncEnabled = false
        opts.isAudioEnabled = false
        opts.applyPreset(.smooth)

        #expect(opts.qualityPreset == .smooth)
        #expect(opts.selectedResolution == 0 && opts.selectedFps == 120 && opts.selectedCodec == "h265")
        #expect(opts.readOnlyMode == true)
        #expect(opts.clipboardSyncEnabled == false)
        #expect(opts.isAudioEnabled == false)
    }

    @Test("Appearance mode persists Light, Dark, and System selections")
    func appearancePersistence() throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let mgr = AppAppearanceManager(defaults: defaults)
        #expect(mgr.mode == .system)
        #expect(mgr.mode.nsAppearance == nil)

        mgr.mode = .dark
        #expect(mgr.mode.nsAppearance?.name == .darkAqua)

        let reloaded = AppAppearanceManager(defaults: defaults)
        #expect(reloaded.mode == .dark)

        reloaded.mode = .light
        #expect(reloaded.mode.nsAppearance?.name == .aqua)
    }

    @Test("Auto-mute preference controls 2nd+ window initial mute state")
    func autoMutePreference() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)
        manager.autoMuteAdditionalWindows = false

        manager.startOrFocus(device: a)
        manager.startOrFocus(device: b)
        let first = try #require(manager.session(for: a))
        let second = try #require(manager.session(for: b))
        #expect(!first.initiallyMuted && !second.initiallyMuted)

        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Single-window reconnect isolates peer sessions and reloads saved options")
    func singleWindowReconnect() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)

        manager.startOrFocus(device: b)
        let peer = try #require(manager.session(for: b))

        manager.selectedDevice = a
        manager.options.applyPreset(.multiWindow)
        manager.startOrFocus(device: a)
        let original = try #require(manager.session(for: a))
        let originalID = original.id

        manager.options.applyPreset(.smooth)
        manager.reconnectSingleSession(original)
        #expect(peer.isCurrent)

        for _ in 0..<100 where manager.session(for: a)?.id == originalID || manager.session(for: a) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        let replaced = try #require(manager.session(for: a))
        #expect(replaced.id != originalID)
        #expect(replaced.options.selectedFps == 120)
        #expect(replaced.options.selectedCodec == "h265")
        #expect(peer.isCurrent)

        await manager.stopAllAndAwaitCleanup()
    }
}
