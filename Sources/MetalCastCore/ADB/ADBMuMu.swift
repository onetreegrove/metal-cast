import Foundation

/// MuMu's native cloner uses named FULL users, not Android clone profiles.
/// Keep this exception separate from generic profile discovery.
enum MuMu {
    static let cloner = "com.netease.mumu.cloner"
    static let clonerPath = "package:/system/priv-app/nemu-cloner/nemu-cloner.apk"
    static let userDetails = "dumpsys user | grep -E '^[[:space:]]*(UserInfo\\{|Type:)'"

    static func copies(users: String, details: String) -> [AppSpace] {
        let lines = details.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var result: [AppSpace] = []
        for row in users.split(whereSeparator: \.isNewline) {
            guard let match = row.wholeMatch(of: #/\s*\d+: id=(\d+), name=nemu_multi_user_(\d+), flags=FULL(?:\|INITIALIZED)?(?: \(running\))?/#),
                  let user = Int(match.1), user > 0, match.1 == match.2,
                  let index = lines.firstIndex(where: { $0.hasPrefix("UserInfo{\(user):nemu_multi_user_\(user):") }),
                  index + 1 < lines.count, lines[index + 1] == "Type: android.os.usertype.full.SECONDARY",
                  !result.contains(.muMu(user: user)) else { continue }
            result.append(.muMu(user: user))
        }
        return result
    }
}

extension ADBManager {
    public func hasMuMuCloner(_ device: ADBDevice) async throws -> Bool {
        let path = try await appCommand(device, ["shell", "pm", "path", "--user", "0", MuMu.cloner],
                                        allowMissingPackage: true)
        return path == MuMu.clonerPath
    }

    func muMuSpaces(_ device: ADBDevice, users: String) async throws -> [AppSpace] {
        let details = try await appCommand(device, ["shell", MuMu.userDetails])
        let spaces = MuMu.copies(users: users, details: details)
        let rows = users.split(whereSeparator: \.isNewline).filter { $0.contains(": id=") }
        let count = users.split(whereSeparator: \.isNewline).first.flatMap {
            $0.contains("users:") ? Int($0.prefix(while: \.isNumber)) : nil
        }
        guard rows.contains(where: { $0.contains(": id=0, ") }),
              count == nil || count == rows.count,
              rows.filter({ $0.contains(", name=nemu_multi_user_") }).count == spaces.count,
              details.components(separatedBy: ":nemu_multi_user_").count - 1 == spaces.count else {
            throw ADBError.commandFailed("MuMu 分身空间信息不完整，请刷新列表")
        }
        return spaces
    }

    /// Recheck actual installs immediately before removal. A newly created
    /// copy may be stopped, disabled, or absent from the cached launcher list.
    func validateMuMuOriginalRemoval(_ app: AndroidApp, on device: ADBDevice) async throws {
        guard try await hasMuMuCloner(device) else { return }
        let users = try await appCommand(device, ["shell", "cmd", "user", "list", "-v"])
        for space in try await muMuSpaces(device, users: users) {
            if try await isInstalled(app, on: device, in: space.user, matchVersion: false) {
                throw ADBError.commandFailed("此应用仍有 MuMu 分身，请先在 MuMu 分身管理中处理副本。")
            }
        }
    }
}
