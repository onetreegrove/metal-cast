import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Full-device projection settings and local cleanup")
struct ProjectionSettingsTests {
    let phone = ADBDevice(serial: "10.0.0.1:5555", state: .device, transportId: "9")
    let offline = ADBDevice(serial: "10.0.0.1:555", state: .offline)
    let clone = AndroidApp(packageName: "com.demo.client", name: "Game", isSystem: false, space: .work(user: 10, parent: 0))!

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

    @Test("Scan is read-only. Cleanup removes only selected offline devices, layout keys and copy aliases")
    func cleanSelected() async throws {
        try await withDevice { manager, _ in
            let store = manager.preferences
            store.save(.init(), for: offline)
            store.save(.init(), for: phone)
            manager.setCopyAlias("Copy", for: clone, on: offline)
            manager.setCopyAlias("PhoneCopy", for: clone, on: phone)
            let oldLayout = MirrorLayoutKey.keys(offline.serial)[0]
            let phoneLayout = MirrorLayoutKey.keys(phone.serial)[0]
            for key in [oldLayout, phoneLayout, MirrorLayoutKey.width] { store.defaults.set(300, forKey: key) }

            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.map(\.id) == [offline.serial])
            #expect(store.hasCustomOptions(for: offline))

            let done = try await manager.cleanProjectionSettings(plan.items)
            #expect(done == 1)
            #expect(!store.hasCustomOptions(for: offline) && store.hasCustomOptions(for: phone))
            #expect(store.defaults.object(forKey: oldLayout) == nil)
            #expect(store.defaults.integer(forKey: phoneLayout) == 300 && store.defaults.integer(forKey: MirrorLayoutKey.width) == 300)
            #expect(manager.copyAlias(for: clone, on: offline) == nil && manager.copyAlias(for: clone, on: phone) == "PhoneCopy")
        }
    }

    @Test("Recheck protects reconnected devices")
    func recheck() async throws {
        try await withDevice { manager, dir in
            let store = manager.preferences
            store.save(.init(), for: offline)
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.count == 1)
            try Data().write(to: dir.appendingPathComponent("returned"))
            let count = try await manager.cleanProjectionSettings(plan.items)
            #expect(count == 0)
            #expect(store.hasCustomOptions(for: offline))
        }
    }

    @Test("Incomplete device list output cannot be used to erase preferences")
    func badScan() async throws {
        try await withDevice { manager, dir in
            manager.preferences.save(.init(), for: offline)
            try Data().write(to: dir.appendingPathComponent("broken"))
            await #expect(throws: ADBError.self) { try await manager.scanProjectionSettings() }
            #expect(manager.preferences.hasCustomOptions(for: offline))
        }
    }
}

extension ProjectionSettingsTests {
    @Test func aliasOwnershipUsesWholeSerial() async throws {
        try await withDevice { manager, _ in
            let store = manager.preferences
            let prefix = ADBDevice(serial: "10.0", state: .offline)
            manager.setCopyAlias("offline", for: clone, on: prefix)
            manager.setCopyAlias("online", for: clone, on: phone)
            let plan = try await manager.scanProjectionSettings(only: [prefix.serial])
            #expect(try await manager.cleanProjectionSettings(plan.items) == 1)
            #expect(manager.copyAlias(for: clone, on: phone) == "online")
            #expect(manager.copyAlias(for: clone, on: prefix) == nil)
            #expect(store.projectionIndex().contains(phone.serial))
        }
    }
}

extension ProjectionSettingsTests {
    @Test("Last online records survive restart, preserve model, and ignore pending devices")
    func historyTransitions() async throws {
        try await withDevice { manager, _ in
            let model = ADBDevice(serial: offline.serial, state: .device, model: "Demo", transportId: "12")
            let history = manager.deviceHistory
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            history.update(from: [], to: [offline], now: start)
            #expect(history.record(for: offline.serial) == nil)
            history.update(from: [offline], to: [model], now: start)
            history.update(from: [model], to: [model], now: start.addingTimeInterval(20))
            #expect(history.record(for: offline.serial)?.lastOnline == start)
            let end = start.addingTimeInterval(90)
            history.update(from: [model], to: [offline], now: end)
            let restored = DeviceHistoryStore(defaults: manager.preferences.defaults)
            #expect(restored.record(for: offline.serial) == .init(model: "Demo", lastOnline: end))
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.map(\.title) == ["Demo"])
            #expect(plan.items.first?.detail == "设备历史")
            #expect(try await manager.cleanProjectionSettings(plan.items) == 1)
            #expect(restored.record(for: offline.serial) == nil)
        }
    }

    @Test("Age filters exclude unknown timestamps and respect strict day boundaries")
    func filterHistory() async throws {
        try await withDevice { manager, _ in
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            for days in [7, 8, 30, 31, 90, 91] {
                let device = ADBDevice(serial: "age-\(days)", state: .device)
                manager.deviceHistory.update(from: [], to: [device], now: now.addingTimeInterval(-Double(days) * 86400))
            }
            manager.preferences.save(.init(), for: offline)
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.filtered(days: 0, now: now).count == 7)
            #expect(plan.filtered(days: 7, now: now).count == 5)
            #expect(plan.filtered(days: 30, now: now).map(\.id) == ["age-91", "age-90", "age-31"])
            let chosen = plan.filtered(days: 90, now: now)
            #expect(chosen.map(\.id) == ["age-91"])
            #expect(try await manager.cleanProjectionSettings(chosen) == 1)
            #expect(manager.preferences.hasCustomOptions(for: offline))
            #expect(manager.deviceHistory.record(for: "age-90") != nil)
        }
    }

    @Test("Preview lists actual categories and a late history or layout change protects the whole record")
    func changedSnapshot() async throws {
        try await withDevice { manager, _ in
            let store = manager.preferences
            let pinnedKey = MirrorLayoutKey.pinnedApps + "." + offline.serial
            store.defaults.set(["demo"], forKey: pinnedKey)
            store.setProtection(true, serial: offline.serial)
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.first?.detail == "只读设置 · 置顶应用")
            manager.deviceHistory.update(from: [], to: [ADBDevice(serial: offline.serial, state: .device)])
            #expect(try await manager.cleanProjectionSettings(plan.items) == 0)
            let fresh = try await manager.scanProjectionSettings()
            store.defaults.set(["other"], forKey: pinnedKey)
            #expect(try await manager.cleanProjectionSettings(fresh.items) == 0)
            #expect(store.protected(offline.serial))
            let final = try await manager.scanProjectionSettings()
            #expect(try await manager.cleanProjectionSettings(final.items) == 1)
            #expect(store.defaults.object(forKey: pinnedKey) == nil)
            #expect(manager.deviceHistory.record(for: offline.serial) == nil)
            #expect(manager.deviceHistory.record(for: phone.serial) != nil)
        }
    }
}
