import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Independent app projection settings and local cleanup")
struct ProjectionSettingsTests {
    let phone = ADBDevice(serial: "10.0.0.1:5555", state: .device, transportId: "9")
    let offline = ADBDevice(serial: "10.0.0.1:555", state: .offline)
    let main = AndroidApp(packageName: "com.demo.client", name: "Game", isSystem: false)!
    let clone = AndroidApp(packageName: "com.demo.client", name: "Game", isSystem: false, space: .muMu(user: 10))!
    let orphan = AndroidApp(packageName: "com.demo.old", name: "Old", isSystem: false)!
    let saved = AppMirrorOverrides(resolution: 0, fps: 0, codec: "h265", nativeDisplay: false, closePolicy: .ask)

    private func withDevice(_ test: (SessionManager, URL) async throws -> Void) async throws {
        let suite = "MetalCast.Cleanup.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let exe = dir.appendingPathComponent("mock-adb")
        let script = #"""
        #!/bin/sh
        cd "\#(dir.path)" || exit 1
        shift 2
        case "$*" in
          "devices -l")
            if [ -f broken ]; then echo 'unavailable'; exit 0; fi
            echo 'List of devices attached'
            echo '10.0.0.1:5555 device transport_id:9'
            if [ -f returned ]; then echo '10.0.0.1:555 unauthorized transport_id:10'; fi
            exit 0 ;;
          "-t 9 get-serialno") echo '10.0.0.1:5555' ;;
          "-t 9 shell am get-current-user") echo 0 ;;
          "-t 9 shell cmd user list -v")
            if [ -f short ]; then echo '3 users:'; else echo '2 users:'; fi
            echo '0: id=0, name=Owner, flags=FULL (running) (current)'
            echo '1: id=10, name=nemu_multi_user_10, flags=FULL|INITIALIZED (running)' ;;
          "-t 9 shell pm path --user 0 com.netease.mumu.cloner")
            echo 'package:/system/priv-app/nemu-cloner/nemu-cloner.apk' ;;
          "-t 9 shell dumpsys user"*)
            echo 'UserInfo{10:nemu_multi_user_10:410} serialNo=10 isPrimary=false'
            echo 'Type: android.os.usertype.full.SECONDARY' ;;
          "-t 9 shell am get-started-user-state 10")
            if [ -f locked ]; then echo RUNNING_LOCKED; else echo RUNNING_UNLOCKED; fi ;;
          "-t 9 shell pm list packages --user 0")
            if [ -e partial ]; then echo 'service error'; exit 0; fi
            echo package:android
            echo package:com.demo.client
            echo package:com.demo.old.sibling
            if [ -f installed ]; then echo package:com.demo.old; fi ;;
          "-t 9 shell pm list packages --user 10") echo package:android ;;
          "-t 9 shell pm path --user 0 com.demo.old")
            if [ -f hidden ]; then echo 'package:/data/app/base.apk'; else exit 1; fi ;;
          "-t 9 shell pm path --user 10 com.demo.client") exit 1 ;;
          *) echo "$*" >> unexpected; exit 1 ;;
        esac
        """#
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let session = SessionManager(defaults: defaults, appService: adb) { _ in }
        session.applyDeviceList([phone], generation: 7)
        try await test(session, dir)
        await session.stopAllAndAwaitCleanup()
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("unexpected").path))
    }

    @Test("Only overridden fields persist, including 0, and a video preset cannot change a saved close policy")
    func inheritance() async throws {
        try await withDevice { manager, _ in
            let store = manager.preferences
            var base = AppMirrorOptions()
            base.applyPreset(.balanced)
            store.saveAppOptions(base, for: nil)
            store.saveOverrides(saved, for: main, on: phone)
            let inherited = manager.appOptions(for: phone, app: main)
            #expect(inherited.selectedResolution == 0 && inherited.selectedFps == 0)
            #expect(inherited.selectedBitrate == 16_000_000 && inherited.selectedCodec == "h265")
            #expect(manager.appOptions(for: phone, app: clone) == base)
            #expect(manager.appOptions(for: offline, app: main) == base)
            base.applyPreset(.multiWindow)
            store.saveAppOptions(base, for: phone)
            let updatedOptions = manager.appOptions(for: phone, app: main)
            #expect(!updatedOptions.preferMuMuNativeDisplay && updatedOptions.closePolicy == .ask)
            #expect(manager.appOptions(for: phone, app: main).selectedBitrate == 8_000_000)
            let updated = try #require(AndroidApp(packageName: main.packageName, name: "Updated", isSystem: false, versionCode: "2"))
            #expect(manager.overrides(for: updated, on: phone) == saved)
            var preset = saved
            preset.applyPreset(.smooth)
            #expect(preset.closePolicy == .ask && preset.nativeDisplay == false && preset.fps == 120)
        }
    }

    @Test("Old and new settings default to manual paste, explicit opt-outs survive reconnect")
    func inputPersistence() async throws {
        try await withDevice { manager, _ in
            let store = manager.preferences
            let old = Data(#"{"selectedResolution":1080,"selectedFps":60,"selectedBitrate":16000000,"selectedCodec":"h265","preferMuMuNativeDisplay":false,"savedClosePolicy":"ask"}"#.utf8)
            store.defaults.set(old, forKey: MirrorPreferenceStore.appPrefix + "device." + phone.serial)
            var base = store.loadAppOptions(for: phone)
            #expect(base.allowClipboardPaste && base.closePolicy == .ask && base.selectedFps == 60)
            #expect(store.loadAppOptions(for: offline).allowClipboardPaste)
            var disabled = AppMirrorOptions()
            disabled.allowClipboardPaste = false
            store.saveAppOptions(disabled, for: offline)
            base.applyPreset(.smooth)
            manager.updateAppOptions(base, for: phone)
            store.saveOverrides(.init(allowClipboardPaste: false), for: clone, on: phone)
            let reopened = SessionManager(defaults: store.defaults) { _ in }
            let next = ADBDevice(serial: phone.serial, state: .device, transportId: "22")
            reopened.applyDeviceList([next], generation: 3)
            #expect(reopened.appOptions.allowClipboardPaste && reopened.appOptions.qualityPreset == .smooth)
            #expect(reopened.appOptions(for: next, app: main).allowClipboardPaste)
            #expect(!reopened.appOptions(for: next, app: clone).allowClipboardPaste)
            #expect(!reopened.appOptions(for: offline, app: main).allowClipboardPaste)
            reopened.startOrFocus(device: next, projection: AppProjection(app: clone, allowClipboardPaste: true))
            #expect(reopened.session(for: next, app: clone)?.projection?.allowClipboardPaste == false)
            await reopened.stopAllAndAwaitCleanup()
        }
    }

    @Test("Scan is read-only. Cleanup removes only the selected offline device, missing packages and layout keys")
    func cleanSelected() async throws {
        try await withDevice { manager, _ in
            let store = manager.preferences
            store.saveAppOptions(.init(), for: nil)
            store.save(.init(), for: offline)
            store.saveAppOptions(.init(), for: offline)
            store.saveOverrides(saved, for: main, on: offline)
            for app in [main, clone, orphan] { store.saveOverrides(saved, for: app, on: phone) }
            manager.setCopyAlias("Copy", for: clone, on: phone)
            let recentKey = MirrorPreferenceStore.recentPrefix + phone.serial
            store.defaults.set([main.id, orphan.id, clone.id], forKey: recentKey)
            let old = MirrorLayoutKey.keys(offline.serial, appID: main.id)[0]
            let original = MirrorLayoutKey.keys(phone.serial, appID: main.id)[0]
            let copy = MirrorLayoutKey.keys(phone.serial, appID: clone.id)[0]
            for key in [old, original, copy, MirrorLayoutKey.width] { store.defaults.set(300, forKey: key) }
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.count == 3 && plan.skipped.isEmpty)
            #expect(store.hasCustomOptions(for: offline) && manager.overrides(for: clone, on: phone) == saved)
            let done = try await manager.cleanProjectionSettings(plan.items.filter { $0.id.appID != orphan.id })
            #expect(done == 2 && store.hasGlobalDefaultAppOptions)
            #expect(!store.hasCustomOptions(for: offline) && !store.hasCustomAppOptions(for: offline))
            #expect(store.defaults.object(forKey: old) == nil && store.defaults.object(forKey: copy) == nil)
            #expect(store.defaults.integer(forKey: original) == 300 && store.defaults.integer(forKey: MirrorLayoutKey.width) == 300)
            #expect(manager.overrides(for: clone, on: phone).isEmpty && manager.copyAlias(for: clone, on: phone) == nil)
            #expect(manager.overrides(for: orphan, on: phone) == saved && manager.overrides(for: main, on: phone) == saved)
            #expect(manager.recentAppIDs(for: phone) == [main.id, orphan.id])
        }
    }

    @Test("Recheck protects reconnected devices, reinstalled packages, new edits, running sessions and locked users")
    func recheck() async throws {
        try await withDevice { manager, dir in
            let store = manager.preferences
            store.saveAppOptions(.init(), for: offline)
            store.saveOverrides(saved, for: orphan, on: phone)
            store.saveOverrides(saved, for: clone, on: phone)
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.count == 3)
            for name in ["locked", "returned", "installed"] { try Data().write(to: dir.appendingPathComponent(name)) }
            let count = try await manager.cleanProjectionSettings(plan.items)
            #expect(count == 0)
            try FileManager.default.removeItem(at: dir.appendingPathComponent("installed"))
            store.saveOverrides(.init(fps: 60), for: orphan, on: phone)
            let updated = try await manager.cleanProjectionSettings(plan.items)
            #expect(updated == 0)
            manager.startOrFocus(device: phone, projection: AppProjection(app: orphan))
            let filtered = try await manager.scanProjectionSettings()
            #expect(filtered.items.isEmpty && filtered.skipped.contains(phone.serial))
            #expect(store.hasCustomAppOptions(for: offline) && !manager.overrides(for: clone, on: phone).isEmpty)
        }
    }

    @Test("Only positively identified user replacements are purged. Partial lists and hidden apps are protected")
    func retiredProfile() async throws {
        try await withDevice { manager, dir in
            let store = manager.preferences
            let copy = try #require(AndroidApp(packageName: main.packageName, name: main.name, isSystem: false,
                                               space: .work(user: 11, parent: 0)))
            store.saveOverrides(saved, for: copy, on: phone, profileSerial: 42)
            #expect(store.replacedProfiles(on: phone, serials: [:]).isEmpty)
            #expect(store.replacedProfiles(on: phone, serials: [11: 42]).isEmpty)
            #expect(store.replacedProfiles(on: phone, serials: [11: 47]) == [copy.id])
            let layout = MirrorLayoutKey.keys(phone.serial, appID: orphan.id)[0]
            store.defaults.set(12, forKey: layout)
            let plan = try await manager.scanProjectionSettings()
            #expect(Set(plan.items.compactMap { $0.id.appID }) == [copy.id, orphan.id])
            for name in ["short", "hidden"] { try Data().write(to: dir.appendingPathComponent(name)) }
            let retained = try await manager.cleanProjectionSettings(plan.items)
            #expect(retained == 0 && store.defaults.integer(forKey: layout) == 12)
            try FileManager.default.removeItem(at: dir.appendingPathComponent("short"))
            let cleaned = try await manager.cleanProjectionSettings(plan.items)
            #expect(cleaned == 1 && store.defaults.integer(forKey: layout) == 12)
            #expect(manager.overrides(for: copy, on: phone).isEmpty)
            manager.setCopyAlias("Retired", for: copy, on: phone)
            let aliases = try await manager.scanProjectionSettings()
            #expect(aliases.items.count == 1 && aliases.items.first?.id.appID == copy.id)
        }
    }

    @Test("Malformed package or device output cannot be used to erase preferences")
    func badScan() async throws {
        try await withDevice { manager, dir in
            manager.preferences.saveOverrides(saved, for: main, on: phone)
            try Data().write(to: dir.appendingPathComponent("partial"))
            let scan = try await manager.scanProjectionSettings()
            #expect(scan.items.isEmpty && scan.skipped.contains(phone.serial))
            try Data().write(to: dir.appendingPathComponent("broken"))
            await #expect(throws: ADBError.self) { try await manager.scanProjectionSettings() }
            #expect(manager.overrides(for: main, on: phone) == saved)
        }
    }
}
