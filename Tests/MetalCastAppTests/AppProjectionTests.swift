import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("App list filtering and full-device session isolation")
struct AppProjectionTests {
    private let app = AndroidApp(packageName: "com.example.chat", name: "Chat", isSystem: false)!
    private let system = AndroidApp(packageName: "com.android.settings", name: "设置", isSystem: true)!

    @Test("Applications default to user apps and combine the type filter with localized search")
    func search() {
        let all = [app, system]
        #expect(AppList.rows(all) == [app])
        #expect(AppList.rows(all, query: "设置").isEmpty)
        #expect(AppList.rows(all, type: .all) == all)
        #expect(AppList.rows(all, type: .all, query: " EXAMPLE. ") == [app])
        #expect(AppList.rows(all, type: .system) == [system])
        #expect(AppList.rows(all, type: .system, query: "设置") == [system])
    }

    @Test("Copy aliases are tracked per device and Android user space")
    func copyAliases() async throws {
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
        manager.setCopyAlias("备用", for: copy, on: phone)
        #expect(manager.copyAlias(for: copy, on: phone) == "备用")
        #expect(manager.copyAlias(for: app, on: phone) == nil)
        manager.setCopyAlias("新的别名", for: copy, on: phone)
        #expect(manager.copyAlias(for: copy, on: phone) == "新的别名")
        manager.setCopyAlias(nil, for: copy, on: phone)
        #expect(manager.copyAlias(for: copy, on: phone) == nil)
    }

    @Test("Changing the selected device's privacy settings stops only its full-device session")
    func privacy() async throws {
        let suite = "MetalCast.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { _ in }
        let a = ADBDevice(serial: "A", state: .device, transportId: "3")
        let b = ADBDevice(serial: "B", state: .device, transportId: "4")
        manager.applyDeviceList([a, b], generation: 1)
        manager.startOrFocus(device: a)
        manager.startOrFocus(device: b)
        #expect(manager.sessions.count == 2)
        manager.selectedDevice = a
        manager.options.clipboardSyncEnabled = false
        #expect(manager.session(for: a)?.isCurrent != true)
        #expect(manager.session(for: b)?.isCurrent == true)
        await manager.stopAllAndAwaitCleanup()
    }
}
