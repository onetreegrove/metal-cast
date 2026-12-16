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
    func hasMuMuCloner(_ device: ADBDevice) async -> Bool {
        let path = try? await appCommand(device, ["shell", "pm", "path", "--user", "0", MuMu.cloner])
        return path == MuMu.clonerPath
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
    private func muMuDisplayState(_ device: ADBDevice) async throws -> String {
        let displays = "dumpsys display | grep 'mBaseDisplayInfo=DisplayInfo.*type EXTERNAL.*mumuscreen'"
        let state = try await appCommand(device, ["shell", "am get-current-user; \(displays); \(Self.activitySummary)"], timeout: 6)
        guard state.split(whereSeparator: \.isNewline).first == "0" else { throw ADBError.appUserChanged }
        return state
    }

    /// Never select an arbitrary or default display, even when a launch reports success.
    private func findMuMuDisplay(_ app: AndroidApp, on device: ADBDevice) async throws -> Int? {
        let state = try await muMuDisplayState(device)
        let displays = MuMu.externalDisplays(state)
        guard !displays.isEmpty else {
            throw ADBError.commandFailed("MuMu 未提供独立屏，请开启后台保活或取消勾选「使用 MuMu 独立屏」")
        }
        var found: Int?
        for display in displays {
            if try await matchesInstance(state, app: app, display: display, device: device) {
                guard found == nil else { throw ADBError.commandFailed("多个 MuMu 屏幕显示此应用，请关闭多余窗口再试") }
                found = display
            }
        }
        return found
    }

    public func openMuMuDisplay(_ app: AndroidApp, on device: ADBDevice, restartDisplay: Int?) async throws -> Int {
        guard app.space.parent == 0, await hasMuMuCloner(device) else {
            throw ADBError.commandFailed("无法确认 MuMu 设备，请刷新应用列表")
        }
        let launcher = try await prepareLauncher(app, on: device)
        let running = try await findMuMuDisplay(app, on: device)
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
            throw ADBError.commandFailed("MuMu 独立屏已关闭或切换应用，已停止该窗口")
        }
    }
}
