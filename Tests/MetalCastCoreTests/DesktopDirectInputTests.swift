import CryptoKit
import Foundation
import Testing
@testable import MetalCastCore

@Suite("Encrypted desktop input")
struct DesktopDirectInputTests {
    @Test("Only private, directly addressed wireless devices negotiate a socket")
    func addresses() {
        for serial in ["10.0.0.1:5555", "172.31.23.76:1234", "192.168.0.5:34200"] {
            #expect(DesktopDirectInput.address(serial) != nil)
        }
        for serial in ["127.0.0.1:5555", "192.0.2.1:1234", "172.32.0.1:5555", "0.0.0.0:1", "android.local:1234",
                       "USB", "10.0.0.1", "10.0.0.1:0", "fe80::2:5555", "adb-wifi._adb-tls-connect._tcp"] {
            #expect(DesktopDirectInput.address(serial) == nil)
        }
    }

    @Test("Fragmented endpoint consumes exactly 68 bytes and no following ACK")
    func endpoint() throws {
        let peer = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        let bytes = Data([0x86, 0x81, 0x12]) + peer + Data([0x85])
        for n in 0..<68 { #expect(DeviceMessage.parse(from: bytes.prefix(n)).bytesConsumed == 0) }
        let result = DeviceMessage.parse(from: bytes)
        guard case .desktopDirect(let port, let key) = result.message else { Issue.record("Endpoint"); return }
        #expect(port == 0x8112 && key == peer && result.bytesConsumed == 68)
    }

    @Test("Keys and ACKs are bound to the session, direction and sequence number")
    func cipher() throws {
        let a = P256.KeyAgreement.PrivateKey()
        let b = P256.KeyAgreement.PrivateKey()
        let link = try DesktopInputCipher(local: a, peer: b.publicKey.x963Representation)
        let secret = try b.sharedSecretFromKeyAgreement(with: a.publicKey)
        let key = secret.x963DerivedSymmetricKey(using: SHA256.self, sharedInfo: Data("MetalCast pointer v1".utf8), outputByteCount: 32)
        let nonce = try AES.GCM.Nonce(data: Data([1] + Array(repeating: 0, count: 10) + [1]))
        let ack = try AES.GCM.seal(Data(), using: key, nonce: nonce).tag
        try link.verify(ack, sequence: 1)
        #expect(throws: (any Error).self) { try link.verify(ack, sequence: 2) }
        let wrong = try DesktopInputCipher(local: P256.KeyAgreement.PrivateKey(), peer: b.publicKey.x963Representation)
        #expect(throws: (any Error).self) { try wrong.verify(ack, sequence: 1) }
        let hello = try link.frame(Data(), sequence: 0)
        #expect(throws: (any Error).self) { try link.verify(Data(hello.dropFirst()), sequence: 0) }
        let body = Data(repeating: 7, count: 37)
        let record = try link.frame(body, sequence: 1)
        #expect(record.count == 54 && record[0] == 53)
        let requestIV = Data(Array(repeating: UInt8(0), count: 11) + [1])
        let box = try AES.GCM.SealedBox(combined: requestIV + record.dropFirst())
        #expect(try AES.GCM.open(box, using: key) == body)
    }

    @Test("Fallback resends only the unconfirmed suffix and retains the final release")
    func journal() {
        var j = DesktopInputJournal()
        func confirm(_ n: UInt32) -> Bool { j.confirm(n) }
        func append(_ data: Data) -> UInt32? { j.append(data) }
        let move = Data(repeating: 2, count: 32)
        let up = Data(repeating: 1, count: 37)
        #expect(append(move) == 1)
        #expect(append(up) == 2)
        #expect(!confirm(2))
        #expect(confirm(1))
        #expect(!confirm(1))
        #expect(j.replay() == Data([0x87, 0, 0, 0, 2, 37]) + up)
        #expect(confirm(2))
        #expect(j.replay().isEmpty)
        for _ in 0..<24 { #expect(append(move) != nil) }
        #expect(append(up) == nil)
        #expect(j.records.count == 24)
    }
}
