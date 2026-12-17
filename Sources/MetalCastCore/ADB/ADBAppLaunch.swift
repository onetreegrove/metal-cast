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
struct AppLauncher: Sendable {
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

struct ActivityRecord: Hashable, Sendable {
    let token: String
    let user: Int
    let package: String
    let activity: String
    let task: Int
    var caller: String?
    var callerUser: Int?
    var requestedOrientation: DesktopOrientation?

    init?(_ line: Substring) {
        guard let start = line.range(of: "ActivityRecord{") else { return nil }
        let fields = line[start.upperBound...].prefix { $0 != "}" }.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 4, let slash = fields[2].firstIndex(of: "/"),
              fields[1].first == "u", let user = Int(fields[1].dropFirst()), user >= 0,
              fields[3].first == "t", let task = Int(fields[3].dropFirst()), task > 0 else { return nil }
        token = String(fields[0])
        self.user = user
        package = String(fields[2][..<slash])
        activity = String(fields[2][fields[2].index(after: slash)...])
        self.task = task
    }

    func identifies(_ other: Self) -> Bool {
        token == other.token && user == other.user && task == other.task && package == other.package
    }

    var isPermissionDialog: Bool {
        let controllers = ["com.android.permissioncontroller", "com.google.android.permissioncontroller",
                           "com.android.packageinstaller", "com.google.android.packageinstaller"]
        return controllers.contains(package) &&
            (activity == ".permission.ui.GrantPermissionsActivity" ||
             controllers.contains { activity == $0 + ".permission.ui.GrantPermissionsActivity" })
    }
}

/// Parse one snapshot for all displays. An activity's caller is printed
/// below its Hist entry, not on the resumed line.
struct DisplayActivities {
    private(set) var resumed: ActivityRecord?
    private var focused: ActivityRecord?
    private(set) var history: [ActivityRecord] = []
    private(set) var systemTasks = Set<Int>()

    var top: ActivityRecord? { resumed ?? focused }

    static func parse(_ output: String) -> [Int: Self] {
        var displays: [Int: Self] = [:]
        var display: Int?
        var stack = Self()
        var pending: Int?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Display #") {
                if let display { displays[display] = stack }
                display = Int(line.dropFirst("Display #".count).prefix(while: \.isNumber))
                stack = Self()
                pending = nil
            } else if let header = line.range(of: "Display: mDisplayId=") {
                // MuMu Android 12 prints focus in a separate per-display
                // section after all the activity histories, including empty tabs.
                if let display { displays[display] = stack }
                display = Int(line[header.upperBound...].prefix(while: \.isNumber))
                stack = display.flatMap { displays[$0] } ?? Self()
                pending = nil
            } else if display != nil {
                if line.contains("Hist ") {
                    pending = nil
                    if let record = ActivityRecord(line) {
                        pending = stack.history.count
                        stack.history.append(record)
                    }
                } else if line.contains("topResumedActivity=") || (stack.resumed == nil &&
                           (line.contains("mResumedActivity:") || line.contains("mResumedActivity="))) {
                    stack.resumed = ActivityRecord(line)
                } else if line.contains("mFocusedApp=") {
                    stack.focused = ActivityRecord(line)
                } else if line.contains("Task{"), let match = line.firstMatch(of: #/Task\{[^}]* #(\d+) .*type=(?:home|recents|assistant|dream)\b/#),
                          let task = Int(match.1) {
                    stack.systemTasks.insert(task)
                } else if let index = pending,
                          let match = line.firstMatch(of: #/^\s*(requestedOrientation|mRequestedOrientation|overrideOrientation)=([A-Z_0-9-]+)/#) {
                    // These fields belong to the preceding Hist entry, not necessarily the resumed one.
                    let direction = DesktopOrientation(android: String(match.2))
                    if match.1 != "overrideOrientation" || stack.history[index].requestedOrientation == nil {
                        stack.history[index].requestedOrientation = direction
                    }
                } else if let index = pending, line.contains("launchedFromPackage=") {
                    pending = nil
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    if let uidField = fields.first(where: { $0.hasPrefix("launchedFromUid=") }) {
                        guard let uid = Int(uidField.dropFirst("launchedFromUid=".count)), uid >= 0 else { continue }
                        stack.history[index].callerUser = uid / 100_000
                    }
                    if let source = fields.first(where: { $0.hasPrefix("launchedFromPackage=") }) {
                        stack.history[index].caller = String(source.dropFirst("launchedFromPackage=".count))
                    }
                }
            }
        }
        if let display { displays[display] = stack }
        return displays
    }

    var records: [ActivityRecord] {
        guard let top, !history.contains(where: { $0.identifies(top) }) else { return history }
        return [top] + history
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
        guard display > 0, let stack = DisplayActivities.parse(output)[display],
              let top = stack.resumed, top.user == app.space.user else { return .missing }
        if top.package == app.packageName { return .target }
        if top.isPermissionDialog, stack.history.contains(where: {
            $0.user == top.user && $0.task == top.task && $0.package == app.packageName
        }) { return .permissionController(top.package) }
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

    func prepareLauncher(_ app: AndroidApp, on device: ADBDevice, desktop: DesktopLaunchInfo? = nil) async throws -> AppLauncher {
        guard app.canLaunch, try await appCommand(device, ["get-serialno"]) == device.serial else {
            throw ADBError.commandFailed("无法确认应用投屏的目标设备或应用")
        }
        try await validateSpace(app.space, device: device)
        guard try await isInstalled(app, on: device, in: app.space.user, matchVersion: false) else {
            throw ADBError.commandFailed("应用实例不可用，请刷新应用列表")
        }
        if let launcher = desktop?.launcher(for: app, on: device) { return launcher }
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

    func startLauncher(_ launcher: AppLauncher, app: AndroidApp, device: ADBDevice, display: Int?, restart: Bool,
                       freeform: Bool = false) async throws {
        let user = String(app.space.user)
        try await verifyAppUser(device, expected: app.space.parent)
        try Task.checkCancellation()
        if restart { try await forceStop(app, on: device) }
        try Task.checkCancellation()
        // Quote the validated component to preserve '$' in nested activity names.
        if restart { try await verifyAppUser(device, expected: app.space.parent) }
        var screen = display.map { ["--display", String($0)] } ?? []
        if freeform, let display, display > 0 { screen += ["--windowingMode", "5"] }
        try await startActivity(device, args: ["--user", user] + screen
            + AppLauncher.intent(launcher.category) + ["-f", "0x10200000", "-n", "'\(launcher.component)'"])
    }

    private static let activityPattern = "^Display #|topResumedActivity=|mResumedActivity[:=]|Hist +#[0-9]+: ActivityRecord"
    static let activitySummary = "dumpsys activity activities | grep -E '\(activityPattern)'"
    static let muMuActivities = "dumpsys activity activities | grep -E '\(activityPattern)|launchedFromPackage=|Display: mDisplayId=|mFocusedApp=ActivityRecord|topDisplayFocusedRootTask=Task|Task\\{.*type=(home|recents|assistant|dream)'"

    func matchesInstance(_ summary: String, app: AndroidApp, display: Int, device: ADBDevice) async throws -> Bool {
        switch Self.displayMatch(summary, app: app, display: display) {
        case .target: return true
        case .permissionController(let package):
            // Only expose an Android-owned dialog with the target app underneath it in the same task.
            return try await isSystemPackage(package, user: app.space.user, device: device)
        case .missing: return false
        }
    }

    func isSystemPackage(_ package: String, user: Int, device: ADBDevice) async throws -> Bool {
        let systems = try await packages(on: device, user: user, system: true, filter: package)
        return systems.split(whereSeparator: \.isNewline).contains {
            $0.split(whereSeparator: \.isWhitespace).first == "package:\(package)"
        }
    }

    /// Always address the user's own display, including personal user zero.
    public func launchInstance(_ app: AndroidApp, on device: ADBDevice, display: Int, restart: Bool,
                               followMuMuIntents: Bool = false, freeform: Bool = false,
                               desktop: DesktopLaunchInfo? = nil) async throws {
        guard display > 0 else { throw ADBError.commandFailed("无法确认应用投屏的目标虚拟屏") }
        let launcher = try await prepareLauncher(app, on: device, desktop: desktop)
        try await startLauncher(launcher, app: app, device: device, display: display, restart: restart, freeform: freeform)
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            try Task.checkCancellation()
            let summary = try await appCommand(device, ["shell", followMuMuIntents ? Self.muMuActivities : Self.activitySummary], timeout: 6)
            // scrcpy allocated this display for us, so an immediate redirect
            // need not leave the original activity in its history.
            let matches = followMuMuIntents
                ? DisplayActivities.parse(summary)[display]?.records.contains {
                    $0.user == app.space.user || $0.user == app.space.parent
                } == true
                : try await matchesInstance(summary, app: app, display: display, device: device)
            if matches {
                try await verifyAppUser(device, expected: app.space.parent)
                return
            }
            try await Task.sleep(for: .milliseconds(350))
        } while ContinuousClock.now < deadline
        throw ADBError.commandFailed("未在指定虚拟屏确认「\(app.title)」的用户和包名")
    }
}

/// Android ActivityInfo constants and their dumpsys equivalents. Unspecified,
/// sensor and locked modes give no reliable information about the preferred axis.
public enum DesktopOrientation: String, Sendable {
    case portrait, landscape

    init?(android value: String) {
        switch value {
        case "1", "7", "9", "12", "SCREEN_ORIENTATION_PORTRAIT", "SCREEN_ORIENTATION_SENSOR_PORTRAIT",
             "SCREEN_ORIENTATION_REVERSE_PORTRAIT", "SCREEN_ORIENTATION_USER_PORTRAIT": self = .portrait
        case "0", "6", "8", "11", "SCREEN_ORIENTATION_LANDSCAPE", "SCREEN_ORIENTATION_SENSOR_LANDSCAPE",
             "SCREEN_ORIENTATION_REVERSE_LANDSCAPE", "SCREEN_ORIENTATION_USER_LANDSCAPE": self = .landscape
        default: return nil
        }
    }
}

/// Only describe this session's own display. Never offer a task from the
/// physical screen or a different profile as an existing desktop window.
public struct DesktopActivities: Equatable, Sendable {
    public let foreground: String?
    public let packages: Set<String>

    public let freeform: Bool?
    public let requestedOrientation: DesktopOrientation?

    init(summary: String, display: Int, user: Int) throws {
        guard let local = try Self.snapshot(summary, displays: [display], user: user)[display] else {
            throw ADBError.commandFailed("无法确认远程桌面的显示编号")
        }
        self = local
    }

    private init(local: DisplayActivities, user: Int, modes: [Int: Bool]) throws {
        if let top = local.top, top.user != user { throw ADBError.appUserChanged }
        foreground = local.top?.package
        requestedOrientation = local.top.flatMap { top in
            guard !top.isPermissionDialog else { return nil }
            return local.history.first { $0.identifies(top) }?.requestedOrientation
        }
        packages = Set(local.records.filter { $0.user == user && !$0.isPermissionDialog }.map(\.package))
        freeform = local.top.flatMap { modes[$0.task] }
    }

    /// A single activity dump serves all surfaces, even when the Mac hosts several streams.
    static func snapshot(_ summary: String, displays: Set<Int>, user: Int) throws -> [Int: Self] {
        let lines = summary.split(whereSeparator: \.isNewline)
        guard user >= 0, let first = lines.first, let current = Int(first) else {
            throw ADBError.commandFailed("无法确认远程桌面的 Android 用户")
        }
        guard current == user else { throw ADBError.appUserChanged }
        let parsed = DisplayActivities.parse(summary)
        var modes = [Int: Bool]()
        for line in lines where line.contains("Task{") {
            if let match = line.firstMatch(of: #/Task\{[^}]* #(\d+) [^}]*mode=(fullscreen|freeform)\b/#),
               let task = Int(match.1) {
                modes[task] = match.2 == "freeform"
            }
        }
        var states = [Int: Self]()
        for display in displays where display > 0 {
            if let local = parsed[display] { states[display] = try Self(local: local, user: user, modes: modes) }
        }
        return states
    }
}

/// A one-launch hint from PackageManager. Only reuse the component for the
/// queried device, user and package. Missing or unfamiliar fields fall back
/// to the regular --components lookup without skipping installation checks.
public struct DesktopLaunchInfo: Sendable {
    public let orientation: DesktopOrientation?
    private let target: AppLauncher?
    private let deviceID: ADBDevice.ID
    private let user: Int

    init(output: String, app: AndroidApp, device: ADBDevice) {
        deviceID = device.id
        user = app.space.user
        orientation = output.firstMatch(of: #/\bscreenOrientation=([A-Z_0-9-]+)/#)
            .flatMap { DesktopOrientation(android: String($0.1)) }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let category = lines.first, AppLauncher.categories.contains(category),
              lines.count >= 3, lines[1].hasPrefix("name="), lines[2] == "packageName=" + app.packageName else {
            target = nil
            return
        }
        let component = app.packageName + "/" + lines[1].dropFirst("name=".count)
        target = AppLauncher(component[...], category: category)
    }

    func launcher(for app: AndroidApp, on device: ADBDevice) -> AppLauncher? {
        guard device.id == deviceID, app.space == .personal(user), target?.package == app.packageName else { return nil }
        return target
    }
}

extension ADBManager {
    public func desktopLaunchOrientation(_ app: AndroidApp, on device: ADBDevice) async -> DesktopOrientation? {
        await desktopLaunchInfo(app, on: device)?.orientation
    }

    public func desktopLaunchInfo(_ app: AndroidApp, on device: ADBDevice) async -> DesktopLaunchInfo? {
        let user = app.space.user
        guard app.space == .personal(user), app.canLaunch else { return nil }
        let categories = AppLauncher.categories.joined(separator: " ")
        let command = """
        for c in \(categories); do
          info=$(cmd package query-activities --user \(user) -a android.intent.action.MAIN -c android.intent.category.$c -p \(app.packageName) | grep -E -m 3 '^[[:space:]]*(name=|packageName=|screenOrientation=)')
          if [ -n "$info" ]; then echo "$c"; echo "$info"; break; fi
        done
        """
        guard let output = try? await appCommand(device, ["shell", command], timeout: 3) else { return nil }
        return DesktopLaunchInfo(output: output, app: app, device: device)
    }

    public func desktopActivities(on device: ADBDevice, displays: Set<Int>, user: Int) async throws -> [Int: DesktopActivities] {
        let filter = Self.activityPattern + #"|Task\{.*mode=|^[[:space:]]*(requestedOrientation|mRequestedOrientation|overrideOrientation)="#
        let command = "am get-current-user; dumpsys activity activities | grep -E '\(filter)'"
        let summary = try await appCommand(device, ["shell", command], timeout: 5)
        return try DesktopActivities.snapshot(summary, displays: displays, user: user)
    }

    public func desktopActivities(on device: ADBDevice, display: Int, user: Int) async throws -> DesktopActivities {
        guard let state = try await desktopActivities(on: device, displays: [display], user: user)[display] else {
            throw ADBError.commandFailed("无法确认远程桌面的显示编号")
        }
        return state
    }
}
