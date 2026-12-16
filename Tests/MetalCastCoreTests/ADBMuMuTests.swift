import Foundation
import Testing
@testable import MetalCastCore

@Suite("MuMu application windows")
struct ADBMuMuTests {
    @Test("Only MuMu's matching secondary users are eligible, including a newly created stopped copy")
    func discovery() throws {
        let users = """
        0: id=0, name=Owner, flags=ADMIN|FULL|INITIALIZED|PRIMARY|SYSTEM (running) (current)
        1: id=10, name=nemu_multi_user_10, flags=FULL
        2: id=11, name=nemu_multi_user_11, flags=FULL|INITIALIZED (running)
        3: id=12, name=nemu_multi_user_99, flags=FULL
        4: id=13, name=Other, flags=FULL|INITIALIZED (running)
        5: id=14, name=nemu_multi_user_14, flags=FULL|DISABLED
        6: id=15, name=nemu_multi_user_15, flags=FULL
        7: id=16, name=nemu_multi_user_16, flags=FULL
        """
        let details = (10...15).map { id in
            let type = id == 15 ? "profile.MANAGED" : "full.SECONDARY"
            return "  UserInfo{\(id):nemu_multi_user_\(id):400} serialNo=\(id) isPrimary=false\n    Type: android.os.usertype.\(type)"
        }.joined(separator: "\n")
        let spaces = MuMu.copies(users: users, details: details)
        #expect(spaces == [.muMu(user: 10), .muMu(user: 11)])
        #expect(MuMu.copies(users: users, details: "").isEmpty)
        let copies = spaces.compactMap { AndroidApp(packageName: "com.test.probe", name: "Probe", isSystem: false, space: $0) }
        #expect(copies.map(\.id) == ["u10:com.test.probe", "u11:com.test.probe"])
        #expect(copies.allSatisfy { !$0.canRemove && $0.space.parent == 0 })
        #expect(Set(copies.map(\.title)).count == 2)
    }

    @Test("The primary, other HDMI and virtual screens cannot become a MuMu target")
    func displays() {
        let screen = #"    mBaseDisplayInfo=DisplayInfo{"HDMI", displayId 5", real 720 x 1612, type EXTERNAL, uniqueId "local:123", deviceProductInfo DeviceProductInfo{name=mumuscreen002, modelYear=null}}"#
        let others = [
            screen.replacingOccurrences(of: "displayId 5", with: "displayId 0"),
            screen.replacingOccurrences(of: "mumuscreen002", with: "TV"),
            screen.replacingOccurrences(of: "EXTERNAL", with: "VIRTUAL"),
            screen.replacingOccurrences(of: "local:123", with: "virtual:123"),
            screen.replacingOccurrences(of: "mBaseDisplayInfo", with: "mOverrideDisplayInfo")
        ].joined(separator: "\n")
        #expect(MuMu.externalDisplays(others).isEmpty)
        #expect(MuMu.externalDisplays(others + "\n" + screen) == [5])
    }

    @Test("The server only captures the selected display without managing device power or the clipboard")
    func arguments() {
        let args = ADBManager.buildServerArgs(serial: "DEVICE", appDisplay: true, muMuDisplayID: 17, maxSize: 720,
                                              powerOffOnClose: true, showTouches: true)
        #expect(args.contains("display_id=17"))
        #expect(args.contains("max_size=1280"))
        #expect(args.contains("audio=false"))
        #expect(args.contains("power_on=false"))
        #expect(args.contains("stay_awake=false"))
        #expect(args.contains("clipboard_autosync=false"))
        #expect(!args.contains { $0.hasPrefix("new_display") || $0.hasPrefix("vd_") || $0.hasPrefix("display_ime_policy") })
        #expect(!args.contains("power_off_on_close=true"))
        #expect(!args.contains("show_touches=true"))
        let virtual = ADBManager.buildServerArgs(serial: "DEVICE", appDisplay: true, localIME: false, maxSize: 720)
        #expect(virtual.contains("new_display=720x1280/300"))
        #expect(!virtual.contains { $0.hasPrefix("display_id=") || $0.hasPrefix("display_ime_policy") })
    }
}
