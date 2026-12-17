import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Persistent preferences, dual theme, and single-window reconnect")
struct DualThemeAndPreferenceTests {
    private let a = ADBDevice(serial: "DEV-A", state: .device, model: "PhoneA", transportId: "10")
    private let b = ADBDevice(serial: "DEV-B", state: .device, model: "PhoneB", transportId: "11")
    private let app = AndroidApp(packageName: "com.example.notes", name: "Notes", isSystem: false)!

    @Test("Full-device and app-mirroring configs remain isolated with a saved app preset")
    func isolatedFullAndAppOptions() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)

        // Configure full-device options to 1080P/60fps and app options to 720P/30fps
        manager.selectedDevice = a
        manager.options.applyPreset(.balanced)
        manager.options.readOnlyMode = false
        manager.options.clipboardSyncEnabled = true
        manager.appOptions.applyPreset(.multiWindow)
        #expect(manager.options.qualityPreset == .balanced)
        #expect(manager.appOptions.qualityPreset == .multiWindow)
        #expect(manager.options.selectedResolution == 1080)
        #expect(manager.appOptions.selectedResolution == 720)

        // Launch app with device appOptions
        manager.startOrFocus(device: a, projection: AppProjection(app: app))
        let appSession = try #require(manager.session(for: a, app: app))
        #expect(appSession.options.selectedResolution == 720)
        #expect(appSession.options.selectedFps == 30)
        #expect(!appSession.options.isAudioEnabled)
        #expect(!appSession.options.clipboardAllowed)
        appSession.stop()
        await appSession.cleanupTask?.value

        var overrides = AppMirrorOverrides(allowClipboardPaste: true)
        overrides.applyPreset(.smooth)
        manager.preferences.saveOverrides(overrides, for: app, on: a)
        manager.startOrFocus(device: a, projection: AppProjection(app: app))
        let boosted = try #require(manager.session(for: a, app: app))
        #expect(boosted.projection?.allowClipboardPaste == true && !boosted.options.clipboardAllowed)
        #expect(boosted.options.selectedResolution == 0)
        #expect(boosted.options.selectedFps == 120)
        #expect(boosted.options.selectedCodec == "h265")
        // Stored per-device appOptions must remain unchanged
        #expect(manager.appOptions.selectedResolution == 720)
        #expect(manager.appOptions.selectedFps == 30)
        // Stored per-device full-device options must remain unchanged
        #expect(manager.options.selectedResolution == 1080)
        #expect(manager.options.selectedFps == 60)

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

    @Test("Single-window reconnect isolates peer sessions and supports MuMu virtual fallback")
    func singleWindowReconnectAndFallback() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)

        manager.startOrFocus(device: b)
        let peer = try #require(manager.session(for: b))

        manager.appOptions.allowClipboardPaste = true
        let nativeProj = AppProjection(app: app, screen: .muMuNative)
        manager.startOrFocus(device: a, projection: nativeProj)
        let original = try #require(manager.session(for: a, app: app))
        let originalID = original.id

        manager.reconnectSingleSession(original, fallbackToVirtualDisplay: true)
        #expect(peer.isCurrent)

        for _ in 0..<100 where manager.session(for: a, app: app)?.id == originalID || manager.session(for: a, app: app) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        let replaced = try #require(manager.session(for: a, app: app))
        #expect(replaced.id != originalID)
        #expect(replaced.projection?.screen == .muMuVirtual)
        #expect(replaced.projection?.allowClipboardPaste == true)
        #expect(peer.isCurrent)

        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Switching one device from app windows to full-device leaves peer devices untouched")
    func switchDeviceToFullScreenMode() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)

        manager.startOrFocus(device: b)
        let peer = try #require(manager.session(for: b))

        manager.startOrFocus(device: a, projection: AppProjection(app: app))
        #expect(manager.mode(for: a) == .applications)

        manager.switchDeviceToFullScreen(a)

        for _ in 0..<100 where manager.mode(for: a) != .fullDevice {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(manager.mode(for: a) == .fullDevice)
        #expect(manager.session(for: a) != nil)
        #expect(peer.isCurrent)

        await manager.stopAllAndAwaitCleanup()
    }
}
