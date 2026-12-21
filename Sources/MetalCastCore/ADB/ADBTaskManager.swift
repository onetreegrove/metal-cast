import Foundation

public struct AndroidTask: Identifiable, Hashable, Sendable {
    public let taskId: Int
    public let userId: Int
    public let packageName: String
    public let component: String?
    public let isRunning: Bool
    public let isForeground: Bool
    public let isHome: Bool
    public let lastActiveTime: Int64
    public let inactiveSeconds: Int?

    /// Matches `AndroidApp.id` for user 0 and secondary users.
    public var id: String { userId == 0 ? packageName : "u\(userId):\(packageName)" }

    public var isProtectedSystem: Bool {
        isHome || packageName == "com.android.systemui"
    }

    public init(
        taskId: Int,
        userId: Int,
        packageName: String,
        component: String? = nil,
        isRunning: Bool,
        isForeground: Bool,
        isHome: Bool = false,
        lastActiveTime: Int64 = 0,
        inactiveSeconds: Int? = nil
    ) {
        self.taskId = taskId
        self.userId = userId
        self.packageName = packageName
        self.component = component
        self.isRunning = isRunning || isForeground
        self.isForeground = isForeground
        self.isHome = isHome
        self.lastActiveTime = lastActiveTime
        self.inactiveSeconds = inactiveSeconds
    }

    public static func isValidPackage(_ value: String) -> Bool {
        value.utf8.count <= Int(UInt8.max) &&
            value.range(of: #"\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\z"#,
                        options: .regularExpression) != nil
    }
}

public enum AndroidTaskParser {
    private static let topMarker = "__MC_TOP__"
    private static let recentsMarker = "__MC_RECENTS__"

    private struct TopApp: Hashable {
        let userId: Int
        let packageName: String
        let component: String?
    }

    /// Parses the output of `listRecentTasks` compound shell command.
    /// Ordering preserves recents order (foreground first, then most recently active).
    public static func parse(_ output: String) -> [AndroidTask] {
        var topSection = ""
        var recentsSection = output
        if let recentsRange = output.range(of: recentsMarker) {
            topSection = String(output[..<recentsRange.lowerBound])
                .replacingOccurrences(of: topMarker, with: "")
            recentsSection = String(output[recentsRange.upperBound...])
        }

        let top = parseTopResumed(topSection)
        var parsed = parseRecentBlocks(recentsSection, top: top)
        if parsed.isEmpty {
            parsed = parseVisibleTaskBlocks(recentsSection, top: top)
        }

        // Deduplicate by task id key (`u<user>:<pkg>` or `<pkg>` for user 0),
        // preferring foreground / running / newer entries.
        var byKey: [String: Int] = [:]
        var result: [AndroidTask] = []
        for task in parsed {
            if let index = byKey[task.id] {
                let existing = result[index]
                let better = (task.isForeground && !existing.isForeground) ||
                    (task.isRunning && !existing.isRunning && !existing.isForeground) ||
                    (task.isForeground == existing.isForeground && task.isRunning == existing.isRunning && task.lastActiveTime > existing.lastActiveTime)
                if better { result[index] = task }
            } else {
                byKey[task.id] = result.count
                result.append(task)
            }
        }

        // Ensure foreground running non-home app is surfaced even if omitted from recents.
        if let top, AndroidTask.isValidPackage(top.packageName), !result.contains(where: {
            $0.userId == top.userId && $0.packageName == top.packageName
        }) {
            let synthetic = AndroidTask(
                taskId: 0,
                userId: top.userId,
                packageName: top.packageName,
                component: top.component,
                isRunning: true,
                isForeground: true,
                isHome: false
            )
            result.insert(synthetic, at: 0)
        }

        // Put foreground first, then running tasks, preserving recents order within each group.
        return result.enumerated().sorted { lhs, rhs in
            if lhs.element.isForeground != rhs.element.isForeground { return lhs.element.isForeground }
            if lhs.element.isRunning != rhs.element.isRunning { return lhs.element.isRunning }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func parseTopResumed(_ section: String) -> TopApp? {
        for raw in section.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let match = line.firstMatch(of: #/ActivityRecord\{[^\s}]+ u(\d+) ([A-Za-z][A-Za-z0-9_.]*)\/([^\s}]+)/#),
                  let userId = Int(match.1) else { continue }
            let pkg = String(match.2)
            guard AndroidTask.isValidPackage(pkg) else { continue }
            let activity = String(match.3)
            let comp = "\(pkg)/\(activity)"
            return TopApp(userId: userId, packageName: pkg, component: AppLauncher.isValidComponent(comp) ? comp : nil)
        }
        return nil
    }

    private static func parseRecentBlocks(_ section: String, top: TopApp?) -> [AndroidTask] {
        var tasks: [AndroidTask] = []
        var lines: [String] = []

        func flush() {
            guard !lines.isEmpty else { return }
            defer { lines.removeAll(keepingCapacity: true) }
            if let task = buildTask(from: lines, top: top) {
                tasks.append(task)
            }
        }

        for raw in section.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Visible recent tasks") {
                flush()
                break
            }
            if trimmed.hasPrefix("* Recent #") {
                flush()
                lines.append(trimmed)
            } else if !lines.isEmpty {
                lines.append(trimmed)
            }
        }
        flush()
        return tasks
    }

    private static func parseVisibleTaskBlocks(_ section: String, top: TopApp?) -> [AndroidTask] {
        var tasks: [AndroidTask] = []
        var lines: [String] = []

        func flush() {
            guard !lines.isEmpty else { return }
            defer { lines.removeAll(keepingCapacity: true) }
            if let task = buildTask(from: lines, top: top) {
                tasks.append(task)
            }
        }

        for raw in section.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("* RecentTaskInfo #") {
                flush()
                lines.append(trimmed)
            } else if !lines.isEmpty {
                lines.append(trimmed)
            }
        }
        flush()
        return tasks
    }

    private static func buildTask(from block: [String], top: TopApp?) -> AndroidTask? {
        guard let header = block.first else { return nil }
        let joined = block.joined(separator: "\n")

        let taskId: Int = {
            if let m = joined.firstMatch(of: #/\btaskId=(\d+)/#), let id = Int(m.1) { return id }
            if let m = joined.firstMatch(of: #/\bid=(\d+)\s+userId=/#), let id = Int(m.1) { return id }
            if let m = header.firstMatch(of: #/#(\d+)\s+type=/#), let id = Int(m.1) { return id }
            return 0
        }()

        let userId: Int = {
            if let m = joined.firstMatch(of: #/\buserId=(\d+)/#), let id = Int(m.1) { return id }
            return 0
        }()

        let component: String? = {
            let patterns: [Regex<(Substring, Substring)>] = [
                #/mActivityComponent=([^\s}]+)/#,
                #/topActivity=\{([^\s}]+)\}/#,
                #/realActivity=\{([^\s}]+)\}/#,
                #/baseActivity=\{([^\s}]+)\}/#,
                #/\bcmp=([^\s}]+)/#
            ]
            for pattern in patterns {
                if let m = joined.firstMatch(of: pattern) {
                    let value = String(m.1)
                    if AppLauncher.isValidComponent(value) { return value }
                }
            }
            return nil
        }()

        let packageName: String? = {
            if let component, let slash = component.firstIndex(of: "/") {
                let pkg = String(component[..<slash])
                if AndroidTask.isValidPackage(pkg) { return pkg }
            }
            if let m = joined.firstMatch(of: #/\bA=\d+:([A-Za-z][A-Za-z0-9_.]*)/#) {
                let pkg = String(m.1)
                if AndroidTask.isValidPackage(pkg) { return pkg }
            }
            return nil
        }()
        guard let packageName else { return nil }

        let isHome = header.contains("type=home") ||
            joined.contains("activityType=home") ||
            joined.contains("activityType=2") ||
            joined.contains("android.intent.category.HOME")

        let isForeground = top.map { $0.userId == userId && $0.packageName == packageName } ?? false
        let isRunning = isForeground || joined.contains("mRootProcess=ProcessRecord{")

        let lastActiveTime: Int64 = {
            if let m = joined.firstMatch(of: #/\blastActiveTime=(\d+)/#), let t = Int64(m.1) { return t }
            return 0
        }()

        let inactiveSeconds: Int? = {
            if let m = joined.firstMatch(of: #/inactive for (\d+)s/#), let secs = Int(m.1) { return secs }
            return nil
        }()

        return AndroidTask(
            taskId: taskId,
            userId: userId,
            packageName: packageName,
            component: component,
            isRunning: isRunning,
            isForeground: isForeground,
            isHome: isHome,
            lastActiveTime: lastActiveTime,
            inactiveSeconds: inactiveSeconds
        )
    }
}

extension ADBManager {
    public func listRecentTasks(on device: ADBDevice) async throws -> [AndroidTask] {
        let cmd = "echo __MC_TOP__; dumpsys activity activities | grep -E 'topResumedActivity=|mResumedActivity:|ResumedActivity:' | head -n 6; echo __MC_RECENTS__; dumpsys activity recents"
        let output = try await appCommand(device, ["shell", cmd], timeout: 6)
        return AndroidTaskParser.parse(output)
    }

    public func switchOrLaunchApp(
        package: String,
        user: Int,
        fallbackComponent: String? = nil,
        on device: ADBDevice
    ) async throws {
        guard user >= 0, AndroidTask.isValidPackage(package) else {
            throw ADBError.commandFailed("无效的应用包名或用户编号")
        }
        let found = try? await launchers(user: user, on: device, package: package)
        if let launcher = found?[package] {
            try await startActivity(
                device,
                args: ["--user", String(user), "-f", "0x10200000"] + AppLauncher.intent(launcher.category) + ["-n", launcher.component]
            )
            return
        }
        if let fallbackComponent, AppLauncher.isValidComponent(fallbackComponent) {
            try await startActivity(
                device,
                args: ["--user", String(user), "-f", "0x10200000", "-n", fallbackComponent]
            )
            return
        }
        throw ADBError.commandFailed("未找到此应用的启动入口")
    }

    public func stopApp(package: String, user: Int, soft: Bool = false, on device: ADBDevice) async throws {
        guard user >= 0, AndroidTask.isValidPackage(package) else {
            throw ADBError.commandFailed("无效的应用包名或用户编号")
        }
        guard package != "com.android.systemui" else {
            throw ADBError.commandFailed("已拦截对系统界面的停止操作")
        }
        let subcommand = soft ? "stop-app" : "force-stop"
        do {
            _ = try await appCommand(device, ["shell", "am", subcommand, "--user", String(user), package], timeout: 8)
        } catch {
            if soft {
                throw ADBError.commandFailed("当前设备可能不支持温和停止，请使用强制关闭。\(error.localizedDescription)")
            }
            throw error
        }
    }

    public func restartApp(
        package: String,
        user: Int,
        fallbackComponent: String? = nil,
        on device: ADBDevice
    ) async throws {
        try await stopApp(package: package, user: user, soft: false, on: device)
        try await Task.sleep(for: .milliseconds(180))
        try await switchOrLaunchApp(package: package, user: user, fallbackComponent: fallbackComponent, on: device)
    }

    public func openAppDetails(package: String, user: Int, on device: ADBDevice) async throws {
        guard user >= 0, AndroidTask.isValidPackage(package) else {
            throw ADBError.commandFailed("无效的应用包名或用户编号")
        }
        try await startActivity(
            device,
            args: [
                "--user", String(user),
                "-a", "android.settings.APPLICATION_DETAILS_SETTINGS",
                "-d", "package:\(package)"
            ]
        )
    }
}
