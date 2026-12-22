import Foundation
import Testing
@testable import MetalCastCore

@Suite("MuMu cloner user discovery")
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

    @Test("requiresMuMuManager stays true when a MuMu copy has no launcher entry")
    func requiresMuMuManagerWithHiddenCopy() throws {
        let original = try #require(AndroidApp(packageName: "com.test.probe", name: "Probe", isSystem: false, space: .personal(0)))
        let catalog = AndroidAppCatalog(user: 0, apps: [original], launchWarning: nil, profile: .muMu,
                                        muMuCopyPackages: [original.packageName])
        #expect(catalog.requiresMuMuManager(original))
        #expect(catalog.markingCopiesIncomplete().muMuCopyPackages == [original.packageName])
    }
}

extension ADBMuMuTests {
    @Test("Follow only a focused MuMu monitor, never an unrelated display or stale snapshot")
    func displayFocus() {
        let base = """
          mBaseDisplayInfo=DisplayInfo{"内置屏幕", displayId 0", state ON, type INTERNAL, deviceProductInfo DeviceProductInfo{name=mumuscreen000, ...}}
          mBaseDisplayInfo=DisplayInfo{"HDMI 屏幕", displayId 84", state ON, type EXTERNAL, deviceProductInfo DeviceProductInfo{name=mumuscreen061, ...}}
          mBaseDisplayInfo=DisplayInfo{"HDMI 屏幕", displayId 99", state ON, type EXTERNAL, deviceProductInfo DeviceProductInfo{name=mumuscreen062, ...}}
        """
        let focused = "  mTopFocusedDisplayId=84\n" + base
        #expect(MuMu.focusedDisplay(focused) == 84)
        #expect(MuMu.focusedDisplay("mTopFocusedDisplayId=99\n" + base) == 99)
        #expect(MuMu.focusedDisplay("mTopFocusedDisplayId=0\n" + base) == 0)
        #expect(MuMu.focusedDisplay("mTopFocusedDisplayId=8\n" + base) == nil)
        #expect(MuMu.focusedDisplay("mTopFocusedDisplayId=99\n" + focused) == nil)
        #expect(MuMu.focusedDisplay(base) == nil)
        #expect(MuMu.focusedDisplay(focused.replacingOccurrences(of: "mumuscreen061", with: "HDMI")) == 0)
        #expect(MuMu.focusedDisplay(focused.replacingOccurrences(of: "EXTERNAL", with: "VIRTUAL")) == 0)
        #expect(MuMu.focusedDisplay(focused.replacingOccurrences(of: "state ON", with: "state OFF")) == 0)
    }

    @Test("Each app launch copies a private classpath from the same session jar")
    func stagedServer() {
        let source = UUID()
        let staged = ADBManager.mirrorServerPath(id: source)
        for display in [84, 99] {
            let instance = UUID()
            let path = ADBManager.mirrorServerPath(id: instance)
            let args = ADBManager.buildServerArgs(serial: "emulator", transportId: "33", displayID: display,
                                                  serverCopy: (source, instance))
            #expect(Array(args.prefix(9)) == ["-t", "33", "shell", "cp", staged, path, "&&", "CLASSPATH=\(path)", "app_process"])
            #expect(args.contains("display_id=\(display)"))
        }
        #expect(!ADBManager.buildServerArgs(serial: "USB").contains("cp"))
    }

    @Test("Secondary capture preserves transport and read-only mode without managing audio or power")
    func displayArgs() {
        let primary = ADBManager.buildServerArgs(serial: "emulator")
        #expect(!primary.contains { $0.hasPrefix("display_id=") })
        let app = ADBManager.buildServerArgs(serial: "emulator", transportId: "33", control: false,
                                             powerOn: false, audio: false, displayID: 84)
        #expect(Array(app.prefix(2)) == ["-t", "33"])
        #expect(app.contains("display_id=84"))
        #expect(app.contains("control=false") && app.contains("audio=false") && app.contains("power_on=false"))
    }
}
