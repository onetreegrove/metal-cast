import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Task commands and connection lifetime")
struct TaskSafetyTests {
    let phone = ADBDevice(serial: "A", state: .device, transportId: "7")

    private func fixture(_ body: (SessionManager, TaskSwitcherModel, URL) async throws -> Void) async throws {
        let name = "MetalCast.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let stub = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        cd "\(dir.path)" || exit 1
        echo "$*" >> calls
        case "$*" in
          *get-serialno*) if [ -f replaced ]; then echo B; else echo A; fi ;;
          *dumpsys*)
            echo '__MC_TOP__'
            if [ -f changed ]; then echo 'topResumedActivity=ActivityRecord{a u0 com.example.calendar/.Main}'; \
            elif [ ! -f unknown ]; then echo 'topResumedActivity=ActivityRecord{a u0 com.example.other/.Main}'; fi
            echo '__MC_RECENTS__'
            echo '* Recent #0: Task{a #1 type=standard A=10022:com.example.calendar}'
            echo 'userId=0 mRootProcess=ProcessRecord{a}'
            ;;
          *force-stop*) echo "$*" >> writes ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: stub.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: adb) { _ in }
        manager.applyDeviceList([phone], generation: 1)
        let model = TaskSwitcherModel(device: phone, isReadOnly: false, session: manager, defaults: defaults)
        defer { model.teardown() }
        try await body(manager, model, dir)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test func reusedTransportAndStaleSnapshot() async throws {
        try await fixture { manager, model, dir in
            await model.refreshNow()
            let item = try #require(model.runningItems.first { $0.packageName == "com.example.calendar" })
            let b = ADBDevice(serial: "B", state: .device, transportId: "7")
            let calls = dir.appendingPathComponent("calls")
            let before = try Data(contentsOf: calls)
            model.stop(item)
            manager.applyDeviceList([], generation: 1)
            manager.applySnapshot((2, 5, [b]))
            manager.startOrFocus(device: b)
            #expect(!manager.applySnapshot((2, 4, [phone])))
            #expect(manager.session(for: b)?.isCurrent == true)
            await model.refreshNow()
            model.stop(item)
            model.restart(item)
            model.cleanBackground()
            await Task.yield()
            #expect(model.tasks.isEmpty && !model.canQuery)
            #expect(try Data(contentsOf: calls) == before)
        }
    }

    @Test func changedIdentityBeforeTrackerNotification() async throws {
        try await fixture { _, model, dir in
            try Data().write(to: dir.appendingPathComponent("replaced"))
            await model.refreshNow()
            #expect(model.tasks.isEmpty)
            let calls = try String(contentsOf: dir.appendingPathComponent("calls"))
            #expect(calls.contains("get-serialno") && !calls.contains("dumpsys"))
        }
    }

    @Test func permissionsCancelPendingWrites() async throws {
        try await fixture { manager, model, dir in
            await model.refreshNow()
            let item = try #require(model.runningItems.first { $0.packageName == "com.example.calendar" })
            model.stop(item)
            manager.options.readOnlyMode = true
            #expect(model.isReadOnly)
            model.restart(item)
            model.cleanBackground()
            await Task.yield()
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("writes").path))
            manager.options.readOnlyMode = false
            #expect(!model.isReadOnly)
        }
    }

    @Test(arguments: ["hidden", "new", "unknown", "pinned"])
    func freshGroupCleanup(_ scenario: String) async throws {
        try await fixture { _, model, dir in
            if scenario == "hidden" {
                await model.refreshNow()
                #expect(model.cleanableTasks.count == 1)
                try Data().write(to: dir.appendingPathComponent("changed"))
            } else if scenario == "unknown" {
                try Data().write(to: dir.appendingPathComponent("unknown"))
            } else if scenario == "pinned" {
                model.togglePin("com.example.calendar")
            }
            model.cleanBackground(broadcast: false)
            for _ in 0..<200 where model.isCleaning { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!model.isCleaning)
            let writes = (try? String(contentsOf: dir.appendingPathComponent("writes"))) ?? ""
            #expect(writes.contains("force-stop --user 0 com.example.calendar") == (scenario == "new"))
        }
    }
}
