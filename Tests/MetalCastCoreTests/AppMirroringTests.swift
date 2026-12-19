import Foundation
import Testing
@testable import MetalCastCore

@Suite("Android application list and full-device args")
struct AppMirroringTests {
    @Test("Parse system apps, localized names, wrapped labels and repeated package IDs")
    func list() {
        let name = "📱 A long application name with extra text"
        let apps = AndroidApp.parseList("""
        [server] INFO: List of apps:
         * 设置                             com.android.settings
         - Work Chat                      com.example.work
         - \(name)
                                           com.example.long
         - Work Chat                      com.example.work
         - Bad                            +com.example.restart
        [server] INFO: finished
        """)
        #expect(apps.map(\.name) == ["设置", "Work Chat", name])
        #expect(apps.map(\.isSystem) == [true, false, false])
        #expect(apps.map(\.packageName) == ["com.android.settings", "com.example.work", "com.example.long"])
    }

    @Test("Reject invalid package identifiers")
    func packageValidation() throws {
        let app = try #require(AndroidApp(packageName: "com.example.app", name: "应用", isSystem: false))
        #expect(app.id == "com.example.app")
        for bad in ["", "?", "+com.example", "?name", "com.ex ample", "com.app\n", "com." + String(repeating: "x", count: 252)] {
            #expect(AndroidApp(packageName: bad, name: "", isSystem: false) == nil)
        }
    }

    @Test("Full-device server args emit max_size without virtual display flags")
    func options() {
        for size: UInt16 in [0, 720, 1080] {
            let normal = ADBManager.buildServerArgs(serial: "USB", transportId: "9", maxSize: size)
            #expect(normal.starts(with: ["-t", "9", "shell"]))
            #expect(!normal.contains { $0.hasPrefix("new_display") || $0.hasPrefix("vd_") || $0.hasPrefix("display_id=") })
            if size > 0 { #expect(normal.contains("max_size=\(size)")) }
        }
    }
}
