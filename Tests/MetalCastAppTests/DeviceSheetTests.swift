import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
struct DeviceSheetTests {
    @Test("The control center follows the status item across displays and stays inside both edges")
    func menuBarAlignment() {
        let primary = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let secondary = NSRect(x: 1920, y: -116, width: 1920, height: 1080)
        let screens = [primary, secondary]
        let parked = NSRect(x: 3840, y: 934, width: 37, height: 30)
        #expect(MenuBarPopover.menuScreen(for: parked, screens: screens) == nil)
        #expect(MenuBarPopover.menuScreen(for: .zero, screens: screens) == nil)
        for screen in screens {
            // AppKit can place the secondary status window 62 points above its visible position.
            let y = screen == primary ? 1050.0 : 996.0
            let item = NSRect(x: screen.minX + 1148, y: y, width: 37, height: 30)
            #expect(MenuBarPopover.menuScreen(for: item, screens: screens) == screen)
            let origin = MenuBarPopover.topLeft(item: item, width: 356, screen: screen)
            #expect(abs(origin.x + 178 - item.midX) <= 0.5)
            #expect(origin.y == screen.maxY - 32)
            for x in [screen.minX, screen.maxX - item.width] {
                let edge = NSRect(x: x, y: y, width: item.width, height: item.height)
                let left = MenuBarPopover.topLeft(item: edge, width: 356, screen: screen).x
                #expect(left >= screen.minX + 6 && left + 356 <= screen.maxX - 6)
            }
        }
    }

    @Test("Dismissing the launcher closes only its current borderless menu panel")
    func dismissMenuBarPopover() {
        _ = NSApplication.shared
        final class MenuPanel: NSPanel {
            var closeCount = 0
            override func close() {
                closeCount += 1
                super.close()
            }
        }
        let popover = MenuBarPopover()
        let host = NSHostingView(rootView: MenuBarPopover.Anchor(popover: popover).frame(width: 40, height: 40))
        func panel() -> MenuPanel {
            let panel = MenuPanel(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = host
            host.layoutSubtreeIfNeeded()
            return panel
        }
        let first = panel()
        popover.dismiss()
        #expect(first.closeCount == 1)
        first.contentView = nil
        let reopened = panel()
        popover.dismiss()
        #expect(reopened.closeCount == 1)
        #expect(first.closeCount == 1)
    }

    @Test("Adding a device looks the same with or without an existing selection")
    func addDeviceIgnoresSelection() throws {
        _ = NSApplication.shared
        let suite = "MetalCast.DeviceSheet.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SessionManager(defaults: defaults) { _ in }

        func renderAddSheet() throws -> Data {
            let renderer = ImageRenderer(content: AddDeviceSheet(session: session, actions: DeviceWindowActions(), dismiss: {}) { _ in })
            let image = try #require(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }

        let window = DeviceDialogWindow()
        defer { window.close() }
        window.install(AddDeviceSheet(session: session, actions: window.actions, dismiss: {}) { _ in }, size: AddDeviceSheet.windowSize)
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        #expect(window.styleMask == .borderless)
        #expect(window.frame.size == AddDeviceSheet.windowSize)
        #expect(host.bounds.size == window.frame.size)

        let empty = try renderAddSheet()
        let existing = ADBDevice(serial: "10.0.0.12:5555", state: .device, model: "Test Phone", transportId: "42")
        let pending = ADBDevice(serial: "USB-1", state: .unauthorized)
        session.applyDeviceList([existing, pending], generation: 1)
        #expect(session.selectedDevice == existing)
        let populated = try renderAddSheet()
        #expect(populated == empty)
    }

    @Test("A row opens the selected endpoint and never fills a pairing code from another phone")
    func targetedEntry() {
        let connect = DiscoveredWirelessDevice(id: "a", name: "a", serviceType: "_adb-tls-connect._tcp", address: "[fe80::1234]:4321")
        let pair = DiscoveredWirelessDevice(id: "b", name: "b", serviceType: "_adb-tls-pairing._tcp", address: "192.0.2.2:34567")
        var form = AddDeviceState(target: connect)
        #expect(form.tab == .manualIP)
        #expect(form.connectInput.endpoint == WirelessEndpoint(address: connect.address))
        form.pairingCode = "012345"
        form.select(pair)
        #expect(form.tab == .pairCode)
        #expect(form.pairInput.endpoint == WirelessEndpoint(address: pair.address))
        #expect(form.pairingCode.isEmpty)
    }

    @Test("Pair-only leaves the debugging port empty and prevents reuse of another device")
    func pairWithoutConnecting() {
        var form = AddDeviceState()
        form.connectInput = WirelessEndpointInput(host: "192.0.2.3", port: "5555")
        form.tab = .pairCode
        form.pairingCode = "012345"
        form.finishPairing(.pairedOnly(address: "192.0.2.4:12345", hostIP: "192.0.2.4", message: "no connection"))
        #expect(form.tab == .manualIP)
        #expect(form.pairedHost == "192.0.2.4")
        #expect(form.connectInput.host == "192.0.2.4")
        #expect(form.connectInput.port.isEmpty && form.connectInput.endpoint == nil)
        #expect(form.pairingCode.isEmpty && form.result == nil)
    }

    @Test("Actions follow only the connected target and feedback is scoped to one method")
    func feedbackAndDeviceSelection() throws {
        let session = SessionManager { _ in }
        var form = AddDeviceState()
        let previous = ADBDevice(serial: "other", state: .device, transportId: "1")
        let target = ADBDevice(serial: "192.0.2.4:3456", state: .device, transportId: "2")
        let offline = ADBDevice(serial: target.serial, state: .offline, transportId: "2")
        session.applyDeviceList([previous, target], generation: 1)
        let connected = try #require(session.wirelessTarget(serial: target.serial))
        form.finishPairing(.pairedAndConnected(address: "192.0.2.4:12345", connectedTarget: connected))
        session.applyDeviceList([target, previous], generation: 1)
        #expect(form.connectedDevice(in: session) == target)
        let replacement = ADBDevice(serial: target.serial, state: .device, transportId: "3")
        session.applyDeviceList([previous, replacement], generation: 1)
        #expect(form.connectedDevice(in: session) == nil)
        session.applyDeviceList([previous, offline], generation: 1)
        #expect(form.connectedDevice(in: session) == nil)
        session.applyDeviceList([target], generation: 1)
        #expect(form.connectedDevice(in: session) == nil)
        let newConnection = try #require(session.wirelessTarget(serial: target.serial))
        session.applyDeviceList([target], generation: 2)
        #expect(session.resolve(newConnection) == nil)
        form.tab = .manualIP
        #expect(form.result == nil)
        form.result = .failed("error")
        form.tab = .usbToWifi
        #expect(form.result == nil)
        form.tab = .manualIP
        #expect(form.result == nil)
    }

    @Test("Only a changed pairing endpoint invalidates the current code")
    func editingPairingAddress() {
        var form = AddDeviceState()
        form.pairInput = WirelessEndpointInput(host: "192.0.2.1:12345", port: "")
        form.pairingCode = "123456"
        form.pairInput.finishEditingHost()
        #expect(form.pairingCode == "123456")
        form.pairInput.port = "12346"
        #expect(form.pairingCode.isEmpty)
        form.pairingCode = "654321"
        form.pairInput.host = "192.0.2.2"
        #expect(form.pairingCode.isEmpty)
    }

    @Test("Reopening a targeted row resets its form only when idle, closing cancels the operation")
    func targetedWindowLifetime() async throws {
        _ = NSApplication.shared
        let session = SessionManager { _ in }
        let target = DiscoveredWirelessDevice(id: "a", name: "a", serviceType: "_adb-tls-pairing._tcp", address: "192.0.2.1:12345")
        session.discoveredWirelessDevices = [target]
        let window = DeviceDialogWindow()
        func open() { window.configure(for: .add(target), session: session) { _ in } }
        open()
        let first = try #require(window.contentView)
        open()
        let second = try #require(window.contentView)
        #expect(first !== second)
        let cancelled = await withCheckedContinuation { continuation in
            window.actions.start("正在配对") {
                open()
                #expect(window.contentView === second)
                window.close()
                let result = await session.pairAndConnectWirelessDevice(address: target.address, code: "123456")
                continuation.resume(returning: Task.isCancelled && result == .failed("已取消无线配对"))
            }
        }
        #expect(cancelled)
        #expect(!session.isPairingWireless && session.selectedDevice == nil)
    }

    @Test("Help supports hover, pin, second click, Escape and focus loss")
    func helpBehavior() throws {
        _ = NSApplication.shared
        let window = DeviceDialogWindow()
        defer { window.close() }
        let actions = window.actions
        actions.help.hover(true)
        #expect(actions.help == .hovering)
        actions.help.hover(false)
        #expect(actions.help == .hidden)
        actions.help.hover(true)
        actions.help.toggle()
        actions.help.hover(false)
        #expect(actions.help == .pinned)
        actions.help.toggle()
        #expect(actions.help == .hidden)
        actions.help.toggle()
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        #expect(actions.help == .hidden)
        actions.help.toggle()
        window.resignKey()
        #expect(actions.help == .hidden)
    }

    @Test("A failed scan clears old rows and a successful scan resets the warning")
    func failedScan() async throws {
        let suite = "MetalCast.DeviceSheet.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let exe = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        shift 2
        [ "$*" = "mdns services" ] || exit 2
        [ -e "\(dir.path)/ok" ] || exit 1
        /bin/sleep 0.15
        echo 'adb-new _adb-tls-connect._tcp 192.0.2.4:3456'
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let session = SessionManager(defaults: defaults, appService: adb) { _ in }
        session.discoveredWirelessDevices = [.init(id: "old", name: "old", serviceType: "_adb-tls-connect._tcp", address: "192.0.2.3:5555")]
        await session.scanWirelessDevices()
        #expect(session.discoveredWirelessDevices.isEmpty && session.wirelessScanFailed)
        try Data().write(to: dir.appendingPathComponent("ok"))
        session.discoveredWirelessDevices = [.init(id: "old", name: "adb-new", serviceType: "_adb-tls-connect._tcp", address: "192.0.2.4:11111")]
        let scan = Task { await session.scanWirelessDevices() }
        for _ in 0..<100 where !session.isScanningWireless { await Task.yield() }
        try #require(session.isScanningWireless)
        let resolved = await session.reconnectEndpoint(serial: "adb-new._adb-tls-connect._tcp")
        let snapshot = await scan.value
        #expect(resolved?.port == 3456)
        #expect(snapshot == session.discoveredWirelessDevices)
        #expect(!session.wirelessScanFailed && !session.isScanningWireless)
        #expect(session.discoveredWirelessDevices.map(\.address) == ["192.0.2.4:3456"])
    }
}
