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
