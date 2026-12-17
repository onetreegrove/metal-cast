import Foundation

public enum AppSpace: Codable, Equatable, Sendable {
    case personal(Int)
    case work(user: Int, parent: Int)
    case native(user: Int, parent: Int)
    case muMu(user: Int)

    public var user: Int {
        switch self {
        case .personal(let id), .work(let id, _), .native(let id, _), .muMu(let id): return id
        }
    }

    public var parent: Int {
        switch self {
        case .personal(let id), .work(_, let id), .native(_, let id): return id
        case .muMu: return 0
        }
    }

    public var badge: String? {
        switch self {
        case .personal: return nil
        case .work: return "分身"
        case .native: return "系统分身"
        case .muMu(let id): return "MuMu 分身 · \(id)"
        }
    }
}

/// A package installed for one Android user, optionally with a launcher entry.
public struct AndroidApp: Identifiable, Equatable, Sendable {
    public let packageName: String
    public let name: String
    public let isSystem: Bool
    public let canLaunch: Bool
    public let versionCode: String?
    public let space: AppSpace
    /// Retain legacy recent entries and window positions for user zero only.
    public var id: String { space.user == 0 ? packageName : "u\(space.user):\(packageName)" }
    public var title: String { space.badge.map { "\(name) · \($0)" } ?? name }
    public var isHelper: Bool { packageName == MetalCastProfile.helperPackage }
    public var canRemove: Bool {
        if case .native = space { return false }
        if case .muMu = space { return false }
        return !isSystem && !isHelper
    }

    public init?(packageName: String, name: String, isSystem: Bool, canLaunch: Bool = true,
                 versionCode: String? = nil, space: AppSpace = .personal(0)) {
        guard space.parent >= 0, space.user >= 0,
              space.badge == nil || (space.user > 0 && space.user != space.parent) else { return nil }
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
        self.space = space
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
