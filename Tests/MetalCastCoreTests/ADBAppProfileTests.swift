import Foundation
import Testing
@testable import MetalCastCore

@Suite("Android application copies")
struct ADBAppProfileTests {
    let users = """
    4 users:

    0: id=0, name=Owner, type=full.SYSTEM, flags=FULL|ADMIN (running) (current)
    1: id=10, name=Work, type=profile.MANAGED, flags=PROFILE|MANAGED_PROFILE (parentId=0) (running) (profile-owner)
    2: id=11, name=OEM, type=profile.CLONE, flags=PROFILE (parentId=0) (running)
    3: id=12, name=Other, type=profile.CLONE, flags=PROFILE (parentId=7) (running)
    """
    let owner = "User 10: admin=com.justonetree.metalcast.helper/.ProfileAdmin,ManagedProfileOwner(parentUserId=0)"
    let work = AppSpace.work(user: 10, parent: 0)

    @Test("Only the active user's own work profile and native clone are included")
    func discovery() throws {
        let result = try ProfileInventory.parse(users: users, owners: owner, parent: 0)
        #expect(result.work == .ready(work))
        #expect(result.native == [.native(user: 11, parent: 0)])
        for other in ["", "no owners", owner.replacingOccurrences(of: "helper/", with: "helper.other/"),
                      owner.replacingOccurrences(of: "parentUserId=0", with: "parentUserId=7")] {
            let blocked = try ProfileInventory.parse(users: users, owners: other, parent: 0)
            guard case .blocked = blocked.work else { Issue.record("Unverified owner was accepted"); continue }
        }
        let paused = try ProfileInventory.parse(users: users.replacingOccurrences(of: "MANAGED_PROFILE", with: "QUIET_MODE"),
                                                owners: owner, parent: 0)
        guard case .unavailable(let space, _) = paused.work, space == work else { Issue.record("Quiet profile was accepted"); return }
        #expect(throws: ADBError.self) { try ProfileInventory.parse(users: users, owners: owner, parent: 7) }
    }

    @Test("Incomplete profile identity blocks setup. Only the same verified work user keeps paused rows")
    func unavailableProfiles() throws {
        for output in [users.replacingOccurrences(of: "(parentId=0)", with: ""),
                       users.replacingOccurrences(of: "4 users:", with: "5 users:"),
                       users.replacingOccurrences(of: "1: id=10", with: "id=10")] {
            let inventory = try ProfileInventory.parse(users: output, owners: owner, parent: 0)
            guard case .blocked = inventory.work else { Issue.record("Ambiguous work identity allowed setup"); continue }
        }
        let app = try #require(AndroidApp(packageName: "com.demo.app", name: "Demo", isSystem: false, space: work))
        let old = AndroidAppCatalog(user: 0, apps: [app], launchWarning: nil, profile: .ready(work))
        let paused = AndroidAppCatalog(user: 0, apps: [], launchWarning: nil, profile: .unavailable(work, "paused"))
        let restored = paused.showingPausedCopies(from: old)
        #expect(restored.apps == [app] && restored.isUnavailable(app))
        for status: MetalCastProfile in [.needsSetup, .blocked("unverified"), .unavailable(.work(user: 12, parent: 0), "locked")] {
            let next = AndroidAppCatalog(user: 0, apps: [], launchWarning: nil, profile: status)
            #expect(next.showingPausedCopies(from: old).apps.isEmpty)
        }
    }

    @Test("Only a permission controller above the expected activity in this exact user's task can appear")
    func permissionDialog() throws {
        let copy = try #require(AndroidApp(packageName: "com.demo.client", name: "Demo", isSystem: false, space: work))
        let dialog = """
        Display #25 (activities from top to bottom):
          topResumedActivity=ActivityRecord{aaa u10 com.google.android.permissioncontroller/com.android.permissioncontroller.permission.ui.GrantPermissionsActivity t8}
          * Hist  #1: ActivityRecord{aaa u10 com.google.android.permissioncontroller/com.android.permissioncontroller.permission.ui.GrantPermissionsActivity t8}
          * Hist  #0: ActivityRecord{bbb u10 com.demo.client/.Main t8}
        Display #26 (activities from top to bottom):
          * Hist  #0: ActivityRecord{ccc u10 com.demo.client/.Main t8}
        """
        #expect(ADBManager.displayMatch(dialog, app: copy, display: 25) == .permissionController("com.google.android.permissioncontroller"))
        for (from, to) in [("bbb u10", "bbb u0"), ("aaa u10", "aaa u0"), ("bbb u10 com.demo.client", "bbb u10 com.demo.client.clone"),
                           ("bbb u10 com.demo.client/.Main t8", "bbb u10 com.demo.client/.Main t18"),
                           ("com.google.android.permissioncontroller", "org.fake.controller"),
                           ("GrantPermissionsActivity", "OtherActivity"), ("Display #25", "Display #0")] {
            #expect(ADBManager.displayMatch(dialog.replacingOccurrences(of: from, with: to), app: copy, display: 25) == .missing)
        }
    }

    @Test("Session-specific display log survives chunk boundaries and ignores unrelated IDs")
    func display() throws {
        var log = VirtualDisplayLog()
        #expect(log.feed("New display: x (id=31)\n[server] INFO: New display: 720x1280/300 (id=0)\n") == nil)
        #expect(log.feed("[server] INFO: New dis") == nil)
        #expect(log.feed("play: 720x1280/300 (id=1") == nil)
        #expect(log.feed("25)\n[server] INFO: OK") == 125)
        let copy = try #require(AndroidApp(packageName: "com.demo.client", name: "Demo", isSystem: false, space: work))
        let output = """
        Display #0 (activities from top to bottom):
          topResumedActivity=ActivityRecord{abc u10 com.demo.client/.Main t5}
        Display #23 (activities from top to bottom):
          topResumedActivity=ActivityRecord{def u0 com.demo.client/.Main t6}
        Display #24 (activities from top to bottom):
          topResumedActivity=ActivityRecord{ghi u10 com.demo.client.extra/.Main t7}
        Display #25 (activities from top to bottom):
          topResumedActivity=ActivityRecord{jkl u10 com.demo.client/.Main t8}
        """
        for id in [0, 23, 24, 26] {
            #expect(ADBManager.displayMatch(output, app: copy, display: id) == .missing)
        }
        #expect(ADBManager.displayMatch(output, app: copy, display: 25) == .target)
        #expect(ControlMessage.startApp(copy, forceStop: true).serialize().isEmpty)
    }

    @Test("Provisioning, install-existing, targeted restart and removal never operate on another user's copy")
    func lifecycle() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mc-work-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let exe = directory.appendingPathComponent("mock-adb")
        let log = directory.appendingPathComponent("calls")
        let apk = directory.appendingPathComponent("helper.apk")
        try Data().write(to: apk)
        let script = """
        #!/bin/sh
        cd "\(directory.path)" || exit 1
        shift 2
        echo "$*" >> calls
        case "$*" in
          "-t 9 get-serialno") echo PHONE ;;
          "-t 9 shell am get-current-user") if [ -f switched ]; then echo 7; else echo 0; fi ;;
          "-t 9 shell cmd user list -v")
            echo '0: id=0, name=User, type=full.SYSTEM, flags=FULL (running) (current)'
            if [ -f work ]; then echo '1: id=10, name=Helper, type=profile.MANAGED, flags=PROFILE (parentId=0) (running)'; fi ;;
          "-t 9 shell pm list features")
            if [ -f unsupported ]; then exit 0; fi
            echo feature:android.software.managed_users
            echo feature:android.software.device_admin ;;
          "-t 9 shell dpm list-owners")
            if [ ! -f work ]; then echo 'no owners'; exit 0; fi
            if [ -f other ]; then echo 'User 10: admin=org.other/.Admin,ProfileOwner'; else echo '\(owner)'; fi ;;
          "-t 9 shell am get-started-user-state 10")
            if [ -f locked ]; then echo RUNNING_LOCKED; else echo RUNNING_UNLOCKED; fi ;;
          "-t 9 install -r --user 0 "*helper.apk) echo Success ;;
          "-t 9 install -r --user 10 "*helper.apk)
            if [ -f wrongkey ]; then echo 'Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]' >&2; exit 1; fi
            touch upgraded
            echo Success ;;
          "-t 9 shell am start -W --user 0 -n com.justonetree.metalcast.helper/.MainActivity")
            echo 'Starting: Intent'
            if [ -f error ]; then echo 'Error: Activity class does not exist.' >&2; exit 0; fi
            echo 'Warning: Activity not started, intent has been delivered.' >&2
            echo 'Activity: com.android.managedprovisioning/.preprovisioning.PreProvisioningActivity' ;;
          "-t 9 shell am start -W --user 0 -f 0x18000000 -n com.justonetree.metalcast.helper/.MainActivity")
            echo 'Starting: Intent'
            echo 'Activity: com.justonetree.metalcast.helper/.MainActivity'
            touch work ;;
          "-t 9 shell pm list packages -3 --show-versioncode --user 0"*) echo 'package:com.demo.client versionCode:2' ;;
          "-t 9 shell pm list packages -s --show-versioncode --user 0") echo 'package:android versionCode:34' ;;
          "-t 9 shell pm list packages -3 --show-versioncode --user 10"*)
            if [ -f upgraded ]; then version=2; else version=1; fi
            echo "package:com.justonetree.metalcast.helper versionCode:$version"
            echo 'package:com.demo.client.extra versionCode:2'
            if [ -f copy ]; then echo 'package:com.demo.client versionCode:2'; fi ;;
          "-t 9 shell pm install-existing --user 10 --wait com.demo.client") touch copy ;;
          "-t 9 shell cmd package query-activities --components --user 10 "*"category.INFO"*) echo 'com.demo.client/.Main' ;;
          "-t 9 shell cmd package query-activities --components --user 0 "*"category.LEANBACK_LAUNCHER"*) echo 'com.demo.client/.TV' ;;
          "-t 9 shell cmd package query-activities "*) echo 'com.demo.client.extra/.WrongPackage' ;;
          "-t 9 shell am start --user 0 --display 27 "*"category.LEANBACK_LAUNCHER"*"-n 'com.demo.client/.TV'") echo 'Starting: Intent' ;;
          "-t 9 shell am force-stop --user 10 com.demo.client") exit 0 ;;
          "-t 9 shell am start --user 10 --display 25 "*"-n 'com.demo.client/.Main'") echo 'Starting: Intent' ;;
          "-t 9 shell dumpsys activity activities"*)
            echo 'Display #27 (activities from top to bottom):'
            echo '  topResumedActivity=ActivityRecord{jkl u0 com.demo.client/.TV t9}'
            echo 'Display #25 (activities from top to bottom):'
            echo '  topResumedActivity=ActivityRecord{jkl u10 com.demo.client/.Main t8}' ;;
          "-t 9 shell pm uninstall --user 10 com.demo.client") echo Success ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let service = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let phone = ADBDevice(serial: "PHONE", state: .device, transportId: "9")
        let original = try #require(AndroidApp(packageName: "com.demo.client", name: "Demo", isSystem: false, versionCode: "2"))
        let unsupported = directory.appendingPathComponent("unsupported")
        try Data().write(to: unsupported)
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.setUpProfile(apk), on: phone, user: 0)
        }
        try FileManager.default.removeItem(at: unsupported)
        let switched = directory.appendingPathComponent("switched")
        try Data().write(to: switched)
        for restart in [false, true] {
            await #expect(throws: ADBError.self) {
                try await service.launchInstance(original, on: phone, display: 27, restart: restart)
            }
        }
        await #expect(throws: ADBError.self) {
            try await service.installApk(serial: "PHONE", transportId: "9", apkPath: apk.path, user: 0)
        }
        let blocked = try String(contentsOf: log, encoding: .utf8)
        #expect(!blocked.contains(" install ") && !blocked.contains("am start ") && !blocked.contains("force-stop"))
        try FileManager.default.removeItem(at: switched)
        try await service.launchInstance(original, on: phone, display: 27, restart: false)
        let error = directory.appendingPathComponent("error")
        try Data().write(to: error)
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.setUpProfile(apk), on: phone, user: 0)
        }
        try FileManager.default.removeItem(at: error)
        try await service.changePackage(.setUpProfile(apk), on: phone, user: 0)
        #expect(try await service.profileReady(on: phone, parent: 0))
        try await service.changePackage(.createCopy(original, target: work), on: phone, user: 0)
        let listing = try await service.appCatalog(on: phone, serverPath: nil)
        #expect(listing.profile == .ready(work) && listing.helperVersion == 1)
        let wrongKey = directory.appendingPathComponent("wrongkey")
        try Data().write(to: wrongKey)
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.updateHelper(apk, target: work, version: 2), on: phone, user: 0)
        }
        try FileManager.default.removeItem(at: wrongKey)
        try await service.changePackage(.updateHelper(apk, target: work, version: 2), on: phone, user: 0)
        for version in [1, 2] {
            await #expect(throws: ADBError.self) {
                try await service.changePackage(.updateHelper(apk, target: work, version: version), on: phone, user: 0)
            }
        }
        #expect(listing.copyExists(for: original))
        let copy = try #require(listing.apps.first { $0.packageName == original.packageName && $0.space == work })
        #expect(copy.canLaunch && copy.id != original.id)
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.createCopy(original, target: work), on: phone, user: 0)
        }
        await #expect(throws: ADBError.self) {
            try await service.launchInstance(copy, on: phone, display: 0, restart: true)
        }
        try await service.launchInstance(copy, on: phone, display: 25, restart: true)
        let live = try await service.inspectProjection(on: phone, app: copy, display: 25)
        #expect(live.user == 10 && live.unlocked == true && live.targetVisible == true)
        let wrongUser = try await service.inspectProjection(on: phone, app: copy, display: 27)
        #expect(wrongUser.targetVisible == false)
        try await service.changePackage(.uninstall(copy), on: phone, user: 0)
        for file in ["locked", "other"] {
            try Data().write(to: directory.appendingPathComponent(file))
            let dormant = try await service.inspectProjection(on: phone, app: copy, display: 25)
            #expect(dormant.unlocked == false && dormant.targetVisible == nil)
            await #expect(throws: ADBError.self) {
                try await service.changePackage(.uninstall(copy), on: phone, user: 0)
            }
            await #expect(throws: ADBError.self) {
                try await service.launchInstance(copy, on: phone, display: 25, restart: true)
            }
        }
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(calls.filter { $0.contains("-f 0x18000000") }.count == 1)
        #expect(calls.filter { $0.contains("install -r --user 10") }.count == 2)
        #expect(calls.contains { $0.contains("am start --user 10 --display 25") && $0.contains("category.INFO") })
        #expect(calls.filter { $0.contains("force-stop") } == ["-t 9 shell am force-stop --user 10 com.demo.client"])
        #expect(calls.filter { $0.contains("uninstall") } == ["-t 9 shell pm uninstall --user 10 com.demo.client"])
        #expect(calls.filter { $0.contains("install-existing") }.count == 1)
        #expect(!calls.contains { $0.contains("remove-user") || $0.contains("switch-user") })
    }
}
