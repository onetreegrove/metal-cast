import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Application window isolation")
struct AppProjectionTests {
    private let app = AndroidApp(packageName: "com.example.chat", name: "Chat", isSystem: false)!
    private let system = AndroidApp(packageName: "com.android.settings", name: "设置", isSystem: true)!

    @Test("Wait for virtual display metadata and control in either order, without waiting for frames")
    func launchOrdering() {
        for controlFirst in [true, false] {
            var gate = AppStartGate()
            gate.hasControl = controlFirst
            gate.hasDisplay = !controlFirst
            let early = gate.claim()
            #expect(!early)
            gate.hasDisplay = true
            gate.hasControl = true
            let ready = gate.claim()
            let duplicate = gate.claim()
            #expect(ready && !duplicate)
        }
    }

    @Test("Applications default to user apps and combine the type filter with localized search")
    func search() {
        let all = [app, system]
        #expect(AppList.rows(all, active: [], recent: []) == [app])
        #expect(AppList.rows(all, active: [], recent: [], query: "设置").isEmpty)
        #expect(AppList.rows(all, active: [], recent: [], type: .all) == all)
        #expect(AppList.rows(all, active: [], recent: [], type: .all, query: " EXAMPLE. ") == [app])
        #expect(AppList.rows(all, active: [], recent: [], type: .system) == [system])
        #expect(AppList.rows(all, active: [], recent: [], type: .system, query: "设置") == [system])
    }

    @Test("Active, recent and remaining apps are ordered within the selected filter")
    func castingAndRecent() throws {
        let other = try #require(AndroidApp(packageName: "com.demo.other", name: "Other", isSystem: false))
        let all = [app, system, other]
        let recent = [other.id, "missing", other.id, system.id]
        #expect(AppList.rows(all, active: [system.id], recent: recent, type: .all) == [system, other, app])
        #expect(AppList.rows(all, active: [system.id, other.id], recent: recent, type: .all) == [other, system, app])
        #expect(AppList.rows(all, active: [system.id], recent: recent) == [other, app])
        #expect(AppList.rows(all, active: [], recent: [], type: .all) == all)
    }

    @Test("Only local input is routed. An explicit paste grant never enables automatic sync")
    func messages() {
        var projection = AppProjection(app: app)
        for key: UInt32 in [3, 24, 25, 26, 187] {
            #expect(!projection.permits(.injectKeycode(action: .down, keycode: key)))
        }
        #expect(!projection.permits(.expandNotificationPanel))
        #expect(!projection.permits(.rotateDevice))
        #expect(!projection.permits(.setScreenPower(on: false)))
        #expect(!projection.permits(.setClipboard(text: "x", paste: true)))
        #expect(projection.permits(.injectText(text: "abc")))
        #expect(projection.permits(.injectKeycode(action: .down, keycode: 4)))
        projection.allowClipboardPaste = true
        #expect(projection.permits(.setClipboard(text: "中文", paste: true)))
        #expect(!projection.permits(.setClipboard(text: "x", paste: false)))
        #expect(!projection.permits(.getClipboard))
    }

    @Test("Two users of one package have separate identities, aliases, windows and recent entries")
    func samePackage() async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let phone = ADBDevice(serial: "PHONE", state: .device, transportId: "42")
        manager.applyDeviceList([phone], generation: 1)
        let copy = try #require(AndroidApp(packageName: app.packageName, name: app.name,
                                          isSystem: false, space: .work(user: 12, parent: 0)))
        #expect(AppTypeFilter.user.filter([app, copy]) == [app, copy])
        #expect(AppTypeFilter.copies.filter([app, copy]) == [copy])
        #expect(AppList.rows([app, copy], active: [copy.id], recent: [app.id]) == [copy, app])
        #expect(AppList.rows([app, copy], active: [], recent: [copy.id, app.id]) == [copy, app])
        manager.setCopyAlias("备用", for: copy, on: phone)
        #expect(manager.copyAlias(for: copy, on: phone) == "备用")
        #expect(manager.copyAlias(for: app, on: phone) == nil)
        for target in [app, copy, copy] {
            manager.startOrFocus(device: phone, projection: AppProjection(app: target))
        }
        let original = try #require(manager.session(for: phone, app: app))
        let sibling = try #require(manager.session(for: phone, app: copy))
        #expect(original.key != sibling.key && original.title != sibling.title)
        #expect(sibling.title.contains("备用") && !original.title.contains("备用"))
        manager.setCopyAlias("新的别名", for: copy, on: phone)
        #expect(sibling.title.contains("新的别名"))
        manager.setCopyAlias(nil, for: copy, on: phone)
        #expect(sibling.title.hasPrefix(copy.title))
        #expect(manager.sessions.count == 2)
        sibling.stop()
        await sibling.cleanupTask?.value
        manager.startOrFocus(device: phone)
        #expect(manager.session(for: phone) == nil && original.isCurrent)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("App overrides do not mutate full-device or peer settings")
    func sessions() async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let a = ADBDevice(serial: "A", state: .device, transportId: "3")
        let b = ADBDevice(serial: "B", state: .device, transportId: "4")
        manager.applyDeviceList([a, b], generation: 1)
        let target = AppProjection(app: app)
        manager.options = MirrorLaunchOptions(screenOffOnStart: true, powerOffOnClose: true, showTouches: true,
                                              captureOrientation: .landscape90, rightClickAction: .home)
        let prefs = manager.options
        #expect(manager.canChooseApp(on: a))
        manager.startOrFocus(device: a, projection: target)
        manager.startOrFocus(device: a)
        let session = try #require(manager.selectedSession)
        let applied = session.options
        #expect(manager.canChooseApp(on: a) && session.projection == target)
        #expect(!applied.clipboardAllowed && !applied.isAudioEnabled && !applied.stayAwake)
        #expect(!applied.powerOffOnClose && !applied.screenOffOnStart && !applied.showTouches)
        #expect(!applied.keyMapEnabled && applied.captureOrientation == .auto && applied.rightClickAction == .back)
        #expect(manager.options == prefs && manager.recentAppIDs(for: a).isEmpty)
        manager.selectedDevice = b
        manager.options.readOnlyMode = true
        #expect(!manager.canChooseApp(on: b))
        manager.startOrFocus(device: b, projection: target)
        #expect(manager.selectedSession == nil)
        manager.startOrFocus(device: b)
        let peer = try #require(manager.selectedSession)
        #expect(peer.projection == nil && peer.options.readOnlyMode && peer.options.isAudioEnabled)
        session.stop()
        await session.cleanupTask?.value
        manager.selectedDevice = a
        manager.startOrFocus(device: a)
        #expect(manager.selectedSession?.options == prefs && peer.isCurrent)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("App targets can coexist on one device. Both directions of exclusion hold until cleanup")
    func exclusivity() async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let a = ADBDevice(serial: "A", state: .device, transportId: "3")
        let b = ADBDevice(serial: "B", state: .device, transportId: "4")
        manager.applyDeviceList([a, b], generation: 1)
        let listWindow = AppManagerModel(device: a, session: manager)
        manager.selectedDevice = b
        manager.startOrFocus(device: b)
        let peer = try #require(manager.session(for: b))
        #expect(manager.canManageApps(on: b) && !manager.canChooseApp(on: b))
        manager.startOrFocus(device: b, projection: AppProjection(app: app))
        #expect(manager.mode(for: b) == .fullDevice && manager.session(for: b, app: app) == nil)
        #expect(manager.canChooseApp(on: a) && listWindow.isConnected)
        for target in [app, system, app] {
            manager.startOrFocus(device: a, projection: AppProjection(app: target))
        }
        manager.startOrFocus(device: a)
        let first = try #require(manager.session(for: a, app: app))
        let second = try #require(manager.session(for: a, app: system))
        #expect(manager.sessions.count == 3 && manager.session(for: a) == nil)
        #expect(manager.mode(for: a) == .applications)
        first.stop(failure: "encoder")
        await first.cleanupTask?.value
        #expect(second.isCurrent && peer.isCurrent)
        manager.startOrFocus(device: a, projection: AppProjection(app: app))
        let replacement = try #require(manager.session(for: a, app: app))
        manager.didFinish(first, failure: "stale")
        #expect(replacement.isCurrent && second.isCurrent)
        manager.stopSessions(for: a)
        manager.startOrFocus(device: a)
        #expect(manager.mode(for: a) == .applications && peer.isCurrent)
        await replacement.cleanupTask?.value
        await second.cleanupTask?.value
        #expect(manager.mode(for: a) == .idle)
        manager.startOrFocus(device: a)
        #expect(manager.mode(for: a) == .fullDevice && peer.isCurrent)
        manager.applyDeviceList([a, b], generation: 2)
        #expect(!listWindow.isConnected && !peer.isCurrent)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Changing the selected device's privacy settings stops all of its apps and leaves a peer alone")
    func privacy() async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let a = ADBDevice(serial: "A", state: .device, transportId: "3")
        let b = ADBDevice(serial: "B", state: .device, transportId: "4")
        manager.applyDeviceList([a, b], generation: 1)
        for target in [app, system] { manager.startOrFocus(device: a, projection: AppProjection(app: target)) }
        manager.startOrFocus(device: b, projection: AppProjection(app: app))
        manager.options.clipboardSyncEnabled = false
        #expect(manager.selectedSessions.filter(\.isCurrent).count == 2)
        manager.options.readOnlyMode = true
        #expect(manager.selectedSessions.filter(\.isCurrent).isEmpty)
        #expect(manager.session(for: b, app: app)?.isCurrent == true)
        await manager.stopAllAndAwaitCleanup()
    }
}
