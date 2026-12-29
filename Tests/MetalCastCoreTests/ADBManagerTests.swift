import Foundation
import Testing
@testable import MetalCastCore

@Suite("ADBManager")
struct ADBManagerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("metalcast-adb-manager-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMockExecutable(in dir: URL, scriptBody: String) throws -> URL {
        let url = dir.appendingPathComponent("mock-adb-\(UUID().uuidString).sh")
        let fullScript = "#!/bin/sh\n\(scriptBody)\n"
        try fullScript.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test(arguments: ["null", "1", "0", "denied"])
    func clipboardNoticeLifecycle(original: String) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let value = dir.appendingPathComponent("value")
        try original.write(to: value, atomically: true, encoding: .utf8)
        let adb = try makeMockExecutable(in: dir, scriptBody: """
        shift 2
        [ "$1 $2 $3" = "-t 42 shell" ] || exit 1
        getprop() { echo 32; }
        am() { echo 10; }
        settings() {
            [ "$1 $2 $4 $5" = "--user 10 secure clipboard_show_access_notifications" ] || exit 1
            case "$3" in
              get) if [ "\(original)" = denied ]; then echo 1; else cat "\(value.path)"; fi ;;
              put) [ "\(original)" != denied ] || return 1; printf %s "$6" > "\(value.path)" ;;
              delete) printf null > "\(value.path)" ;;
            esac
        }
        eval "$4"
        """)
        let manager = ADBManager(runner: ADBProcessRunner(customAdbPath: adb.path,
                                                         explicitEndpoint: try ADBServerEndpoint()))
        let device = ADBDevice(serial: "SERIAL", state: .device, transportId: "42")
        let state = await manager.silenceClipboardNotices(on: device)
        #expect((state != nil) == (original == "null" || original == "1"))
        #expect(try String(contentsOf: value, encoding: .utf8) == (original == "denied" ? original : "0"))
        if let state { await manager.restoreClipboardNotices(state, on: device) }
        #expect(try String(contentsOf: value, encoding: .utf8) == original)
    }

    @Test("connectWifi times out cleanly and disconnects zombie offline transport")
    func connectWifiTimeoutCleansUpOfflineTransport() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("adb-calls.log")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "$*" >> "\(logFile.path)"
        # Strip leading -L <endpoint>
        shift 2
        case "$1" in
          devices)
            echo "List of devices attached"
            ;;
          connect)
            echo $$ > "\(dir.path)/connect.pid"
            exec /bin/sleep 30
            ;;
          disconnect)
            echo "disconnected $2"
            ;;
        esac
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        do {
            _ = try await manager.connectWifi(ip: "10.128.0.151", port: 5555, timeout: 0.3)
            Issue.record("Expected adb connect to time out")
        } catch ADBError.commandFailed(let message) {
            #expect(message.contains("连接 10.128.0.151:5555 超时"))
        }

        // The preflight and cleanup commands can queue behind other suites.
        // Verify the timed-out process and protocol, independent of that delay.
        let text = try String(contentsOf: dir.appendingPathComponent("connect.pid"), encoding: .utf8)
        let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        try #require(pid > 0)
        let deadline = ContinuousClock.now + .seconds(2)
        while kill(pid, 0) == 0 && .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        let calls = try String(contentsOf: logFile, encoding: .utf8)
        let commands = calls.split(separator: "\n").map { $0.split(separator: " ").dropFirst(2).joined(separator: " ") }
        #expect(commands == ["devices -l", "connect 10.128.0.151:5555", "disconnect 10.128.0.151:5555"])
    }

    @Test("connectWifi clears stale offline transport before reconnecting and rejects offline status")
    func connectWifiRejectsStaleOfflineDevice() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("adb-calls.log")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "$*" >> "\(logFile.path)"
        shift 2
        case "$1" in
          devices)
            echo "List of devices attached"
            echo "192.168.1.50:5555\toffline\ttransport_id:5"
            ;;
          disconnect)
            echo "disconnected $2"
            ;;
          connect)
            echo "connected to 192.168.1.50:5555"
            ;;
        esac
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        let ok = try await manager.connectWifi(ip: "192.168.1.50", port: 5555, timeout: 1.0)
        #expect(!ok)

        let calls = try String(contentsOf: logFile, encoding: .utf8)
        #expect(calls.contains("disconnect 192.168.1.50:5555"))
    }

    @Test("connectWifi succeeds when device state reaches device")
    func connectWifiSucceedsWhenDeviceOnline() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stateFile = dir.appendingPathComponent("connected.flag")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        shift 2
        case "$1" in
          devices)
            echo "List of devices attached"
            if [ -f "\(stateFile.path)" ]; then
              echo "192.168.1.50:5555\tdevice\tmodel:Pixel\ttransport_id:9"
            fi
            ;;
          connect)
            touch "\(stateFile.path)"
            echo "connected to 192.168.1.50:5555"
            ;;
        esac
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        let ok = try await manager.connectWifi(ip: "192.168.1.50", port: 5555, timeout: 1.0)
        #expect(ok)
    }

    @Test("Mirror operations keep the original transport for every command including cleanup")
    func boundMirrorCommands() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("commands")
        let exe = try makeMockExecutable(in: dir, scriptBody: """
        shift 2
        echo "$*" >> "\(log.path)"
        case "$*" in
          "-t 42 get-serialno") echo SERIAL ;;
          "-t 42 shell am get-current-user") echo 7 ;;
          *) echo Success ;;
        esac
        """)
        let manager = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let device = ADBDevice(serial: "SERIAL", state: .device, transportId: "42")
        let id = UUID()
        let remote = ADBManager.mirrorServerPath(id: id)
        let server = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/scrcpy-server")
        try await manager.pushServer(serial: device.serial, transportId: "42", localPath: server.path, remotePath: remote)
        try await manager.reverse(serial: device.serial, transportId: "42", remoteSocket: "scrcpy_1234", localPort: 32000)
        let args = ADBManager.buildServerArgs(serial: device.serial, transportId: "42", serverRemotePath: remote, powerOn: false)
        #expect(args.starts(with: ["-t", "42", "shell", "CLASSPATH=" + remote]))
        #expect(args.contains("power_on=false"))
        let apk = dir.appendingPathComponent("app.apk")
        try Data().write(to: apk)
        try await manager.installApk(serial: device.serial, transportId: "42", apkPath: apk.path)
        try await manager.setLockedDeviceRotation(serial: device.serial, transportId: "42", rotation: 1)
        try await manager.removeReverse(serial: device.serial, transportId: "42", remoteSocket: "scrcpy_1234")
        try await manager.removeMirrorServer(from: device, id: id)
        let commands = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(commands.filter { $0.contains(" install ") } == ["-t 42 install -r --user 7 \(apk.path)"])
        #expect(commands.allSatisfy { $0.hasPrefix("-t 42 ") })
        #expect(commands.contains("-t 42 reverse --remove localabstract:scrcpy_1234"))
        #expect(commands.last == "-t 42 shell rm -f \(remote)")
    }

    @Test("App listing rejects old systems before push and cleans up the exact jar on failure")
    func appListingErrors() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("commands")
        let exe = try makeMockExecutable(in: dir, scriptBody: """
        shift 2
        echo "$*" >> "\(log.path)"
        case "$*" in
          "-t 1 shell getprop "*) echo 28 ;;
          "-t 2 shell getprop "*) echo 34 ;;
          *list_apps=true*) exit 1 ;;
        esac
        """)
        let manager = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let server = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/scrcpy-server")
        for id in ["1", "2"] {
            let device = ADBDevice(serial: "SERIAL", state: .device, transportId: id)
            await #expect(throws: ADBError.self) {
                _ = try await manager.listMirrorApps(on: device, serverPath: server.path)
            }
        }
        let commands = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        try #require(commands.count == 5)
        #expect(commands[0].hasPrefix("-t 1 shell getprop"))
        #expect(commands[1].hasPrefix("-t 2 shell getprop"))
        let remote = try #require(commands[2].split(separator: " ").last)
        #expect(remote.hasPrefix("/data/local/tmp/metalcast-"))
        #expect(commands[3].hasPrefix("-t 2 shell CLASSPATH=\(remote) "))
        #expect(commands[4] == "-t 2 shell rm -f \(remote)")
    }

    @Test("buildServerArgs emits expected defaults and optional flags")
    func buildServerArgsFlags() {
        let defaultArgs = ADBManager.buildServerArgs(serial: "ABC123")
        #expect(defaultArgs.contains("audio=true"))
        #expect(defaultArgs.contains("control=true"))
        #expect(defaultArgs.contains("audio_codec=raw"))
        #expect(defaultArgs.contains("stay_awake=true"))
        #expect(!defaultArgs.contains(where: { $0.hasPrefix("audio_dup=") }))
        #expect(!defaultArgs.contains(where: { $0.hasPrefix("power_off_on_close=") }))
        #expect(!defaultArgs.contains(where: { $0.hasPrefix("show_touches=") }))
        #expect(!defaultArgs.contains(where: { $0.hasPrefix("clipboard_autosync=") }))
        #expect(!defaultArgs.contains(where: { $0.hasPrefix("capture_orientation=") }))

        let dupPlaybackArgs = ADBManager.buildServerArgs(
            serial: "ABC123",
            audio: true,
            audioSource: "output",
            audioDup: true,
            stayAwake: false,
            powerOffOnClose: true,
            showTouches: true,
            clipboardAutosync: false,
            captureOrientation: "@90"
        )
        #expect(dupPlaybackArgs.contains("audio_source=playback"))
        #expect(dupPlaybackArgs.contains("audio_dup=true"))
        #expect(dupPlaybackArgs.contains("stay_awake=false"))
        #expect(dupPlaybackArgs.contains("power_off_on_close=true"))
        #expect(dupPlaybackArgs.contains("show_touches=true"))
        #expect(dupPlaybackArgs.contains("clipboard_autosync=false"))
        #expect(dupPlaybackArgs.contains("capture_orientation=@90"))

        let micArgs = ADBManager.buildServerArgs(
            serial: "ABC123",
            audio: true,
            audioSource: "mic",
            audioDup: true
        )
        #expect(micArgs.contains("audio_source=mic"))
        #expect(!micArgs.contains("audio_dup=true"))

        let readOnlyArgs = ADBManager.buildServerArgs(
            serial: "ABC123",
            control: false,
            stayAwake: true,
            powerOffOnClose: true,
            showTouches: true,
            clipboardAutosync: false
        )
        #expect(readOnlyArgs.contains("control=false"))
        #expect(!readOnlyArgs.contains(where: { $0.hasPrefix("stay_awake=") }))
        #expect(!readOnlyArgs.contains(where: { $0.hasPrefix("power_off_on_close=") }))
        #expect(!readOnlyArgs.contains(where: { $0.hasPrefix("show_touches=") }))
        #expect(!readOnlyArgs.contains(where: { $0.hasPrefix("clipboard_autosync=") }))
    }

    @Test("nextLockedRotation toggles reliably and recovers when portrait-locked apps ignore previous request")
    func nextLockedRotationToggleBehavior() {
        #expect(ADBManager.nextLockedRotation(isCurrentlyLandscape: false, lastRequestedRotation: nil) == 1)
        #expect(ADBManager.nextLockedRotation(isCurrentlyLandscape: true, lastRequestedRotation: nil) == 0)
        #expect(ADBManager.nextLockedRotation(isCurrentlyLandscape: false, lastRequestedRotation: 1) == 0)
        #expect(ADBManager.nextLockedRotation(isCurrentlyLandscape: false, lastRequestedRotation: 0) == 1)
        #expect(ADBManager.nextLockedRotation(isCurrentlyLandscape: true, lastRequestedRotation: 1) == 0)
    }

    @Test("setLockedDeviceRotation uses wm user-rotation lock natively and skips settings fallback on success")
    func setLockedDeviceRotationUsesWmNative() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("adb-calls.log")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "$*" >> "\(logFile.path)"
        exit 0
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        try await manager.setLockedDeviceRotation(serial: "ABC123", rotation: 1)

        let calls = try String(contentsOf: logFile, encoding: .utf8)
        #expect(calls.contains("-s ABC123 shell wm user-rotation lock 1"))
        #expect(!calls.contains("settings put"))
    }

    @Test("setLockedDeviceRotation falls back to settings put when wm user-rotation is unsupported")
    func setLockedDeviceRotationFallsBackToSettingsPut() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("adb-calls.log")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "$*" >> "\(logFile.path)"
        if echo "$*" | grep -q "wm user-rotation"; then
          echo "Unknown command: user-rotation" >&2
          exit 1
        fi
        exit 0
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        try await manager.setLockedDeviceRotation(serial: "ABC123", rotation: 1)

        let calls = try String(contentsOf: logFile, encoding: .utf8)
        #expect(calls.contains("-s ABC123 shell wm user-rotation lock 1"))
        #expect(calls.contains("settings put system accelerometer_rotation 0 && settings put system user_rotation 1"))
    }

    @Test("Pairing accepts exactly six ASCII digits and preserves a leading zero")
    func validatePairingCode() {
        #expect(ADBManager.normalizedPairingCode(" 012345\n") == "012345")
        for invalid in ["", "12345", "1234567", "abcdefg", "12345a", "123 456", "１２３４５６"] {
            #expect(ADBManager.normalizedPairingCode(invalid) == nil)
        }
    }

    @Test("pairDeviceDetailed parses pairing GUID and formats IPv6 endpoints")
    func pairDeviceDetailedSuccessAndGuid() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("adb-calls.log")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "$*" >> "\(logFile.path)"
        shift 2
        if [ "$1" = "pair" ]; then
          echo "Successfully paired to $2 [guid=adb-2A123456-xyz]"
          exit 0
        fi
        exit 1
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        let res = try await manager.pairDeviceDetailed(ip: "fe80::1", port: 37123, code: "482910")
        #expect(res.success)
        #expect(res.pairedGuid == "adb-2A123456-xyz")

        let calls = try String(contentsOf: logFile, encoding: .utf8)
        #expect(calls.contains("pair [fe80::1]:37123 482910"))
    }

    @Test("pairDeviceDetailed keeps stderr error details when stdout contains daemon startup banner")
    func pairDeviceDetailedPreservesStderrOnFailure() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "* daemon started successfully"
        echo "Failed: Wrong password or connection dropped" >&2
        exit 1
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        let res = try await manager.pairDeviceDetailed(address: "192.168.1.50:37123", code: "000000")
        #expect(!res.success)
        #expect(res.pairedGuid == nil)
        #expect(res.message.contains("Wrong password or connection dropped"))
    }

    @Test("DiscoveredWirelessDevice endpoint parsing and post-pair candidate selection")
    func wirelessEndpointAndCandidateSelection() {
        let ipv4 = DiscoveredWirelessDevice.parseEndpoint("192.168.1.50:37123")
        #expect(ipv4.ip == "192.168.1.50")
        #expect(ipv4.port == 37123)

        let bracketedIpv6 = DiscoveredWirelessDevice.parseEndpoint("[fe80::1]:42345")
        #expect(bracketedIpv6.ip == "fe80::1")
        #expect(bracketedIpv6.port == 42345)

        let bareIpv6 = DiscoveredWirelessDevice.parseEndpoint("fe80::1")
        #expect(bareIpv6.ip == "fe80::1")
        #expect(bareIpv6.port == nil)

        let discovered = [
            DiscoveredWirelessDevice(id: "p1", name: "adb-2A123456-xyz", serviceType: "_adb-tls-pairing._tcp", address: "192.168.1.50:37123"),
            DiscoveredWirelessDevice(id: "c_other", name: "adb-OTHER-111", serviceType: "_adb-tls-connect._tcp", address: "192.168.1.50:40001"),
            DiscoveredWirelessDevice(id: "c_guid", name: "adb-2A123456-xyz", serviceType: "_adb-tls-connect._tcp", address: "192.168.1.50:42345")
        ]

        let byGuid = DiscoveredWirelessDevice.selectConnectCandidate(
            from: discovered,
            pairedHostIP: "192.168.1.50",
            pairedGuid: "adb-2A123456-xyz"
        )
        #expect(byGuid?.id == "c_guid")

        let byIpFallback = DiscoveredWirelessDevice.selectConnectCandidate(
            from: [discovered[0], discovered[1]],
            pairedHostIP: "192.168.1.50",
            pairedGuid: nil
        )
        #expect(byIpFallback?.id == "c_other")

        let existing = ADBDevice(serial: "192.168.1.50:5555", state: .device)
        let autoByGuid = ADBDevice(serial: "adb-2A123456-xyz._adb-tls-connect._tcp", state: .device)
        let selected = ADBDevice.selectAutoConnectedDevice(
            from: [existing, autoByGuid],
            pairedHostIP: "192.168.1.50",
            pairedGuid: "adb-2A123456-xyz",
            previousOnlineSerials: ["192.168.1.50:5555"]
        )
        #expect(selected?.serial == autoByGuid.serial)
    }

    @Test("getMdnsServices deduplicates identical rows and keeps distinct service types")
    func getMdnsServicesDeduplicates() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        shift 2
        if [ "$1" = "mdns" ] && [ "$2" = "services" ]; then
          echo "List of discovered mdns services"
          printf "adb-123\t_adb-tls-connect._tcp\t192.168.1.50:42345\n"
          printf "adb-123\t_adb-tls-connect._tcp\t192.168.1.50:42345\n"
          printf "adb-123\t_adb-tls-pairing._tcp\t192.168.1.50:42345\n"
          exit 0
        fi
        exit 1
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )
        let manager = ADBManager(runner: runner)

        let services = try await manager.getMdnsServices()
        #expect(services.count == 2)
        #expect(Set(services.map(\.id)).count == 2)
    }
}
