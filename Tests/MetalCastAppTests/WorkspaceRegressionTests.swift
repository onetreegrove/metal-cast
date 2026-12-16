import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Dashboard, file selection and session isolation")
struct WorkspaceRegressionTests {
    private let a = ADBDevice(serial: "A", state: .device, transportId: "1")
    private let b = ADBDevice(serial: "B", state: .device, transportId: "2")
    private let app = AndroidApp(packageName: "com.example.notes", name: "Notes", isSystem: false)!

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
            var appOptions = manager.appOptions
            appOptions.applyPreset(.smooth)
            let accepted = manager.updateFullOptions(full, for: a) { _ in true }
            #expect(!accepted)
            manager.updateAppOptions(appOptions, for: a)
            #expect(!store.hasCustomOptions(for: b) && !store.hasCustomAppOptions(for: b))
            #expect(manager.appOptions == store.loadAppOptions(for: b))
            let global = store.load(for: nil)
            let globalApp = store.loadAppOptions(for: nil)
            manager.applyDeviceList([a], generation: 1)
            #expect(manager.selectedDevice == nil)
            manager.options = full
            manager.appOptions = appOptions
            #expect(store.load(for: nil) == global)
            #expect(store.loadAppOptions(for: nil) == globalApp)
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

    @Test("Clipboard settings preserve app windows and a changed target invalidates the alert")
    func confirmationRace() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
            let active = try #require(manager.session(for: a, app: app))
            var options = manager.options
            options.clipboardSyncEnabled = false
            manager.updateFullOptions(options, for: a) { _ in
                Issue.record("Automatic clipboard does not apply to app windows")
                return false
            }
            #expect(active.isCurrent && !manager.options.clipboardSyncEnabled)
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
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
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

    @Test("A new window during wireless confirmation invalidates the request")
    func wirelessConfirmationRace() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
            let other = try #require(AndroidApp(packageName: "com.example.reader", name: "Reader", isSystem: false))
            let hasFeedback = await manager.requestWirelessSwitch(a) { affected in
                #expect(affected.count == 1)
                manager.startOrFocus(device: a, projection: AppProjection(app: other))
                return true
            }
            #expect(!hasFeedback && !manager.isSwitchingWireless)
            #expect(manager.orderedSessions.count == 2 && manager.orderedSessions.allSatisfy(\.isCurrent))
        }
    }

    @Test("Control center and app window share a live catalog only within a connection")
    func sharedCatalog() async throws {
        try await withManager { manager, _ in
            let model = manager.appManager(for: a)
            #expect(model === manager.appManager(for: a))
            #expect(model !== manager.appManager(for: b))
            #expect(model.useMuMuScreen)
            manager.appOptions.preferMuMuNativeDisplay = false
            #expect(!model.useMuMuScreen)
            manager.updateAppOptions(nil, for: a)
            #expect(model.useMuMuScreen)
            model.pasteGrant = UUID()
            manager.applyDeviceList([a, b], generation: 2)
            #expect(!model.isConnected && model.pasteGrant == nil)
            let refreshed = manager.appManager(for: a)
            #expect(model !== refreshed)
            manager.applyDeviceList([b], generation: 2)
            manager.applyDeviceList([a, b], generation: 2)
            #expect(!refreshed.isConnected)
            #expect(refreshed !== manager.appManager(for: a))
        }
    }

    @Test("Reconnect, fallback and MuMu restart discard quality and paste overrides", arguments: [0, 1, 2])
    func temporarySettings(mode: Int) async throws {
        try await withManager { manager, _ in
            var quality = AppMirrorOptions()
            quality.applyPreset(.smooth)
            let projection = AppProjection(app: app, allowClipboardPaste: true, screen: .muMuNative,
                                           oneShotQuality: quality)
            manager.startOrFocus(device: a, projection: projection)
            let old = try #require(manager.session(for: a, app: app))
            #expect(old.options.selectedFps == 120)
            manager.appOptions.applyPreset(.balanced)
            if mode == 2 { manager.restartMuMu(old, display: 7) }
            else { manager.reconnectSingleSession(old, fallbackToVirtualDisplay: mode == 1) }
            await old.cleanupTask?.value
            let new = try #require(manager.session(for: a, app: app))
            #expect(new.options.selectedFps == 60 && new.projection?.oneShotQuality == nil)
            #expect(new.projection?.allowClipboardPaste == false)
            #expect(new.projection?.screen == (mode == 1 ? .muMuVirtual : .muMuNative))
            #expect(new.projection?.restartDisplay == (mode == 2 ? 7 : nil))
        }
    }

    @Test("Reconnecting a temporary virtual screen follows the current MuMu setting")
    func inheritScreenOnReconnect() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a, projection: AppProjection(app: app, screen: .muMuVirtual))
            let old = try #require(manager.session(for: a, app: app))
            manager.reconnectSingleSession(old)
            await old.cleanupTask?.value
            let native = try #require(manager.session(for: a, app: app))
            #expect(native.projection?.screen == .muMuNative)
            manager.appOptions.preferMuMuNativeDisplay = false
            manager.reconnectSingleSession(native)
            await native.cleanupTask?.value
            #expect(manager.session(for: a, app: app)?.projection?.screen == .muMuVirtual)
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

    @Test("Shift, Select All and delete confirmation cannot include filtered-out files")
    func fileSelection() throws {
        let model = FileManagerViewModel(device: a, bindingKey: a.id)
        model.rawEntries = ["1.PNG", "2.txt", "3.png", "4.png"].map {
            ADBRemoteEntry(rawNameBytes: Data($0.utf8), displayName: $0, isLosslessUTF8: true,
                           kind: .regular, size: 1, isSizeReliable: true, mtime: nil, isRestricted: $0 == "4.png")
        }
        model.selectAllOperable()
        model.filterQuery = " png "
        let expected = ["1.PNG", "3.png"]
        #expect(model.operableSelectedEntries.map(\.displayName) == expected)
        model.selectRow(model.visibleEntries[0], modifiers: [])
        model.selectRow(model.visibleEntries[1], modifiers: .shift)
        #expect(model.operableSelectedEntries.map(\.displayName) == expected)
        model.selectAllOperable()
        model.beginDelete()
        guard case .deleteConfirm(let sheet) = model.activeSheet else {
            Issue.record("No confirmation")
            return
        }
        #expect(sheet.targets.map(\.remoteEntry.displayName) == expected)
        model.filterQuery = "txt"
        #expect(!model.canDownloadOrDeleteSelection && model.selectedEntryIds.isEmpty)
        model.selectRow(model.visibleEntries[0], modifiers: .shift)
        #expect(model.operableSelectedEntries.map(\.displayName) == ["2.txt"])
        model.currentComponents = [Data("DCIM".utf8)]
        #expect(model.filterQuery.isEmpty && model.selectedEntryIds.isEmpty)
    }

    @Test("Old or missing frames are not treated as live rendering")
    func pipelineActivity() {
        let now = ContinuousClock.now
        let old = now - .seconds(10)
        var progress = FrameProgress(video: nil, decoded: nil, presented: nil)
        #expect(progress.state(at: now) == .waiting)
        progress = FrameProgress(video: old, decoded: old, presented: old)
        #expect(progress.state(at: now) == .idle)
        progress = FrameProgress(video: now, decoded: old, presented: old)
        #expect(progress.state(at: now) == .decoding)
        progress = FrameProgress(video: now, decoded: now, presented: old)
        #expect(progress.state(at: now) == .presenting)
        progress = FrameProgress(video: now, decoded: now, presented: now)
        #expect(progress.state(at: now) == .flowing)
    }
}
