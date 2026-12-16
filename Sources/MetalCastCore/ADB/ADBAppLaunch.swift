import Foundation

/// Display IDs come from the log pipe of this session's own scrcpy process.
/// Never guess from the newest display on a device with concurrent launches.
public struct VirtualDisplayLog: Sendable {
    private var pending = ""
    public init() {}

    public mutating func feed(_ text: String) -> Int? {
        pending += text
        defer { pending = String(pending.suffix(512)) }
        guard let header = pending.range(of: #"\[server\] INFO: New display: [^\r\n]*?\(id=[1-9][0-9]*\)"#, options: .regularExpression),
              let id = Int(pending[header].dropLast().split(separator: "=").last ?? ""), id > 0 else { return nil }
        pending.removeSubrange(..<header.upperBound)
        return id
    }
}

/// PackageManager's normal launch order, including TV-only apps. The inventory
/// and the component passed to am start must agree, even for secondary users.
struct AppLauncher {
    static let categories = ["INFO", "LAUNCHER", "LEANBACK_LAUNCHER"]
    let package: String
    let component: String
    let category: String

    static func intent(_ category: String) -> [String] {
        ["-a", "android.intent.action.MAIN", "-c", "android.intent.category." + category]
    }

    init?(_ line: Substring, category: String) {
        let value = line.trimmingCharacters(in: .whitespaces)
        guard value.range(of: #"\A[A-Za-z][A-Za-z0-9_.]+/\.?[A-Za-z_$][A-Za-z0-9_$.]*\z"#,
                          options: .regularExpression) != nil, let slash = value.firstIndex(of: "/") else { return nil }
        self.package = String(value[..<slash])
        self.component = value
        self.category = category
    }
}

private struct ActivityRecord {
    let user: String
    let package: String
    let activity: String
    let task: String

    init?(_ line: Substring) {
        guard let start = line.range(of: "ActivityRecord{") else { return nil }
        let fields = line[start.upperBound...].prefix { $0 != "}" }.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 4, let slash = fields[2].firstIndex(of: "/"),
              fields[3].first == "t", Int(fields[3].dropFirst()) != nil else { return nil }
        user = String(fields[1])
        package = String(fields[2][..<slash])
        activity = String(fields[2][fields[2].index(after: slash)...])
        task = String(fields[3])
    }

    var isPermissionDialog: Bool {
        let controllers = ["com.android.permissioncontroller", "com.google.android.permissioncontroller",
                           "com.android.packageinstaller", "com.google.android.packageinstaller"]
        return controllers.contains(package) &&
            (activity == ".permission.ui.GrantPermissionsActivity" ||
             controllers.contains { activity == $0 + ".permission.ui.GrantPermissionsActivity" })
    }
}

extension ADBManager {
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

    enum DisplayMatch: Equatable {
        case target, permissionController(String), missing
    }

    static func displayMatch(_ output: String, app: AndroidApp, display: Int) -> DisplayMatch {
        guard display > 0 else { return .missing }
        var inDisplay = false
        var top: ActivityRecord?
        var targetTasks = Set<String>()
        let user = "u\(app.space.user)"
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Display #") {
                if inDisplay { break }
                inDisplay = Int(line.dropFirst("Display #".count).prefix(while: \.isNumber)) == display
            } else if inDisplay, let record = ActivityRecord(line) {
                if line.contains("topResumedActivity=") {
                    top = record
                } else if line.contains("mResumedActivity:") {
                    if top == nil { top = record }
                } else if line.contains("Hist "), record.user == user, record.package == app.packageName {
                    targetTasks.insert(record.task)
                }
            }
        }
        guard let top, top.user == user else { return .missing }
        if top.package == app.packageName { return .target }
        if top.isPermissionDialog && targetTasks.contains(top.task) { return .permissionController(top.package) }
        return .missing
    }

    /// Read-only, only requested while the connection inspector is visible.
    public func inspectProjection(on device: ADBDevice, app: AndroidApp?, display: Int?) async throws
        -> (user: Int, unlocked: Bool?, targetVisible: Bool?) {
        let current = try await currentAppUser(device)
        guard let app else { return (current, nil, nil) }
        guard current == app.space.parent else { throw ADBError.appUserChanged }
        let user = app.space.user
        let state = try? await appCommand(device, ["shell", "am", "get-started-user-state", String(user)], timeout: 3)
        let unlocked: Bool? = switch state {
        case "RUNNING_UNLOCKED": true
        case "RUNNING_LOCKED", "STOPPING", "SHUTDOWN", "BOOTING", "RUNNING_UNLOCKING", "User is not started: \(user)": false
        default: nil
        }
        try Task.checkCancellation()
        guard let display, display > 0, unlocked != false,
              let summary = try? await appCommand(device, ["shell", Self.activitySummary], timeout: 3),
              summary.contains("Display #") else { return (user, unlocked, nil) }
        let matched = try? await matchesInstance(summary, app: app, display: display, device: device)
        return (user, unlocked, matched)
    }

    func prepareLauncher(_ app: AndroidApp, on device: ADBDevice) async throws -> AppLauncher {
        guard app.canLaunch, try await appCommand(device, ["get-serialno"]) == device.serial else {
            throw ADBError.commandFailed("无法确认应用投屏的目标设备或应用")
        }
        try await validateSpace(app.space, device: device)
        guard try await isInstalled(app, on: device, in: app.space.user, matchVersion: false) else {
            throw ADBError.commandFailed("应用实例不可用，请刷新应用列表")
        }
        guard let launcher = try await launchers(user: app.space.user, on: device, package: app.packageName)[app.packageName]
        else { throw ADBError.commandFailed("找不到指定用户的应用启动入口") }
        try await startMuMuCopyIfNeeded(app, on: device)
        return launcher
    }

    private func forceStop(_ app: AndroidApp, on device: ADBDevice) async throws {
        try Task.checkCancellation()
        let result = try await appCommand(device, ["shell", "am", "force-stop", "--user",
                                                    String(app.space.user), app.packageName])
        guard !result.contains("Error"), !result.contains("Exception") else {
            throw ADBError.commandFailed("未能停止指定用户下的应用")
        }
    }

    /// Verify the live display before the caller releases it. Closing must never
    /// use prepareLauncher(), which may start a stopped MuMu user.
    public func stopProjectedInstance(_ app: AndroidApp, on device: ADBDevice, display: Int,
                                      muMuNative: Bool, installation: MuMuInstallation?) async throws {
        guard display > 0, app.canLaunch, try await appCommand(device, ["get-serialno"]) == device.serial else {
            throw ADBError.commandFailed("无法确认目标设备或应用")
        }
        try await validateSpace(app.space, device: device)
        guard try await isInstalled(app, on: device, in: app.space.user, matchVersion: app.versionCode != nil) else {
            throw ADBError.commandFailed("应用已更新或移除")
        }
        if case .muMu(let user) = app.space, let installation, installation != .unknown {
            let copies = try await muMuDataIdentities(app.packageName, device: device)
            guard let current = copies[user], current != .unknown, !current.replaces(installation) else {
                throw ADBError.commandFailed("无法确认原来的 MuMu 分身")
            }
        }
        if muMuNative {
            try await verifyMuMuDisplay(display, app: app, on: device)
        } else {
            let summary = try await appCommand(device, ["shell", Self.activitySummary], timeout: 4)
            guard try await matchesInstance(summary, app: app, display: display, device: device) else {
                throw ADBError.commandFailed("虚拟屏上的应用已变化")
            }
        }
        try await verifyAppUser(device, expected: app.space.parent)
        try await forceStop(app, on: device)
    }

    func startLauncher(_ launcher: AppLauncher, app: AndroidApp, device: ADBDevice, display: Int?, restart: Bool) async throws {
        let user = String(app.space.user)
        try await verifyAppUser(device, expected: app.space.parent)
        try Task.checkCancellation()
        if restart { try await forceStop(app, on: device) }
        try Task.checkCancellation()
        // Quote the validated component to preserve '$' in nested activity names.
        if restart { try await verifyAppUser(device, expected: app.space.parent) }
        let screen = display.map { ["--display", String($0)] } ?? []
        try await startActivity(device, args: ["--user", user] + screen
            + AppLauncher.intent(launcher.category) + ["-f", "0x10200000", "-n", "'\(launcher.component)'"])
    }

    static let activitySummary =
        "dumpsys activity activities | grep -E '^Display #|topResumedActivity=|mResumedActivity:|Hist +#[0-9]+: ActivityRecord'"

    func matchesInstance(_ summary: String, app: AndroidApp, display: Int, device: ADBDevice) async throws -> Bool {
        switch Self.displayMatch(summary, app: app, display: display) {
        case .target: return true
        case .permissionController(let package):
            // Only expose an Android-owned dialog with the target app underneath it in the same task.
            let systems = try await packages(on: device, user: app.space.user, system: true, filter: package)
            return systems.split(whereSeparator: \.isNewline).contains {
                $0.split(whereSeparator: \.isWhitespace).first == "package:\(package)"
            }
        case .missing: return false
        }
    }

    /// Always address the user's own display, including personal user zero.
    public func launchInstance(_ app: AndroidApp, on device: ADBDevice, display: Int, restart: Bool) async throws {
        guard display > 0 else { throw ADBError.commandFailed("无法确认应用投屏的目标虚拟屏") }
        let launcher = try await prepareLauncher(app, on: device)
        try await startLauncher(launcher, app: app, device: device, display: display, restart: restart)
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            try Task.checkCancellation()
            let summary = try await appCommand(device, ["shell", Self.activitySummary], timeout: 6)
            if try await matchesInstance(summary, app: app, display: display, device: device) {
                try await verifyAppUser(device, expected: app.space.parent)
                return
            }
            try await Task.sleep(for: .milliseconds(350))
        } while ContinuousClock.now < deadline
        throw ADBError.commandFailed("未在指定虚拟屏确认「\(app.title)」的用户和包名，已停止该窗口")
    }
}
