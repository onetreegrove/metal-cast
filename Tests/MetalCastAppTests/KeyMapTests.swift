import Foundation
import Testing
@testable import MetalCastApp

@Suite("Key maps")
struct KeyMapTests {
    @Test("Out-of-range key codes fail during import", arguments: [-1, 0, 4_294_967_296])
    func invalidKeycode(_ code: Int) throws {
        let json = #"{"keyMapNodes":[{"type":"KMT_ANDROID_KEY","androidKey":\#(code)}]}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(KeyMapProfile.self, from: Data(json.utf8))
        }
    }

    @Test("The largest representable key code remains valid")
    func validKeycode() throws {
        let json = #"{"keyMapNodes":[{"type":"KMT_ANDROID_KEY","androidKey":4294967295}]}"#
        let profile = try JSONDecoder().decode(KeyMapProfile.self, from: Data(json.utf8))
        #expect(profile.keyMapNodes.first?.androidKey == Int(UInt32.max))
    }

    @Test("All bundled profiles and their triggers are usable")
    func shippedProfiles() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/keymap")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        #expect(!files.isEmpty)
        for file in files {
            let profile = try JSONDecoder().decode(KeyMapProfile.self, from: Data(contentsOf: file))
            #expect(!profile.keyMapNodes.isEmpty)
            let keys = [profile.switchKey, profile.mouseMoveMap?.smallEyes?.key] +
                profile.keyMapNodes.flatMap { [$0.key, $0.leftKey, $0.rightKey, $0.upKey, $0.downKey] }
            for key in keys.compactMap({ $0 }) {
                #expect(KeyMappingConverter.parseTrigger(from: key) != nil)
            }
        }
    }
}
