import AppKit
import MetalCastCore

/// A desktop owns one scrcpy display for its lifetime. The selected app can
/// change without changing the key, transport, user, window or video settings.
struct DesktopConfiguration: Equatable, Sendable {
    var longEdge = 2560
    var dpi = 240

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
    func resolution(for pixels: CGSize) -> DisplaySize? {
        guard isValid, pixels.width.isFinite, pixels.height.isFinite,
              pixels.width >= 1, pixels.height >= 1 else { return nil }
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
    func startDesktop(on device: ADBDevice, app: AndroidApp, configuration: DesktopConfiguration) -> Bool {
        guard mode(for: device) == .idle, configuration.isValid, canChooseApp(on: device),
              cachedCatalog(for: device)?.desktopApps().contains(app) == true else { return false }
        startOrFocus(device: device, projection: AppProjection(app: app, screen: .desktop(configuration)))
        return desktop(for: device)?.isCurrent == true
    }
}
