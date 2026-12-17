import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("MuMu lifecycle with a simulated device")
struct MuMuLifecycleTests {
    private let phone = ADBDevice(serial: "MUMU", state: .device, transportId: "9")
    private let main = AndroidApp(packageName: "com.demo.client", name: "Demo", isSystem: false, versionCode: "2")!

    private func withDevice(_ run: (SessionManager, URL, UserDefaults) async throws -> Void) async throws {
        let suite = "MetalCast.Tests.\(UUID())"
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
          "-t 9 get-serialno") echo MUMU ;;
          "-t 9 shell am get-current-user") echo 0 ;;
          "-t 9 shell getprop ro.build.version.sdk") echo 32 ;;
          "-t 9 shell pm list features") echo feature:android.software.activities_on_secondary_displays ;;
          "-t 9 shell CLASSPATH="*"video_codec="*)
            case "$*" in
              *"new_display="*) echo '[server] INFO: New display: 720x1280/300 (id=12)'; end=closed10 ;;
              *) end=closed0 ;;
            esac
            while [ ! -f "$end" ] && [ ! -f finish ]; do sleep 0.05; done ;;
          "-t 9 shell CLASSPATH="*) echo 'List of apps:' ;;
          "-t 9 reverse "*) exit 0 ;;
          "-t 9 shell am get-started-user-state 10") echo RUNNING_UNLOCKED ;;
          "-t 9 shell am start --user 10 --display 12 "*) echo 'Starting: Intent' ;;
          "-t 9 shell dumpsys activity activities"*)
            echo 'Display #12 (activities from top to bottom):'
            echo '  topResumedActivity=ActivityRecord{abc u10 com.demo.client/.Main t9}' ;;
          "-t 9 push "*|"-t 9 shell rm "*) exit 0 ;;
          "-t 9 shell cmd user list -v")
            echo '2 users:'
            echo '0: id=0, name=Owner, flags=FULL (running) (current)'
            echo '1: id=10, name=nemu_multi_user_10, flags=FULL|INITIALIZED (running)' ;;
          "-t 9 shell pm path --user 0 com.netease.mumu.cloner")
            echo 'package:/system/priv-app/nemu-cloner/nemu-cloner.apk' ;;
          "-t 9 shell dumpsys user"*)
            if [ -f partial ]; then exit 0; fi
            echo 'UserInfo{10:nemu_multi_user_10:410} serialNo=10 isPrimary=false'
            echo 'Type: android.os.usertype.full.SECONDARY' ;;
          "-t 9 shell pm list packages -3 --show-versioncode --user 0"*) echo 'package:com.demo.client versionCode:2' ;;
          "-t 9 shell pm list packages -s --show-versioncode --user 0"*) echo 'package:android versionCode:34' ;;
          "-t 9 shell pm list packages -3 --show-versioncode --user 10"*)
            if [ -f failed ]; then echo retry >> attempts; exit 1; fi
            if [ ! -f deleted ]; then echo 'package:com.demo.client versionCode:2'; fi ;;
          "-t 9 shell dumpsys package com.demo.client"*)
            if [ -f replaced ]; then inode=200; else inode=100; fi
            echo "    User 10: ceDataInode=$inode installed=true" ;;
          "-t 9 shell cmd package query-activities "*) echo 'com.demo.client/.Main' ;;
          "-t 9 shell pm uninstall "*) touch uninstalled; echo Success ;;
          "-t 9 shell am get-current-user;"*)
            echo 0
            if [ ! -f opened ] || [ -f transition ]; then
              echo 'Display #0 (activities from top to bottom):'
              if [ -f transition ]; then mv transition transitioned; fi
              exit 0
            fi
            if [ -f transitioned ]; then id=15; else id=11; fi
            echo "  mBaseDisplayInfo=DisplayInfo{HDMI, displayId $id\", type EXTERNAL, uniqueId \"local:123\", DeviceProductInfo{name=mumuscreen002, data}}"
            echo "Display #$id (activities from top to bottom):"
            if [ -f changed ]; then user=10; else user=0; fi
            echo "  topResumedActivity=ActivityRecord{abc u$user com.demo.client/.Main t8}" ;;
          "-t 9 shell am force-stop --user 0 com.demo.client") echo "$*" >> stopped; touch transition closed0 ;;
          "-t 9 shell am force-stop --user 10 com.demo.client") echo "$*" >> stopped; touch closed10 ;;
          "-t 9 shell am start --user 0 -a "*) touch opened; echo 'Starting: Intent' ;;
          *) exit 1 ;;
        esac
        """#
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let session = SessionManager(defaults: defaults, appService: adb) { _ in }
        session.applyDeviceList([phone], generation: 1)
        do {
            try await run(session, dir, defaults)
        } catch {
            try? Data().write(to: dir.appendingPathComponent("finish"))
            await session.stopAllAndAwaitCleanup()
            throw error
        }
        try Data().write(to: dir.appendingPathComponent("finish"))
        await session.stopAllAndAwaitCleanup()
    }

    private func simulateStream(_ manager: SessionManager, app: AndroidApp,
                                screen: AppProjection.Screen) async throws -> MirrorSession {
        _ = NSApplication.shared
        manager.startOrFocus(device: phone, projection: AppProjection(app: app, screen: screen))
        let mirror = try #require(manager.session(for: phone, app: app))
        await mirror.launch(presentWindow: false, powerOn: false)
        let connection = try #require(mirror.connection, "\(manager.failures)")
        connection.onDeviceName?("Mock", "h264", 720, 1280)
        connection.onControlReady?()
        mirror.receiveFirstFrame()
        let deadline = ContinuousClock.now + .seconds(5)
        while !mirror.isStreaming && mirror.isCurrent && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(mirror.isStreaming, "\(mirror.statusMessage) \(manager.failures)")
        return mirror
    }

    @Test("An explicit close targets only the virtual copy. The original survives until its own window closes",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func closeCopyAndOriginal() async throws {
        try await withDevice { manager, dir, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let original = try await simulateStream(manager, app: main, screen: .muMuNative)
            let clone = try await simulateStream(manager, app: copy, screen: .muMuVirtual)
            manager.appOptions.closePolicy = .ask
            manager.requestAppWindowStop(on: phone, single: clone) { request in
                #expect(!request.batch && request.policy == .ask)
                return .cancel
            }
            #expect(clone.isCurrent && original.isCurrent)
            manager.appOptions.closePolicy = .mirrorOnly
            manager.requestAppWindowStop(on: phone, single: clone, confirmAppClose: true) { request in
                #expect(request.confirmAppClose)
                return .stopApp
            }
            await clone.cleanupTask?.value
            #expect(manager.failures.isEmpty && original.isCurrent && clone.connection == nil)
            let log = dir.appendingPathComponent("stopped")
            let first = try String(contentsOf: log, encoding: .utf8)
            #expect(first == "-t 9 shell am force-stop --user 10 com.demo.client\n")
            manager.appOptions.closePolicy = .stopApp
            let controller = try #require(original.mirrorWindowController)
            controller.window?.performClose(nil)
            await original.cleanupTask?.value
            let both = try String(contentsOf: log, encoding: .utf8)
            #expect(both == first + "-t 9 shell am force-stop --user 0 com.demo.client\n")
            #expect(manager.sessions.isEmpty && manager.failures.isEmpty)
        }
    }

    @Test("Stop All confirms once and targets the two running users even if another device is selected",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func closeBatch() async throws {
        try await withDevice { manager, dir, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let original = try await simulateStream(manager, app: main, screen: .muMuNative)
            let clone = try await simulateStream(manager, app: copy, screen: .muMuVirtual)
            manager.appOptions.closePolicy = .stopApp
            let peer = ADBDevice(serial: "other", state: .device, transportId: "10")
            manager.applyDeviceList([phone, peer], generation: 1)
            manager.selectedDevice = peer
            #expect(manager.appOptions.closePolicy == .mirrorOnly)
            var prompts = 0
            manager.requestAppWindowStop(on: phone) { request in
                prompts += 1
                #expect(request.batch && request.policy == .stopApp && request.windows.count == 2)
                return .stopApp
            }
            await original.cleanupTask?.value
            await clone.cleanupTask?.value
            #expect(prompts == 1 && manager.sessions.isEmpty && manager.failures.isEmpty)
            let log = try String(contentsOf: dir.appendingPathComponent("stopped"), encoding: .utf8)
            #expect(log.split(separator: "\n").sorted() == ["-t 9 shell am force-stop --user 0 com.demo.client",
                                                           "-t 9 shell am force-stop --user 10 com.demo.client"])
        }
    }

    @Test("A selection to stop mirroring only, a mode switch and shutdown all leave the app running",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"),
          arguments: ["ask", "switch", "quit", "disconnect", "mirrorOnly", "override"])
    func preserveApp(reason: String) async throws {
        try await withDevice { manager, dir, _ in
            let window = try await simulateStream(manager, app: main, screen: .muMuNative)
            manager.appOptions.closePolicy = .stopApp
            switch reason {
            case "ask":
                manager.appOptions.closePolicy = .ask
                manager.requestAppWindowStop(on: phone, single: window) { _ in .mirrorOnly }
            case "switch":
                manager.switchDeviceToFullScreen(phone)
            case "quit":
                await manager.stopAllAndAwaitCleanup(timeout: 0)
            case "disconnect":
                manager.applyDeviceList([], generation: 2)
            case "override":
                window.stop()
            default:
                manager.appOptions.closePolicy = .mirrorOnly
                window.requestUserStop()
            }
            #expect(!window.isClosingApp && !window.isCurrent)
            try Data().write(to: dir.appendingPathComponent("finish"))
            await window.cleanupTask?.value
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("stopped").path))
        }
    }

    @Test("A failed identity check still releases the stream and reports the skipped close",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func failedAppClose() async throws {
        try await withDevice { manager, dir, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let window = try await simulateStream(manager, app: copy, screen: .muMuVirtual)
            manager.appOptions.closePolicy = .stopApp
            try Data().write(to: dir.appendingPathComponent("replaced"))
            window.requestUserStop()
            try Data().write(to: dir.appendingPathComponent("finish"))
            await window.cleanupTask?.value
            #expect(manager.sessions.isEmpty && window.connection == nil)
            #expect(manager.failures[phone.id]?.contains("无法确认原来的 MuMu 分身") == true)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("stopped").path))
        }
    }

    @Test("A mixed batch respects per-instance close policies and only force-stops checked, eligible windows",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func mixedPolicies() async throws {
        try await withDevice { manager, dir, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let original = try await simulateStream(manager, app: main, screen: .muMuNative)
            let clone = try await simulateStream(manager, app: copy, screen: .muMuVirtual)
            manager.appOptions.closePolicy = .stopApp
            #expect(manager.saveOverrides(.init(closePolicy: .mirrorOnly), for: main, on: phone, expectedGeneration: 1))
            #expect(manager.saveOverrides(.init(closePolicy: .ask), for: copy, on: phone, expectedGeneration: 1))
            #expect(original.userStopTitle == "仅停止投屏" && clone.userStopTitle == "停止投屏…")
            manager.requestAppWindowStop(on: phone) { request in
                #expect(request.eligible == [clone.id])
                #expect(request.policies[original.id] == .mirrorOnly && request.policies[clone.id] == .ask)
                return .selected([original.id, clone.id])
            }
            #expect(!original.isClosingApp && clone.isClosingApp)
            try Data().write(to: dir.appendingPathComponent("closed0"))
            await original.cleanupTask?.value
            await clone.cleanupTask?.value
            let log = try String(contentsOf: dir.appendingPathComponent("stopped"), encoding: .utf8)
            #expect(log == "-t 9 shell am force-stop --user 10 com.demo.client\n")
        }
    }

    @Test("Live manual input follows device settings and independent copy overrides without automatic sync",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func liveInputPreference() async throws {
        try await withDevice { manager, _, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let original = try await simulateStream(manager, app: main, screen: .muMuNative)
            let clone = try await simulateStream(manager, app: copy, screen: .muMuVirtual)
            let view = try #require(clone.mirrorWindowController?.mtkView)
            try #require(clone.canControl)
            var reads = 0
            func readClipboard() -> String? {
                reads += 1
                return nil
            }
            #expect(original.projection?.allowClipboardPaste == true && clone.projection?.allowClipboardPaste == true)
            #expect(view.inputController.projection?.permits(.setClipboard(text: "中文", paste: true)) == true)
            #expect(view.inputController.projection?.permits(.setClipboard(text: "中文", paste: false)) == false)
            #expect(!clone.options.clipboardAllowed && manager.clipboardOwnerID == nil)
            view.pasteText(readClipboard())
            #expect(reads == 1)
            #expect(manager.saveOverrides(.init(allowClipboardPaste: false), for: copy, on: phone, expectedGeneration: 1))
            #expect(original.projection?.allowClipboardPaste == true && clone.projection?.allowClipboardPaste == false)
            view.pasteText(readClipboard())
            #expect(reads == 1)
            #expect(view.inputController.projection?.permits(.setClipboard(text: "中文", paste: true)) == false)
            #expect(manager.saveOverrides(.init(), for: copy, on: phone, expectedGeneration: 1))
            #expect(view.inputController.projection?.allowClipboardPaste == true)
            manager.appOptions.allowClipboardPaste = false
            #expect(view.inputController.projection?.allowClipboardPaste == false)
            #expect(original.projection?.allowClipboardPaste == false)
            view.pasteText(readClipboard())
            #expect(reads == 1)
            manager.updateAppOptions(nil, for: phone)
            #expect(view.inputController.projection?.allowClipboardPaste == true)
            #expect(original.projection?.allowClipboardPaste == true)
            #expect(original.isStreaming && clone.isStreaming)
        }
    }

    @Test("Opening the settings sheet preserves the saved projection and manual input preference",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func settingsSheet() async throws {
        _ = NSApplication.shared
        try await withDevice { manager, _, _ in
            let model = manager.appManager(for: phone)
            model.refresh()
            let limit = ContinuousClock.now + .seconds(5)
            while model.loading && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(15)) }
            let copy = try #require(model.catalog?.apps.first { $0.space == .muMu(user: 10) })
            let changes = AppMirrorOverrides(fps: 60, closePolicy: .stopApp, allowClipboardPaste: true)
            #expect(manager.saveOverrides(changes, for: copy, on: phone, expectedGeneration: 1))
            let sheet = AppProjectionSettingsSheet(app: copy, model: model, session: manager)
            let size = NSSize(width: 560, height: 610)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let controller = NSHostingController(rootView: sheet)
            window.contentViewController = controller
            window.setContentSize(size)
            await Task.yield()
            controller.view.layoutSubtreeIfNeeded()
            #expect(controller.sizeThatFits(in: size) == size)
            #expect(manager.sessions.isEmpty)
            #expect(manager.overrides(for: copy, on: phone) == changes)
        }
    }

    @Test("Saved instance overrides and manual input survive launches, reconnect and reopening MetalCast")
    func savedProjection() async throws {
        try await withDevice { manager, _, defaults in
            let model = manager.appManager(for: phone)
            model.refresh()
            let limit = ContinuousClock.now + .seconds(5)
            while model.loading && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(15)) }
            let list = try #require(model.catalog)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let changes = AppMirrorOverrides(resolution: 1080, fps: 60, nativeDisplay: false, closePolicy: .ask, allowClipboardPaste: true)
            #expect(!manager.saveOverrides(changes, for: copy, on: phone, expectedGeneration: 0))
            #expect(manager.saveOverrides(changes, for: copy, on: phone, expectedGeneration: 1))
            manager.setCopyAlias("挂机", for: copy, on: phone)
            manager.appOptions.allowClipboardPaste = false
            manager.appOptions.selectedBitrate = 16_000_000
            #expect(model.launch(copy))
            let saved = try #require(manager.session(for: phone, app: copy))
            #expect(saved.projection?.screen == .muMuVirtual && saved.options.selectedFps == 60)
            #expect(saved.options.selectedResolution == 1080 && saved.options.selectedBitrate == 16_000_000)
            #expect(manager.overrides(for: main, on: phone).isEmpty)
            saved.stop()
            await saved.cleanupTask?.value
            #expect(model.launch(copy))
            let second = try #require(manager.session(for: phone, app: copy))
            #expect(second.projection?.screen == .muMuVirtual && second.options.selectedFps == 60)
            #expect(second.projection?.allowClipboardPaste == true && manager.appOptions(for: phone, app: copy).closePolicy == .ask)
            manager.reconnectSingleSession(second)
            await second.cleanupTask?.value
            let restored = try #require(manager.session(for: phone, app: copy))
            #expect(restored.options.selectedFps == 60 && restored.projection?.screen == .muMuVirtual)
            #expect(restored.projection?.allowClipboardPaste == true)
            let reopened = SessionManager(defaults: defaults) { _ in }
            let rebound = ADBDevice(serial: phone.serial, state: .device, transportId: "90")
            #expect(reopened.overrides(for: copy, on: rebound) == changes)
            #expect(manager.saveOverrides(.init(), for: copy, on: phone, expectedGeneration: 1))
            #expect(reopened.overrides(for: copy, on: rebound).isEmpty)
            #expect(restored.projection?.allowClipboardPaste == false)
            #expect(restored.options.selectedResolution == 1080 && manager.appOptions(for: phone, app: copy).closePolicy == .mirrorOnly)
        }
    }

    @Test("Replaced MuMu copies and reassigned displays are never force-stopped")
    func protectReassignedInstances() async throws {
        try await withDevice { manager, dir, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let identity = try #require(list.muMuInstallations[copy.id])
            try Data().write(to: dir.appendingPathComponent("replaced"))
            await #expect(throws: ADBError.self) {
                try await manager.appService.stopProjectedInstance(copy, on: phone, display: 12,
                                                                  muMuNative: false, installation: identity)
            }
            try Data().write(to: dir.appendingPathComponent("opened"))
            try Data().write(to: dir.appendingPathComponent("changed"))
            await #expect(throws: MuMuDisplayMismatch.self) {
                try await manager.appService.stopProjectedInstance(main, on: phone, display: 11,
                                                                  muMuNative: true, installation: nil)
            }
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("stopped").path))
        }
    }

    @Test("Stop All cancels a pending restart while its peer remains on the same device")
    func stopRestart() async throws {
        try await withDevice { manager, _, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            manager.startOrFocus(device: phone, projection: AppProjection(app: main, screen: .muMuNative))
            manager.startOrFocus(device: phone, projection: AppProjection(app: copy, screen: .muMuNative))
            let original = try #require(manager.session(for: phone, app: main))
            let mirror = try #require(manager.session(for: phone, app: copy))
            manager.restartMuMu(mirror, display: 11)
            try #require(mirror.restartPending && mirror.canStop)
            manager.stopSessions(for: phone)
            #expect(!mirror.restartPending && !mirror.canStop)
            await mirror.cleanupTask?.value
            await original.cleanupTask?.value
            #expect(manager.sessions.isEmpty)
        }
    }

    @Test("Temporary read failures keep the copy, alias and live window. A confirmed removal clears all three")
    func incompleteCatalog() async throws {
        try await withDevice { manager, dir, defaults in
            let list = try await manager.catalog(for: phone, refresh: true)
            let copy = try #require(list.apps.first { $0.space == .muMu(user: 10) })
            let saved = AppMirrorOverrides(fps: 60)
            #expect(manager.saveOverrides(saved, for: copy, on: phone, expectedGeneration: 1))
            manager.setCopyAlias("A", for: copy, on: phone)
            defaults.set([copy.id, main.id], forKey: "MetalCast.RecentApps." + phone.serial)
            manager.startOrFocus(device: phone, projection: AppProjection(app: copy, screen: .muMuNative))
            let mirror = try #require(manager.session(for: phone, app: copy))
            let failed = dir.appendingPathComponent("failed")
            try Data().write(to: failed)
            let stale = try await manager.catalog(for: phone, refresh: true)
            #expect(stale.apps.contains(copy) && stale.isUnavailable(copy))
            #expect(manager.overrides(for: copy, on: phone) == saved)
            #expect(mirror.isCurrent)
            #expect(manager.copyAlias(for: copy, on: phone) == "A")
            let calls = try String(contentsOf: dir.appendingPathComponent("attempts"), encoding: .utf8)
            #expect(calls.split(separator: "\n").count == 2)
            try FileManager.default.removeItem(at: failed)
            let restored = try await manager.catalog(for: phone, refresh: true)
            #expect(!restored.isUnavailable(copy) && mirror.isCurrent)
            let deleted = dir.appendingPathComponent("deleted")
            try Data().write(to: deleted)
            let empty = try await manager.catalog(for: phone, refresh: true)
            #expect(!empty.apps.contains(copy) && !mirror.isCurrent)
            #expect(manager.overrides(for: copy, on: phone).isEmpty)
            #expect(manager.recentAppIDs(for: phone) == [main.id])
            try FileManager.default.removeItem(at: deleted)
            let reinstalled = try await manager.catalog(for: phone, refresh: true)
            #expect(reinstalled.apps.contains(copy) && manager.copyAlias(for: copy, on: phone) == nil)
            #expect(manager.saveOverrides(saved, for: copy, on: phone, expectedGeneration: 1))
            manager.setCopyAlias("B", for: copy, on: phone)
            try Data().write(to: dir.appendingPathComponent("replaced"))
            _ = try await manager.catalog(for: phone, refresh: true)
            #expect(manager.copyAlias(for: copy, on: phone) == nil)
            #expect(manager.overrides(for: copy, on: phone).isEmpty)
        }
    }

    @Test("The service protects the original even when the catalog predates the copy or the user list is incomplete")
    func protectOriginal() async throws {
        try await withDevice { manager, dir, _ in
            let list = try await manager.catalog(for: phone, refresh: true)
            #expect(list.requiresMuMuManager(main))
            for marker in ["present", "failed", "partial"] {
                try Data().write(to: dir.appendingPathComponent(marker))
                await #expect(throws: ADBError.self) {
                    try await manager.appService.changePackage(.uninstall(main), on: phone, user: 0)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("uninstalled").path))
        }
    }

    @Test("The first launch allocates a screen, restart tolerates a gap and reassignment is rejected")
    func displayAllocation() async throws {
        try await withDevice { manager, dir, _ in
            let service = manager.appService
            let first = try await service.openMuMuDisplay(main, on: phone, restartDisplay: nil)
            #expect(first == 11)
            let second = try await service.openMuMuDisplay(main, on: phone, restartDisplay: first)
            #expect(second == 15)
            try Data().write(to: dir.appendingPathComponent("changed"))
            await #expect(throws: MuMuDisplayMismatch.self) {
                try await service.verifyMuMuDisplay(second, app: main, on: phone)
            }
        }
    }
}
