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

    @Test("Close policy defaults safely for old app settings, persists by device and resets with app options")
    func appWindowClosePreference() async throws {
        try await withManager { manager, store in
            let legacy = #"{"selectedResolution":1080,"selectedFps":60,"selectedBitrate":16000000,"selectedCodec":"h264","preferMuMuNativeDisplay":false}"#
            let loaded = try JSONDecoder().decode(AppMirrorOptions.self, from: Data(legacy.utf8))
            #expect(loaded.closePolicy == .mirrorOnly && !loaded.preferMuMuNativeDisplay)
            manager.selectedDevice = a
            manager.appOptions = loaded
            manager.appOptions.closePolicy = .stopApp
            manager.appOptions.applyPreset(.smooth)
            manager.selectedDevice = b
            #expect(manager.appOptions.closePolicy == .mirrorOnly)
            manager.appOptions.closePolicy = .ask
            #expect(store.loadAppOptions(for: a).closePolicy == .stopApp)
            #expect(store.loadAppOptions(for: b).closePolicy == .ask)
            #expect(store.loadAppOptions(for: nil).closePolicy == .mirrorOnly)
            manager.updateAppOptions(nil, for: b)
            #expect(manager.appOptions.closePolicy == .mirrorOnly)
            manager.selectedDevice = a
            #expect(manager.appOptions.closePolicy == .stopApp && !manager.appOptions.preferMuMuNativeDisplay)
        }
    }

    @Test("Cancelling a launch or an outgoing restart never prompts or requests an application stop")
    func appCloseWhileStarting() async throws {
        try await withManager { manager, _ in
            manager.selectedDevice = a
            manager.appOptions.closePolicy = .ask
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
            let connecting = try #require(manager.session(for: a, app: app))
            connecting.requestUserStop()
            #expect(!connecting.isClosingApp)
            await connecting.cleanupTask?.value
            manager.appOptions.closePolicy = .stopApp
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
            let outgoing = try #require(manager.session(for: a, app: app))
            manager.reconnectSingleSession(outgoing)
            #expect(outgoing.restartPending)
            outgoing.requestUserStop()
            await outgoing.cleanupTask?.value
            #expect(manager.sessions.isEmpty && manager.failures.isEmpty)
        }
    }

    @Test("Stop all requires confirmation and cannot close a window created during confirmation")
    func appCloseBatchRace() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
            manager.startOrFocus(device: b, projection: AppProjection(app: app))
            let first = try #require(manager.session(for: a, app: app))
            let peer = try #require(manager.session(for: b, app: app))
            manager.requestAppWindowStop(on: a) { request in
                #expect(request.batch && request.windows.count == 1)
                return .cancel
            }
            #expect(first.isCurrent && peer.isCurrent)
            let newApp = try #require(AndroidApp(packageName: "com.demo.extra", name: "Extra", isSystem: false))
            manager.requestAppWindowStop(on: a) { _ in
                manager.startOrFocus(device: a, projection: AppProjection(app: newApp))
                return .stopApp
            }
            #expect(first.isCurrent && manager.sessions.count == 3)
            manager.requestAppWindowStop(on: a) { _ in .mirrorOnly }
            #expect(!first.isCurrent && peer.isCurrent)
        }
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

    @Test("A single full-screen preset leaves defaults intact and stopping cancels pending app launches")
    func temporaryFullPreset() async throws {
        try await withManager { manager, store in
            manager.options.applyPreset(.smooth)
            let original = store.load(for: a)
            manager.startOrFocus(device: a, fullPreset: .multiWindow)
            let mirror = try #require(manager.session(for: a))
            var expected = original
            expected.applyPreset(.multiWindow)
            #expect(mirror.options == expected && original != expected)
            #expect(manager.options == original && store.load(for: a) == original)
            #expect(manager.canRequestApp(on: a) && !manager.canChooseApp(on: a))
            let requested = manager.requestAppProjection(AppProjection(app: app), on: a) { _ in true }
            #expect(requested && manager.hasPendingRestart(mirror))
            manager.stopSessions(for: a)
            await mirror.cleanupTask?.value
            #expect(manager.sessions(for: a).isEmpty)
        }
    }

    @Test("Stopping all windows during multi-app cleanup cancels the requested switch to full-screen")
    func cancelSwitchDuringCleanup() async throws {
        try await withManager { manager, _ in
            let second = try #require(AndroidApp(packageName: "com.example.books", name: "Books", isSystem: false))
            manager.startOrFocus(device: a, projection: AppProjection(app: app))
            manager.startOrFocus(device: a, projection: AppProjection(app: second))
            manager.startOrFocus(device: b)
            let windows = manager.sessions(for: a)
            #expect(windows.count == 2)
            manager.switchDeviceToFullScreen(a)
            #expect(manager.isSwitchingToFull(a) && !manager.canRequestApp(on: a))
            manager.stopSessions(for: a)
            for window in windows { await window.cleanupTask?.value }
            #expect(!manager.isSwitchingToFull(a) && manager.sessions(for: a).isEmpty)
            #expect(manager.session(for: b)?.isCurrent == true)
        }
    }

    @Test("A stale confirmation must not launch the app on a reconnected device")
    func staleFullSession() async throws {
        try await withManager { manager, _ in
            manager.startOrFocus(device: a)
            let accepted = manager.requestAppProjection(AppProjection(app: app), on: a) { full in
                manager.applyDeviceList([a, b], generation: 2)
                return true
            }
            #expect(!accepted)
            await manager.session(for: a)?.cleanupTask?.value
            #expect(manager.mode(for: a) == .idle)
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
        #expect(restored === first && restored.isDrawerOpen && restored.filterQuery == "invoice")
        #expect(coordinator.takeRequest()?.id == a.id)
        let missing = ADBDevice(serial: "C", state: .device)
        coordinator.openOrFocus(device: missing)
        #expect(opened == 2 && coordinator.takeRequest() == nil)
        let reused = ADBDevice(serial: "C", state: .device, transportId: "1")
        #expect(coordinator.model(for: reused) !== first)
        coordinator.discardDisconnectedDevices([b, reused])
        #expect(coordinator.model(for: a) !== first)
    }

    @Test("Shift, Select All and delete confirmation cannot include filtered-out files")
    func fileSelection() throws {
        let model = FileManagerViewModel(device: a)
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
