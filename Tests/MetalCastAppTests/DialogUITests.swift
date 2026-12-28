import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Unified dialog and alert UI")
struct DialogUITests {
    @Test("Non-destructive confirm alert uses Precision Card spec and binds Return/Escape")
    func standardConfirmAlert() {
        _ = NSApplication.shared
        let spec = MCAlert.makeConfirmSpec(
            title: "安装 APK 到设备",
            subtitle: "xiuxing-master_prod_0.0.849.apk",
            subtitleMonospaced: true,
            symbol: "shippingbox.fill",
            details: [
                MCAlertDetailRow(label: "目标设备", value: "DCO_AL00", tag: "Wi-Fi #36"),
                MCAlertDetailRow(label: "连接地址", value: "127.0.0.1:16384", monospaced: true)
            ],
            callout: MCAlertCallout(tone: .warning, text: "请只安装可信来源的 APK。"),
            confirmTitle: "安装"
        )
        #expect(spec.tone == .accent)
        #expect(spec.width == MCAlertSpec.defaultWidth)
        #expect(spec.actions.count == 2)
        #expect(spec.cancelAction?.title == "取消")
        #expect(spec.cancelAction?.id == 0)
        #expect(spec.defaultAction?.title == "安装")
        #expect(spec.defaultAction?.role == .primary)
        #expect(spec.defaultAction?.id == 1)
        #expect(spec.shortcutHint == "Esc 取消 · ↵ 确认")

        var selected: [Int] = []
        let panel = MCAlert.makePanel(for: spec) { selected.append($0) }
        #expect(panel.frame.width == 420)
        #expect(panel.frame.height > 180)
        #expect(panel.isOpaque == false)
        #expect(panel.hasShadow == true)

        if let enter = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ) {
            panel.sendEvent(enter)
        }
        if let esc = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ) {
            panel.sendEvent(esc)
        }
        #expect(selected == [1, 0])
    }

    @Test("Destructive confirm alert disables Return confirmation and binds Escape to cancel")
    func destructiveConfirmAlert() {
        _ = NSApplication.shared
        let spec = MCAlert.makeConfirmSpec(
            title: "卸载应用？",
            subtitle: "com.example.app",
            subtitleMonospaced: true,
            callout: MCAlertCallout(tone: .danger, text: "此操作无法撤销。"),
            confirmTitle: "卸载应用",
            cancelTitle: "取消",
            destructive: true
        )
        #expect(spec.tone == .danger)
        #expect(spec.defaultAction == nil)
        #expect(spec.cancelAction?.title == "取消")
        #expect(spec.actions.last?.title == "卸载应用")
        #expect(spec.actions.last?.role == .destructive)
        #expect(spec.shortcutHint == "Esc 取消")

        var selected: [Int] = []
        let panel = MCAlert.makePanel(for: spec) { selected.append($0) }
        #expect(panel.frame.width == 420)
        if let enter = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ) {
            panel.sendEvent(enter)
        }
        #expect(selected.isEmpty)

        if let esc = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ) {
            panel.sendEvent(esc)
        }
        #expect(selected == [0])
    }

    @Test("Prompt and three-button Precision Card specs lay out cleanly")
    func promptAndThreeButtonSpecs() {
        _ = NSApplication.shared
        let promptSpec = MCAlert.makePromptSpec(
            title: "设置分身别名",
            subtitle: "微信 · 用户 10",
            message: "仅保存在这台 Mac 上。",
            input: MCAlertInput(label: "显示名称", initialValue: "工作号", placeholder: "留空恢复原名称", maxLength: 40)
        )
        let promptPanel = MCAlert.makePanel(for: promptSpec)
        #expect(promptPanel.frame.width == 420)
        #expect(promptPanel.frame.height > 160)
        #expect(promptPanel.inputState.text == "工作号")

        let threeButtonSpec = MCAlertSpec(
            title: "要保存投屏设置的更改吗？",
            tone: .warning,
            detailLines: ["投屏 · 默认\n帧率 60 → 120"],
            message: "放弃后将丢失当前草稿。",
            actions: [
                MCAlertAction(id: 2, title: "放弃更改", role: .destructiveOutline, placement: .leading),
                MCAlertAction(id: 0, title: "继续编辑", role: .cancel, isCancel: true),
                MCAlertAction(id: 1, title: "保存", role: .primary, isDefault: true)
            ]
        )
        #expect(threeButtonSpec.width == MCAlertSpec.expandedWidth)
        #expect(threeButtonSpec.leadingActions.map(\.title) == ["放弃更改"])
        #expect(threeButtonSpec.trailingActions.map(\.title) == ["继续编辑", "保存"])
        #expect(threeButtonSpec.shortcutHint == nil)
        let threePanel = MCAlert.makePanel(for: threeButtonSpec)
        #expect(threePanel.frame.width == 460)
        #expect(threePanel.frame.height > 200)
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
