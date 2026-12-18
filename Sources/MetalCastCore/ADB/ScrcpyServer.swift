import Foundation
import CryptoKit

/// Resolve both classpaths once. All children of a desktop use the same
/// staged archive, even after a change of preference.
public struct ScrcpyServer: Equatable, Sendable {
    public enum Version: String, Sendable {
        case current = "5.1"
        case legacy = "4.1"

        var stock: String { self == .current ? "scrcpy-server" : "scrcpy-server-4.1" }
        var desktop: String { self == .current ? "desktop-server.jar" : "desktop-server-4.1.jar" }

        // SHA-256 of the official GitHub releases. Never advertise a different
        // protocol version just because the file was renamed.
        var checksum: String {
            switch self {
            case .current: return "7adb82c9634e015df3b34d7eef44a2a0fde4cd2a5d302a886e438e47f15c1739"
            case .legacy: return "deacb991ed2509715160ffdc7907e47b4160eb30d1566217e9047fd5b8850cae"
            }
        }
    }

    public let version: Version
    public let stock: URL
    public let desktop: URL

    public static func displayName(for sessionID: UUID) -> String {
        "MetalCast-\(sessionID.uuidString.prefix(13))"
    }

    private static let resources: URL = {
        if Bundle.main.bundleURL.pathExtension == "app", let url = Bundle.main.resourceURL { return url }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
    }()

    private static let current = ScrcpyServer(in: resources, version: .current)
    private static let legacy = ScrcpyServer(in: resources, version: .legacy)

    public static func bundled(legacyOnly: Bool = false) -> ScrcpyServer? {
        legacyOnly ? legacy : current ?? legacy
    }

    init?(in directory: URL, version: Version) {
        let stock = directory.appendingPathComponent(version.stock)
        guard let data = try? Data(contentsOf: stock, options: .mappedIfSafe),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == version.checksum else { return nil }
        self.version = version
        self.stock = stock
        let custom = directory.appendingPathComponent(version.desktop)
        // A missing desktop extension disables private encoder controls only.
        self.desktop = Self.isArchive(custom) ? custom : stock
    }

    static func isArchive(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return data.starts(with: [0x50, 0x4b, 0x03, 0x04])
            && data.range(of: Data("classes.dex".utf8)) != nil
            && data.suffix(65_557).range(of: Data([0x50, 0x4b, 0x05, 0x06])) != nil
    }
}
