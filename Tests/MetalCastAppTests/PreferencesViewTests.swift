import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@Suite("Preferences window")
@MainActor
struct PreferencesViewTests {
    @Test("Preferences fill the window frame and respect the draft close check")
    func preferencesFrame() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 974, height: 626)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .fullSizeContentView, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        let suite = "MetalCast.Preferences.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SessionManager(defaults: defaults) { _ in }
        let navigation = PreferencesNavigation()
        let root = PreferencesView(navigation: navigation, session: session, appearance: AppAppearanceManager(defaults: defaults))
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.setContentSize(rect.size)
        host.layoutSubtreeIfNeeded()
        let frame = try #require(host.superview)
        frame.layoutSubtreeIfNeeded()
        #expect(window.titleVisibility == .hidden && window.titlebarAppearsTransparent)
        #expect(window.standardWindowButton(.closeButton)?.isHidden == true)
        #expect(window.canBecomeKey)
        #expect(window.styleMask.contains(.resizable))
        #expect(!window.isOpaque && window.backgroundColor == .clear)
        #expect(window.isMovableByWindowBackground)
        #expect(host.bounds.size == window.frame.size)
        #expect(frame.bounds.size == rect.size)
        // The transparent system title bar must not intercept clicks on the custom close button.
        let closePoint = NSPoint(x: host.bounds.maxX - 34, y: host.isFlipped ? 28 : host.bounds.maxY - 28)
        let hit = try #require(frame.hitTest(host.convert(closePoint, to: frame.superview)))
        #expect(hit === host || hit.isDescendant(of: host))

        let gate = ProjectionCloseGate.Gate()
        var requested = false
        navigation.guardEdits.shouldLeave = { requested = true; return false }
        gate.edits = navigation.guardEdits
        host.addSubview(gate)
        window.performClose(nil)
        #expect(requested)
    }

    @Test("Search recognizes action names, groups, symbols and Mac key names")
    func shortcutSearch() {
        func titles(_ query: String) -> [String] {
            PreferenceShortcutGroup.matching(query).flatMap(\.entries).map(\.title)
        }
        for term in ["截图", "⌘⇧S", "cmd+shift+s", " Command Shift S "] {
            #expect(titles(term) == ["截图"])
        }
        for mode in ["工作台模式", "精简模式"] {
            #expect(titles(mode) == ["切换工作台模式与精简模式"])
        }
        #expect(titles("沉浸模式") == ["进入或退出沉浸模式"])
        #expect(titles("esc") == ["返回"])
        #expect(titles("⌘/") == ["快捷键速查"])
        #expect(titles("控制中心") == ["偏好设置", "快捷键速查"])
        #expect(!titles("S").contains("返回"))
        #expect(titles("没有此功能").isEmpty)
        #expect(titles("  ") == titles(""))
    }

    @Test("Global quality changes preserve per-device choices and unrelated options")
    func qualityDefaults() throws {
        let suite = "MetalCast.Preferences.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let phone = ADBDevice(serial: "prefs", state: .device, transportId: "42")
        manager.applyDeviceList([phone], generation: 1)
        manager.options.applyPreset(.multiWindow)
        manager.globalDefaultFullOptions.readOnlyMode = true
        manager.globalDefaultFullOptions.applyPreset(.smooth)
        #expect(manager.options.qualityPreset == .multiWindow)
        let store = MirrorPreferenceStore(defaults: defaults)
        #expect(store.load(for: nil).qualityPreset == .smooth)
        #expect(store.load(for: nil).readOnlyMode)
        #expect(store.hasCustomOptions(for: phone))
    }

    @Test("Switching between all panes at the minimum size leaves preferences untouched",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func navigation() async throws {
        _ = NSApplication.shared
        let suite = "MetalCast.Preferences.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SessionManager(defaults: defaults) { _ in }
        let appearance = AppAppearanceManager(defaults: defaults)
        let navigation = PreferencesNavigation(.globalDefaults)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(suite).path
        session.screenshotDirectoryPath = missing
        let original = session.globalDefaultFullOptions
        let rect = NSRect(x: 0, y: 0, width: 680, height: 380)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = PreferencesView(navigation: navigation, session: session, appearance: appearance)
        let controller = NSHostingController(rootView: root)
        window.contentViewController = controller
        window.setContentSize(rect.size)
        for tab in PreferencesTab.allCases {
            navigation.selected = tab
            await Task.yield()
            controller.view.layoutSubtreeIfNeeded()
            // fittingSize reports the ideal size. Explicitly propose the minimum window size.
            #expect(controller.sizeThatFits(in: rect.size) == rect.size)
        }
        #expect(appearance.mode == .system)
        #expect(!session.hasValidCustomScreenshotDirectory)
        #expect(session.screenshotDirectoryPath == missing)
        #expect(session.globalDefaultFullOptions == original)
        #expect(!session.screenshotCopyOnly)
    }
}
