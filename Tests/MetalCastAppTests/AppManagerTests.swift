import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("App manager workflow")
struct AppManagerTests {
    @Test("An open manager stays bound to its phone, handles concurrent APK installs, and clears aliases on uninstall")
    func manageWhileAnotherDeviceIsSelected() async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let exe = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        shift 2
        case "$*" in
          "-t 42 get-serialno") echo SERIAL ;;
          "-t 42 shell am get-current-user")
            if [ -e "\(dir.path)/changed-user" ]; then echo 11; else echo 0; fi ;;
          "-t 42 shell pm list packages "*"--user 11") echo 'package:com.other.client versionCode:4' ;;
          "-t 42 shell cmd package query-activities --components --user 11 "*) echo 'com.other.client/.Other' ;;
          "-t 42 shell cmd user list -v")
            echo '2 users:'
            echo '0: id=0, name=Owner, type=full.SYSTEM, flags=FULL (running)'
            echo '1: id=10, name=Copy, type=profile.CLONE, flags=PROFILE (parentId=0) (running)' ;;
          "-t 42 shell dpm list-owners") echo 'no owners' ;;
          "-t 42 shell pm list features") echo 'feature:android.software.managed_users' ;;
          "-t 42 shell am get-started-user-state 10") echo RUNNING_UNLOCKED ;;
          "-t 42 shell pm list packages -3 --show-versioncode --user 10") echo 'package:com.demo.notes versionCode:11' ;;
          "-t 42 shell cmd package query-activities --components --user 10 "*) echo 'com.demo.notes/.Main' ;;
          "-t 42 shell am start --user "*"-n com.demo.notes/.Main")
            echo "$7" >> "\(dir.path)/opened"
            echo 'Starting: Intent { cmp=com.demo.notes/.Main }' ;;
          "-t 42 shell getprop ro.build.version.sdk") echo 34 ;;
          "-t 42 push "*|"-t 42 shell rm "*) exit 0 ;;
          "-t 42 shell CLASSPATH="*"list_apps=true")
            echo '[server] INFO: List of apps:'
            printf ' - %-30s %s\\n' 'Notes' 'com.demo.notes'
            printf ' * %-30s %s\\n' 'Settings' 'com.android.settings' ;;
          "-t 42 shell cmd package query-activities --components --user 0 "*)
            echo 'com.demo.notes/.Main'
            echo 'com.android.settings/.Settings' ;;
          "-t 42 shell pm list packages -s --show-versioncode --user 0")
            echo 'package:com.android.settings versionCode:34'
            echo 'package:com.android.provider versionCode:33' ;;
          "-t 42 shell pm list packages -3 --show-versioncode --user 0"*)
            if [ ! -e "\(dir.path)/uninstalled" ]; then echo 'package:com.demo.notes versionCode:11'; fi
            if [ -e "\(dir.path)/installed" ]; then echo 'package:com.demo.added versionCode:1'; fi ;;
          "-t 42 shell pm uninstall --user 0 com.demo.notes")
            touch "\(dir.path)/uninstalled" && echo Success ;;
          "-t 42 install -r --user 0 "*"sample.apk")
            sleep 0.25
            touch "\(dir.path)/installed"
            echo Success ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: adb) { _ in }
        let a = ADBDevice(serial: "SERIAL", state: .device, transportId: "42")
        let b = ADBDevice(serial: "OTHER", state: .device, transportId: "43")
        manager.applyDeviceList([a, b], generation: 1)
        let model = manager.appManager(for: a)
        manager.selectedDevice = b
        manager.startOrFocus(device: b)
        model.refresh()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let catalog = try #require(model.catalog, "Catalog failed: \(model.message)")
        let notes = try #require(catalog.apps.first { $0.name == "Notes" })
        let hidden = try #require(catalog.apps.first { !$0.canLaunch })
        let copy = try #require(catalog.apps.first { $0.space == .native(user: 10, parent: 0) })
        let opened = dir.appendingPathComponent("opened")
        await model.open(hidden)
        manager.preferences.setProtection(true, serial: a.serial)
        await model.open(notes)
        #expect(!FileManager.default.fileExists(atPath: opened.path))
        manager.preferences.setProtection(false, serial: a.serial)
        await model.open(notes)
        #expect(!model.hasError && model.openingAppID == nil)
        await model.open(copy)
        #expect(!model.hasError && model.openingAppID == nil)
        #expect(try String(contentsOf: opened, encoding: .utf8) == "0\n10\n")
        manager.startOrFocus(device: a)
        let full = try #require(manager.session(for: a))
        #expect(full.isCurrent && manager.session(for: b)?.isCurrent == true)

        let file = dir.appendingPathComponent("sample.apk")
        try Data().write(to: file)
        let install = Task { try await manager.installDroppedAPK(file, on: a, user: catalog.user) }
        let startDeadline = ContinuousClock.now + .seconds(2)
        while manager.packageOperations.isEmpty && ContinuousClock.now < startDeadline { await Task.yield() }
        try #require(!model.canChange && manager.packageOperations == [a.id])
        do {
            try await manager.changePackage(.uninstall(notes), on: a, user: catalog.user)
            Issue.record("Concurrent uninstall was accepted")
        } catch is ADBError {}
        try await install.value
        let refreshDeadline = ContinuousClock.now + .seconds(5)
        while model.loading && ContinuousClock.now < refreshDeadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.canChange)
        let embedded = manager.appManager(for: a)
        #expect(embedded === model)
        #expect(embedded.catalog?.apps.contains { $0.packageName == "com.demo.added" } == true)

        let outdated = try #require(AndroidApp(packageName: notes.packageName, name: notes.name,
                                               isSystem: false, versionCode: "10"))
        do {
            try await manager.changePackage(.uninstall(outdated), on: a, user: catalog.user)
            Issue.record("Stale uninstall was accepted")
        } catch is ADBError {}

        try await manager.changePackage(.uninstall(notes), on: a, user: catalog.user)
        #expect(full.isCurrent && manager.session(for: b)?.isCurrent == true)
        #expect(manager.packageOperations.isEmpty)
        let updated = try #require(try? await manager.catalog(for: a, refresh: false))
        #expect(!updated.apps.contains { $0.id == notes.id })

        try Data().write(to: dir.appendingPathComponent("changed-user"))
        await model.open(copy)
        #expect(try String(contentsOf: opened, encoding: .utf8) == "0\n10\n")
        let end = ContinuousClock.now + .seconds(5)
        while model.loading && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.catalog?.user == 11)
        #expect(manager.session(for: b)?.isCurrent == true)
        await manager.stopAllAndAwaitCleanup()
    }
}
