import Foundation
import Testing
@testable import MetalCastCore

@Suite("ADBShellClient")
struct ADBShellClientTests {
    private static func shellFrame(id: UInt8, payload: Data) -> Data {
        var d = Data([id])
        d.appendUInt32LE(UInt32(payload.count))
        d.append(payload)
        return d
    }

    private static func readShellFrame(from conn: MockADBTCPServer.MockConnection) async throws -> (id: UInt8, payload: Data) {
        let header = try await conn.readExact(5)
        let id = header[header.startIndex]
        let len = Int(header.readUInt32LE(at: 1))
        let payload = len > 0 ? try await conn.readExact(len) : Data()
        return (id, payload)
    }

    @Test("Folder creation and rename reject restricted, ambiguous and reserved names before opening a socket")
    func validateNameChanges() throws {
        let root = "/storage/emulated/0"
        func makeEntry(_ name: String, _ kind: ADBRemoteEntryKind) -> ADBRemoteEntry {
            ADBRemoteEntry(rawNameBytes: Data(name.utf8), displayName: name, isLosslessUTF8: true,
                           kind: kind, size: nil, isSizeReliable: false, mtime: nil)
        }
        func change(_ name: String, in parent: String? = nil, source: ADBRemoteEntry? = nil) throws -> String {
            try ADBShellClient.nameChangeScript(root: root, directory: parent.map { [Data($0.utf8)] } ?? [],
                                               source: source, name: name)
        }
        for name in ["", ".", "..", "a/b", "a\nb", ".metalcast-tmp-123", String(repeating: "字", count: 86)] {
            #expect(throws: ADBFileError.self) { try change(name) }
        }
        #expect(throws: ADBFileError.self) { try change("DaTa", in: "Android") }
        #expect(throws: ADBFileError.self) { try change("new", in: "Android", source: makeEntry("obb", .directory)) }
        #expect(throws: ADBFileError.self) { try change("new", source: makeEntry("Android", .directory)) }
        #expect(throws: ADBFileError.self) { try change("new", source: makeEntry("link", .symlink)) }
        let quoted = "Tom's $(date)"
        let folder = try change(quoted, in: "My Downloads")
        let escaped = try ADBPathUtils.escapeShellSingleQuoted(quoted)
        #expect(folder.contains("dst=" + escaped) && folder.contains("mkdir -- \"$dst\""))
        let rename = try change("old (2)", source: makeEntry(quoted, .regular))
        #expect(rename.contains("src=" + escaped) && rename.contains("mv -nT --"))
        #expect(rename.contains("[ ! -L \"$dst\" ]") && rename.contains("[ ! -e \"$src\" ]"))
    }

    @Test("Shell v2 inline command parses stdout/stderr/exit and rejects missing exit frame")
    func inlineExecutionAndMissingExitFrame() async throws {
        let server = try await MockADBTCPServer { conn in
            Task {
                defer { conn.close() }
                guard try await conn.readHostRequest() == "host:transport-id:3" else { return }
                try await conn.send(Data("OKAY".utf8))
                let service = try await conn.readHostRequest()
                try await conn.send(Data("OKAY".utf8))

                if service.contains("missing-exit") {
                    try await conn.send(Self.shellFrame(id: 1, payload: Data("partial\n".utf8)))
                    // Close without id=3 exit frame
                } else {
                    var resp = Self.shellFrame(id: 1, payload: Data("/storage/emulated/0\n".utf8))
                    resp.append(Self.shellFrame(id: 2, payload: Data("warn\n".utf8)))
                    resp.append(Self.shellFrame(id: 3, payload: Data([0])))
                    try await conn.sendFragmentedOneByte(Data(resp.prefix(7)), delayNanoseconds: 200_000)
                    try await conn.send(Data(resp.dropFirst(7)))
                }
            }
        }
        defer { server.stop() }

        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: server.port)
        let shell = ADBShellClient()

        let conn1 = ADBSocketConnection(endpoint: endpoint)
        defer { conn1.close() }
        try await conn1.connect()
        let root = try await shell.resolveSharedStorageRoot(connection: conn1, transportId: "3")
        #expect(root == "/storage/emulated/0")

        let conn2 = ADBSocketConnection(endpoint: endpoint)
        defer { conn2.close() }
        try await conn2.connect()
        do {
            _ = try await shell.execute(connection: conn2, transportId: "3", command: "echo missing-exit")
            Issue.record("Expected operationUnconfirmed when kIdExit is missing")
        } catch let error as ADBFileError {
            guard case .operationUnconfirmed = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
    }

    @Test("Commands >= 3800 bytes automatically switch to shell,v2,raw:sh stdin feeding")
    func longCommandUsesShStdinFallback() async throws {
        final class Capture: @unchecked Sendable {
            private let lock = NSLock()
            var openedService: String?
            var stdinData = Data()
            var closedStdin = false
            func setService(_ s: String) {
                lock.lock(); openedService = s; lock.unlock()
            }
            func appendStdin(_ d: Data) {
                lock.lock(); stdinData.append(d); lock.unlock()
            }
            func markClosed() {
                lock.lock(); closedStdin = true; lock.unlock()
            }
        }
        let capture = Capture()

        let server = try await MockADBTCPServer { conn in
            Task {
                defer { conn.close() }
                guard try await conn.readHostRequest() == "host:transport-id:3" else { return }
                try await conn.send(Data("OKAY".utf8))
                let service = try await conn.readHostRequest()
                capture.setService(service)
                try await conn.send(Data("OKAY".utf8))

                while true {
                    let (id, payload) = try await Self.readShellFrame(from: conn)
                    if id == 0 {
                        capture.appendStdin(payload)
                    } else if id == 4 {
                        capture.markClosed()
                        break
                    }
                }
                var resp = Self.shellFrame(id: 1, payload: Data("ok\n".utf8))
                resp.append(Self.shellFrame(id: 3, payload: Data([0])))
                try await conn.send(resp)
            }
        }
        defer { server.stop() }

        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: server.port)
        let conn = ADBSocketConnection(endpoint: endpoint)
        defer { conn.close() }
        try await conn.connect()

        let longCmd = "echo '" + String(repeating: "a", count: 4000) + "'"
        let shell = ADBShellClient()
        let result = try await shell.execute(connection: conn, transportId: "3", command: longCmd)

        #expect(result.usedStdinFallback == true)
        #expect(result.exitCode == 0)
        #expect(capture.openedService == "shell,v2,raw:sh")
        #expect(capture.closedStdin == true)
        #expect(String(data: capture.stdinData, encoding: .utf8) == longCmd + "\n")
    }

    @Test("Empty directory probe maps exit codes 0, 10, 11, 12, 13 and uses trailing-newline sentinel")
    func emptyDirectoryProbeCodes() async throws {
        let codes: [UInt8] = [0, 10, 11, 12, 13]
        actor CodeQueue {
            var remaining: [UInt8]
            init(_ items: [UInt8]) { remaining = items }
            func pop() -> UInt8 { remaining.removeFirst() }
        }
        let queue = CodeQueue(codes)

        let server = try await MockADBTCPServer { conn in
            Task {
                defer { conn.close() }
                guard try await conn.readHostRequest() == "host:transport-id:3" else { return }
                try await conn.send(Data("OKAY".utf8))
                let service = try await conn.readHostRequest()
                #expect(service.contains("p=$(pwd -P && echo x)"))
                try await conn.send(Data("OKAY".utf8))

                let code = await queue.pop()
                try await conn.send(Self.shellFrame(id: 3, payload: Data([code])))
            }
        }
        defer { server.stop() }

        let endpoint = try ADBServerEndpoint(host: "127.0.0.1", port: server.port)
        let shell = ADBShellClient()

        var results: [ADBEmptyDirectoryProbeResult] = []
        for _ in codes {
            let conn = ADBSocketConnection(endpoint: endpoint)
            defer { conn.close() }
            try await conn.connect()
            let res = try await shell.probeEmptyDirectory(
                connection: conn,
                transportId: "3",
                physicalRoot: "/storage/emulated/0",
                components: [Data("Empty\nDir".utf8)]
            )
            results.append(res)
        }

        #expect(results == [.accessibleEmpty, .notFound, .notDirectoryOrSymlink, .pathChanged, .permissionDenied])
    }

    @Test("A destination appearing during mv -n is a conflict even when mv exits successfully")
    func noClobberRace() throws {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let stage = dir.appendingPathComponent(".metalcast-tmp-test")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let physical = try #require(realpath(dir.path, nil))
        defer { free(physical) }
        let source = stage.appendingPathComponent("payload")
        try Data([1, 2, 3]).write(to: source)
        for (mode, status) in [(ADBCommitMode.mvNoClobberNoTarget, 0), (.mvNoClobberWithGuard, 1)] {
            let target = "file-\(status)"
            let script = try ADBShellClient.commitScript(parentPhysicalPath: String(cString: physical), tempDirName: stage.lastPathComponent,
                tempPayloadName: "payload", destinationName: target, commitMode: mode)
            // Simulate a competitor after the script's first existence check, at the exact point of mv.
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", "mv() { printf other > \"$4\"; return \(status); }\n" + script]
            try shell.run()
            shell.waitUntilExit()
            #expect(shell.terminationStatus == 22)
            #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
            #expect(try Data(contentsOf: dir.appendingPathComponent(target)) == Data("other".utf8))
        }
    }
}
