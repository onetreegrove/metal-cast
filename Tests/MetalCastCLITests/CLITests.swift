import Foundation
import Testing
import MetalCastCore
import MetalCastDiagnostics

@Suite("CLI diagnostics")
struct CLITests {
    @Test func requiresExplicitTarget() {
        for args in [[], ["--serial"], ["--serial", ""], ["--serial", "-a"], ["--serial", "a", "b"]] {
            #expect(VideoDiagnostics.target(arguments: args) == nil)
        }
        #expect(VideoDiagnostics.target(arguments: ["--serial", "A"]) == "A")
    }

    @Test("An explicit missing executable never falls back to a real adb")
    func noFallback() {
        let runner = ADBProcessRunner(customAdbPath: "/missing/\(UUID().uuidString)/adb")
        #expect(throws: ADBFileError.self) { try runner.resolveExecutableAdbURL() }
    }

    @Test("No devices, empty payload and early server exit return failure", arguments: ["none", "wrong", "empty", "exit"])
    func failureStatus(_ scenario: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let exe = folder.appendingPathComponent("mock-adb")
        let log = folder.appendingPathComponent("calls")
        let server = folder.appendingPathComponent("server")
        let script = """
        #!/bin/sh
        echo "$*" >> "\(log.path)"
        case "$*" in
            *"devices -l"*) echo "List of devices attached"
                if [ "\(scenario)" != none ]; then echo 'fake-serial device model:test transport_id:1'; fi ;;
            *" shell "*) exit 17 ;;
        esac
        """
        try Data(script.utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        if scenario == "empty" {
            try Data().write(to: server)
        } else {
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/scrcpy-server")
            try FileManager.default.copyItem(at: source, to: server)
        }
        let runner = ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] })
        try #require(try runner.resolveExecutableAdbURL().path == exe.path)
        let status = await VideoDiagnostics.run(runner: runner, server: server, serial: scenario == "wrong" ? "other" : "fake-serial")
        #expect(status == EXIT_FAILURE)
        let calls = try String(contentsOf: log, encoding: .utf8)
        if scenario == "exit" {
            #expect(calls.contains("control=false"))
            #expect(calls.contains("reverse --remove"))
        } else {
            #expect(!calls.contains(" push "))
            #expect(!calls.contains("reverse"))
        }
    }
}
