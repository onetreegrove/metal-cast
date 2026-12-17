import Foundation
import Testing
@testable import MetalCastCore

@Suite("scrcpy application display protocol")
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

    @Test("START_APP names exactly one package with no stop or search prefix")
    func start() throws {
        let app = try #require(AndroidApp(packageName: "com.example.app", name: "应用", isSystem: false))
        #expect(ControlMessage.startApp(app).serialize() == Data([16, 15]) + Data(app.id.utf8))
        for bad in ["", "?", "+com.example", "?name", "com.ex ample", "com.app\n", "com." + String(repeating: "x", count: 252)] {
            #expect(AndroidApp(packageName: bad, name: "", isSystem: false) == nil)
        }
    }

    @Test("App display dimensions never leak into whole-device launches")
    func options() {
        for (size, config): (UInt16, String) in [(0, ""), (720, "720x1280/300"), (1080, "1080x1920/420")] {
            let args = ADBManager.buildServerArgs(serial: "USB", transportId: "9", appDisplay: true, maxSize: size)
            #expect(args.starts(with: ["-t", "9", "shell"]))
            #expect(args.contains("new_display=\(config)"))
            #expect(args.contains("vd_system_decorations=false"))
            #expect(args.contains("vd_destroy_content=true"))
            #expect(args.contains("display_ime_policy=local"))
            #expect(args.contains("clipboard_autosync=false"))
            #expect(args.contains("audio=false") && args.contains("power_on=false") && args.contains("stay_awake=false"))
            #expect(!args.contains("max_size=\(size)"))
            let normal = ADBManager.buildServerArgs(serial: "USB", maxSize: size)
            #expect(!normal.contains { $0.hasPrefix("new_display") || $0.hasPrefix("vd_") })
            if size > 0 { #expect(normal.contains("max_size=\(size)")) }
        }
    }
}

extension AppMirroringTests {
    @Test("Explicit display size and independent encoder limit survive a 720 or 1080 long-edge selection")
    func separateEncoderLimit() {
        let spec = VirtualDisplaySpec(width: 1920, height: 1080, dpi: 420)
        let args = ADBManager.buildServerArgs(serial: "A", appDisplay: true, virtualDisplay: spec, maxSize: 960)
        #expect(args.contains("new_display=1920x1080/420") && args.contains("flex_display=false"))
        #expect(args.contains("max_size=960"))
        let native = ADBManager.buildServerArgs(serial: "A", appDisplay: true, muMuDisplayID: 8,
                                                virtualDisplay: spec, maxSize: 720)
        #expect(native.contains("display_id=8") && native.contains("max_size=720"))
        #expect(!native.contains { $0.hasPrefix("new_display") || $0.hasPrefix("flex_display") })
        let physical = ADBManager.buildServerArgs(serial: "A", appDisplay: true,
            virtualDisplay: .init(width: 0, height: 0, dpi: 320), maxSize: 1080)
        #expect(physical.contains("new_display=") && physical.contains("max_size=1080"))
    }
}
