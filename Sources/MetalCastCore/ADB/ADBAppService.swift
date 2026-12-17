import Foundation

public enum AppPackageChange: Sendable {
    case install(URL)
    case uninstall(AndroidApp)
    case setUpProfile(URL)
    case openMuMuCloner
    case updateHelper(URL, target: AppSpace, version: Int)
    case createCopy(AndroidApp, target: AppSpace)
}

public struct AndroidAppCatalog: Sendable {
    public let user: Int
    public let apps: [AndroidApp]
    public let launchWarning: String?
    public let profile: MetalCastProfile
    public let helperVersion: Int?
    public let copiesIncomplete: Bool
    /// Keyed by user and package, including installed copies with no launcher.
    public let muMuInstallations: [String: MuMuInstallation]
    public let profileSerials: [Int: UInt64]

    init(user: Int, apps: [AndroidApp], launchWarning: String?, profile: MetalCastProfile, helperVersion: Int? = nil,
         copiesIncomplete: Bool = false, muMuInstallations: [String: MuMuInstallation] = [:],
         profileSerials: [Int: UInt64] = [:]) {
        self.profileSerials = profileSerials
        self.copiesIncomplete = copiesIncomplete
        self.muMuInstallations = muMuInstallations
        self.user = user
        self.apps = apps
        self.launchWarning = launchWarning
        self.profile = profile
        self.helperVersion = helperVersion
    }

    public var muMuCloner: AndroidApp? {
        guard profile == .muMu else { return nil }
        return apps.first { $0.packageName == MuMu.cloner && $0.space == .personal(0) && $0.isSystem && $0.canLaunch }
    }

    public func isUnavailable(_ app: AndroidApp) -> Bool {
        if case .muMu = app.space { return copiesIncomplete }
        if case .unavailable(let space, _) = profile { return app.space == space }
        return false
    }

    public func requiresMuMuManager(_ app: AndroidApp) -> Bool {
        guard profile == .muMu, app.space == .personal(0), app.canRemove else { return false }
        return copiesIncomplete || muMuInstallations.keys.contains { $0.hasSuffix(":" + app.packageName) }
    }

    public func markingCopiesIncomplete() -> Self {
        Self(user: user, apps: apps, launchWarning: "分身列表读取不完整，已保留上次结果，请稍后刷新。",
             profile: profile, copiesIncomplete: true, muMuInstallations: muMuInstallations, profileSerials: profileSerials)
    }

    public func showingPausedCopies(from previous: Self?) -> Self {
        if copiesIncomplete, let previous, previous.user == user, previous.profile == .muMu {
            return previous.markingCopiesIncomplete()
        }
        guard case .unavailable(let space, _) = profile, let previous, previous.user == user else { return self }
        let paused = previous.apps.filter { $0.space == space }
        return Self(user: user, apps: apps + paused, launchWarning: launchWarning, profile: profile,
                    copiesIncomplete: copiesIncomplete, profileSerials: profileSerials)
    }

    public func copyExists(for app: AndroidApp) -> Bool {
        apps.contains { $0.packageName == app.packageName && $0.space.badge != nil }
    }

    /// Keep non-launchable packages visible for management. scrcpy provides
    /// labels only. Launchability is resolved per Android user.
    static func merge(user: Int, thirdParty: String, system: String, launchers: [AndroidApp],
                      warning: String? = nil, space: AppSpace? = nil, launchable: Set<String>? = nil) -> Self {
        let labels = Dictionary(launchers.map { ($0.packageName, $0) }, uniquingKeysWith: { a, _ in a })
        var entries: [String: AndroidApp] = [:]
        for (text, isSystem) in [(thirdParty, false), (system, true)] {
            for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("package:") {
                let parts = line.dropFirst("package:".count).split(whereSeparator: \.isWhitespace)
                guard let first = parts.first else { continue }
                let id = String(first)
                let launcher = labels[id]
                let version = parts.first { $0.hasPrefix("versionCode:") }.map { String($0.dropFirst(12)) }
                entries[id] = AndroidApp(packageName: id, name: launcher?.name ?? id,
                                         isSystem: isSystem || launcher?.isSystem == true,
                                         canLaunch: launchable?.contains(id) ?? (launcher != nil),
                                         versionCode: version, space: space ?? .personal(user))
            }
        }
        let sorted = entries.values.sorted {
            if $0.canLaunch != $1.canLaunch { return $0.canLaunch }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return Self(user: user, apps: sorted, launchWarning: warning, profile: .needsSetup)
    }
}

extension ADBManager {
    func appCommand(_ device: ADBDevice, _ args: [String], timeout: TimeInterval = 15,
                    expectSuccess: Bool = false, allowMissingPackage: Bool = false) async throws -> String {
        guard let id = device.transportId, !id.isEmpty else {
            throw ADBError.commandFailed("缺少设备连接编号，请重新连接设备")
        }
        let result = try await runCommand(args: ["-t", id] + args, timeout: timeout,
                                          timeoutMessage: "应用操作超时，请在手机上确认结果后刷新")
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = [result.stderr, output].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // Android's am start can report a failure on stderr with exit status 0.
        // Match diagnostic lines, never a substring of a component or a benign Warning.
        let errorLine = reason.split(whereSeparator: \.isNewline).first { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("Error:") || line.hasPrefix("Error type ") || line.hasPrefix("Exception occurred")
                || line.hasPrefix("Security exception:") || line.hasPrefix("java.lang.") && line.contains("Exception")
                || line.hasPrefix("Failure [")
        }
        if let errorLine {
            let detail = errorLine.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE")
                ? "APK 签名不匹配，请使用同一签名的安装包。请保留工作资料。" : String(errorLine.prefix(500))
            throw ADBError.commandFailed(detail)
        }
        if allowMissingPackage && result.exitCode == 1 && reason.isEmpty { return "" }
        guard result.exitCode == 0, !expectSuccess || output.split(whereSeparator: \.isNewline).contains("Success") else {
            throw ADBError.commandFailed(reason.isEmpty ? "设备未确认操作成功，请刷新列表" : String(reason.prefix(500)))
        }
        return output
    }

    @discardableResult
    func startActivity(_ device: ADBDevice, args: [String]) async throws -> String? {
        try Task.checkCancellation()
        let output = try await appCommand(device, ["shell", "am", "start"] + args)
        guard output.contains("Starting:"), !output.contains("Status: timeout") else {
            throw ADBError.commandFailed("系统未确认应用启动，请在手机上检查")
        }
        let activity = output.split(whereSeparator: \.isNewline).first { $0.hasPrefix("Activity: ") }
        return activity.map { String($0.dropFirst("Activity: ".count)) }
    }

    private func openProfileHelper(_ device: ADBDevice, user: Int) async throws {
        let target = ["-W", "--user", String(user)]
        let component = ["-n", MetalCastProfile.helperPackage + "/.MainActivity"]
        var activity = try await startActivity(device, args: target + component)
        if activity?.hasPrefix("com.android.managedprovisioning/") == true {
            // Updating the APK can leave Android's old setup dialog at the top
            // of the task. Open the helper separately without dismissing it.
            try await verifyAppUser(device, expected: user)
            activity = try await startActivity(device, args: target + ["-f", "0x18000000"] + component)
        }
        if let activity, !activity.hasPrefix(MetalCastProfile.helperPackage + "/") {
            throw ADBError.commandFailed("辅助程序未能显示，请在手机上打开 MetalCast Helper")
        }
    }

    func verifyAppUser(_ device: ADBDevice, expected: Int) async throws {
        guard try await currentAppUser(device) == expected else { throw ADBError.appUserChanged }
    }

    func currentAppUser(_ device: ADBDevice) async throws -> Int {
        let output = try await appCommand(device, ["shell", "am", "get-current-user"])
        guard let user = Int(output), user >= 0 else { throw ADBError.commandFailed("无法确认当前 Android 用户") }
        return user
    }

    func packages(on device: ADBDevice, user: Int, system: Bool, filter: String? = nil) async throws -> String {
        var args = ["shell", "pm", "list", "packages", system ? "-s" : "-3", "--show-versioncode", "--user", String(user)]
        if let filter { args.append(filter) }
        let output = try await appCommand(device, args)
        guard output.isEmpty || output.contains("package:") else {
            throw ADBError.commandFailed("无法获取 Android 应用列表，请检查设备授权")
        }
        return output
    }

    public func appCatalog(on device: ADBDevice, serverPath: String?) async throws -> AndroidAppCatalog {
        let user = try await currentAppUser(device)
        async let thirdParty = packages(on: device, user: user, system: false)
        async let system = packages(on: device, user: user, system: true)
        var labels: [AndroidApp] = []
        var launchable = Set<String>()
        var warning: String?
        if let serverPath {
            do {
                labels = try await listMirrorApps(on: device, serverPath: serverPath)
                launchable = Set(try await launchers(user: user, on: device).keys)
            } catch {
                try Task.checkCancellation()
                warning = error.localizedDescription
            }
        } else {
            warning = "未找到 scrcpy-server，暂时只能管理应用"
        }
        let inventory = try await (thirdParty, system)
        let main = AndroidAppCatalog.merge(user: user, thirdParty: inventory.0, system: inventory.1,
                                           launchers: labels, warning: warning, launchable: launchable)
        let result = try await addingCopies(to: main, device: device)
        try await verifyAppUser(device, expected: user)
        return result
    }

    public func validateRemoval(_ app: AndroidApp, on device: ADBDevice, user: Int) async throws {
        guard app.canRemove, app.space.parent == user,
              try await appCommand(device, ["get-serialno"]) == device.serial else {
            throw ADBError.commandFailed("目标设备、应用或用户不可移除")
        }
        try await validateSpace(app.space, device: device)
        if user == 0 && app.space == .personal(0) {
            try await validateMuMuOriginalRemoval(app, on: device)
        }
        guard try await isInstalled(app, on: device, in: app.space.user, matchVersion: true) else {
            throw ADBError.commandFailed("应用已变更或不可卸载，请刷新列表")
        }
    }

    public func changePackage(_ change: AppPackageChange, on device: ADBDevice, user: Int) async throws {
        // Never retarget a destructive action to a new transport or Android profile.
        if case .uninstall(let app) = change {
            try await validateRemoval(app, on: device, user: user)
        } else {
            guard try await appCommand(device, ["get-serialno"]) == device.serial else {
                throw ADBError.commandFailed("目标设备已变化，请重新打开应用管理")
            }
            try await verifyAppUser(device, expected: user)
        }
        let args: [String]
        switch change {
        case .openMuMuCloner:
            guard user == 0, try await hasMuMuCloner(device) else {
                throw ADBError.commandFailed("无法确认 MuMu 的系统分身工具，请刷新应用列表")
            }
            try await verifyAppUser(device, expected: user)
            try await startActivity(device, args: ["--user", "0", "--display", "0"]
                + AppLauncher.intent("LAUNCHER") + ["-n", MuMu.cloner + "/.multi.MainActivity"])
            return
        case .setUpProfile(let url), .install(let url), .updateHelper(let url, _, _):
            guard url.isFileURL, url.pathExtension.lowercased() == "apk",
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ADBError.commandFailed("请选择本地 APK 文件")
            }
            if case .setUpProfile = change {
                let state = try await profileInventory(device, parent: user)
                guard state.work == .needsSetup else { throw ADBError.commandFailed("工作资料状态已变化，请刷新") }
            }
            var installUser = user
            if case .updateHelper(_, let space, let version) = change {
                guard case .work = space, space.parent == user else { throw ADBError.commandFailed("工作资料已变化") }
                try await validateSpace(space, device: device)
                let installed = try await helperVersion(on: device, user: space.user)
                guard let installed, version > installed else {
                    throw ADBError.commandFailed("无法确认需要更新辅助程序，请刷新应用列表")
                }
                installUser = space.user
            }
            args = ["install", "-r", "--user", String(installUser), url.path]
        case .createCopy(let app, let target):
            try await createCopy(app, target: target, parent: user, on: device)
            return
        case .uninstall(let app):
            args = ["shell", "pm", "uninstall", "--user", String(app.space.user), app.packageName]
        }
        try await verifyAppUser(device, expected: user)
        try Task.checkCancellation()
        _ = try await appCommand(device, args, timeout: 180, expectSuccess: true)
        if case .setUpProfile = change {
            try await verifyAppUser(device, expected: user)
            try await openProfileHelper(device, user: user)
        } else if case .updateHelper(_, let space, let version) = change {
            try await validateSpace(space, device: device)
            guard try await helperVersion(on: device, user: space.user) == version else {
                throw ADBError.commandFailed("未能确认辅助程序更新，请刷新查看版本")
            }
        }
    }
}
