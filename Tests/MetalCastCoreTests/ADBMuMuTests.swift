import Foundation
import Testing
@testable import MetalCastCore

@Suite("MuMu application windows")
struct ADBMuMuTests {
    private let app = AndroidApp(packageName: "com.demo.client", name: "Demo", isSystem: false, space: .muMu(user: 10))!

    @Test("Follow a shared task and keep its live apps switchable after reordering")
    func sharedTask() throws {
        let first = """
        Display #7 (activities from top to bottom):
          topResumedActivity=ActivityRecord{ccc u10 com.demo.login/.Login t18}
          * Hist  #3: ActivityRecord{ccc u10 com.demo.login/.Login t18}
          * Hist  #2: ActivityRecord{bbb u10 com.demo.browser/.Web t18}
          * Hist  #1: ActivityRecord{aba u10 com.demo.client/.Main$Inner t18}
          * Hist  #0: ActivityRecord{aaa u10 com.demo.client/.Splash t18}
          * Hist  #0: ActivityRecord{ddd u10 com.demo.unrelated/.Main t2}
        Display #70 (activities from top to bottom):
          topResumedActivity=ActivityRecord{eee u10 com.demo.unrelated/.Main t18}
        """
        let login = try #require(MuMuAppStack(first, display: 7, app: app, native: true))
        #expect(login.foreground?.packageName == "com.demo.login")
        #expect(login.targets.map(\.app.packageName) == [app.packageName, "com.demo.login", "com.demo.browser", "com.demo.unrelated"])
        #expect(login.switchArguments(to: login.targets[0]) == [
            "start", "--user", "10", "--display", "7", "--task", "18", "-f", "0x00020000", "-n",
            "'com.demo.client/.Main$Inner'"
        ])
        #expect(login.switchArguments(to: login.targets[3]) == ["task", "focus", "2"])
        #expect(ADBManager.displayMatch(first, app: app, display: 7) == .missing)
        let reordered = """
        Display #7 (activities from top to bottom):
          mResumedActivity: ActivityRecord{aba u10 com.demo.client/.Main$Inner t18}
          * Hist  #2: ActivityRecord{aba u10 com.demo.client/.Main$Inner t18}
          * Hist  #1: ActivityRecord{ccc u10 com.demo.login/.Login t18}
          * Hist  #0: ActivityRecord{bbb u10 com.demo.browser/.Web t18}
        """
        let home = try #require(MuMuAppStack(reordered, display: 7, app: app, native: true))
        #expect(home.foreground == app)
        #expect(home.targets.map(\.app.id) == login.targets.prefix(3).map(\.app.id))
        #expect(home.switchArguments(to: home.targets[1])?.last == "'com.demo.login/.Login'")
        let exited = reordered.components(separatedBy: "* Hist  #1:")[0]
        let remaining = try #require(MuMuAppStack(exited, display: 7, app: app, native: true))
        #expect(remaining.targets.map(\.app) == [app])
    }

    @Test("The local foreground needs neither a caller nor the original task")
    func newTask() throws {
        let state = """
        Display #7 (activities from top to bottom):
          topResumedActivity=ActivityRecord{ccc u10 com.demo.login/.Login t21}
          * Hist  #0: ActivityRecord{ccc u10 com.demo.login/.Login t21}
          * Hist  #0: ActivityRecord{bbb u10 com.demo.browser/.Web t20}
            launchedFromUid=1000 launchedFromPackage=android
        """
        let live = try #require(MuMuAppStack(state, display: 7, app: app, native: true))
        #expect(live.foreground?.id == "u10:com.demo.login")
        #expect(live.targets.map(\.app.id) == [app.id, "u10:com.demo.login", "u10:com.demo.browser"])
        #expect(live.switchArguments(to: live.targets[2]) == ["task", "focus", "20"])
        let owner = state.replacingOccurrences(of: "u10 com.demo.login", with: "u0 com.demo.login")
        #expect(MuMuAppStack(owner, display: 7, app: app, native: true)?.foreground?.id == "com.demo.login")
        for (from, to) in [("u10 com.demo.login", "u11 com.demo.login"), ("Display #7", "Display #0")] {
            #expect(MuMuAppStack(state.replacingOccurrences(of: from, with: to), display: 7,
                                 app: app, native: true) == nil)
        }
        let replaced = state.replacingOccurrences(of: "bbb", with: "xxx")
        let updated = try #require(MuMuAppStack(replaced, display: 7, app: app, native: true))
        #expect(updated.switchArguments(to: live.targets[2]) == nil)
    }

    @Test("A separate MuMu display can be followed from native or virtual windows", arguments: [true, false])
    func crossScreen(native: Bool) throws {
        let state = """
        Display #7 (activities from top to bottom):
          topResumedActivity=ActivityRecord{aaa u10 com.demo.client/.Main t18}
        Display #0 (activities from top to bottom):
          topResumedActivity=ActivityRecord{home u0 com.demo.home/.Home t1}
          * Task{abc #1 type=home U=0}
        Display #8 (activities from top to bottom):
          topResumedActivity=ActivityRecord{virtual u10 com.demo.other/.Activity t24}
        """
        let child = """
        mBaseDisplayInfo=DisplayInfo{HDMI, displayId 17", type EXTERNAL, uniqueId "local:123", DeviceProductInfo{name=mumuscreen003, data}}
        Display #17 (activities from top to bottom):
          mFocusedApp=ActivityRecord{ccc u0 com.demo.login/.Login t21}
          * Hist  #0: ActivityRecord{ccc u0 com.demo.login/.Login t21}
            launchedFromUid=1010235 launchedFromPackage=com.demo.client userId=0
        """
        let initial = try #require(MuMuAppStack(state, display: 7, app: app, native: native))
        #expect(initial.targets.map(\.app) == [app])
        let next = try #require(MuMuAppStack(state + "\n" + child, display: 7, app: app, native: native))
        #expect(next.targets.map(\.app.id) == [app.id, "com.demo.login"])
        let redirect = try #require(next.redirect(from: initial, recentInput: false))
        #expect(redirect.display == 17)
        #expect(ADBManager.displayMatch(child, app: redirect.app, display: 17) == .missing)
        let resumed = child.replacingOccurrences(of: "mFocusedApp=", with: "mResumedActivity=")
        #expect(ADBManager.displayMatch(resumed, app: redirect.app, display: 17) == .target)
        let history = child.split(separator: "\n").filter { !$0.contains("mFocusedApp=") }.joined(separator: "\n")
        let pending = try #require(MuMuAppStack(state + "\n" + history, display: 7, app: app, native: native))
        #expect(pending.targets.map(\.app.id) == next.targets.map(\.app.id))
        #expect(pending.redirect(from: initial, recentInput: true) == nil)
        #expect(pending.switchArguments(to: pending.targets[1]) == ["display", "move-stack", "21", "7"])
        #expect(next.redirect(from: pending, recentInput: false) == redirect)
        #expect(next.switchArguments(to: redirect) == ["display", "move-stack", "21", "7"])
        #expect(next.redirect(from: next, recentInput: true) == nil)
        let unknown = child.replacingOccurrences(of: "launchedFromPackage=com.demo.client", with: "launchedFromPackage=android")
        let manual = try #require(MuMuAppStack(state + "\n" + unknown, display: 7, app: app, native: native))
        #expect(manual.redirect(from: initial, recentInput: false) == nil)
        #expect(manual.redirect(from: initial, recentInput: true)?.app.id == "com.demo.login")
        let anotherCaller = child.replacingOccurrences(of: "launchedFromUid=1010235", with: "launchedFromUid=1101234")
        let unrelated = try #require(MuMuAppStack(state + "\n" + anotherCaller, display: 7, app: app, native: native))
        #expect(unrelated.redirect(from: initial, recentInput: true) == nil)
        let changed = unknown.replacingOccurrences(of: "ccc", with: "ddd")
        let other = try #require(MuMuAppStack(state + "\n" + changed, display: 7, app: app, native: native))
        #expect(other.redirect(from: manual, recentInput: true) == nil)
        #expect(manual.targets.count == 2)
    }

    @Test("MuMu 12 reports focus after the history of the last, sometimes empty, display")
    func separateDisplayFocus() throws {
        let summary = """
        Display #46 (activities from top to bottom):
          * Hist  #0: ActivityRecord{aaa u0 com.demo.web/.Web t48}
        Display #0 (activities from top to bottom):
          * Task{abc #1 type=home U=0}
          topResumedActivity=ActivityRecord{bbb u0 app.lawnchair/.Launcher t2}
        Display #47 (activities from top to bottom):
          Display: mDisplayId=46 rootTasks=1
          mFocusedApp=ActivityRecord{aaa u0 com.demo.web/.Web t48}
          Display: mDisplayId=0 rootTasks=4
          mFocusedApp=ActivityRecord{bbb u0 app.lawnchair/.Launcher t2}
          Display: mDisplayId=47 rootTasks=0
        """
        let screens = DisplayActivities.parse(summary)
        #expect(screens[46]?.top?.package == "com.demo.web")
        #expect(screens[46]?.history.count == 1)
        #expect(screens[0]?.top?.package == "app.lawnchair")
        #expect(screens[47]?.top == nil)
    }

    @Test("A reused target needs a new intent matching its exact user, task, activity and focus")
    func singleTaskIntent() throws {
        let summary = """
        mBaseDisplayInfo=DisplayInfo{HDMI, displayId 68", type EXTERNAL, uniqueId "local:123", DeviceProductInfo{name=mumuscreen003, data}}
        Display #68 (activities from top to bottom):
          topResumedActivity=ActivityRecord{a616c9a u0 com.demo.web/.Web t70}
        Display #70 (activities from top to bottom):
          topResumedActivity=ActivityRecord{b34bbd5 u10 com.demo.client/.Main t71}
          topDisplayFocusedRootTask=Task{968127c #70 type=standard A=10045:com.demo.web U=0}
        """
        let current = try #require(MuMuAppStack(summary, display: 70, app: app, native: false))
        let event = "1797477520.504 [0,174156954,70\n1797477520764"
        #expect(current.redirect(from: current, recentInput: true) == nil)
        #expect(current.reusedTarget(event: event, sinceInput: .milliseconds(300))?.app.id == "com.demo.web")
        #expect(current.reusedTarget(event: event, sinceInput: .milliseconds(100)) == nil)
        for (a, b) in [("[0,", "[10,"), (",70", ",71"), ("174156954", "174156955"), ("520.504", "510.504")] {
            let stale = event.replacingOccurrences(of: a, with: b)
            #expect(current.reusedTarget(event: stale, sinceInput: .seconds(5)) == nil)
        }
        let local = summary.replacingOccurrences(of: "#70 type=", with: "#71 type=")
        #expect(MuMuAppStack(local, display: 70, app: app, native: false)?.focusedExternalTarget == nil)
    }

    @Test("Grant permissions stays tied to the calling app and is never a switch target")
    func childPermission() throws {
        let state = """
        Display #7 (activities from top to bottom):
          topResumedActivity=ActivityRecord{ccc u10 com.android.permissioncontroller/.permission.ui.GrantPermissionsActivity t18}
          * Hist  #1: ActivityRecord{bbb u10 com.demo.browser/.Web t18}
          * Hist  #0: ActivityRecord{aaa u10 com.demo.client/.Main t18}
        """
        let live = try #require(MuMuAppStack(state, display: 7, app: app, native: true))
        #expect(live.permissionController?.package == "com.android.permissioncontroller")
        #expect(live.targets.map(\.app.packageName) == [app.packageName, "com.demo.browser"])
        #expect(live.foreground?.packageName == "com.demo.browser")
        #expect(live.switchArguments(to: live.targets[0]) == nil)
        let other = state.replacingOccurrences(of: "GrantPermissionsActivity t18", with: "GrantPermissionsActivity t25")
        #expect(MuMuAppStack(other, display: 7, app: app, native: true)?.canSwitch == false)
    }

    @Test("Only MuMu's matching secondary users are eligible, including a newly created stopped copy")
    func discovery() throws {
        let users = """
        0: id=0, name=Owner, flags=ADMIN|FULL|INITIALIZED|PRIMARY|SYSTEM (running) (current)
        1: id=10, name=nemu_multi_user_10, flags=FULL
        2: id=11, name=nemu_multi_user_11, flags=FULL|INITIALIZED (running)
        3: id=12, name=nemu_multi_user_99, flags=FULL
        4: id=13, name=Other, flags=FULL|INITIALIZED (running)
        5: id=14, name=nemu_multi_user_14, flags=FULL|DISABLED
        6: id=15, name=nemu_multi_user_15, flags=FULL
        7: id=16, name=nemu_multi_user_16, flags=FULL
        """
        let details = (10...15).map { id in
            let type = id == 15 ? "profile.MANAGED" : "full.SECONDARY"
            return "  UserInfo{\(id):nemu_multi_user_\(id):400} serialNo=\(id) isPrimary=false\n    Type: android.os.usertype.\(type)"
        }.joined(separator: "\n")
        let spaces = MuMu.copies(users: users, details: details)
        #expect(spaces == [.muMu(user: 10), .muMu(user: 11)])
        #expect(MuMu.copies(users: users, details: "").isEmpty)
        let copies = spaces.compactMap { AndroidApp(packageName: "com.test.probe", name: "Probe", isSystem: false, space: $0) }
        #expect(copies.map(\.id) == ["u10:com.test.probe", "u11:com.test.probe"])
        #expect(copies.allSatisfy { !$0.canRemove && $0.space.parent == 0 })
        #expect(Set(copies.map(\.title)).count == 2)
    }

    @Test("The primary, other HDMI and virtual screens cannot become a MuMu target")
    func displays() {
        let screen = #"    mBaseDisplayInfo=DisplayInfo{"HDMI", displayId 5", real 720 x 1612, type EXTERNAL, uniqueId "local:123", deviceProductInfo DeviceProductInfo{name=mumuscreen002, modelYear=null}}"#
        let others = [
            screen.replacingOccurrences(of: "displayId 5", with: "displayId 0"),
            screen.replacingOccurrences(of: "mumuscreen002", with: "TV"),
            screen.replacingOccurrences(of: "EXTERNAL", with: "VIRTUAL"),
            screen.replacingOccurrences(of: "local:123", with: "virtual:123"),
            screen.replacingOccurrences(of: "mBaseDisplayInfo", with: "mOverrideDisplayInfo")
        ].joined(separator: "\n")
        #expect(MuMu.externalDisplays(others).isEmpty)
        #expect(MuMu.externalDisplays(others + "\n" + screen) == [5])
    }

    @Test("A re-created copy can reuse the same inode. Updating the original or restarting keeps the alias")
    func copyIdentity() throws {
        let old = """
            User 10: ceDataInode=7733451 installed=true stopped=false
          User 0:
            seq=14, package=com.demo.app
          User 10:
            seq=17, package=com.demo.app
            seq=24, package=com.demo.app.extra
        """
        func sample(_ output: String) throws -> MuMuInstallation {
            try #require(MuMuInstallation.parse(output, package: "com.demo.app")[10])
        }
        let original = try sample(old)
        let new = old.replacingOccurrences(of: "seq=17", with: "seq=19")
        #expect(try sample(new).replaces(original))
        #expect(try !sample(old.replacingOccurrences(of: "stopped=false", with: "stopped=true")).replaces(original))
        #expect(try !sample(new.replacingOccurrences(of: "seq=14", with: "seq=18")).replaces(original))
        #expect(!MuMuInstallation.unknown.replaces(original))
    }

    @Test("Late identity checks expire and old control messages cannot outlive their authorization")
    func inputExpiry() throws {
        let lease = DisplayInputLease()
        let connection = ScrcpyConnection(inputLease: lease)
        #expect(!connection.inputAllowed)
        lease.confirm(checkedAt: .now - .seconds(2))
        #expect(!connection.inputAllowed)
        let now = ContinuousClock.now
        lease.confirm(checkedAt: now)
        let active = try #require(lease.token())
        #expect(connection.inputAllowed)
        #expect(lease.token(at: now + .seconds(1)) == nil)
        lease.invalidate()
        #expect(!connection.inputAllowed)
        lease.confirm(checkedAt: .now)
        #expect(lease.token() != active)
        #expect(ScrcpyConnection().inputAllowed)
    }

    @Test("The server only captures the selected display without managing device power or the clipboard")
    func arguments() {
        let args = ADBManager.buildServerArgs(serial: "DEVICE", appDisplay: true, muMuDisplayID: 17, maxSize: 720,
                                              powerOffOnClose: true, showTouches: true)
        #expect(args.contains("display_id=17"))
        #expect(args.contains("max_size=1280"))
        #expect(args.contains("audio=false"))
        #expect(args.contains("power_on=false"))
        #expect(args.contains("stay_awake=false"))
        #expect(args.contains("clipboard_autosync=false"))
        #expect(!args.contains { $0.hasPrefix("new_display") || $0.hasPrefix("vd_") || $0.hasPrefix("display_ime_policy") })
        #expect(!args.contains("power_off_on_close=true"))
        #expect(!args.contains("show_touches=true"))
        let virtual = ADBManager.buildServerArgs(serial: "DEVICE", appDisplay: true, localIME: false, maxSize: 720)
        #expect(virtual.contains("new_display=720x1280/300"))
        #expect(!virtual.contains { $0.hasPrefix("display_id=") || $0.hasPrefix("display_ime_policy") })
    }
}
