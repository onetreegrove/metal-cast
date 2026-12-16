import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@Suite("Preferences window")
@MainActor
struct PreferencesViewTests {
    @Test("Search recognizes action names, groups, symbols and Mac key names")
    func shortcutSearch() {
        func titles(_ query: String) -> [String] {
            PreferenceShortcutGroup.matching(query).flatMap(\.entries).map(\.title)
        }
        for term in ["截图", "⌘⇧S", "cmd+shift+s", " Command Shift S "] {
            #expect(titles(term) == ["截图"])
        }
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
        manager.globalDefaultAppOptions.preferMuMuNativeDisplay = false
        manager.globalDefaultFullOptions.applyPreset(.smooth)
        manager.globalDefaultAppOptions.applyPreset(.balanced)
        #expect(manager.options.qualityPreset == .multiWindow)
        #expect(manager.appOptions.qualityPreset == .balanced)
        let store = MirrorPreferenceStore(defaults: defaults)
        #expect(store.load(for: nil).qualityPreset == .smooth)
        #expect(store.load(for: nil).readOnlyMode)
        #expect(!store.loadAppOptions(for: nil).preferMuMuNativeDisplay)
        #expect(!store.hasCustomAppOptions(for: phone))
    }

    @Test("Switching between all four panes at the minimum size leaves preferences untouched",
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
