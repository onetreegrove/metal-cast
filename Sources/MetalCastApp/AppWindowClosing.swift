import AppKit
import MetalCastCore

/// Capture what a confirmation covers before entering AppKit's nested event loop.
@MainActor
struct AppWindowCloseRequest {
    enum Choice { case cancel, mirrorOnly, stopApp }

    let device: ADBDevice
    let windows: [MirrorSession]
    let batch: Bool
    let policy: AppWindowClosePolicy
    let confirmAppClose: Bool

    func decision(prompt: @MainActor (Self) -> Choice) -> Choice {
        if batch || confirmAppClose || policy == .ask { return prompt(self) }
        return policy == .stopApp ? .stopApp : .mirrorOnly
    }

    func present() -> Choice {
        let alert = NSAlert()
        let running = windows.filter(\.isStreaming)
        let canCloseApps = !running.isEmpty && (policy != .mirrorOnly || confirmAppClose)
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
            alert.addButton(withTitle: batch ? "停止投屏并关闭 \(running.count) 个应用" : "停止投屏并关闭应用")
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
        let running = Set(windows.filter(\.isStreaming).map(\.id))
        let request = AppWindowCloseRequest(device: device, windows: windows, batch: single == nil,
                                            policy: appOptions(for: device).closePolicy, confirmAppClose: confirmAppClose)
        let choice = request.decision(prompt: prompt)
        guard choice != .cancel, !isSwitchingToFull(device) else { return }
        if single == nil {
            let current = Set(sessions(for: device).filter(\.canStop).map(\.id))
            guard current.isSubset(of: Set(windows.map(\.id))) else { return }
        }
        for mirror in windows where isBound(mirror) && mirror.canStop {
            // A launch completing during the dialog was not among the listed app targets.
            mirror.stopAfterUserChoice(closeApp: choice == .stopApp && running.contains(mirror.id))
        }
    }
}
