import Foundation
import Testing
@testable import MetalCastCore

@Suite("Android package operations")
struct ADBAppServiceTests {
    @Test("Inventory includes non-launchable packages and treats system classification conservatively")
    func inventory() throws {
        let launch = try #require(AndroidApp(packageName: "com.example.chat", name: "聊天", isSystem: false))
        let protected = try #require(AndroidApp(packageName: "com.example.system", name: "工具", isSystem: true))
        let catalog = AndroidAppCatalog.merge(
            user: 7, thirdParty: """
            package:com.example.chat versionCode:10
            package:com.example.background versionCode:22
            package:com.example.system versionCode:30
            package:com.example.both versionCode:4
            """, system: """
            package:android versionCode:34
            package:com.example.both versionCode:5
            package:android.settings versionCode:34
            """, launchers: [launch, protected])
        #expect(catalog.user == 7 && catalog.apps.count == 6)
        let chat = try #require(catalog.apps.first { $0.packageName == launch.packageName })
        #expect(chat.id == "u7:com.example.chat" && chat.space == .personal(7))
        #expect(chat.canLaunch && chat.name == launch.name && !chat.isSystem && chat.versionCode == "10")
        let background = try #require(catalog.apps.first { $0.packageName == "com.example.background" })
        #expect(!background.canLaunch && background.name == background.packageName)
        #expect(catalog.apps.filter(\.isSystem).count == 4)
    }

    @Test("Normal and force-stop launch use distinct length-prefixed control messages")
    func restart() throws {
        let app = try #require(AndroidApp(packageName: "com.example.app", name: "Test", isSystem: false))
        #expect(ControlMessage.startApp(app).serialize() == Data([16, 15]) + Data(app.id.utf8))
        #expect(ControlMessage.startApp(app, forceStop: true).serialize() == Data([16, 16, 43]) + Data(app.id.utf8))
        let long = try #require(AndroidApp(packageName: "com." + String(repeating: "a", count: 251), name: "", isSystem: false))
        #expect(ControlMessage.startApp(long, forceStop: true).serialize().isEmpty)
    }

    @Test("Install and uninstall bind the transport and user and refuse ambiguous, stale or protected packages")
    func packageCommands() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mc-pkg-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("commands")
        let exe = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        shift 2
        echo "$*" >> "\(log.path)"
        case "$*" in
          "-t 42 get-serialno") echo SERIAL ;;
          "-t 42 shell am get-current-user") echo 7 ;;
          "-t 42 shell pm list packages -3 --show-versioncode --user 7 "*)
            echo 'package:com.demo.client versionCode:11'
            echo 'package:com.demo.client.dev versionCode:12' ;;
          "-t 42 shell pm uninstall --user 7 com.demo.client") echo Success ;;
          "-t 42 install -r --user 7 "*)
            [ "$#" -eq 7 ] || exit 1
            case "$7" in
              *bad.apk) echo 'Failure [INVALID_APK]' ;;
              *) echo 'Performing Streamed Install'; echo Success ;;
            esac ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let service = ADBManager(runner: ADBProcessRunner(customAdbPath: exe.path, environmentProvider: { [:] }))
        let device = ADBDevice(serial: "SERIAL", state: .device, transportId: "42")
        let apk = dir.appendingPathComponent("Title with spaces.apk")
        let invalid = dir.appendingPathComponent("bad.apk")
        try Data().write(to: apk)
        try Data().write(to: invalid)
        try await service.changePackage(.install(apk), on: device, user: 7)
        let valid = try #require(AndroidApp(packageName: "com.demo.client", name: "", isSystem: false, versionCode: "11", space: .personal(7)))
        try await service.changePackage(.uninstall(valid), on: device, user: 7)
        for (name, system, version) in [("com.demo", false, "11"), ("com.demo.client", true, "11"), ("com.demo.client", false, "10")] {
            let app = try #require(AndroidApp(packageName: name, name: "", isSystem: system, versionCode: version, space: .personal(7)))
            await #expect(throws: ADBError.self) {
                try await service.changePackage(.uninstall(app), on: device, user: 7)
            }
        }
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.install(invalid), on: device, user: 7)
        }
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.install(apk), on: device, user: 0)
        }
        let changed = ADBDevice(serial: "OTHER", state: .device, transportId: "42")
        await #expect(throws: ADBError.self) {
            try await service.changePackage(.uninstall(valid), on: changed, user: 7)
        }
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.filter { $0.contains(" pm uninstall ") }.count == 1)
        #expect(lines.filter { $0.contains(" install ") }.count == 2)
    }
}
