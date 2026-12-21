import AppKit
@testable import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Workspace startup, focus and shutdown", .serialized)
struct WorkspaceLifecycleTests {
    private let phone = ADBDevice(serial: "fixture", state: .device, transportId: "1")

    private func fixture(_ test: (SessionManager) async throws -> Void) async throws {
        _ = NSApplication.shared
        let name = "MetalCast.WorkspaceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let manager = SessionManager(defaults: defaults) { _ in
            try? await Task.sleep(for: .seconds(10))
        }
        manager.applyDeviceList([phone], generation: 1)
        try await test(manager)
        await manager.stopAllAndAwaitCleanup()
    }

    private func hidden(_ manager: SessionManager) throws -> DeviceWorkspaceWindowController {
        try #require(manager.workspaces.ensureWorkspace(for: phone, session: manager, presentWindow: false))
    }

    @Test(arguments: ["starting", "bound", "restarting"])
    func closeCancelsReservation(_ stage: String) async throws {
        try await fixture { manager in
            let window = try hidden(manager)
            #expect(window.window?.isVisible == false)
            #expect(!manager.workspaces.hasOpenWindows)
            manager.startOrFocus(device: phone)
            let pending = try #require(manager.session(for: phone))
            if stage != "starting" { window.bind(session: pending) }
            if stage == "restarting" { manager.reconnectSingleSession(pending) }
            window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            await pending.cleanupTask?.value
            #expect(manager.session(for: phone) == nil)
            #expect(!manager.hasPendingRestart(pending))
            #expect(!manager.workspaces.hasOpenWindows)
        }
    }

    @Test func rotateAndLoseFocus() async throws {
        try await fixture { manager in
            let window = try hidden(manager)
            manager.startOrFocus(device: phone)
            let mirror = try #require(manager.session(for: phone))
            window.bind(session: mirror)
            let connection = ScrcpyConnection(audioEnabled: false)
            connection.playbackControl.connected(write: { _, done in done() })
            window.attachConnection(connection)
            let model = try #require(window.state.autoClickModel)
            model.recording = true
            window.updateResolution(width: 720, height: 1280)
            #expect(model.recording)
            window.updateResolution(width: 1280, height: 720)
            #expect(!model.recording && model.orientation == .landscape)
            let game = window.mtkView.gameInputController
            game.setProfile(try JSONDecoder().decode(KeyMapProfile.self, from: Data(#"{"keyMapNodes":[]}"#.utf8)))
            game.activateGameMode()
            #expect(game.isGameModeActive)
            window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
            #expect(!game.isGameModeActive)
            game.activateGameMode()
            _ = window.mtkView.resignFirstResponder()
            #expect(!game.isGameModeActive)
            manager.options.readOnlyMode = true
            await mirror.cleanupTask?.value
            manager.startOrFocus(device: phone)
            window.bind(session: try #require(manager.session(for: phone)))
            #expect(window.taskModel.isReadOnly && window.mtkView.isReadOnly)
        }
    }

    @Test func orientationPausesHeldGestureUntilRestored() async throws {
        try await fixture { manager in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let ws = try hidden(manager)
            manager.startOrFocus(device: phone)
            ws.bind(session: try #require(manager.session(for: phone)))
            let connection = ScrcpyConnection(audioEnabled: false)
            let (events, output) = AsyncStream<Data>.makeStream()
            defer { output.finish() }
            connection.playbackControl.connected(write: { bytes, done in output.yield(bytes); done() })
            ws.attachConnection(connection, store: ScriptStore(directory: folder))
            let model = try #require(ws.state.autoClickModel)
            model.loadLibraryIfNeeded()
            for _ in 0..<200 where model.fileBusy { try await Task.sleep(for: .milliseconds(5)) }
            try #require(!model.fileBusy)
            model.draft = AutoScriptDocument(name: "test", task: ClickTask(steps: [
                .longPress(pos: NormPoint(x: 0.5, y: 0.5), press: 3000)
            ]))
            model.draft.run.roundGap = 250
            model.toggleRun()
            try #require(model.running)
            let timeout = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { output.finish() }
            }
            defer { timeout.cancel() }
            var iterator = events.makeAsyncIterator()
            let down = await iterator.next()
            try #require(down?[1] == 0)
            ws.updateResolution(width: 1280, height: 720)
            #expect(model.paused)
            let up = await iterator.next()
            #expect(up?[1] == 1)
            model.resume()
            #expect(model.paused)
            ws.updateResolution(width: 720, height: 1280)
            model.resume()
            #expect(!model.paused)
            model.stop()
        }
    }

    @Test func settingsDriveWindowGeometry() async throws {
        try await fixture { manager in
            let defaults = manager.preferences.defaults
            defaults.set(58.0, forKey: "MetalCast.Workspace.originX.fixture")
            defaults.set(55.0, forKey: "MetalCast.Workspace.originY.fixture")
            manager.options.layout = .init(size: .width(480), position: .center, dock: .bottom, toolbar: .shown)
            let first = try hidden(manager)
            let frame = try #require(first.window?.frame)
            #expect(abs(frame.width - 480) < 1)
            if let screen = NSScreen.main { #expect(abs(frame.midX - screen.visibleFrame.midX) < 2) }
            #expect(first.state.isInspectorCollapsed && first.state.toolbarAtBottom && !first.state.toolbarHidden)
            manager.options.layout = .init(size: .width(360), position: .remembered, dock: .right, toolbar: .hidden)
            let second = try hidden(manager)
            #expect(second.window?.frame.width == 360)
            #expect(!second.state.toolbarAtBottom && second.state.toolbarHidden)
            #expect(second.window?.isVisible == false)
        }
    }

    @Test func quitWaitsForPreviouslyStoppedRecording() async throws {
        try await fixture { manager in
            var sealed = false
            manager.trackRecording(Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                sealed = true
            })
            #expect(manager.sessions.isEmpty && manager.hasPendingRecordings)
            await manager.stopAllAndAwaitCleanup(timeout: 0)
            #expect(sealed)
        }
    }
}
