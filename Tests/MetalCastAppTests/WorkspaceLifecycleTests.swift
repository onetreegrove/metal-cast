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

    @Test(arguments: ["expanded", "right", "bottom", "hidden"])
    func borderlessProjection(_ layout: String) async throws {
        try await fixture { manager in
            manager.options.layout = .init(size: .adaptive, dock: layout == "bottom" ? .bottom : .right,
                                           toolbar: layout == "hidden" ? .hidden : .shown)
            let ws = try hidden(manager)
            let window = try #require(ws.window)
            let video = try #require(ws.mtkView)
            ws.setBorderless(true)
            #expect(!ws.state.isBorderless)
            manager.startOrFocus(device: phone)
            let mirror = try #require(manager.session(for: phone))
            ws.bind(session: mirror)
            ws.updateResolution(width: 720, height: 1612)
            ws.setInspectorCollapsed(layout != "expanded")
            ws.setAlwaysOnTop(true)
            let original = window.frame
            let toolbar = window.toolbar
            let style = window.styleMask
            ws.setBorderless(true)
            #expect(ws.state.isBorderless && ws.state.inspectorHidden)
            #expect(!window.styleMask.contains(.titled) && window.styleMask.contains(.resizable))
            #expect(window.toolbar == nil && !window.hasShadow)
            #expect(!window.isOpaque && window.backgroundColor == .clear)
            #expect(window.canBecomeKey && window.firstResponder === video)
            #expect(video.layer?.cornerRadius == 0 && video.layer?.borderWidth == 0)
            for (width, height) in [(720, 1612), (1612, 720), (720, 1612)] {
                ws.updateResolution(width: width, height: height)
                window.contentView?.layoutSubtreeIfNeeded()
                let root = try #require(window.contentView?.layer)
                #expect(root.masksToBounds && root.cornerCurve == .continuous && root.cornerRadius == 18)
                #expect(video.convert(video.bounds, to: nil) == CGRect(origin: .zero, size: window.frame.size))
                #expect(abs(video.bounds.width - video.bounds.height * CGFloat(width) / CGFloat(height)) < 2)
                #expect(window.level == .floating)
            }
            ws.setBorderless(false)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(window.styleMask == style && window.toolbar === toolbar && window.hasShadow)
            #expect(window.isOpaque && window.backgroundColor == .windowBackgroundColor)
            #expect(window.contentView?.layer?.masksToBounds == false && window.contentView?.layer?.cornerRadius == 0)
            #expect(window.frame.size == original.size)
            #expect(ws.state.isInspectorCollapsed == (layout != "expanded"))
            #expect(ws.state.toolbarHidden == (layout == "hidden"))
            #expect(video.layer?.cornerRadius == 14 && video.layer?.borderWidth == 1)
            ws.setBorderless(true)
            #expect(ws.switchTab(.control))
            #expect(!ws.state.isBorderless && !ws.state.inspectorHidden)
            ws.setBorderless(true)
            ws.unbind(session: mirror, failure: nil)
            #expect(!ws.state.isBorderless && window.styleMask == style)
            #expect(window.isOpaque && window.contentView?.layer?.cornerRadius == 0)
        }
    }

    @Test func borderlessControlsStayAboveVideoAndReturnToHandle() async throws {
        try await fixture { manager in
            let ws = try hidden(manager)
            let window = try #require(ws.window)
            let video = try #require(ws.mtkView)
            let stage = try #require(video.superview)
            let bar = try #require(stage.subviews.compactMap { $0 as? BorderlessControls }.first)
            #expect(bar.isHidden)
            manager.startOrFocus(device: phone)
            ws.bind(session: try #require(manager.session(for: phone)))
            ws.updateResolution(width: 720, height: 1612)
            ws.setBorderless(true)
            window.contentView?.layoutSubtreeIfNeeded()
            let size = window.frame.size
            #expect(!bar.isHidden && !bar.isExpanded)
            #expect(abs(stage.bounds.midX - bar.frame.midX) <= 1)
            #expect(stage.bounds.maxY - bar.frame.maxY == 5)
            let handle = try #require(bar.hitTest(CGPoint(x: bar.frame.midX, y: bar.frame.midY)) as? NSButton)
            let outside = NSPoint(x: bar.frame.minX - 10, y: bar.frame.midY)
            #expect(stage.hitTest(stage.convert(outside, to: stage.superview)) === video)
            handle.performClick(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(bar.isExpanded && window.frame.size == size)
            let buttons = bar.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSButton }
            #expect(buttons.count == 5)
            #expect(buttons.allSatisfy { $0.title.isEmpty && $0.image != nil && $0.imagePosition == .imageOnly })
            #expect(bar.frame.width <= stage.bounds.width)
            let close = try #require(buttons.first { $0.toolTip == "关闭窗口并停止投屏" })
            let pin = try #require(buttons.first { $0.toolTip == "窗口置顶" })
            pin.performClick(nil)
            #expect(window.level == .floating && ws.state.isAlwaysOnTop)
            #expect(pin.toolTip == "取消窗口置顶")
            pin.performClick(nil)
            #expect(window.level == .normal && !ws.state.isAlwaysOnTop)
            ws.setAlwaysOnTop(true)
            #expect(pin.toolTip == "取消窗口置顶")
            let tasks = try #require(buttons.first { $0.toolTip?.hasPrefix("多任务管理") == true })
            let exit = try #require(buttons.first { $0.toolTip?.hasPrefix("退出沉浸模式") == true })
            let collapse = try #require(buttons.first { $0.toolTip == "收起操作条" })
            // Exercise the button without presenting an actual popover or querying ADB.
            var requested = false
            bar.onTasks = { requested = true }
            tasks.performClick(nil)
            #expect(requested && ws.state.isBorderless)
            collapse.performClick(nil)
            #expect(!bar.isExpanded)
            handle.performClick(nil)
            window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(stage.bounds.size == window.frame.size)
            #expect(bar.frame.width <= stage.bounds.width)
            #expect(buttons.allSatisfy { $0.title.isEmpty && $0.imagePosition == .imageOnly })
            #expect(buttons.allSatisfy { $0.frame.width >= 20 && $0.frame.maxX <= bar.bounds.width })
            exit.performClick(nil)
            #expect(bar.isHidden && !ws.state.isBorderless && window.level == .floating)
            ws.setBorderless(true)
            #expect(!bar.isHidden && !bar.isExpanded)
            handle.performClick(nil)
            var closed = false
            ws.onDidClose = { _ in closed = true }
            ws.state.projectionGuard.shouldLeave = { false }
            close.performClick(nil)
            #expect(!closed && ws.state.isBorderless)
            ws.state.projectionGuard.shouldLeave = nil
            close.performClick(nil)
            #expect(closed)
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

    @Test func initialModeHonorsExplicitChoicesAndPerDeviceHistory() async throws {
        try await fixture { manager in
            let store = manager.preferences
            store.defaults.set(true, forKey: "MetalCast.Workspace.inspectorCollapsed." + phone.serial)
            let legacy = try hidden(manager)
            #expect(legacy.state.isInspectorCollapsed)
            manager.options.layout = .init(mode: .workspace, size: .width(360))
            let workspace = try hidden(manager)
            #expect(!workspace.state.inspectorHidden)
            workspace.setInspectorCollapsed(false)
            manager.options.layout = .init(mode: .compact)
            let compact = try hidden(manager)
            #expect(compact.state.isInspectorCollapsed && !compact.state.isBorderless)
            compact.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            manager.options.layout = nil
            let remembered = try hidden(manager)
            #expect(remembered.state.isInspectorCollapsed)
            let other = ADBDevice(serial: "second", state: .device, transportId: "2")
            let second = try #require(manager.workspaces.ensureWorkspace(for: other, session: manager, presentWindow: false))
            #expect(!second.state.inspectorHidden)
            #expect(store.deviceKeys(serial: phone.serial).contains(MirrorLayoutKey.windowMode + "." + phone.serial))
        }
    }

    @Test func immersiveStartupAndRememberedReconnect() async throws {
        try await fixture { manager in
            manager.options.layout = .init(mode: .immersive)
            let ws = try hidden(manager)
            manager.startOrFocus(device: phone)
            let session = try #require(manager.session(for: phone))
            ws.bind(session: session)
            #expect(!ws.state.isBorderless)
            ws.updateResolution(width: 720, height: 1612)
            #expect(ws.state.isBorderless && ws.window?.styleMask.contains(.titled) == false)
            ws.unbind(session: session, failure: "offline")
            #expect(!ws.state.isBorderless)
            ws.bind(session: session)
            ws.updateResolution(width: 720, height: 1612)
            #expect(ws.state.isBorderless)
            ws.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            await session.cleanupTask?.value
            manager.options.layout = nil
            let reopened = try hidden(manager)
            manager.startOrFocus(device: phone)
            let next = try #require(manager.session(for: phone))
            reopened.bind(session: next)
            reopened.updateResolution(width: 720, height: 1612)
            #expect(reopened.state.isBorderless)
            reopened.setBorderless(false)
            reopened.updateResolution(width: 1612, height: 720)
            #expect(!reopened.state.isBorderless)
            #expect(manager.preferences.defaults.string(forKey: MirrorLayoutKey.windowMode + "." + phone.serial)
                    == InitialWindowMode.workspace.rawValue)
        }
    }

    @Test func openingManagementTabOverridesPendingImmersiveStartup() async throws {
        try await fixture { manager in
            manager.options.layout = .init(mode: .immersive)
            let ws = try hidden(manager)
            #expect(ws.switchTab(.files))
            manager.startOrFocus(device: phone)
            ws.bind(session: try #require(manager.session(for: phone)))
            ws.updateResolution(width: 720, height: 1612)
            #expect(!ws.state.inspectorHidden && ws.state.activeTab == .files)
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
