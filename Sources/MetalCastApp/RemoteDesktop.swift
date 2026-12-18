import AppKit
import MetalCastCore

/// Shared and native desktops switch tasks on a single display. The Mac layout
/// groups independently resizable displays under one device and desktop window.
struct DesktopConfiguration: Equatable, Sendable {
    var longEdge = 2560
    var dpi = 240
    enum Mode: Sendable { case shared, windows, native }
    var mode: Mode = .shared

    var isValid: Bool { (960...4096).contains(longEdge) && (120...480).contains(dpi) }

    func applying(to base: AppMirrorOptions) -> AppMirrorOptions {
        var options = base
        let width = min(longEdge, 1920) / 16 * 16
        options.display = AppDisplaySettings(source: .virtual, size: .init(width: width, height: width * 9 / 16),
                                             direction: .landscape, dpi: dpi, longEdge: UInt16(clamping: longEdge))
        options.layout = WindowDefaults(size: .width(960), position: .center, dock: .bottom, toolbar: .shown)
        return options
    }

    /// The input is the video surface in backing pixels, excluding the dock.
    /// Fit both axes together and quantize to avoid restarting the encoder for subpixel changes.
    func resolution(for pixels: CGSize, paneAspect: CGFloat? = nil) -> DisplaySize? {
        guard isValid, pixels.width.isFinite, pixels.height.isFinite,
              pixels.width >= 1, pixels.height >= 1 else { return nil }
        if mode == .windows {
            // Quantize the short edge first. Reusing the pane's intended aspect
            // avoids repeated resize packets caused by one-point tiling changes.
            let aspect = paneAspect ?? (pixels.width / pixels.height)
            guard aspect.isFinite, aspect > 0 else { return nil }
            let ratio = max(aspect, 1 / aspect)
            let limit = CGFloat(longEdge / 8 * 8)
            let minimum = ceil(CGFloat(dpi) * 360 / 160 / 8) * 8
            let short = max(minimum, floor(min(pixels.width, pixels.height) / 8) * 8)
            let long = min(limit, (short * ratio / 8).rounded() * 8)
            let aligned = max(8, (long / ratio / 8).rounded() * 8)
            return aspect < 1 ? DisplaySize(width: Int(aligned), height: Int(long))
                              : DisplaySize(width: Int(long), height: Int(aligned))
        }
        let scale = min(1, CGFloat(longEdge) / max(pixels.width, pixels.height))
        func align(_ value: CGFloat) -> Int { max(8, Int(value * scale / 8) * 8) }
        return DisplaySize(width: align(pixels.width), height: align(pixels.height))
    }
}

extension AndroidAppCatalog {
    func desktopApps(user expected: Int? = nil) -> [AndroidApp] {
        guard expected == nil || expected == user else { return [] }
        return apps.filter { $0.space == .personal(user) && $0.canLaunch && !isUnavailable($0) }
    }
}

extension SessionManager {
    func desktop(for device: ADBDevice) -> MirrorSession? {
        sessions.values.first { $0.device.id == device.id && $0.isDesktop }
    }

    @discardableResult
    func startDesktop(on device: ADBDevice, configuration: DesktopConfiguration = .init(mode: .windows)) -> Bool {
        guard mode(for: device) == .idle, configuration.isValid, configuration.mode == .windows,
              canChooseApp(on: device) else { return false }
        startOrFocus(device: device, desktopHost: configuration)
        return desktop(for: device)?.isCurrent == true
    }

    @discardableResult
    func startDesktop(on device: ADBDevice, app: AndroidApp, configuration: DesktopConfiguration) -> Bool {
        guard configuration.mode != .windows, mode(for: device) == .idle, configuration.isValid, canChooseApp(on: device),
              cachedCatalog(for: device)?.desktopApps().contains(app) == true else { return false }
        startOrFocus(device: device, projection: AppProjection(app: app, screen: .desktop(configuration)))
        return desktop(for: device)?.isCurrent == true
    }
}
extension MirrorSession {
    var desktopPanes: [MirrorSession] {
        desktopHost != nil ? desktopChildren.filter { $0.phase != .stopping } : [self]
    }
    var desktopPackages: Set<String> {
        desktopPanes.reduce(into: Set<String>()) { result, pane in
            result.formUnion(pane.desktopActivities?.packages ?? [])
            if let package = pane.projection?.app.packageName { result.insert(package) }
        }
    }

    var desktopTasks: [AndroidApp] {
        guard let catalog = desktopOwner?.cachedCatalog(for: device) else { return [projection?.app].compactMap { $0 } }
        let packages = desktopPackages
        return catalog.desktopApps(user: projection?.app.space.user).filter { packages.contains($0.packageName) }
    }

    func activateDesktopPane() {
        guard isDesktop, isCurrent else { return }
        canvas?.activate(self)
    }

    func showDesktopFailure(_ message: String) {
        desktopRoot.mirrorWindowController?.desktopWorkspace?.record("桌面操作失败", message, symbol: "exclamationmark.triangle.fill")
        if let activePane {
            activePane.mirrorWindowController?.mtkView.showFeedback(message)
        } else {
            canvas?.showFailure(message)
        }
    }

    func openDesktopPane(_ app: AndroidApp, restoring window: DesktopSessionWindow?) -> Bool {
        guard let desktopHost, let owner = desktopOwner, let canvas else { return false }
        if let existing = desktopPanes.first(where: {
            $0.projection?.app.id == app.id || $0.desktopActivities?.packages.contains(app.packageName) == true
        }) {
            canvas.activate(existing)
            if existing.phase == .starting { return true }
            guard existing.canControl, let display = existing.displayID else { return false }
            if existing.foregroundApp?.id != app.id {
                existing.launchInPane(app, display: display)
            }
            return true
        }
        if let closing = desktopChildren.first(where: { $0.projection?.app.id == app.id }) {
            guard window == nil else { return false }
            closing.reopenWhenClosed = app
            return true
        }
        var target = AppProjection(app: app, screen: .desktop(desktopHost))
        target.allowClipboardPaste = owner.appOptions(for: device).allowClipboardPaste &&
            owner.appOptions(for: device, app: app).allowClipboardPaste
        let pane = MirrorSession(device: device, generation: generation, options: options,
                                 projection: target, initiallyMuted: true, owner: owner, server: server)
        pane.desktopParent = self
        desktopChildren.append(pane)
        canvas.prepare(pane, restoring: window)
        pane.start { await $0.launch(presentWindow: false, powerOn: false) }
        return true
    }
}
