import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("USB to Wi-Fi control permissions")
struct WirelessSwitchTests {
    private let usb = ADBDevice(serial: "USB-A", state: .device, transportId: "1")
    private let wifi = ADBDevice(serial: "192.0.2.17:5555", state: .device, transportId: "2")

    private func withManager(_ body: (SessionManager, URL) async throws -> Void) async throws {
        let name = "MetalCast.Switch.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let executable = dir.appendingPathComponent("adb")
        let script = """
        #!/bin/sh
        cd "\(dir.path)" || exit 1
        shift 2
        case "$*" in
          "-t 1 shell ip -f inet addr show wlan0") echo 'inet 192.0.2.17/24' ;;
          "-t 1 tcpip 5555") touch switching; while [ -e hold ]; do sleep 0.02; done ;;
          "connect \(wifi.serial)") touch connected; echo 'connected to \(wifi.serial)' ;;
          "devices -l")
            echo 'List of devices attached'
            if [ -e connected ]; then echo '\(wifi.serial) device transport_id:2'; fi ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let service = ADBManager(runner: ADBProcessRunner(customAdbPath: executable.path))
        let manager = SessionManager(defaults: defaults, appService: service) { _ in }
        manager.applyDeviceList([usb], generation: 1)
        do {
            try await body(manager, dir)
        } catch {
            await manager.stopAllAndAwaitCleanup()
            throw error
        }
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("A switch can only tighten protection and never replaces the wireless profile",
          arguments: ["usb", "profile", "wifi", "neither"])
    func preserveProtection(_ source: String) async throws {
        try await withManager { manager, _ in
            let store = manager.preferences
            if source == "usb" { store.setProtection(true, serial: usb.serial) }
            if source == "profile" { store.saveLink(.init(custom: .init(readOnly: true)), serial: usb.serial) }
            if source == "wifi" { store.setProtection(true, serial: wifi.serial) }
            let wirelessLink = source == "usb" ? ProjectionLink()
                : ProjectionLink(custom: .init(fps: 25, readOnly: false, sync: true, audio: false))
            store.saveLink(wirelessLink, serial: wifi.serial)
            var expected = store.load(for: wifi)
            expected.readOnlyMode = source != "neither"
            manager.startOrFocus(device: usb)
            let original = try #require(manager.session(for: usb))
            let result = await manager.switchToWireless(usb) { $0.map(\.id) == [original.id] }
            try #require(result?.didConnect == true)
            #expect(!original.isCurrent && manager.selectedDevice == wifi)
            #expect(manager.wirelessAliases[wifi.serial] == usb.serial)
            #expect(store.deviceLink(wifi.serial) == wirelessLink)
            #expect(store.load(for: usb) == original.options)
            #expect(manager.options == expected)
            manager.startOrFocus(device: wifi)
            let wireless = try #require(manager.session(for: wifi))
            #expect(wireless.options == expected)
            #expect(wireless.options.clipboardAllowed == !expected.readOnlyMode)
            let reopened = MirrorPreferenceStore(defaults: store.defaults)
            #expect(reopened.load(for: wifi) == expected)
            #expect(!reopened.load(for: nil).readOnlyMode)
        }
    }

    @Test("Switching again asks before stopping an existing wireless control channel")
    func activeWirelessAlias() async throws {
        try await withManager { manager, _ in
            let result = await manager.switchToWireless(usb) { _ in true }
            try #require(result?.didConnect == true)
            manager.startOrFocus(device: wifi)
            let active = try #require(manager.session(for: wifi))
            manager.applyDeviceList([usb, wifi], generation: 1)
            manager.preferences.setProtection(true, serial: usb.serial)
            let cancelled = await manager.switchToWireless(usb) { _ in false }
            #expect(cancelled == nil && active.isCurrent && !manager.preferences.protected(wifi.serial))

            let switched = await manager.switchToWireless(usb) { $0.map(\.id) == [active.id] }
            await active.cleanupTask?.value
            #expect(switched?.didConnect == true && manager.session(for: wifi) == nil)
            manager.startOrFocus(device: wifi)
            #expect(manager.session(for: wifi)?.options.readOnlyMode == true)
        }
    }

    @Test("A matching IP alone cannot stop an independent wireless window", arguments: [false, true])
    func independentWirelessWindow(_ reused: Bool) async throws {
        try await withManager { manager, dir in
            if reused {
                let first = await manager.switchToWireless(usb) { _ in true }
                try #require(first?.didConnect == true)
                manager.applyDeviceList([usb], generation: 1)
                try FileManager.default.removeItem(at: dir.appendingPathComponent("switching"))
            }
            try Data().write(to: dir.appendingPathComponent("connected"))
            manager.applyDeviceList([usb, wifi], generation: 1)
            manager.preferences.setProtection(true, serial: usb.serial)
            manager.startOrFocus(device: wifi)
            let active = try #require(manager.session(for: wifi))
            let switched = await manager.switchToWireless(usb) { _ in true }
            #expect(switched?.didConnect == false)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("switching").path))
            #expect(active.isCurrent)
            #expect(!manager.preferences.protected(wifi.serial))
        }
    }

    @Test("An early tracker snapshot cannot start an unprotected mirror or bind a stale generation",
          arguments: [false, true])
    func earlyTransport(_ replaced: Bool) async throws {
        try await withManager { manager, dir in
            manager.preferences.setProtection(true, serial: usb.serial)
            let hold = dir.appendingPathComponent("hold")
            try Data().write(to: hold)
            let task = Task { await manager.switchToWireless(usb) { _ in true } }
            defer { task.cancel() }
            let deadline = ContinuousClock.now + .seconds(5)
            let marker = dir.appendingPathComponent("switching").path
            while !FileManager.default.fileExists(atPath: marker), .now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(FileManager.default.fileExists(atPath: marker) && manager.isSwitchingWireless)
            manager.applyDeviceList([wifi], generation: replaced ? 2 : 1)
            manager.startOrFocus(device: wifi)
            #expect(manager.session(for: wifi) == nil)
            #expect(!manager.canManageApps(on: wifi))
            try FileManager.default.removeItem(at: hold)
            let result = await task.value
            #expect(result?.didConnect == !replaced)
            #expect(manager.options.readOnlyMode == !replaced)
            #expect(manager.preferences.protected(wifi.serial) == !replaced)
            #expect(manager.wirelessAliases.isEmpty == replaced)
            #expect(!manager.isSwitchingWireless && manager.canManageApps(on: wifi))
        }
    }

    @Test("Direct launcher switch eligibility and feedback follow device transport and confirmation")
    func launcherSwitchFeedback() async throws {
        try await withManager { manager, _ in
            #expect(manager.canSwitchToWireless(usb))
            #expect(!manager.canSwitchToWireless(wifi))

            manager.startOrFocus(device: usb)
            let cancelled = await manager.switchToWirelessWithFeedback(usb) { _ in false }
            #expect(cancelled == nil)
            #expect(manager.wirelessSwitchFeedback == nil)

            let switched = await manager.switchToWirelessWithFeedback(usb) { _ in true }
            #expect(switched?.didConnect == true)
            if case .connected(let target) = manager.wirelessSwitchFeedback {
                #expect(target.device.serial == wifi.serial)
                #expect(manager.resolve(target) == wifi)
            } else {
                Issue.record("Expected connected feedback after launcher USB-to-WiFi switch")
            }
            #expect(!manager.canSwitchToWireless(wifi))
        }
    }
}
