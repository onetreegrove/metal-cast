import Foundation

/// PackageManager's normal launch order, including TV-only apps. Used to determine
/// app launchability per Android user and start MuMu's cloner activity.
struct AppLauncher {
    static let categories = ["INFO", "LAUNCHER", "LEANBACK_LAUNCHER"]
    let package: String
    let component: String
    let category: String

    static func intent(_ category: String) -> [String] {
        ["-a", "android.intent.action.MAIN", "-c", "android.intent.category." + category]
    }

    static func isValidComponent(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z][A-Za-z0-9_.]+/\.?[A-Za-z_$][A-Za-z0-9_$.]*\z"#,
                    options: .regularExpression) != nil
    }

    init?(_ line: Substring, category: String) {
        let value = line.trimmingCharacters(in: .whitespaces)
        guard Self.isValidComponent(value), let slash = value.firstIndex(of: "/") else { return nil }
        self.package = String(value[..<slash])
        self.component = value
        self.category = category
    }
}

extension ADBManager {
    /// Open the catalog entry in its own Android user, including managed profiles.
    public func openApp(_ app: AndroidApp, on device: ADBDevice) async throws {
        guard app.canLaunch else { throw ADBError.commandFailed("此应用没有启动入口") }
        if app.packageName == MuMu.cloner && app.space == .personal(0) {
            // Some MuMu versions hide the cloner from launcher queries.
            try await changePackage(.openMuMuCloner, on: device, user: 0)
            return
        }
        try await validateSpace(app.space, device: device)
        try await switchOrLaunchApp(package: app.packageName, user: app.space.user, on: device)
    }

    func launchers(user: Int, on device: ADBDevice, package: String? = nil) async throws -> [String: AppLauncher] {
        var result = [String: AppLauncher]()
        for category in AppLauncher.categories {
            let args = ["shell", "cmd", "package", "query-activities", "--components", "--user", String(user)]
                + AppLauncher.intent(category) + (package.map { ["-p", $0] } ?? [])
            let output = try await appCommand(device, args)
            for line in output.split(whereSeparator: \.isNewline) {
                guard let entry = AppLauncher(line, category: category),
                      package == nil || entry.package == package else { continue }
                if package != nil { return [entry.package: entry] }
                if result[entry.package] == nil { result[entry.package] = entry }
            }
        }
        return result
    }
}
