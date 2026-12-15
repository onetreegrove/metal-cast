import Foundation

public enum AppPackageChange: Sendable {
    case install(URL)
    case uninstall(AndroidApp)
}

public struct AndroidAppCatalog: Sendable {
    public let user: Int
    public let apps: [AndroidApp]
    public let launchWarning: String?

    /// Package Manager supplies the inventory and the uninstall boundary. scrcpy supplies labels
    /// and launchability only. A package without a launcher must still be manageable.
    static func merge(user: Int, thirdParty: String, system: String, launchers: [AndroidApp],
                      warning: String? = nil) -> Self {
        let labels = Dictionary(launchers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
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
                                         canLaunch: launcher != nil, versionCode: version)
            }
        }
        let sorted = entries.values.sorted {
            if $0.canLaunch != $1.canLaunch { return $0.canLaunch }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return Self(user: user, apps: sorted, launchWarning: warning)
    }
}

extension ADBManager {
    private func appCommand(_ device: ADBDevice, _ args: [String], timeout: TimeInterval = 15,
                            expectSuccess: Bool = false) async throws -> String {
        guard let id = device.transportId, !id.isEmpty else {
            throw ADBError.commandFailed("缺少设备连接编号，请重新连接设备")
        }
        let result = try await runCommand(args: ["-t", id] + args, timeout: timeout,
                                          timeoutMessage: "应用操作超时，请在手机上确认结果后刷新")
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitCode == 0, !expectSuccess || output.split(whereSeparator: \.isNewline).contains("Success") else {
            let reason = [result.stderr, output].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            throw ADBError.commandFailed(reason.isEmpty ? "设备未确认操作成功，请刷新列表" : String(reason.prefix(500)))
        }
        return output
    }

    private func currentAppUser(_ device: ADBDevice) async throws -> Int {
        let output = try await appCommand(device, ["shell", "am", "get-current-user"])
        guard let user = Int(output), user >= 0 else { throw ADBError.commandFailed("无法确认当前 Android 用户") }
        return user
    }

    private func packages(on device: ADBDevice, user: Int, system: Bool, filter: String? = nil) async throws -> String {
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
        var launchers: [AndroidApp] = []
        var warning: String?
        if let serverPath {
            do {
                launchers = try await listMirrorApps(on: device, serverPath: serverPath)
            } catch {
                try Task.checkCancellation()
                warning = error.localizedDescription
            }
        } else {
            warning = "未找到 scrcpy-server，暂时只能管理应用"
        }
        let inventory = try await (thirdParty, system)
        guard try await currentAppUser(device) == user else {
            throw ADBError.commandFailed("Android 用户已切换，请刷新列表")
        }
        return AndroidAppCatalog.merge(user: user, thirdParty: inventory.0, system: inventory.1,
                                       launchers: launchers, warning: warning)
    }

    public func changePackage(_ change: AppPackageChange, on device: ADBDevice, user: Int) async throws {
        // Never retarget a destructive action to a new transport or Android profile.
        guard try await appCommand(device, ["get-serialno"]) == device.serial,
              try await currentAppUser(device) == user else {
            throw ADBError.commandFailed("目标设备或 Android 用户已变化，请重新打开应用管理")
        }
        let args: [String]
        switch change {
        case .install(let url):
            guard url.isFileURL, url.pathExtension.lowercased() == "apk",
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ADBError.commandFailed("请选择本地 APK 文件")
            }
            args = ["install", "-r", "--user", String(user), url.path]
        case .uninstall(let app):
            guard !app.isSystem else { throw ADBError.commandFailed("不能卸载系统应用") }
            // pm's filter is a substring. Require an exact, still third-party package match.
            let rows = try await packages(on: device, user: user, system: false, filter: app.id)
            let fresh = AndroidAppCatalog.merge(user: user, thirdParty: rows, system: "", launchers: [])
            guard fresh.apps.contains(where: { $0.id == app.id && $0.versionCode == app.versionCode }) else {
                throw ADBError.commandFailed("应用已变更或不可卸载，请刷新列表")
            }
            args = ["shell", "pm", "uninstall", "--user", String(user), app.id]
        }
        _ = try await appCommand(device, args, timeout: 180, expectSuccess: true)
    }
}
