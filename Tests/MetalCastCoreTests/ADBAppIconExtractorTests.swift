import Foundation
import Testing
@testable import MetalCastCore

@Suite("APK icon extraction")
struct ADBAppIconExtractorTests {
    @Test("Extracts real launcher icon bytes from connected device",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_ICON_SMOKE"] == "1"))
    func liveSmoke() async throws {
        let adb = ADBManager.shared
        let devices = try await adb.getDevices()
        let device = try #require(devices.first { $0.state == .device })
        for pkg in ["com.paoyou.xiuxing.dev", "com.coloros.calculator", "com.tencent.mm"] {
            let data = await adb.extractAppIconData(package: pkg, user: 0, on: device)
            print("[IconSmoke] \(pkg) -> \(data?.count ?? -1) bytes")
            if pkg == "com.paoyou.xiuxing.dev" {
                #expect((data?.count ?? 0) > 100)
            }
        }
    }

    @Test("Rejects malformed manifest and arsc data safely")
    func malformedInputs() {
        #expect(APKIconParser.parseApplicationIconResID(manifestData: Data()) == nil)
        #expect(APKIconParser.parseApplicationIconResID(manifestData: Data([0x03, 0x00, 0x08, 0x00])) == nil)
        #expect(APKIconParser.resolveResourcePaths(arscData: Data(), resID: 0x7F0D_0001).isEmpty)
        #expect(APKIconParser.parseAdaptiveIconForegroundResID(xmlData: Data("not xml".utf8)) == nil)
    }
}
