import Foundation
import Testing
@testable import MetalCastCore

@Suite("ADBProcessRunner")
struct ADBProcessRunnerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("metalcast-adb-runner-tests-\(UUID().uuidString)")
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

    @Test("run prepends -L endpoint and sanitizes child environment")
    func runPrependsAndSanitizes() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "ARGS:$*"
        echo "SOCK:${ADB_SERVER_SOCKET:-UNSET}"
        echo "ADDR:${ANDROID_ADB_SERVER_ADDRESS:-UNSET}"
        echo "PORT:${ANDROID_ADB_SERVER_PORT:-UNSET}"
        echo "EXTRA:${CUSTOM_VAR:-UNSET}"
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            environmentProvider: {
                [
                    "PATH": "/usr/bin:/bin",
                    "ADB_SERVER_SOCKET": "tcp:127.0.0.1:5044",
                    "ANDROID_ADB_SERVER_ADDRESS": "127.0.0.1",
                    "ANDROID_ADB_SERVER_PORT": "5044",
                    "CUSTOM_VAR": "preserved"
                ]
            }
        )

        let result = try await runner.run(args: ["devices", "-l"])
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("ARGS:-L tcp:127.0.0.1:5044 devices -l"))
        #expect(result.stdout.contains("SOCK:UNSET"))
        #expect(result.stdout.contains("ADDR:UNSET"))
        #expect(result.stdout.contains("PORT:UNSET"))
        #expect(result.stdout.contains("EXTRA:preserved"))
    }

    @Test("spawn also prepends -L endpoint and sanitizes child environment")
    func spawnPrependsAndSanitizes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let outputFile = dir.appendingPathComponent("spawn-env.txt")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        {
          echo "ARGS:$*"
          echo "SOCK:${ADB_SERVER_SOCKET:-UNSET}"
          echo "PORT:${ANDROID_ADB_SERVER_PORT:-UNSET}"
        } > "\(outputFile.path)"
        """)

        let endpoint = try ADBServerEndpoint(host: "localhost", port: 5066)
        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: endpoint,
            environmentProvider: {
                [
                    "ADB_SERVER_SOCKET": "tcp:127.0.0.1:9999",
                    "ANDROID_ADB_SERVER_PORT": "9999"
                ]
            }
        )

        let process = try runner.spawn(args: ["shell", "echo", "hi"])
        process.waitUntilExit()

        let recorded = try String(contentsOf: outputFile, encoding: .utf8)
        #expect(recorded.contains("ARGS:-L tcp:localhost:5066 shell echo hi"))
        #expect(recorded.contains("SOCK:UNSET"))
        #expect(recorded.contains("PORT:UNSET"))
    }

    @Test("An immediate server exit is observable before any socket has connected")
    func immediateExit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let adb = try makeMockExecutable(in: dir, scriptBody: "exit 17")
        let runner = ADBProcessRunner(customAdbPath: adb.path)
        let (stream, continuation) = AsyncStream<Int32>.makeStream()
        let process = try runner.spawn(args: ["shell"], onExit: { code in
            continuation.yield(code)
            continuation.finish()
        })
        process.waitUntilExit()
        let code = await stream.first(where: { _ in true })
        #expect(code == 17)
    }

    @Test("spawn delivers trailing diagnostics before the exit callback even without a newline")
    func trailingDiagnostics() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let adb = try makeMockExecutable(in: dir, scriptBody: "printf 'encoder failed' >&2; exit 1")
        let runner = ADBProcessRunner(customAdbPath: adb.path)
        let (stream, continuation) = AsyncStream<String>.makeStream()
        let process = try runner.spawn(args: ["shell"], onExit: { _ in
            continuation.finish()
        }, onOutput: { continuation.yield($0) })
        process.waitUntilExit()
        var text = ""
        for await chunk in stream { text += chunk }
        #expect(text == "encoder failed")
    }

    @Test("Concurrent cancellation terminates child processes promptly")
    func concurrentCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let markerFile = dir.appendingPathComponent("started.txt")
        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        echo "started" > "\(markerFile.path)"
        sleep 30
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )

        let tasks = (0..<4).map { _ in
            Task {
                try await runner.run(args: ["wait-for-device"])
            }
        }

        try await Task.sleep(nanoseconds: 150_000_000)
        for task in tasks {
            task.cancel()
        }

        let start = Date()
        for task in tasks {
            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
        }
        #expect(Date().timeIntervalSince(start) < 2.0)
    }

    @Test("run timeout terminates child process and reports adbServerStartFailed")
    func runTimeout() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockAdb = try makeMockExecutable(in: dir, scriptBody: "sleep 10")
        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )

        await #expect(throws: ADBFileError.self) {
            _ = try await runner.run(args: ["start-server"], timeout: 0.25)
        }
    }

    @Test("maxOutputBytes truncation inside multi-byte UTF-8 preserves valid prefix instead of empty string")
    func multiByteUtf8TruncationPreservesOutput() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockAdb = try makeMockExecutable(in: dir, scriptBody: """
        printf '中文测试输出ABCDEF'
        """)

        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )

        // 7 bytes splits inside the 3rd Chinese 3-byte UTF-8 character ("测" = bytes 6..8)
        let result = try await runner.run(args: ["version"], maxOutputBytes: 7)
        #expect(result.exitCode == 0)
        #expect(!result.stdout.isEmpty)
        #expect(result.stdout.hasPrefix("中文"))
    }

    @Test("Pre-cancelled and immediate-cancelled tasks do not crash releasing suspended DispatchSources")
    func preCancelledTaskDoesNotCrashOnSuspendedSources() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockAdb = try makeMockExecutable(in: dir, scriptBody: "sleep 1")
        let runner = ADBProcessRunner(
            customAdbPath: mockAdb.path,
            explicitEndpoint: try ADBServerEndpoint(),
            environmentProvider: { ["PATH": "/usr/bin:/bin"] }
        )

        for i in 0..<24 {
            let task = Task {
                if i % 2 == 0 {
                    await Task.yield()
                }
                return try await runner.run(args: ["version"])
            }
            if i % 3 == 0 {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
            task.cancel()

            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
        }
    }
}

extension ADBProcessRunnerTests {
    @Test func binaryOutputPreservesNonUTF8AndLimit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exe = try makeMockExecutable(in: dir, scriptBody: #"printf '\211\120\116\107\000\377\123'"#)
        let runner = ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] })
        let result = try await runner.runBinary(args: ["exec-out"], timeout: 2, maxOutputBytes: 6)
        #expect(result.exitCode == 0)
        #expect(result.stdout == Data([137, 80, 78, 71, 0, 255]))
    }
}
