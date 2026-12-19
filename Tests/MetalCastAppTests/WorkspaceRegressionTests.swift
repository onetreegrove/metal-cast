import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Dashboard, file selection and session isolation")
struct WorkspaceRegressionTests {
    private let a = ADBDevice(serial: "A", state: .device, transportId: "1")
    private let b = ADBDevice(serial: "B", state: .device, transportId: "2")

    private func withManager(_ test: (SessionManager, MirrorPreferenceStore) async throws -> Void) async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)
        do {
            try await test(manager, MirrorPreferenceStore(defaults: defaults))
        } catch {
            await manager.stopAllAndAwaitCleanup()
            throw error
        }
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("A stale settings pane cannot edit another device or the global defaults")
    func staleTarget() async throws {
        try await withManager { manager, store in
            manager.selectedDevice = b
            var full = manager.options
            full.applyPreset(.balanced)
            let accepted = manager.updateFullOptions(full, for: a) { _ in true }
            #expect(!accepted)
            #expect(!store.hasCustomOptions(for: b))
            let global = store.load(for: nil)
            manager.applyDeviceList([a], generation: 1)
            #expect(manager.selectedDevice == nil)
            manager.options = full
            #expect(store.load(for: nil) == global)
        }
    }

    @Test("Reset compares effective launch permissions and respects cancellation")
    func resetPrivacy() async throws {
        try await withManager { manager, store in
            manager.globalDefaultFullOptions.clipboardSyncEnabled = false
            manager.options.clipboardSyncEnabled = true
            manager.startOrFocus(device: a)
            manager.startOrFocus(device: b)
            let full = try #require(manager.session(for: a))
            let peer = try #require(manager.session(for: b))
            let canceled = manager.updateFullOptions(nil, for: a) { affected in
                #expect(affected.map(\.id) == [full.id])
                return false
            }
            #expect(!canceled && full.isCurrent && store.hasCustomOptions(for: a))
            let accepted = manager.updateFullOptions(nil, for: a) { _ in true }
            #expect(accepted && !full.isCurrent && peer.isCurrent)
            #expect(!manager.options.clipboardAllowed && !store.hasCustomOptions(for: a))
        }
    }

    @Test("A changed selected device invalidates an in-flight confirmation alert")
    func confirmationRace() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a)
            let active = try #require(manager.session(for: a))
            var options = manager.options
            options.readOnlyMode = true
            let changed = manager.updateFullOptions(options, for: a) { _ in
                manager.selectedDevice = b
                return true
            }
            #expect(!changed && active.isCurrent && !manager.options.readOnlyMode)
            manager.selectedDevice = a
            manager.updateFullOptions(options, for: a) { _ in true }
            #expect(!active.isCurrent && manager.options.readOnlyMode)
        }
    }

    @Test("Canceling wireless conversion preserves all current windows")
    func cancelWireless() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a)
            manager.startOrFocus(device: b)
            var confirmed: [String] = []
            await manager.requestWirelessSwitch(a) { sessions in
                confirmed = sessions.map(\.device.serial)
                return false
            }
            #expect(confirmed == [a.serial])
            #expect(manager.orderedSessions.count == 2 && manager.orderedSessions.allSatisfy(\.isCurrent))
        }
    }

    @Test("A transport disconnect during wireless confirmation invalidates the request")
    func wirelessConfirmationRace() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a)
            let hasFeedback = await manager.requestWirelessSwitch(a) { affected in
                #expect(affected.count == 1)
                manager.applyDeviceList([a, b], generation: 2)
                return true
            }
            #expect(!hasFeedback && !manager.isSwitchingWireless)
        }
    }

    @Test("Control center and standalone manager share a live catalog only within a connection")
    func sharedCatalog() async throws {
        try await withManager { manager, _ in
            let model = manager.appManager(for: a)
            #expect(model === manager.appManager(for: a))
            #expect(model !== manager.appManager(for: b))
            manager.applyDeviceList([a, b], generation: 2)
            #expect(!model.isConnected)
            let refreshed = manager.appManager(for: a)
            #expect(model !== refreshed)
            manager.applyDeviceList([b], generation: 2)
            manager.applyDeviceList([a, b], generation: 2)
            #expect(!refreshed.isConnected)
            #expect(refreshed !== manager.appManager(for: a))
        }
    }

    @Test("Playback volume belongs to one session and never opts out of inheritance")
    func liveVolume() async throws {
        try await withManager { manager, store in
            manager.startOrFocus(device: a)
            let session = try #require(manager.session(for: a))
            session.playbackVolume = 0.37
            #expect(!store.hasCustomOptions(for: a))
            manager.globalDefaultFullOptions.applyPreset(.balanced)
            #expect(store.load(for: a).selectedFps == 60)
            manager.options.showTouches = true
            #expect(session.playbackVolume == 0.37 && store.load(for: a).audioVolume == 1)
        }
    }

    @Test("Full-screen launches use the saved preset and stop cleanly")
    func savedFullPreset() async throws {
        try await withManager { manager, store in
            manager.options.applyPreset(.smooth)
            let original = store.load(for: a)
            manager.startOrFocus(device: a)
            let mirror = try #require(manager.session(for: a))
            #expect(mirror.options == original && original.qualityPreset == .smooth)
            #expect(manager.options == original && store.load(for: a) == original)
            manager.stopSessions(for: a)
            await mirror.cleanupTask?.value
            #expect(manager.sessions(for: a).isEmpty)
        }
    }

    @Test("File shortcuts target one device and preserve each panel's state without sharing reused transports")
    func filePanelRouting() {
        let coordinator = FilePanelCoordinator()
        var opened = 0
        coordinator.showDashboard = { opened += 1 }
        let first = coordinator.model(for: a)
        first.currentComponents = [Data("Documents".utf8)]
        first.filterQuery = "invoice"
        first.isDrawerOpen = true
        coordinator.openOrFocus(device: b)
        #expect(opened == 1 && coordinator.takeRequest()?.id == b.id)
        #expect(coordinator.takeRequest() == nil)
        #expect(coordinator.model(for: b).currentComponents.isEmpty)
        coordinator.openOrFocus(device: a)
        let restored = coordinator.model(for: a)
        #expect(restored === first && restored.filterQuery == "invoice" && restored.isDrawerOpen)
        #expect(coordinator.takeRequest()?.id == a.id)

        let reusedTransport = ADBDevice(serial: "A", state: .device, transportId: "99")
        let next = coordinator.model(for: reusedTransport)
        #expect(next !== first && next.currentComponents.isEmpty && !next.isDrawerOpen)
    }
}
