import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Workspace video fitting and orientation memory", .serialized)
struct WorkspaceGeometryTests {
    private let phone = ADBDevice(serial: "mumu-fixture", state: .device, transportId: "33")

    private func fixture(_ run: (SessionManager, UserDefaults) throws -> Void) throws {
        _ = NSApplication.shared
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([phone], generation: 1)
        try run(manager, defaults)
    }

    private func workspace(_ manager: SessionManager) throws -> DeviceWorkspaceWindowController {
        try #require(manager.workspaces.ensureWorkspace(for: phone, session: manager, presentWindow: false))
    }

    private func checkFit(_ controller: DeviceWorkspaceWindowController, right: CGFloat, bottom: CGFloat = 0) throws {
        let window = try #require(controller.window)
        let view = try #require(controller.mtkView)
        let stage = try #require(view.superview)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        #expect(abs(window.frame.width - stage.frame.width - right - 1) <= 1)
        #expect(abs(window.frame.height - stage.frame.height - 38 - bottom) <= 1)
        let video = view.inputController.deviceSize
        // At the minimum window width, height can limit a portrait video. The
        // spare pixels must then be split evenly instead of stretching the image.
        let area = stage.bounds.insetBy(dx: 12, dy: 12)
        let scale = min(area.width / video.width, area.height / video.height)
        #expect(abs(view.frame.midX - area.midX) <= 1)
        #expect(abs(view.frame.midY - area.midY) <= 1)
        #expect(abs(view.frame.width - floor(video.width * scale)) <= 1)
        #expect(abs(view.frame.height - floor(video.height * scale)) <= 1)
        #expect(abs(view.frame.width - view.frame.height * video.width / video.height) < 3)
        let center = try #require(view.inputController.mapPoint(CGPoint(x: view.bounds.midX, y: view.bounds.midY), in: view.bounds.size))
        #expect(abs(Int(center.x) - Int(video.width / 2)) <= 1)
        #expect(abs(Int(center.y) - Int(video.height / 2)) <= 1)
    }

    @Test func screenshotGeometry() {
        let fit = WorkspaceGeometry(aspect: 720.0 / 1612, rightWidth: 560, bottomHeight: 0,
                                    collapsed: false, available: CGSize(width: 1440, height: 900))
        let size = fit.fitted(length: 678)
        #expect(size.height == 740)
        #expect(abs((size.width - 561) - 326) <= 1)
        let wider = fit.resized(from: size, to: CGSize(width: size.width + 30, height: size.height))
        #expect(wider.width == size.width + 30 && wider.height > size.height)
        let shorter = fit.resized(from: size, to: CGSize(width: size.width, height: 660))
        #expect(shorter.height == 660 && shorter.width < size.width)
        #expect(fit.fitted(length: 10000).height == 900)
    }

    @Test func portraitFollowsRealAspectAndIgnoresLegacyLandscapeWidth() throws {
        try fixture { manager, defaults in
            defaults.set(440.0, forKey: "MetalCast.Workspace.phoneWidth." + phone.serial)
            let controller = try workspace(manager)
            let window = try #require(controller.window)
            // NSWindow.minSize can include system toolbar chrome. Compare the
            // video-driven frame against the workspace layout in screen points.
            let screen = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
            let length = min(740, max(600, floor(screen.height * 0.86))) - 38 - 24
            func expectedFrame(for height: CGFloat) -> CGSize {
                WorkspaceGeometry(aspect: 720 / height, rightWidth: 560, bottomHeight: 0,
                                  collapsed: false, available: screen).fitted(length: length)
            }
            controller.updateResolution(width: 720, height: 1612)
            let portrait = window.frame.size
            #expect(portrait == expectedFrame(for: 1612))
            try checkFit(controller, right: 560)
            controller.updateResolution(width: 360, height: 806)
            #expect(window.frame.size == portrait)
            controller.updateResolution(width: 720, height: 1280)
            try checkFit(controller, right: 560)
            #expect(window.frame.width > portrait.width)
            #expect(window.frame.size == expectedFrame(for: 1280))
            controller.updateResolution(width: 1612, height: 720)
            try checkFit(controller, right: 560)
            controller.updateResolution(width: 720, height: 1612)
            #expect(window.frame.size == portrait)
            try checkFit(controller, right: 560)
        }
    }

    @Test("Short displays preserve the minimum pane width and center height-limited video")
    func shortDisplayPortrait() {
        let screen = CGSize(width: 1024, height: 674)
        let narrow = WorkspaceGeometry(aspect: 720.0 / 1612, rightWidth: 560, bottomHeight: 0,
                                       collapsed: false, available: screen)
        let wide = WorkspaceGeometry(aspect: 720.0 / 1280, rightWidth: 560, bottomHeight: 0,
                                     collapsed: false, available: screen)
        #expect(narrow.fitted(length: 538).height == 618)
        #expect(wide.fitted(length: 538).height == 600)
        let bottom = WorkspaceGeometry(aspect: 720.0 / 1612, rightWidth: 0, bottomHeight: 46,
                                      collapsed: true, available: screen)
        #expect(bottom.fitted(length: 538) == CGSize(width: 320, height: 674))
    }

    @Test func manualSizesSurviveRotationReopenAndInspectorToggle() throws {
        try fixture { manager, defaults in
            let controller = try workspace(manager)
            let window = try #require(controller.window)
            @MainActor func resize(_ proposed: CGSize) -> CGSize {
                controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
                let size = controller.windowWillResize(window, to: proposed)
                window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
                controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
                return window.frame.size
            }
            controller.updateResolution(width: 720, height: 1612)
            let portrait = resize(CGSize(width: window.frame.width, height: 645))
            try checkFit(controller, right: 560)
            controller.updateResolution(width: 1612, height: 720)
            let landscape = resize(CGSize(width: 1160, height: window.frame.height))
            try checkFit(controller, right: 560)
            controller.setInspectorCollapsed(true)
            try checkFit(controller, right: 46)
            controller.setInspectorCollapsed(false)
            #expect(window.frame.size == landscape)
            controller.updateResolution(width: 720, height: 1612)
            #expect(window.frame.size == portrait)
            let reopened = try workspace(manager)
            reopened.updateResolution(width: 1612, height: 720)
            #expect(reopened.window?.frame.size == landscape)
            reopened.updateResolution(width: 720, height: 1612)
            #expect(reopened.window?.frame.size == portrait)
            let key = MirrorLayoutKey.videoLengths + "." + phone.serial
            #expect(defaults.dictionary(forKey: key)?.count == 2)
            #expect(manager.preferences.deviceKeys(serial: phone.serial).contains(key))
            #expect(manager.preferences.projectionIndex() == [phone.serial])
        }
    }

    @Test func bottomAndHiddenToolbarsDoNotStealVideoSpace() throws {
        try fixture { manager, _ in
            manager.options.layout = .init(size: .adaptive, dock: .bottom, toolbar: .shown)
            let controller = try workspace(manager)
            controller.updateResolution(width: 720, height: 1612)
            let original = controller.window?.frame.size
            controller.setInspectorCollapsed(true)
            try checkFit(controller, right: 0, bottom: 46)
            controller.state.toolbarHidden = true
            controller.setInspectorCollapsed(true)
            try checkFit(controller, right: 0)
            controller.setInspectorCollapsed(false)
            #expect(controller.window?.frame.size == original)
        }
    }

    @Test func rotationDuringDragDoesNotReplaceRememberedDimensions() throws {
        try fixture { manager, defaults in
            let key = MirrorLayoutKey.videoLengths + "." + phone.serial
            let saved = ["portrait": 610.0, "landscape": 650.0]
            defaults.set(saved, forKey: key)
            let controller = try workspace(manager)
            controller.updateResolution(width: 720, height: 1612)
            controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
            controller.updateResolution(width: 1280, height: 720)
            controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
            #expect(defaults.dictionary(forKey: key) as? [String: Double] == saved)
            try checkFit(controller, right: 560)
        }
    }

    @Test func fullScreenTransitionDefersFittingAndIgnoresSpuriousSizeChanges() throws {
        try fixture { manager, defaults in
            let controller = try workspace(manager)
            let window = try #require(controller.window)
            controller.updateResolution(width: 720, height: 1612)
            let portrait = window.frame
            controller.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
            controller.updateResolution(width: 1612, height: 720)
            let proposed = CGSize(width: 1800, height: 1080)
            #expect(controller.windowWillResize(window, to: proposed) == proposed)
            #expect(window.frame == portrait)
            controller.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification))
            try checkFit(controller, right: 560)
            #expect(window.frame.width > portrait.width)
            #expect(defaults.object(forKey: MirrorLayoutKey.videoLengths + "." + phone.serial) == nil)
        }
    }

    @Test func boundsAreRespectedAcrossDisplaysAndToolbarModes() {
        for screen in [CGSize(width: 1024, height: 640), CGSize(width: 1440, height: 900), CGSize(width: 2560, height: 1440)] {
            for aspect in [720.0 / 1612, 9.0 / 16, 1.0, 16.0 / 9, 1612.0 / 720] {
                for (right, bottom) in [(560.0, 0.0), (46.0, 0.0), (0.0, 46.0), (0.0, 0.0)] {
                    let fit = WorkspaceGeometry(aspect: aspect, rightWidth: right, bottomHeight: bottom,
                                                collapsed: right < 100, available: screen)
                    for length in [1.0, 678.0, 5000.0] {
                        let size = fit.fitted(length: length)
                        #expect(size.width <= screen.width && size.height <= screen.height)
                        #expect(size.width >= fit.minimum.width && size.height >= fit.minimum.height)
                        let refit = fit.fitted(length: fit.videoLength(in: size))
                        #expect(abs(refit.width - size.width) <= 1 && abs(refit.height - size.height) <= 1)
                    }
                }
            }
        }
    }
}

extension WorkspaceGeometryTests {
    @Test("Window grid respects visible bounds, aspect and minimum sizes without overlap")
    func batchGrid() throws {
        let screen = CGRect(x: -1920, y: 30, width: 1920, height: 1000)
        let videos = [0.45, 0.6, 1.8, 0.5].map {
            WorkspaceGeometry(aspect: $0, rightWidth: 0, bottomHeight: 0, collapsed: true,
                              available: screen.size, borderless: true)
        }
        let frames = try #require(DeviceWorkspaceCoordinator.tileFrames(videos, in: screen))
        #expect(frames.count == videos.count)
        for (i, frame) in frames.enumerated() {
            #expect(screen.contains(frame))
            #expect(abs(frame.width / frame.height - videos[i].aspect) < 0.01)
            #expect(!frames.prefix(i).contains { $0.intersects(frame) })
        }
        #expect(DeviceWorkspaceCoordinator.tileFrames(videos, in: CGRect(x: 0, y: 0, width: 120, height: 120)) == nil)
    }
}
