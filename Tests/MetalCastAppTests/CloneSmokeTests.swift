import AppKit
@testable import MetalCastCore
import Testing
@testable import MetalCastApp

/// Run only against a disposable, provisioned emulator containing the bundled test fixture.
@MainActor
struct CloneSmokeTests {
    @Test("Create two copies, route taps, restart only the work copy and remove only its package",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_CLONE_EMULATOR"] != nil))
    func liveAppClone() async throws {
        _ = NSApplication.shared
        let serial = try #require(ProcessInfo.processInfo.environment["METALCAST_CLONE_EMULATOR"])
        try #require(serial.hasPrefix("emulator-"))
        let managerID = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: managerID))
        defer { defaults.removePersistentDomain(forName: managerID) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false) }
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.serial == serial && $0.state == .device })
        let transport = try #require(device.transportId)
        func shell(_ command: String) async throws -> String {
            let response = try await ADBProcessRunner.shared.run(args: ["-t", transport, "shell", command], timeout: 12)
            return response.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let avd = try await shell("getprop ro.boot.qemu.avd_name")
        try #require(avd == "MetalCastProbe")
        manager.selectedDevice = device
        manager.options = MirrorLaunchOptions(selectedResolution: 720, selectedFps: 30, selectedBitrate: 4_000_000)
        let name = "com.justonetree.metalcast.probe"
        let initial = try await manager.catalog(for: device, refresh: true)
        guard case .ready(let work) = initial.profile else {
            Issue.record("Helper not ready: \(initial.profile)")
            return
        }
        let main = try #require(initial.apps.first { $0.packageName == name && $0.space == .personal(0) })
        try #require(!initial.copyExists(for: main), "Use a clean emulator without an existing test copy")
        try await manager.changePackage(.createCopy(main, target: work), on: device, user: initial.user)
        let list = try await manager.catalog(for: device, refresh: true)
        let copy = try #require(list.apps.first { $0.packageName == name && $0.space == work })
        let model = AppManagerModel(device: device, session: manager)
        model.refresh(force: false)
        let loadDeadline = ContinuousClock.now + .seconds(5)
        while model.loading && ContinuousClock.now < loadDeadline { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.canChange)
        func start(_ app: AndroidApp) async throws -> MirrorSession {
            try #require(manager.saveOverrides(.init(allowClipboardPaste: true), for: app,
                                               on: device, expectedGeneration: manager.generation))
            model.launch(app)
            let stream = try #require(manager.session(for: device, app: app))
            let end = ContinuousClock.now + .seconds(45)
            while stream.isCurrent && !stream.isStreaming && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(100))
            }
            if !stream.isStreaming { await stream.cleanupTask?.value }
            try #require(stream.isStreaming, "Instance startup failed: \(manager.failures)")
            return stream
        }
        func tap(_ stream: MirrorSession, y: CGFloat = 640) async throws {
            let input = try #require(stream.mirrorWindowController?.mtkView.inputController)
            let point = CGPoint(x: 360, y: y)
            let size = CGSize(width: 720, height: 1280)
            input.handleMouseDown(at: point, in: size)
            try await Task.sleep(for: .milliseconds(90))
            input.handleMouseUp(at: point, in: size)
            try await Task.sleep(for: .milliseconds(450))
        }
        func count(_ user: Int) async throws -> Int {
            let result = try await shell("logcat -d -s CloneProbe:I | grep -F 'UserHandle{\(user)} count=' | tail -1")
            return try #require(Int(result.components(separatedBy: "count=").last ?? ""))
        }
        func inputMarker(_ user: Int) async throws -> String {
            try await shell("logcat -d -s CloneProbe:I | grep -F 'UserHandle{\(user)} input=' | tail -1")
        }
        func typeChinese(_ text: String, in stream: MirrorSession) async throws {
            try await tap(stream, y: 1070)
            let user = try #require(stream.projection?.app.space.user)
            let login = try await shell("dumpsys activity activities | grep topResumedActivity")
            try #require(login.contains(" u\(user) \(name)/.Probe$Login "))
            let view = try #require(stream.mirrorWindowController?.mtkView)
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(450))
            view.inputController.sendKeycode(66)
            try await Task.sleep(for: .milliseconds(750))
            let returned = try await shell("dumpsys activity activities | grep topResumedActivity")
            try #require(returned.contains(" u\(user) \(name)/.Probe "))
        }
        do {
            let personal = try await start(main)
            let clone = try await start(copy)
            let display = try #require(clone.displayID)
            try #require(personal.displayID != display && display > 0 && personal.isStreaming)
            manager.setCopyAlias("备用账号", for: copy, on: device)
            #expect(clone.mirrorWindowController?.window?.title.contains("备用账号") == true)
            #expect(personal.mirrorWindowController?.window?.title.contains("备用账号") == false)
            manager.setCopyAlias(nil, for: copy, on: device)
            #expect(clone.mirrorWindowController?.window?.title.hasPrefix(copy.title) == true)
            try await Task.sleep(for: .seconds(7))
            let dialog = try await shell("dumpsys activity activities | grep -E '^Display #|topResumedActivity=|mResumedActivity:|Hist +#[0-9]+: ActivityRecord'")
            guard case .permissionController = ADBManager.displayMatch(dialog, app: copy, display: display) else {
                Issue.record("Missing or misidentified first-launch permission request: \(dialog)")
                await manager.stopAllAndAwaitCleanup(timeout: 10)
                return
            }
            try #require(clone.canControl)
            clone.mirrorWindowController?.mtkView.inputController.sendBack()
            try await Task.sleep(for: .milliseconds(800))
            let before = try await count(0)
            let second = try await count(work.user)
            try await tap(personal)
            #expect(try await count(0) == before + 1)
            #expect(try await count(work.user) == second)
            try await tap(clone)
            try await tap(clone)
            #expect(try await count(work.user) == second + 2)
            let oldPersonal = try await inputMarker(0)
            let oldWork = try await inputMarker(work.user)
            try await typeChinese("个人测试", in: personal)
            #expect(try await inputMarker(0) != oldPersonal)
            #expect(try await inputMarker(work.user) == oldWork)
            #expect(try await inputMarker(0).hasSuffix("input=personal"))
            try await typeChinese("分身测试", in: clone)
            #expect(try await inputMarker(work.user) != oldWork)
            #expect(try await inputMarker(work.user).hasSuffix("input=work"))
            #expect(try await inputMarker(0).hasSuffix("input=personal"))
            if let helper = BundledHelper.current, let version = list.helperVersion, version < helper.version {
                try await manager.changePackage(.updateHelper(helper.apk, target: work, version: helper.version),
                                                on: device, user: initial.user)
                let upgraded = try await manager.catalog(for: device, refresh: true)
                #expect(upgraded.profile == .ready(work) && upgraded.helperVersion == helper.version)
                #expect(upgraded.copyExists(for: main))
            }
            let pids = try await shell("pidof \(name)")
            clone.openConfirmedInstance(restart: true)
            try #require(!clone.canControl)
            let restartDeadline = ContinuousClock.now + .seconds(20)
            while clone.isCurrent && !clone.canControl && ContinuousClock.now < restartDeadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            try #require(clone.canControl && clone.displayID == display)
            let after = try await shell("pidof \(name)")
            #expect(pids.split(separator: " ").count == 2 && after.split(separator: " ").count == 2)
            #expect(Set(pids.split(separator: " ")).intersection(after.split(separator: " ")).count == 1)
            #expect(try await count(work.user) == second + 2)
            try await manager.changePackage(.uninstall(copy), on: device, user: 0)
            let remaining = try await manager.catalog(for: device, refresh: true)
            #expect(remaining.apps.contains { $0.id == main.id })
            #expect(!remaining.apps.contains { $0.id == copy.id })
            try #require(personal.isStreaming && !clone.isCurrent)
            try await tap(personal)
            #expect(try await count(0) == before + 2)
        } catch {
            await manager.stopAllAndAwaitCleanup(timeout: 10)
            throw error
        }
        await manager.stopAllAndAwaitCleanup(timeout: 10)
        #expect(manager.sessions.isEmpty)
    }
}
