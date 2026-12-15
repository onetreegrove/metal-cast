import Foundation

/// A package installed for one Android user, optionally with a launcher entry.
public struct AndroidApp: Identifiable, Equatable, Sendable {
    public let packageName: String
    public let name: String
    public let isSystem: Bool
    public let canLaunch: Bool
    public let versionCode: String?
    public var id: String { packageName }

    public init?(packageName: String, name: String, isSystem: Bool, canLaunch: Bool = true, versionCode: String? = nil) {
        // START_APP has a one-byte length and interprets "+" and "?" as commands.
        guard packageName.utf8.count <= Int(UInt8.max),
              (isSystem && !canLaunch && packageName == "android") ||
                packageName.range(of: #"\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\z"#,
                                  options: .regularExpression) != nil else { return nil }
        self.packageName = packageName
        self.name = name.isEmpty ? packageName : name
        self.isSystem = isSystem
        self.canLaunch = canLaunch
        self.versionCode = versionCode
    }

    public static func parseList(_ output: String) -> [AndroidApp] {
        var apps: [AndroidApp] = []
        var seen = Set<String>()
        var pending: (name: String, system: Bool)?
        for line in output.split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: .whitespaces)
            let system = row.hasPrefix("* ")
            let label: String
            let package: String
            let isSystem: Bool
            if system || row.hasPrefix("- ") {
                let value = row.dropFirst(2)
                // LogUtils pads the label to 30 Java characters, or wraps long labels.
                guard let end = value.lastIndex(of: " "), value[..<end].utf16.count == 30 else {
                    pending = (String(value), system)
                    continue
                }
                label = value[..<end].trimmingCharacters(in: .whitespaces)
                package = String(value[value.index(after: end)...])
                isSystem = system
            } else if let entry = pending, line.hasPrefix("   ") {
                label = entry.name
                package = row
                isSystem = entry.system
            } else {
                pending = nil
                continue
            }
            pending = nil
            guard let app = AndroidApp(packageName: package, name: label, isSystem: isSystem) else { continue }
            if seen.insert(app.id).inserted { apps.append(app) }
        }
        return apps
    }
}
