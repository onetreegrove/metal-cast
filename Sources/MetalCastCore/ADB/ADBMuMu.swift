import Foundation

public struct MuMuDisplayMismatch: LocalizedError, Sendable {
    public var errorDescription: String? { "MuMu 独立屏已关闭或无法确认前台应用归属" }
}

/// MuMu can immediately reuse both a user number and a directory inode.
/// The package change log is per user. An APK update affects the original
/// too, while removing and recreating only a copy advances its own sequence.
public struct MuMuInstallation: Codable, Equatable, Sendable {
    public static let unknown = Self()

    let inode: UInt64?
    let sequence: UInt64?
    let originalSequence: UInt64?

    init(inode: UInt64? = nil, sequence: UInt64? = nil, originalSequence: UInt64? = nil) {
        self.inode = inode
        self.sequence = sequence
        self.originalSequence = originalSequence
    }

    public func replaces(_ old: Self) -> Bool {
        if let inode, let previous = old.inode, inode != previous { return true }
        guard let originalSequence, originalSequence == old.originalSequence,
              let sequence, let last = old.sequence, sequence > last else { return false }
        return sequence - last >= 2
    }

    static func parse(_ output: String, package: String) -> [Int: Self] {
        var directories = [Int: UInt64]()
        var sequences = [Int: UInt64]()
        var current: Int?
        for line in output.split(whereSeparator: \.isNewline) {
            if let match = line.firstMatch(of: #/User (\d+): ceDataInode=(\d+) installed=true/#),
               let id = Int(match.1), let inode = UInt64(match.2), inode > 0 {
                directories[id] = inode
            } else if let match = line.wholeMatch(of: #/\s*User (\d+):\s*/#) {
                current = Int(match.1)
            } else if let current, line.hasSuffix(", package=" + package),
                      let match = line.firstMatch(of: #/seq=(\d+),/#) {
                sequences[current] = UInt64(match.1)
            }
        }
        return Dictionary(uniqueKeysWithValues: Set(directories.keys).union(sequences.keys).map { user in
            (user, Self(inode: directories[user], sequence: sequences[user], originalSequence: sequences[0]))
        })
    }
}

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

    func muMuDataIdentities(_ package: String, device: ADBDevice) async throws -> [Int: MuMuInstallation] {
        let pattern = package.replacingOccurrences(of: ".", with: "[.]")
        let output = try await appCommand(device, ["shell",
            "dumpsys package \(package) | grep -E '^ +User [0-9]+:( ceDataInode=|$)|seq=[0-9]+, package=\(pattern)$'"])
        return MuMuInstallation.parse(output, package: package)
    }

    // Only called for an explicit launch, after matching both installs and the launcher.
    func startMuMuCopyIfNeeded(_ app: AndroidApp, on device: ADBDevice) async throws {
        guard case .muMu(let user) = app.space else { return }
        guard !app.isSystem, !app.isHelper,
              try await isInstalled(app, on: device, in: 0, matchVersion: true) else {
            throw ADBError.commandFailed("找不到对应的 MuMu 原应用，请刷新列表")
        }
        let state = ["shell", "am", "get-started-user-state", String(user)]
        var status = try await appCommand(device, state)
        if status == "RUNNING_UNLOCKED" { return }
        if status == "User is not started: \(user)" {
            try await validateSpace(app.space, device: device)
            try Task.checkCancellation()
            _ = try await appCommand(device, ["shell", "am", "start-user", String(user)])
        }
        // Cold starts can spend more than the normal adb timeout unlocking.
        // Do not block an adb process in "start-user -w" or switch foreground users.
        let deadline = ContinuousClock.now + .seconds(60)
        repeat {
            try await Task.sleep(for: .milliseconds(800))
            status = try await appCommand(device, state)
            if status == "RUNNING_UNLOCKED" {
                try await validateSpace(app.space, device: device)
                guard try await isInstalled(app, on: device, in: user, matchVersion: true) else {
                    throw ADBError.commandFailed("MuMu 分身已变化，请刷新列表")
                }
                return
            }
        } while ContinuousClock.now < deadline && ["BOOTING", "RUNNING_LOCKED", "RUNNING_UNLOCKING"].contains(status)
        throw ADBError.commandFailed("请先在 MuMu 中打开并解锁此分身，再重试投屏")
    }
}

extension MuMu {
    // A device may also have unrelated HDMI, virtual and unused standby screens.
    static func externalDisplays(_ state: String) -> Set<Int> {
        Set(state.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.trimmingCharacters(in: .whitespaces).hasPrefix("mBaseDisplayInfo=DisplayInfo{"),
                  let match = line.firstMatch(of: #/, displayId ([1-9]\d*)"?, .*type EXTERNAL, uniqueId "local:\d+".*DeviceProductInfo\{name=mumuscreen\d+,/#)
            else { return nil }
            return Int(match.1)
        })
    }
}

extension ADBManager {
    func muMuDisplayState(_ device: ADBDevice) async throws -> String {
        let displays = "dumpsys display | grep 'mBaseDisplayInfo=DisplayInfo.*type EXTERNAL.*mumuscreen'"
        let state = try await appCommand(device, ["shell", "am get-current-user; \(displays); \(Self.muMuActivities)"], timeout: 6)
        guard let first = state.split(whereSeparator: \.isNewline).first, let current = Int(first), current >= 0 else {
            throw ADBError.commandFailed("无法确认 MuMu 当前用户")
        }
        guard current == 0 else { throw ADBError.appUserChanged }
        return state
    }

    /// Never select an arbitrary or default display, even when a launch reports success.
    private func findMuMuDisplay(_ app: AndroidApp, on device: ADBDevice,
                                 beforeLaunch: Bool = false) async throws -> Int? {
        let state = try await muMuDisplayState(device)
        let displays = MuMu.externalDisplays(state)
        // The first application can allocate the first screen. A restart can
        // also briefly leave the device with no external displays.
        if beforeLaunch && displays.isEmpty {
            let features = try await appCommand(device, ["shell", "pm", "list", "features"])
            guard features.split(whereSeparator: \.isNewline).contains("feature:android.software.activities_on_secondary_displays") else {
                throw ADBError.commandFailed("MuMu 未声明独立屏支持，请改用虚拟屏")
            }
        }
        var found: Int?
        for display in displays {
            // Before launch, particularly before a force-stop, match only the
            // original foreground. After launch it may have already redirected.
            let matches = beforeLaunch
                ? try await matchesInstance(state, app: app, display: display, device: device)
                : matchesMuMuLaunch(state, app: app, display: display)
            if matches {
                guard found == nil else { throw ADBError.commandFailed("多个 MuMu 屏幕显示此应用，请关闭多余窗口再试") }
                found = display
            }
        }
        return found
    }

    public func openMuMuDisplay(_ app: AndroidApp, on device: ADBDevice, restartDisplay: Int?) async throws -> Int {
        guard app.space.parent == 0, try await hasMuMuCloner(device) else {
            throw ADBError.commandFailed("无法确认 MuMu 设备，请刷新应用列表")
        }
        let launcher = try await prepareLauncher(app, on: device)
        let running = try await findMuMuDisplay(app, on: device, beforeLaunch: true)
        if let restartDisplay {
            guard running == restartDisplay else { throw ADBError.commandFailed("MuMu 应用窗口已变化，已取消重启") }
        } else if let running {
            return running
        }
        // Let MuMu allocate its own screen. A force-stop can retire the old display ID.
        try await startLauncher(launcher, app: app, device: device, display: nil, restart: restartDisplay != nil)
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            try Task.checkCancellation()
            if let display = try await findMuMuDisplay(app, on: device) { return display }
            try await Task.sleep(for: .milliseconds(350))
        } while ContinuousClock.now < deadline
        throw ADBError.commandFailed("未找到此应用的 MuMu 独立屏，请开启后台保活或取消勾选「使用 MuMu 独立屏」后重试")
    }

    public func verifyMuMuDisplay(_ display: Int, app: AndroidApp, on device: ADBDevice) async throws {
        let state = try await muMuDisplayState(device)
        guard MuMu.externalDisplays(state).contains(display),
              try await matchesInstance(state, app: app, display: display, device: device) else {
            throw MuMuDisplayMismatch()
        }
    }
}
