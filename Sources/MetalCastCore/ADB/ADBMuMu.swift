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
    public func hasMuMuCloner(_ device: ADBDevice, timeout: TimeInterval = 15) async throws -> Bool {
        let path = try await appCommand(device, ["shell", "pm", "path", "--user", "0", MuMu.cloner],
                                        timeout: timeout, allowMissingPackage: true)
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

extension MuMu {
    // The launcher stays resumed on display 0 even while an app has focus on a
    // separate MuMu monitor. Never choose the first external or resumed display.
    static let displayQuery = """
    focus=$(dumpsys window windows | grep 'mTopFocusedDisplayId=')
    echo "$focus"
    case "$focus" in
        *mTopFocusedDisplayId=0|"") ;;
        *) dumpsys display | grep 'mBaseDisplayInfo=DisplayInfo' ;;
    esac
    """

    static func focusedDisplay(_ snapshot: String) -> Int? {
        let lines = snapshot.split(whereSeparator: \.isNewline)
        let focus = lines.compactMap { $0.wholeMatch(of: #/\s*mTopFocusedDisplayId=(\d+)\s*/#)?.1 }
        guard focus.count == 1, let id = Int(focus[0]), id <= Int32.max else { return nil }
        if id == 0 { return 0 }
        for line in lines where line.contains("mBaseDisplayInfo=DisplayInfo{") {
            guard let match = line.firstMatch(of: #/, displayId (\d+)\b/#), Int(match.1) == id else { continue }
            guard line.contains("state ON, type EXTERNAL,"),
                  line.firstMatch(of: #/DeviceProductInfo\{name=mumuscreen[0-9]+,/#) != nil else { return 0 }
            return id
        }
        return nil
    }
}

extension ADBManager {
    public func focusedMuMuDisplay(_ device: ADBDevice) async throws -> Int? {
        let snapshot = try await appCommand(device, ["shell", MuMu.displayQuery], timeout: 3)
        return MuMu.focusedDisplay(snapshot)
    }

    /// scrcpy's default HOME goes to the focused monitor, where MuMu ignores it.
    public func returnToMuMuLauncher(_ device: ADBDevice) async throws {
        _ = try await appCommand(device, ["shell", "input", "-d", "0", "keyevent", "KEYCODE_HOME"], timeout: 3)
    }

    /// Only window lifecycle events wake the focus probe. No log text is stored.
    public func watchMuMuFocus(_ device: ADBDevice, changed: @escaping @Sendable () -> Void) async throws -> Process {
        guard let id = device.transportId, !id.isEmpty else { throw CancellationError() }
        try await validateAppBinding(device, transport: id)
        return try runner.spawn(args: ["-t", id, "shell", "logcat", "-b", "events", "-T", "1", "-s",
                                       "wm_set_resumed_activity:I", "wm_task_to_front:I", "wm_task_removed:I",
                                       "wm_activity_launch_time:I", "input_focus:I"], onOutput: { _ in changed() })
    }
}
