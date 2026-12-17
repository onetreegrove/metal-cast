import AppKit
import MetalCastCore

/// Capture what a confirmation covers before entering AppKit's nested event loop.
@MainActor
struct AppWindowCloseRequest {
    enum Choice: Equatable { case cancel, mirrorOnly, stopApp, selected(Set<UUID>) }

    let device: ADBDevice
    let windows: [MirrorSession]
    let batch: Bool
    let policies: [UUID: AppWindowClosePolicy]
    var policy: AppWindowClosePolicy {
        guard let value = policies.values.first else { return .mirrorOnly }
        return policies.values.allSatisfy { $0 == value } ? value : .ask
    }
    var eligible: Set<UUID> { Set(policies.compactMap { $1 != .mirrorOnly || confirmAppClose ? $0 : nil }) }

    func targets(for choice: Choice) -> Set<UUID> {
        switch choice {
        case .cancel, .mirrorOnly: return []
        case .selected(let ids): return ids.intersection(eligible)
        case .stopApp: return eligible
        }
    }
    let confirmAppClose: Bool

    func decision(prompt: @MainActor (Self) -> Choice) -> Choice {
        if batch || confirmAppClose || policy == .ask { return prompt(self) }
        return policy == .stopApp ? .stopApp : .mirrorOnly
    }

    // Ask once for the batch. "Ask" starts unchecked. "Mirror only" cannot be
    // promoted to a force-stop by a choice intended for another window.
    private func presentBatch() -> Choice {
        let alert = NSAlert()
        alert.messageText = "停止 \(device.mirrorTitle) 的全部 \(windows.count) 个应用投屏？"
        alert.informativeText = "所有窗口都会停止投屏。勾选的应用还会被强制停止，同一用户在其他屏幕上的任务也会中断，未保存的内容可能丢失。"
        alert.alertStyle = .warning
        let height: CGFloat = 28
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: height * CGFloat(min(7, windows.count))))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = windows.count > 7
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 378, height: height * CGFloat(windows.count)))
        var boxes: [UUID: NSButton] = [:]
        for (i, window) in windows.enumerated() {
            guard let app = window.projection?.app else { continue }
            let policy = policies[window.id]
            let label = "\(window.appTitle ?? app.title) · 用户 \(app.space.user) · \(policy?.title ?? "仅取消连接")"
            let box = NSButton(checkboxWithTitle: label, target: nil, action: nil)
            box.frame = NSRect(x: 0, y: CGFloat(windows.count - i - 1) * height, width: 376, height: height)
            box.cell?.lineBreakMode = .byTruncatingMiddle
            box.toolTip = "\(label) · \(app.packageName)"
            box.state = policy == .stopApp ? .on : .off
            box.isEnabled = eligible.contains(window.id)
            content.addSubview(box)
            boxes[window.id] = box
        }
        scroll.documentView = content
        content.scroll(NSPoint(x: 0, y: max(0, content.frame.height - scroll.frame.height)))
        alert.accessoryView = scroll
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "仅停止全部投屏")
        alert.addButton(withTitle: "按以上选择停止")
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .mirrorOnly
        case .alertThirdButtonReturn: return .selected(Set(boxes.compactMap { $1.state == .on ? $0 : nil }))
        default: return .cancel
        }
    }

    func present() -> Choice {
        if batch && !eligible.isEmpty { return presentBatch() }
        let alert = NSAlert()
        let running = windows.filter(\.isStreaming)
        let canCloseApps = !eligible.isEmpty
        let offerBoth = policy == .ask && !confirmAppClose && canCloseApps
        let names = running.compactMap { window -> String? in
            guard let app = window.projection?.app else { return nil }
            return "\(window.appTitle ?? app.title) · 用户 \(app.space.user) · \(app.packageName)"
        }
        let title = windows.first?.appTitle ?? "应用"
        if batch {
            alert.messageText = "停止 \(device.mirrorTitle) 的全部 \(windows.count) 个应用投屏？"
        } else {
            alert.messageText = confirmAppClose ? "停止投屏并关闭「\(title)」？" : "如何关闭「\(title)」的投屏窗口？"
        }
        if canCloseApps {
            alert.alertStyle = .warning
            let targets = names.joined(separator: "\n")
            alert.informativeText = "\(device.mirrorTitle)\n\(targets)\n\n关闭应用会强制停止对应用户下的应用，同一应用在其他屏幕上的任务也会中断，未保存的内容可能丢失。"
        } else {
            alert.informativeText = "不会强制停止应用。虚拟屏中的未保存内容可能丢失。其他设备和文件传输不受影响。"
        }
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        if !canCloseApps || offerBoth {
            alert.addButton(withTitle: batch ? "仅停止全部投屏" : "仅停止投屏")
        }
        if canCloseApps {
            alert.addButton(withTitle: "停止投屏并关闭应用")
        }
        switch alert.runModal() {
        case .alertSecondButtonReturn: return canCloseApps && !offerBoth ? .stopApp : .mirrorOnly
        case .alertThirdButtonReturn where offerBoth: return .stopApp
        default: return .cancel
        }
    }
}

extension SessionManager {
    /// Resolve settings from the window's device, even when the dashboard points elsewhere.
    func requestAppWindowStop(on device: ADBDevice, single: MirrorSession? = nil,
                              confirmAppClose: Bool = false,
                              prompt: @MainActor (AppWindowCloseRequest) -> AppWindowCloseRequest.Choice = { $0.present() }) {
        guard mode(for: device) == .applications, !isSwitchingToFull(device) else { return }
        let windows = single.map { [$0] } ?? sessions(for: device).filter(\.canStop)
        guard !windows.isEmpty, windows.allSatisfy({ $0.device.id == device.id && isBound($0) && $0.canStop }) else { return }
        func policies() -> [UUID: AppWindowClosePolicy] {
            var result: [UUID: AppWindowClosePolicy] = [:]
            for window in windows where window.isStreaming && window.canStopProjectedApp {
                guard let app = window.projection?.app else { continue }
                result[window.id] = appOptions(for: device, app: app).closePolicy
            }
            return result
        }
        let request = AppWindowCloseRequest(device: device, windows: windows, batch: single == nil,
                                            policies: policies(), confirmAppClose: confirmAppClose && single != nil)
        let choice = request.decision(prompt: prompt)
        guard choice != .cancel, !isSwitchingToFull(device) else { return }
        if single == nil {
            let current = Set(sessions(for: device).filter(\.canStop).map(\.id))
            guard current.isSubset(of: Set(windows.map(\.id))) else { return }
        }
        let targets = request.targets(for: choice)
        let current = policies()
        guard targets.allSatisfy({ current[$0] == request.policies[$0] }) else { return }
        for mirror in windows where isBound(mirror) && mirror.canStop {
            mirror.stopAfterUserChoice(closeApp: targets.contains(mirror.id))
        }
    }
}
