import Foundation

extension ADBManager {
    /// Called only after the user enables phone badges for the current session.
    /// Keep notification keys (including tags) on Android. No notification content is requested.
    static func desktopBadgeCommand(user: Int) -> String {
        """
        u=$(am get-current-user) || exit 1
        echo "$u"
        [ "$u" = "\(user)" ] || exit 0
        set -o pipefail
        cmd notification list 2>/dev/null | sed -n 's/^[[:space:]]*\(user)|\\([a-zA-Z0-9_.]*\\)|.*$/\\1/p' | sort | uniq -c || exit 1
        am get-current-user
        """
    }

    static func parseDesktopBadges(_ output: String, user: Int) throws -> [String: Int] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let first = lines.first, let last = lines.last, let start = Int(first), let end = Int(last) else {
            throw ADBError.commandFailed("无法确认通知所属的 Android 用户")
        }
        guard start == user, end == user else { throw ADBError.appUserChanged }
        guard lines.count >= 2 else { throw ADBError.commandFailed("通知统计未完成") }
        var counts: [String: Int] = [:]
        for line in lines.dropFirst().dropLast() {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, let count = Int(parts[0]), count > 0,
                  let app = AndroidApp(packageName: String(parts[1]), name: "", isSystem: false) else { continue }
            counts[app.packageName] = count
        }
        return counts
    }

    public func desktopBadges(on device: ADBDevice, user: Int) async throws -> [String: Int] {
        let output = try await appCommand(device, ["shell", Self.desktopBadgeCommand(user: user)], timeout: 6)
        return try Self.parseDesktopBadges(output, user: user)
    }
}
