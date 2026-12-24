import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Unified dialog and alert UI")
struct DialogUITests {
    @Test("Non-destructive confirm alert places primary action first and binds Escape to cancel")
    func standardConfirmAlert() {
        _ = NSApplication.shared
        let alert = MCAlert.makeConfirmAlert(
            title: "安装应用？",
            message: "确认安装此 APK。",
            confirmTitle: "安装"
        )
        #expect(alert.alertStyle == .informational)
        #expect(alert.buttons.count == 2)
        #expect(alert.buttons[0].title == "安装")
        #expect(alert.buttons[0].hasDestructiveAction == false)
        #expect(alert.buttons[1].title == "取消")
        #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
    }

    @Test("Destructive confirm alert marks primary button destructive, clears Return, and binds Escape to cancel")
    func destructiveConfirmAlert() {
        _ = NSApplication.shared
        let alert = MCAlert.makeConfirmAlert(
            title: "卸载应用？",
            message: "此操作无法撤销。",
            confirmTitle: "卸载应用",
            cancelTitle: "取消",
            destructive: true
        )
        #expect(alert.alertStyle == .warning)
        #expect(alert.buttons.count == 2)
        #expect(alert.buttons[0].title == "卸载应用")
        #expect(alert.buttons[0].hasDestructiveAction == true)
        #expect(alert.buttons[0].keyEquivalent == "")
        #expect(alert.buttons[1].title == "取消")
        #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
    }

    @Test("Unified sheets and device details window lay out with expected dimensions")
    func unifiedSheetsLayout() throws {
        _ = NSApplication.shared
        let session = SessionManager { _ in }
        let device = ADBDevice(serial: "192.168.1.31:5555", state: .device, model: "Pixel 8 Pro", transportId: "14")
        session.applyDeviceList([device], generation: 1)

        let window = DeviceDialogWindow()
        defer { window.close() }
        window.configure(for: .details(device), session: session) { _ in }
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        #expect(window.frame.width == 420)
        #expect(window.frame.height > 200)

        let scopeHost = NSHostingView(rootView: ConfigurationScopeSheet())
        #expect(scopeHost.fittingSize.width == 560)
        #expect(scopeHost.fittingSize.height > 200)

        let cleanupHost = NSHostingView(rootView: ProjectionCleanupSheet(session: session))
        #expect(cleanupHost.fittingSize.width == 590)
        #expect(cleanupHost.fittingSize.height == 520)
    }
}
