import Foundation

public enum MetalCastProfile: Equatable, Sendable {
    public static let helperPackage = "com.justonetree.metalcast.helper"
    case needsSetup
    case muMu
    case ready(AppSpace)
    case unavailable(AppSpace, String)
    case blocked(String)
}

/// Discovery is intentionally limited to the foreground user's own profiles.
/// Other administrators' work profiles and unrelated secondary users stay private.
struct ProfileInventory {
    var work: MetalCastProfile = .needsSetup
    var native: [AppSpace] = []

    static func parse(users: String, owners: String, parent: Int) throws -> Self {
        var inventory = Self()
        var foundParent = false
        var foundWork = false
        var uncertain = false
        var seen = Set<Int>()
        let expectedCount = users.split(whereSeparator: \.isNewline).first.flatMap { line in
            line.contains("user") ? Int(line.prefix(while: \.isNumber)) : nil
        }
        for line in users.components(separatedBy: .newlines) {
            guard let idRange = line.range(of: #"^\s*\d+: id=\d+, name="#, options: .regularExpression),
                  let id = Int(line[idRange].dropLast(", name=".count).split(separator: "=").last ?? ""),
                  let typeRange = line.range(of: ", type=", options: .backwards) else {
                if line.contains("MANAGED") || line.contains("id=") { uncertain = true }
                continue
            }
            if !seen.insert(id).inserted { throw ADBError.commandFailed("Android 用户编号重复") }
            let details = line[typeRange.upperBound...]
            let type = details.prefix { $0 != "," }
            if id == parent && type.contains("full.") { foundParent = true }
            let managed = type == "profile.MANAGED" || type == "android.os.usertype.profile.MANAGED"
            guard id > 0, id != parent, details.contains("(parentId=\(parent))") else {
                if managed && details.range(of: #"\(parentId=\d+\)"#, options: .regularExpression) == nil {
                    uncertain = true
                }
                continue
            }
            let online = details.contains("(running)") && !details.contains("QUIET_MODE")
                && !details.contains("DISABLED") && !details.contains("(partial)")
            switch type {
            case "profile.CLONE", "android.os.usertype.profile.CLONE":
                if online { inventory.native.append(.native(user: id, parent: parent)) }
            case "profile.MANAGED", "android.os.usertype.profile.MANAGED":
                let admins = owners.components(separatedBy: .newlines).filter { $0.hasPrefix("User \(id):") }
                let owned = !admins.isEmpty && admins.allSatisfy { row in
                    let fields = row.split(whereSeparator: \.isWhitespace)
                    guard fields.count >= 3 else { return false }
                    let flags = fields[2].split(separator: ",").map(String.init)
                    let base = MetalCastProfile.helperPackage
                    return (flags.first == "admin=\(base)/.ProfileAdmin" || flags.first == "admin=\(base)/\(base).ProfileAdmin")
                        && (flags.contains("ManagedProfileOwner(parentUserId=\(parent))")
                            || (flags.contains("ProfileOwner") && !flags.contains { $0.hasPrefix("ManagedProfileOwner") }))
                }
                if foundWork || !owned {
                    inventory.work = .blocked("已有其他管理程序的工作资料，MetalCast 不会访问或替换它。")
                } else if !online {
                    inventory.work = .unavailable(.work(user: id, parent: parent), "工作资料已暂停或锁定，请在手机上启用并解锁后刷新。")
                } else {
                    inventory.work = .ready(.work(user: id, parent: parent))
                }
                foundWork = true
            default:
                if details.contains("MANAGED_PROFILE") { uncertain = true }
            }
        }
        guard foundParent else { throw ADBError.commandFailed("无法确认手机上的个人空间") }
        if uncertain || (expectedCount != nil && expectedCount != seen.count) {
            inventory.work = .blocked("无法确认工作资料的归属，已停用分身管理。请检查手机的用户空间。")
        }
        return inventory
    }
}

extension ADBManager {
    public func profileReady(on device: ADBDevice, parent: Int) async throws -> Bool {
        guard try await currentAppUser(device) == parent,
              case .ready(let space) = try await profileInventory(device, parent: parent).work else { return false }
        try await requireUnlocked(space, on: device)
        return true
    }

    func profileInventory(_ device: ADBDevice, parent: Int) async throws -> ProfileInventory {
        let users = try await appCommand(device, ["shell", "cmd", "user", "list", "-v"])
        if parent == 0, try await hasMuMuCloner(device) {
            return ProfileInventory(work: .muMu, native: try await muMuSpaces(device, users: users))
        }
        let owners = try await appCommand(device, ["shell", "dpm", "list-owners"])
        var inventory = try ProfileInventory.parse(users: users, owners: owners, parent: parent)
        if inventory.work == .needsSetup {
            let features = try await appCommand(device, ["shell", "pm", "list", "features"])
            let available = Set(features.split(whereSeparator: \.isNewline))
            guard available.contains("feature:android.software.managed_users"),
                  available.contains("feature:android.software.device_admin") else {
                inventory.work = .blocked("此设备未声明工作资料或设备管理功能，无法创建分身。")
                return inventory
            }
            // A device that cannot identify the owner after provisioning would leave
            // the user with a work profile MetalCast cannot manage.
            if (owners != "no owners" && !owners.contains("admin=")) || owners.contains("ManagedProfileOwner(parentUserId=\(parent))") {
                inventory.work = .blocked("系统无法核对工作资料管理员，已停用创建功能。")
            }
        }
        return inventory
    }

    func helperVersion(on device: ADBDevice, user: Int) async throws -> Int? {
        let packages = try await packages(on: device, user: user, system: false, filter: MetalCastProfile.helperPackage)
        let list = AndroidAppCatalog.merge(user: user, thirdParty: packages, system: "", launchers: [])
        return list.apps.first(where: \.isHelper)?.versionCode.flatMap(Int.init)
    }

    private func requireUnlocked(_ space: AppSpace, on device: ADBDevice) async throws {
        let state = try await appCommand(device, ["shell", "am", "get-started-user-state", String(space.user)])
        guard state == "RUNNING_UNLOCKED" else {
            throw ADBError.commandFailed("请在手机上启用并解锁分身所在的空间，然后刷新")
        }
    }

    func validateSpace(_ space: AppSpace, device: ADBDevice) async throws {
        try await verifyAppUser(device, expected: space.parent)
        guard space.badge != nil else { return }
        let inventory = try await profileInventory(device, parent: space.parent)
        guard inventory.work == .ready(space) || inventory.native.contains(space) else {
            throw ADBError.commandFailed("分身空间已变化或不可用，请刷新应用列表")
        }
        if case .muMu = space { return }
        try await requireUnlocked(space, on: device)
    }

    func addingCopies(to main: AndroidAppCatalog, device: ADBDevice) async throws -> AndroidAppCatalog {
        var apps = main.apps
        var warning = main.launchWarning
        var helperVersion: Int?
        var incomplete = false
        var installs = [String: MuMuInstallation]()
        var identities = [String: [Int: MuMuInstallation]]()
        var inventory: ProfileInventory
        do {
            inventory = try await profileInventory(device, parent: main.user)
        } catch {
            try Task.checkCancellation()
            incomplete = true
            inventory = ProfileInventory(work: .blocked("手机未提供可识别的用户空间信息，暂时无法管理分身。"))
        }
        // MuMu hides its own launcher from some pm list packages builds.
        if inventory.work == .muMu, !apps.contains(where: { $0.packageName == MuMu.cloner }),
           let manager = AndroidApp(packageName: MuMu.cloner, name: "MuMu 应用分身", isSystem: true) {
            apps.append(manager)
        }
        var spaces = inventory.native
        if case .ready(let work) = inventory.work { spaces.append(work) }
        // Android can recycle an integer user ID after a work/native profile
        // is deleted. Do not persist user names or treat missing evidence as removal.
        var profileSerials = [Int: UInt64]()
        if !spaces.isEmpty, inventory.work != .muMu,
           let details = try? await appCommand(device, ["shell", MuMu.userDetails], timeout: 4) {
            for line in details.split(whereSeparator: \.isNewline) {
                guard let match = line.firstMatch(of: #/^\s*UserInfo\{(\d+):.*\}\s+serialNo=(\d+)/#),
                      let user = Int(match.1), spaces.contains(where: { $0.user == user }) else { continue }
                profileSerials[user] = UInt64(match.2)
            }
        }
        let labels = Dictionary(uniqueKeysWithValues: main.apps.map { ($0.packageName, $0.name) })
        for space in spaces {
            do {
                // PackageManager can list a stopped MuMu user. Opening the
                // catalog must never start the user or any of their apps.
                if inventory.work != .muMu { try await requireUnlocked(space, on: device) }
                let packages = try await packages(on: device, user: space.user, system: false)
                let available = try await launchers(user: space.user, on: device)
                let knownLabels = available.keys.compactMap { id in
                    AndroidApp(packageName: id, name: labels[id] ?? id, isSystem: false)
                }
                let copies = AndroidAppCatalog.merge(user: space.user, thirdParty: packages, system: "",
                                                     launchers: knownLabels, space: space)
                if case .work = space {
                    helperVersion = copies.apps.first(where: \.isHelper)?.versionCode.flatMap(Int.init)
                }
                if inventory.work == .muMu {
                    for copy in copies.apps where !copy.isHelper {
                        if identities[copy.packageName] == nil {
                            identities[copy.packageName] = (try? await muMuDataIdentities(copy.packageName, device: device)) ?? [:]
                            try Task.checkCancellation()
                        }
                        installs[copy.id] = identities[copy.packageName]?[space.user] ?? MuMuInstallation()
                    }
                }
                apps += copies.apps.filter { copy in
                    !copy.isHelper && (inventory.work != .muMu ||
                        (copy.canLaunch && main.apps.contains { !$0.isSystem && $0.packageName == copy.packageName }))
                }
            } catch {
                try Task.checkCancellation()
                if case .work = space {
                    inventory.work = .unavailable(space, "工作资料未解锁或读取受限，请在手机上启用并解锁后刷新。")
                } else {
                    if inventory.work == .muMu { incomplete = true }
                    warning = warning ?? "系统分身暂时不可访问，请检查手机设置。"
                }
            }
        }
        // Keep siblings together, including when the personal original has been removed.
        let groups = Dictionary(grouping: apps, by: \.packageName)
        var visited = Set<String>()
        apps = apps.flatMap { app -> [AndroidApp] in
            guard visited.insert(app.packageName).inserted else { return [] }
            return groups[app.packageName] ?? []
        }
        return AndroidAppCatalog(user: main.user, apps: apps, launchWarning: warning, profile: inventory.work,
                                 helperVersion: helperVersion, copiesIncomplete: incomplete,
                                 muMuInstallations: installs, profileSerials: profileSerials)
    }

    // pm filters by substring. Require an exact match before every package mutation.
    func isInstalled(_ app: AndroidApp, on device: ADBDevice, in user: Int, matchVersion: Bool) async throws -> Bool {
        if app.isSystem && user == 0 && app.packageName == MuMu.cloner {
            return try await hasMuMuCloner(device)
        }
        let rows = try await packages(on: device, user: user, system: app.isSystem, filter: app.packageName)
        let parsed = AndroidAppCatalog.merge(user: user, thirdParty: rows, system: "", launchers: [])
        return parsed.apps.contains { $0.packageName == app.packageName && (!matchVersion || $0.versionCode == app.versionCode) }
    }

    func createCopy(_ app: AndroidApp, target: AppSpace, parent: Int, on device: ADBDevice) async throws {
        guard case .work = target, target.parent == parent, app.space == .personal(parent), !app.isHelper,
              !app.isSystem, app.canLaunch, try await isInstalled(app, on: device, in: parent, matchVersion: true) else {
            throw ADBError.commandFailed("请刷新后选择可启动的个人应用")
        }
        try await validateSpace(target, device: device)
        guard try await !isInstalled(app, on: device, in: target.user, matchVersion: false) else {
            throw ADBError.commandFailed("分身已存在，请刷新列表")
        }
        try await verifyAppUser(device, expected: parent)
        try Task.checkCancellation()
        let result = try await appCommand(device, ["shell", "pm", "install-existing", "--user", String(target.user),
                                                   "--wait", app.packageName], timeout: 90)
        guard !result.contains("Failure"), !result.contains("Error"),
              try await isInstalled(app, on: device, in: target.user, matchVersion: true) else {
            throw ADBError.commandFailed("未能确认分身安装成功，请在手机上检查工作资料并刷新")
        }
    }
}
