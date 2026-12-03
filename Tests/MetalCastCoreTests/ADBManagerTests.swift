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
            sleep 30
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

        let start = Date()
        await #expect(throws: ADBError.self) {
            _ = try await manager.connectWifi(ip: "10.128.0.151", port: 5555, timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(start) < 2.0)

        let calls = try String(contentsOf: logFile, encoding: .utf8)
        #expect(calls.contains("connect 10.128.0.151:5555"))
        #expect(calls.contains("disconnect 10.128.0.151:5555"))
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
}
