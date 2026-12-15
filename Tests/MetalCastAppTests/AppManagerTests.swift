import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("App manager workflow")
struct AppManagerTests {
    @Test("An open manager stays bound to its phone and uninstall only closes the matching window")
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
          "-t 42 shell am get-current-user") echo 0 ;;
          "-t 42 shell getprop ro.build.version.sdk") echo 34 ;;
          "-t 42 push "*|"-t 42 shell rm "*) exit 0 ;;
          "-t 42 shell CLASSPATH="*"list_apps=true")
            echo '[server] INFO: List of apps:'
            printf ' - %-30s %s\\n' 'Notes' 'com.demo.notes'
            printf ' * %-30s %s\\n' 'Settings' 'com.android.settings' ;;
          "-t 42 shell pm list packages -s --show-versioncode --user 0")
            echo 'package:com.android.settings versionCode:34'
            echo 'package:com.android.provider versionCode:33' ;;
          "-t 42 shell pm list packages -3 --show-versioncode --user 0"*)
            if [ ! -e "\(dir.path)/uninstalled" ]; then echo 'package:com.demo.notes versionCode:11'; fi ;;
          "-t 42 shell pm uninstall --user 0 com.demo.notes")
            touch "\(dir.path)/uninstalled" && echo Success ;;
          "-t 42 install -r "*"sample.apk")
            sleep 0.25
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
        let model = AppManagerModel(device: a, session: manager)
        manager.selectedDevice = b
        manager.startOrFocus(device: b)
        model.refresh()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let catalog = try #require(model.catalog, "Catalog failed: \(model.message)")
        let notes = try #require(catalog.apps.first { $0.name == "Notes" })
        let settings = try #require(catalog.apps.first { $0.name == "Settings" })
        let hidden = try #require(catalog.apps.first { !$0.canLaunch })
        model.allowPaste = true
        model.launch(hidden)
        model.launch(notes)
        model.launch(settings)
        let target = try #require(manager.session(for: a, app: notes))
        let sibling = try #require(manager.session(for: a, app: settings))
        #expect(manager.sessions(for: a).count == 2)
        #expect(target.projection?.allowClipboardPaste == true && sibling.projection?.allowClipboardPaste == false)
        defaults.set([notes.id, settings.id], forKey: "MetalCast.RecentApps." + a.serial)
        // Simulate a legacy drop still in flight. The app manager must refuse the
        // competing uninstall before it even starts to tear down the target.
        let file = dir.appendingPathComponent("sample.apk")
        let install = Task { try await manager.installDroppedAPK(file, on: a) }
        let startDeadline = ContinuousClock.now + .seconds(2)
        while manager.packageOperations.isEmpty && ContinuousClock.now < startDeadline { await Task.yield() }
        try #require(!model.canChange && manager.packageOperations == [a.id])
        do {
            try await manager.changePackage(.uninstall(notes), on: a, user: catalog.user)
            Issue.record("Concurrent uninstall was accepted")
        } catch is ADBError {
            #expect(target.isCurrent)
        }
        try await install.value
        #expect(model.canChange)
        try await manager.changePackage(.uninstall(notes), on: a, user: catalog.user)
        #expect(!target.isCurrent && sibling.isCurrent && manager.session(for: b)?.isCurrent == true)
        #expect(manager.recentAppIDs(for: a) == [settings.id])
        #expect(manager.packageOperations.isEmpty)
        let updated = try await manager.catalog(for: a, refresh: false)
        #expect(!updated.apps.contains { $0.id == notes.id })
        await manager.stopAllAndAwaitCleanup()
    }
}
