import Foundation

/// Missing entries mean "unknown", not an empty package list. No launcher query,
/// provisioning, APK installation or user startup is needed for this inspection.
public struct ProjectionInventory: Sendable {
    public let parent: Int
    public let missingPackages: [Int: Set<String>]
    public let removedUsers: Set<Int>
}

extension ADBManager {
    /// Only accept a complete user list as evidence that a profile was deleted.
    static func confirmedUsers(_ output: String, parent: Int) -> Set<Int>? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let header = lines.first, let count = Int(header.prefix(while: \.isNumber)),
              header.contains("user"), lines.count == count + 1 else { return nil }
        let ids = Set(lines.dropFirst().compactMap { line -> Int? in
            guard let match = line.firstMatch(of: #/^\s*\d+: id=(\d+), name=/#) else { return nil }
            return Int(match.1)
        })
        return ids.count == count && ids.contains(parent) ? ids : nil
    }

    public func projectionInventory(on device: ADBDevice, apps: [Int: Set<String>]) async throws -> ProjectionInventory {
        let users = Set(apps.keys)
        guard try await appCommand(device, ["get-serialno"]) == device.serial else {
            throw ADBError.commandFailed("无法核对设备序列号")
        }
        let parent = try await currentAppUser(device)
        var accessible: Set<Int> = [parent]
        var removed = Set<Int>()
        if users.contains(where: { $0 != parent }) {
            let raw = try? await appCommand(device, ["shell", "cmd", "user", "list", "-v"])
            if let raw, let ids = Self.confirmedUsers(raw, parent: parent) {
                removed = users.subtracting(ids)
            }
            if let profiles = try? await profileInventory(device, parent: parent) {
                var spaces = profiles.native
                if case .ready(let work) = profiles.work { spaces.append(work) }
                for space in spaces where users.contains(space.user) {
                    let state = try? await appCommand(device, ["shell", "am", "get-started-user-state", String(space.user)])
                    if state == "RUNNING_UNLOCKED" { accessible.insert(space.user) }
                    removed.remove(space.user)
                }
            }
        }

        var missing: [Int: Set<String>] = [:]
        for user in users.intersection(accessible) {
            try Task.checkCancellation()
            // Include disabled apps, system packages and apps without a launcher.
            guard let output = try? await appCommand(device, ["shell", "pm", "list", "packages", "--user", String(user)]) else { continue }
            let rows = output.split(whereSeparator: \.isNewline)
            guard rows.contains("package:android"), rows.allSatisfy({
                $0.hasPrefix("package:") && $0.count > 8 && !$0.contains(where: \.isWhitespace)
            }) else { continue }
            let installed = Set(rows.map { String($0.dropFirst("package:".count)) })
            // A truncated list, or an OEM-hidden package such as MuMu's cloner,
            // must not be mistaken for an uninstall. Require a second negative lookup.
            var absent = Set<String>()
            for package in (apps[user] ?? []).subtracting(installed) {
                try Task.checkCancellation()
                guard AndroidApp(packageName: package, name: "", isSystem: false) != nil,
                      let path = try? await appCommand(device, ["shell", "pm", "path", "--user", String(user), package],
                                                       allowMissingPackage: true) else { continue }
                if path.isEmpty { absent.insert(package) }
            }
            missing[user] = absent
        }
        try Task.checkCancellation()
        try await verifyAppUser(device, expected: parent)
        return ProjectionInventory(parent: parent, missingPackages: missing, removedUsers: removed)
    }
}
