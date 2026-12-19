import AppKit
import MetalCastCore

@MainActor
final class AppIconCache: ObservableObject {
    static let shared = AppIconCache()

    @Published private(set) var icons: [String: NSImage] = [:]
    private var inFlight = Set<String>()
    private var missed = Set<String>()
    private let cacheDir: URL

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("MetalCast/Icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDir = dir
    }

    func icon(for packageName: String, versionCode: String? = nil) -> NSImage? {
        let key = cacheKey(package: packageName, versionCode: versionCode)
        if let cached = icons[key] { return cached }
        return nil
    }

    func loadIfNeeded(
        packageName: String,
        versionCode: String? = nil,
        user: Int,
        device: ADBDevice,
        adb: ADBManager = .shared
    ) {
        let key = cacheKey(package: packageName, versionCode: versionCode)
        if icons[key] != nil || inFlight.contains(key) || missed.contains(key) { return }
        inFlight.insert(key)

        let diskURL = cacheDir.appendingPathComponent("\(key).png")
        if FileManager.default.fileExists(atPath: diskURL.path),
           let diskImage = NSImage(contentsOf: diskURL) {
            icons[key] = diskImage
            inFlight.remove(key)
            return
        }

        Task { [weak self] in
            let raw = await adb.extractAppIconData(package: packageName, user: user, on: device)
            guard let self else { return }
            defer { self.inFlight.remove(key) }
            guard let raw, let decoded = NSImage(data: raw), let normalized = Self.normalizeIcon(decoded) else {
                self.missed.insert(key)
                return
            }
            self.icons[key] = normalized
            if let tiff = normalized.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: diskURL, options: .atomic)
            }
        }
    }

    private func cacheKey(package: String, versionCode: String?) -> String {
        let safePkg = package.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_", options: .regularExpression)
        if let versionCode, !versionCode.isEmpty {
            let safeVer = versionCode.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
            return "\(safePkg)_\(safeVer)"
        }
        return safePkg
    }

    private static func normalizeIcon(_ source: NSImage) -> NSImage? {
        let size = NSSize(width: 64, height: 64)
        let target = NSImage(size: size)
        target.lockFocus()
        defer { target.unlockFocus() }
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        return target
    }
}
