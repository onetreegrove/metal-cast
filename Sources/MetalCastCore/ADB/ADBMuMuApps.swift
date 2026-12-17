import Foundation

/// The stream stays attached to one display. The menu can also bring an
/// existing Android task here when MuMu opens a link on a different screen.
public struct MuMuAppStack: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public let app: AndroidApp
        public let display: Int
        fileprivate let activity: ActivityRecord?
        fileprivate let isTaskTop: Bool

        fileprivate func called(by source: AndroidApp) -> Bool {
            guard let record = activity, record.caller == source.packageName else { return false }
            return (record.callerUser ?? record.user) == source.space.user
        }
    }

    let original: AndroidApp
    public let display: Int
    let native: Bool
    let permissionController: ActivityRecord?
    fileprivate let focusedTask: Int?
    public let foreground: AndroidApp?
    public let targets: [Target]
    public var permitsManualInput: Bool { permissionController == nil && foreground != nil }
    public var canSwitch: Bool { permissionController == nil && targets.count > 1 }

    init?(_ summary: String, display: Int, app: AndroidApp, native: Bool) {
        let screens = DisplayActivities.parse(summary)
        guard display > 0, let local = screens[display] else { return nil }
        self.display = display
        self.original = app
        self.native = native
        focusedTask = summary.firstMatch(of: #/topDisplayFocusedRootTask=Task\{[^}\n]* #(\d+)\b/#).flatMap { Int($0.1) }

        // A clone may open an app installed only in the owner space. Keep its
        // actual user so a return to the clone cannot select the wrong copy.
        func instance(_ record: ActivityRecord) -> AndroidApp? {
            guard record.user == app.space.user || record.user == app.space.parent,
                  !record.isPermissionDialog else { return nil }
            if record.user == app.space.user && record.package == app.packageName { return app }
            let space = record.user == app.space.user ? app.space : .personal(app.space.parent)
            return AndroidApp(packageName: record.package, name: record.package, isSystem: true,
                              canLaunch: false, space: space)
        }

        let top = local.top
        if let top, top.user != app.space.user && top.user != app.space.parent { return nil }
        permissionController = top?.isPermissionDialog == true ? top : nil
        let records = local.records
        let current = top?.isPermissionDialog == true
            ? records.first { $0.task == top?.task && !$0.isPermissionDialog } : top
        foreground = current.flatMap(instance)

        var result = [Target]()
        var seen = Set<String>()
        var tasks = Set<Int>()
        for record in records {
            let first = tasks.insert(record.task).inserted
            guard !local.systemTasks.contains(record.task), let item = instance(record),
                  seen.insert(item.id).inserted else { continue }
            result.append(Target(app: item, display: display, activity: record, isTaskTop: first))
        }
        if let index = result.firstIndex(where: { $0.app.id == app.id }) {
            result.insert(result.remove(at: index), at: 0)
        } else {
            // Only the original may be reopened after its activity has finished.
            result.insert(Target(app: app, display: display, activity: nil, isTaskTop: false), at: 0)
        }

        // Never mirror display zero. Only its active application task can
        // be a destination, and only on the already bound secondary display.
        let others = MuMu.externalDisplays(summary).union([0]).subtracting([display])
        for id in others.sorted() {
            // A background MuMu tab can have history but no resumed activity.
            // Offer it manually until Android confirms its foreground.
            guard let screen = screens[id], let top = screen.top ?? (id > 0 ? screen.history.first : nil),
                  !screen.systemTasks.contains(top.task), let item = instance(top),
                  !["android", "com.android.systemui", "com.android.launcher", "com.android.launcher3"].contains(top.package),
                  let record = screen.records.first(where: { $0.task == top.task }),
                  record.identifies(top),
                  seen.insert(item.id).inserted else { continue }
            result.append(Target(app: item, display: id, activity: record, isTaskTop: screen.top != nil))
        }
        targets = result
    }

    /// An existing screen is a manual choice, not a new redirect. A fresh
    /// foreground with an explicit caller takes priority over a new MuMu tab
    /// seen immediately after a click. Ambiguous results stay in the menu.
    public func redirect(from previous: Self, recentInput: Bool) -> Target? {
        let source = previous.foreground ?? previous.original
        guard canSwitch, previous.display == display, previous.original.id == original.id,
              foreground == nil || foreground?.id == source.id else { return nil }
        let fresh = targets.filter { target in
            guard target.display != display, target.isTaskTop, let record = target.activity else { return false }
            return !previous.targets.contains { old in
                old.isTaskTop && old.display == target.display && old.activity?.identifies(record) == true
            }
        }
        let linked = fresh.filter { $0.called(by: source) }
        if !linked.isEmpty { return linked.count == 1 ? linked[0] : nil }
        guard recentInput, fresh.count == 1, let target = fresh.first, target.display > 0,
              target.activity?.caller == nil || target.activity?.caller == "android",
              !previous.targets.contains(where: { $0.display == target.display && $0.isTaskTop }) else { return nil }
        return target
    }

    // A singleTask activity can receive a new intent without changing its
    // token, caller or display. Focus alone can also be a click in another tab.
    var focusedExternalTarget: Target? {
        guard canSwitch, let focusedTask else { return nil }
        return targets.first { $0.display > 0 && $0.display != display && $0.isTaskTop && $0.activity?.task == focusedTask }
    }

    func reusedTarget(event: String, sinceInput elapsed: Duration) -> Target? {
        guard let target = focusedExternalTarget, let record = target.activity,
              let match = event.firstMatch(of: #/^(\d+\.\d+) \[(\d+),(\d+),(\d+)\s+(\d+)$/#),
              let timestamp = Double(match.1), let now = Double(match.5),
              let token = Int(record.token, radix: 16), Int(match.2) == record.user, Int(match.3) == token,
              Int(match.4) == record.task else { return nil }
        let age = now - timestamp * 1000
        guard age >= 0, age <= 4000, Duration.milliseconds(age) <= elapsed else { return nil }
        return target
    }

    func switchArguments(to target: Target) -> [String]? {
        guard canSwitch, targets.contains(target), target.app.id != foreground?.id,
              let record = target.activity else { return nil }
        if target.display != display {
            return ["display", "move-stack", String(record.task), String(display)]
        }
        if target.isTaskTop {
            return ["task", "focus", String(record.task)]
        }
        let component = "\(record.package)/\(record.activity)"
        guard AppLauncher.isValidComponent(component) else { return nil }
        return ["start", "--user", String(record.user), "--display", String(display),
                "--task", String(record.task), "-f", "0x00020000", "-n", "'\(component)'"]
    }
}

extension ADBManager {
    /// Only query after input when an already open external tab has focus.
    /// Strip the component, action and URI on Android before crossing ADB.
    public func reusedMuMuTarget(in stack: MuMuAppStack, after input: ContinuousClock.Instant,
                                 on device: ADBDevice) async throws -> MuMuAppStack.Target? {
        guard stack.focusedExternalTarget != nil, input.duration(to: .now) <= .seconds(4) else { return nil }
        let query = "logcat -b events -d -v epoch -s wm_new_intent:I 2>/dev/null | grep 'wm_new_intent:' | tail -1 | cut -d, -f1-3 | awk '{print $1,$6}'; date +%s%3N"
        let event = try await appCommand(device, ["shell", query], timeout: 1)
        return stack.reusedTarget(event: event, sinceInput: input.duration(to: .now))
    }

    /// A manual fallback may attach to the existing MuMu tab without starting
    /// its launcher. Refuse a stale menu item, including a reused display ID.
    public func existingMuMuDisplay(for target: MuMuAppStack.Target, on device: ADBDevice) async throws -> Int {
        guard target.display > 0, let record = target.activity,
              try await appCommand(device, ["get-serialno"]) == device.serial else { throw MuMuDisplayMismatch() }
        let state = try await muMuDisplayState(device)
        guard MuMu.externalDisplays(state).contains(target.display),
              let screen = DisplayActivities.parse(state)[target.display],
              let current = screen.top ?? screen.history.first,
              current.identifies(record) else { throw MuMuDisplayMismatch() }
        return target.display
    }

    /// Initial native display discovery still needs evidence of the original
    /// app. Once bound, the foreground need not share its task or caller.
    func matchesMuMuLaunch(_ summary: String, app: AndroidApp, display: Int) -> Bool {
        guard display > 0, let screen = DisplayActivities.parse(summary)[display] else { return false }
        return screen.records.contains { $0.package == app.packageName && $0.user == app.space.user }
    }

    public func muMuAppStack(_ app: AndroidApp, on device: ADBDevice, display: Int,
                             native: Bool) async throws -> MuMuAppStack {
        let state = try await muMuDisplayState(device)
        guard !native || MuMu.externalDisplays(state).contains(display) else { throw MuMuDisplayMismatch() }
        guard let stack = MuMuAppStack(state, display: display, app: app, native: native) else {
            if let top = DisplayActivities.parse(state)[display]?.top,
               top.user != app.space.user && top.user != app.space.parent { throw MuMuDisplayMismatch() }
            throw ADBError.commandFailed("暂时无法读取 MuMu 屏幕任务")
        }
        if let dialog = stack.permissionController {
            guard try await isSystemPackage(dialog.package, user: dialog.user, device: device) else {
                throw MuMuDisplayMismatch()
            }
        }
        return stack
    }

    public func switchMuMuApp(to target: MuMuAppStack.Target, in previous: MuMuAppStack,
                              on device: ADBDevice, automatic: Bool = false) async throws -> MuMuAppStack {
        let app = previous.original
        guard previous.canSwitch, previous.targets.contains(target),
              try await appCommand(device, ["get-serialno"]) == device.serial else { throw MuMuDisplayMismatch() }
        let launcher = target.activity == nil ? try await prepareLauncher(app, on: device) : nil
        let live = try await muMuAppStack(app, on: device, display: previous.display, native: previous.native)
        if live.foreground?.id == target.app.id { return live }
        guard live.canSwitch, live.targets.contains(target), live.foreground?.id == previous.foreground?.id,
              !automatic || previous.focusedExternalTarget != target || live.focusedExternalTarget == target
        else { throw ADBError.commandFailed("应用任务已变化，暂时无法切换") }
        try Task.checkCancellation()
        if let launcher {
            try await startLauncher(launcher, app: app, device: device, display: live.display, restart: false)
        } else if let args = live.switchArguments(to: target) {
            _ = try await appCommand(device, ["shell", "am"] + args, timeout: 4)
        } else {
            throw ADBError.commandFailed("未找到可切换的活动页面")
        }
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            try await Task.sleep(for: .milliseconds(150))
            let next = try await muMuAppStack(app, on: device, display: live.display, native: live.native)
            if next.foreground?.id == target.app.id { return next }
        } while ContinuousClock.now < deadline
        throw ADBError.commandFailed("未能切换到所选应用")
    }

    /// scrcpy destroys a virtual display's contents on disconnect. Give a
    /// borrowed task back only while its exact activity and origin still exist.
    public func returnMuMuTasks(_ targets: [MuMuAppStack.Target], from display: Int,
                                original: AndroidApp, on device: ADBDevice) async throws {
        guard display > 0, try await appCommand(device, ["get-serialno"]) == device.serial else { return }
        var returned = Set<Int>()
        var failure: Error?
        for target in targets.reversed() {
            guard let record = target.activity, target.display != display, !returned.contains(record.task) else { continue }
            let state = try await muMuDisplayState(device)
            let screens = DisplayActivities.parse(state)
            guard let current = screens[display], current.records.contains(where: { $0.identifies(record) }),
                  target.display == 0 || MuMu.externalDisplays(state).contains(target.display) else { continue }
            // A normal intent may briefly send the whole virtual task to
            // display 0. Returning it would expose the source app on close.
            guard !current.records.contains(where: {
                $0.task == record.task && $0.user == original.space.user && $0.package == original.packageName
            }) else { continue }
            try Task.checkCancellation()
            returned.insert(record.task)
            do {
                _ = try await appCommand(device, ["shell", "am", "display", "move-stack", String(record.task),
                                                 String(target.display)], timeout: 3)
            } catch {
                // A denied move should not prevent returning the remaining tasks.
                failure = error
            }
        }
        if let failure { throw failure }
    }
}
