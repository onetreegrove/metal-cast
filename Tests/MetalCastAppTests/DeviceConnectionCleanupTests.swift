import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Manual offline connection cleanup")
struct DeviceConnectionCleanupTests {
    let old = ADBDevice(serial: "127.0.0.1:16384", state: .offline, transportId: "5")
    let phone = ADBDevice(serial: "USB-A", state: .device, transportId: "1")
    let wifi = ADBDevice(serial: "192.0.2.1:5555", state: .offline, transportId: "6")
    let ipv6 = ADBDevice(serial: "[::1]:5555", state: .offline, transportId: "7")

    private func withServer(_ devices: [ADBDevice], _ test: (SessionManager, URL) async throws -> Void) async throws {
        let name = "MetalCast.Disconnect.\(UUID())"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let executable = dir.appendingPathComponent("adb")
        let script = #"""
        #!/bin/sh
        cd "\#(dir.path)" || exit 1
        shift 2
        case "$*" in
          "devices -l")
            if [ -f broken ]; then echo "unavailable"; exit 0; fi
            echo 'List of devices attached'
            cat list ;;
          "disconnect "*)
            echo "$*" >> calls
            if [ "$2" = "192.0.2.1:5555" ]; then echo 'failed' >&2; exit 1; fi
            if [ "$2" = "[::1]:5555" ]; then exit 0; fi
            grep -v -F "$2 " list > next
            mv next list
            if [ -f interrupt ]; then touch broken; fi ;;
          *) echo "$*" >> calls; exit 1 ;;
        esac
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try writeList(devices, dir)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: executable.path, environmentProvider: { [:] }))
        let manager = SessionManager(defaults: defaults, appService: adb) { _ in }
        manager.applyDeviceList(devices, generation: 7)
        try await test(manager, dir)
        await manager.stopAllAndAwaitCleanup()
    }

    private func writeList(_ devices: [ADBDevice], _ dir: URL) throws {
        let lines = devices.map { "\($0.serial) \($0.state.rawValue) transport_id:\($0.transportId ?? "0")" }
        try lines.joined(separator: "\n").write(to: dir.appendingPathComponent("list"), atomically: true, encoding: .utf8)
    }

    private func calls(_ dir: URL) throws -> [String] {
        let url = dir.appendingPathComponent("calls")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    @Test("Only complete offline network targets qualify")
    func candidates() {
        #expect(old.offlineEndpoint != nil)
        #expect(ipv6.offlineEndpoint?.ip == "::1")
        for serial in ["USB.A", "emulator-5554", "adb-x._adb-tls-connect._tcp", "10.0.0.1", "x:0", "x:65536", "::1:5555"] {
            #expect(ADBDevice(serial: serial, state: .offline).offlineEndpoint == nil)
        }
        for state: ADBDevice.DeviceState in [.unknown, .device, .unauthorized, .recovery, .bootloader] {
            #expect(ADBDevice(serial: old.serial, state: state).offlineEndpoint == nil)
        }
    }

    @Test("Single removal preserves matching preferences, history and both active mirrors")
    func removeSingle() async throws {
        let peer = ADBDevice(serial: "192.0.2.1:5556", state: .device, transportId: "2")
        try await withServer([phone, peer, old, wifi]) { manager, dir in
            manager.startOrFocus(device: phone)
            manager.startOrFocus(device: peer)
            manager.preferences.save(.init(), for: old)
            manager.deviceHistory.update(from: [], to: [ADBDevice(serial: old.serial, state: .device)])
            let before = manager.deviceHistory.record(for: old.serial)
            let result = await manager.removeOfflineConnections([old], generation: 7)
            #expect(result.removed == 1 && result.failed == 0 && result.interruption == nil)
            let commands = try calls(dir)
            #expect(commands == ["disconnect 127.0.0.1:16384"])
            #expect(manager.devices == [phone, peer, wifi])
            #expect(manager.sessions.count == 2 && manager.sessions.values.allSatisfy { $0.isCurrent })
            #expect(manager.preferences.hasCustomOptions(for: old))
            #expect(manager.deviceHistory.record(for: old.serial) == before)
            let plan = try await manager.scanProjectionSettings()
            #expect(plan.items.map(\.id) == [old.serial])
        }
    }

    @Test("Count failed commands and zero-exit no-ops, continue to the next unique endpoint")
    func partialFailure() async throws {
        try await withServer([phone, old, wifi, ipv6]) { manager, dir in
            let result = await manager.removeOfflineConnections([wifi, ipv6, old, old, phone], generation: 7)
            #expect(result.removed == 1 && result.failed == 2 && result.skipped == 2)
            let commands = try calls(dir)
            #expect(commands == ["disconnect 192.0.2.1:5555", "disconnect [::1]:5555", "disconnect 127.0.0.1:16384"])
            #expect(manager.devices == [phone, wifi, ipv6])
        }
    }

    @Test("Stale generation, reconnects, reused addresses, duplicates and pairing are protected")
    func recheck() async throws {
        try await withServer([old, wifi, ipv6]) { manager, dir in
            let all = manager.devices
            manager.isPairingWireless = true
            #expect(await manager.removeOfflineConnections(all, generation: 7).skipped == 3)
            manager.isPairingWireless = false
            #expect(await manager.removeOfflineConnections(all, generation: 6).skipped == 3)
            try writeList([
                ADBDevice(serial: old.serial, state: .device, transportId: "5"),
                ADBDevice(serial: wifi.serial, state: .offline, transportId: "30"),
                ipv6, ADBDevice(serial: ipv6.serial, state: .unauthorized, transportId: "8")
            ], dir)
            #expect(await manager.removeOfflineConnections(all, generation: 7).skipped == 3)
            let commands = try calls(dir)
            #expect(commands.isEmpty)
        }
    }

    @Test("Stop the batch when ADB cannot return a complete list")
    func interrupted() async throws {
        try await withServer([old, wifi]) { manager, dir in
            try Data().write(to: dir.appendingPathComponent("interrupt"))
            let result = await manager.removeOfflineConnections([old, wifi], generation: 7)
            #expect(result.interruption != nil && result.removed == 0)
            #expect(manager.canStartCleanup)
            let retry = await manager.removeOfflineConnections([wifi], generation: 7)
            #expect(retry.interruption != nil)
            let commands = try calls(dir)
            #expect(commands == ["disconnect 127.0.0.1:16384"])
        }
    }
}
