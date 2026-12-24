import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
// Each catalog refresh spawns several mock ADB processes. Keep independent fixtures
// sequential while still exercising concurrent operations on the same device.
@Suite("App manager workflow", .serialized)
struct AppManagerTests {
    private let a = ADBDevice(serial: "SERIAL", state: .device, transportId: "42")
    private let b = ADBDevice(serial: "OTHER", state: .device, transportId: "43")

    private func withManager(_ body: (SessionManager, AppManagerModel, URL) async throws -> Void) async throws {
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
        echo "$*" >> "\(dir.path)/calls"
        case "$*" in
          "-t 42 get-serialno") echo SERIAL ;;
          "-t 42 shell am get-current-user")
            if [ -e "\(dir.path)/hold" ]; then
              touch "\(dir.path)/checking"
              while [ -e "\(dir.path)/hold" ]; do sleep 0.02; done
            fi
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
        manager.applyDeviceList([a, b], generation: 1)
        let model = manager.appManager(for: a)
        manager.selectedDevice = b
        try Data().write(to: dir.appendingPathComponent("sample.apk"))
        try await body(manager, model, dir)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("An open manager stays bound to its phone, handles concurrent APK installs, and clears aliases on uninstall")
    func manageWhileAnotherDeviceIsSelected() async throws {
        try await withManager { manager, model, dir in
            manager.preferences.setProtection(true, serial: b.serial)
            try await manageApps(on: manager, model: model, dir: dir)
        }
    }

    private func manageApps(on manager: SessionManager, model: AppManagerModel, dir: URL) async throws {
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
        #expect(!model.canChange && model.canUseCatalog)
        await model.open(notes)
        #expect(!FileManager.default.fileExists(atPath: opened.path))
        manager.preferences.setProtection(false, serial: a.serial)
        #expect(model.canChange)
        await model.open(notes)
        #expect(!model.hasError && model.openingAppID == nil)
        await model.open(copy)
        #expect(!model.hasError && model.openingAppID == nil)
        #expect(try String(contentsOf: opened, encoding: .utf8) == "0\n10\n")
        manager.startOrFocus(device: a)
        let full = try #require(manager.session(for: a))
        #expect(full.isCurrent && manager.session(for: b)?.isCurrent == true)

        let file = dir.appendingPathComponent("sample.apk")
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
    }

    @Test("Read-only devices allow catalog queries but refuse every package change before contacting ADB",
          arguments: ["device", "profile", "override", "running"])
    func readOnlyPackages(_ source: String) async throws {
        try await withManager { manager, model, dir in
            switch source {
            case "profile":
                let old = manager.projectionSnapshot()
                var next = old
                let plan = ProjectionProfile(name: "Read only", values: .init(readOnly: true))
                try #require(next.library.put(plan) == true)
                next.links[a.serial] = ProjectionLink(profileID: plan.id)
                try #require(manager.commitProjection(next, from: old) { _ in true })
            case "override":
                manager.preferences.saveLink(.init(custom: .init(readOnly: true)), serial: a.serial)
            case "running":
                manager.preferences.setProtection(true, serial: a.serial)
                manager.startOrFocus(device: a)
                try #require(manager.session(for: a)?.options.readOnlyMode == true)
                manager.preferences.setProtection(false, serial: a.serial)
            default:
                manager.preferences.setProtection(true, serial: a.serial)
            }
            manager.selectedDevice = b
            model.refresh()
            let deadline = ContinuousClock.now + .seconds(5)
            while model.loading && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            let catalog = try #require(model.catalog)
            let app = try #require(catalog.apps.first { $0.name == "Notes" && $0.space == .personal(0) })
            let work = AppSpace.work(user: 12, parent: 0)
            let copy = try #require(AndroidApp(packageName: app.packageName, name: app.name, isSystem: false, space: work))
            manager.setCopyAlias("Local", for: copy, on: a)
            #expect(model.canUseCatalog && model.isReadOnly && !model.canChange)
            #expect(!manager.isReadOnly(b))
            let calls = dir.appendingPathComponent("calls")
            let before = try Data(contentsOf: calls)
            let file = dir.appendingPathComponent("sample.apk")
            let changes: [AppPackageChange] = [
                .install(file), .uninstall(app), .uninstall(copy), .createCopy(app, target: work),
                .setUpProfile(file), .updateHelper(file, target: work, version: 3), .openMuMuCloner
            ]
            for change in changes {
                do {
                    try await manager.changePackage(change, on: a, user: catalog.user)
                    Issue.record("Read-only device accepted \(change)")
                } catch ADBError.commandFailed(let message) {
                    #expect(message.contains("只读"))
                }
            }
            do {
                try await manager.installDroppedAPK(file, on: a, user: catalog.user)
                Issue.record("Read-only device accepted an APK drop")
            } catch ADBError.commandFailed(let message) {
                #expect(message.contains("只读"))
            }
            #expect(try Data(contentsOf: calls) == before)
            #expect(manager.packageOperations.isEmpty && !model.busy)
            #expect(manager.copyAlias(for: copy, on: a) == "Local")
            #expect(manager.cachedCatalog(for: a) != nil)
        }
    }

    @Test("Enabling protection during Android user verification stops the pending install",
          arguments: [true, false])
    func revokePendingInstall(_ dropped: Bool) async throws {
        try await withManager { manager, _, dir in
            let hold = dir.appendingPathComponent("hold")
            let checking = dir.appendingPathComponent("checking")
            let file = dir.appendingPathComponent("sample.apk")
            try Data().write(to: hold)
            defer { try? FileManager.default.removeItem(at: hold) }
            let install = Task {
                if dropped { try await manager.installDroppedAPK(file, on: a, user: 0) }
                else { try await manager.changePackage(.install(file), on: a, user: 0) }
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while !FileManager.default.fileExists(atPath: checking.path) && .now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(FileManager.default.fileExists(atPath: checking.path))
            manager.preferences.setProtection(true, serial: a.serial)
            try FileManager.default.removeItem(at: hold)
            if case .success = await install.result { Issue.record("Install continued after permission revocation") }
            let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
            #expect(!calls.contains("install -r") && manager.packageOperations.isEmpty)
            manager.preferences.setProtection(false, serial: a.serial)
            try await manager.changePackage(.install(file), on: a, user: 0)
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("installed").path))
        }
    }

    @Test("Read-only protection leaves file transfers and file deletion available, including APK files")
    func filePanelRemainsWritable() async throws {
        try await withManager { manager, _, _ in
            let panel = manager.filePanels.model(for: a)
            let id = ADBFileSessionID(endpoint: try ADBServerEndpoint(port: 1), serverGeneration: 1,
                                      transportId: "42", serial: a.serial)
            panel.sessionSnapshot = ADBFileSessionSnapshot(
                sessionId: id, deviceName: a.serial, isWifi: false, physicalRoot: "/sdcard",
                capabilities: .init(features: ["shell_v2"], commitMode: .mvNoClobberNoTarget), initialComponents: [])
            panel.viewState = .normal
            let entry = ADBRemoteEntry(rawNameBytes: Data("sample.apk".utf8), displayName: "sample.apk",
                                       isLosslessUTF8: true, kind: .regular, size: 32, isSizeReliable: true, mtime: nil)
            panel.rawEntries = [entry]
            await panel.waitForSorting()
            panel.selectedEntryIds = [entry.id]
            let old = manager.projectionSnapshot()
            var next = old
            next.protection[a.serial] = true
            try #require(manager.commitProjection(next, from: old) { _ in true })
            #expect(manager.appManager(for: a).isReadOnly)
            #expect(manager.filePanels.model(for: a) === panel)
            #expect(panel.canUpload && panel.canEditName && panel.canDownloadOrDeleteSelection)
            #expect(panel.operableSelectedEntries == [entry])
            panel.beginDelete()
            guard case .deleteConfirm(let sheet) = panel.activeSheet else {
                Issue.record("Read-only protection intercepted file deletion")
                return
            }
            #expect(sheet.targets.map(\.remoteEntry) == [entry])
        }
    }

    @Test("File conflicts and delete confirmations are scoped to the original session and directory")
    func staleFileConfirmations() async throws {
        let endpoint = try ADBServerEndpoint(port: 1)
        let panel = FileManagerViewModel(device: a)
        func snapshot(_ generation: UInt64) -> ADBFileSessionSnapshot {
            let id = ADBFileSessionID(endpoint: endpoint, serverGeneration: generation, transportId: "42", serial: a.serial)
            return ADBFileSessionSnapshot(sessionId: id, deviceName: a.serial, isWifi: false, physicalRoot: "/sdcard",
                capabilities: .init(features: ["shell_v2"], commitMode: .mvNoClobberNoTarget), initialComponents: [])
        }
        let first = snapshot(1)
        panel.sessionSnapshot = first
        panel.viewState = .normal
        let entry = ADBRemoteEntry(rawNameBytes: Data("sample.bin".utf8), displayName: "sample.bin",
            isLosslessUTF8: true, kind: .regular, size: 3, isSizeReliable: true, mtime: nil)
        panel.rawEntries = [entry]
        await panel.waitForSorting()
        panel.selectedEntryIds = [entry.id]
        panel.beginDelete()
        try #require(panel.activeSheet != nil)
        panel.sessionSnapshot = snapshot(2)
        await panel.confirmDelete()
        #expect(panel.activeSheet == nil && panel.bannerMessage?.contains("重新确认") == true)

        typealias Direction = FileManagerViewModel.ConflictDirection
        let download = Direction.download(sourceComponents: [], localDirectory: FileManager.default.temporaryDirectory)
        let upload = Direction.upload(targetComponents: [], parentPhysicalPath: "/sdcard", rejectedSummary: nil)
        func present(_ direction: Direction) {
            panel.bannerMessage = nil
            panel.activeSheet = .conflict(.init(session: first.sessionId, direction: direction, destinationDisplayPath: "",
                nonConflictUploads: [], nonConflictDownloads: [], rows: []))
        }
        for direction in [upload, download] {
            present(direction)
            await panel.confirmConflictSheet(globalResolution: .keepBoth)
            #expect(panel.activeSheet == nil && panel.bannerMessage?.contains("会话") == true)
        }
        panel.sessionSnapshot = first
        panel.currentComponents = [Data("other".utf8)]
        present(download)
        await panel.confirmConflictSheet(globalResolution: .keepBoth)
        #expect(panel.bannerMessage?.contains("目录") == true)
        panel.currentComponents = []
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        present(.download(sourceComponents: [], localDirectory: missing))
        await panel.confirmConflictSheet(globalResolution: .keepBoth)
        #expect(panel.bannerMessage?.contains("目标目录") == true)
    }

    @Test("A damaged ledger shows a warning and blocks uploads without disabling ordinary file selection")
    func ledgerStatusInFilePanel() async throws {
        try await withManager { _, _, dir in
            let url = dir.appendingPathComponent("broken.json")
            try Data("invalid".utf8).write(to: url)
            let service = ADBFileService(ledgerURL: url)
            let panel = FileManagerViewModel(device: a, fileService: service)
            let id = ADBFileSessionID(endpoint: try ADBServerEndpoint(port: 1), serverGeneration: 1,
                                      transportId: "42", serial: a.serial)
            panel.sessionSnapshot = ADBFileSessionSnapshot(
                sessionId: id, deviceName: a.serial, isWifi: false, physicalRoot: "/sdcard",
                capabilities: .init(features: ["shell_v2"], commitMode: .mvNoClobberNoTarget), initialComponents: [])
            panel.viewState = .normal
            await panel.loadLedgerStatus()
            #expect(panel.ledgerBlocked && !panel.canUpload)
            #expect(panel.ledgerNotice?.contains("暂停上传") == true)
            let entry = ADBRemoteEntry(rawNameBytes: Data("one".utf8), displayName: "one",
                isLosslessUTF8: true, kind: .regular, size: 10, isSizeReliable: true, mtime: nil)
            panel.rawEntries = [entry]
            await panel.waitForSorting()
            panel.selectedEntryIds = [entry.id]
            #expect(panel.canDownloadOrDeleteSelection)
        }
    }
}
