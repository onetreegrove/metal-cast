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

    @Test("Picker matches localized names and case-insensitive package names with a system filter")
    func search() {
        let all = [app, system]
        #expect(AppPickerSheet.matches(all, query: "", includeSystem: false) == [app])
        #expect(AppPickerSheet.matches(all, query: " EXAMPLE. ", includeSystem: true) == [app])
        #expect(AppPickerSheet.matches(all, query: "设置", includeSystem: true) == [system])
        #expect(AppPickerSheet.matches(all, query: "android", includeSystem: false).isEmpty)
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

    @Test("One slot per device. App overrides do not mutate full-device or peer settings")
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
        #expect(!manager.canChooseApp(on: a) && session.projection == target)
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
}
