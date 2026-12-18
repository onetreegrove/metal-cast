import CryptoKit
import Foundation
import Network

// The only key material sent through ADB is the ephemeral public keys.
// One key per connection. Each direction has its own implicit nonce counter.
struct DesktopInputCipher {
    private let key: SymmetricKey

    init(local: P256.KeyAgreement.PrivateKey, peer: Data) throws {
        let remote = try P256.KeyAgreement.PublicKey(x963Representation: peer)
        let secret = try local.sharedSecretFromKeyAgreement(with: remote)
        key = secret.x963DerivedSymmetricKey(using: SHA256.self,
            sharedInfo: Data("MetalCast pointer v1".utf8), outputByteCount: 32)
    }

    private func nonce(_ seq: UInt32, reply: Bool) throws -> AES.GCM.Nonce {
        var data = Data(repeating: 0, count: 8)
        if reply { data[0] = 1 }
        withUnsafeBytes(of: seq.bigEndian) { data.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: data)
    }

    func frame(_ data: Data, sequence: UInt32) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, nonce: nonce(sequence, reply: false))
        return Data([UInt8(data.count + 16)]) + box.ciphertext + box.tag
    }

    func verify(_ tag: Data, sequence: UInt32) throws {
        let box = try AES.GCM.SealedBox(nonce: nonce(sequence, reply: true), ciphertext: Data(), tag: tag)
        _ = try AES.GCM.open(box, using: key)
    }
}

/// Only unacknowledged batches may be replayed, with the original order and
/// sequence numbers. The Android receiver deduplicates across both streams.
struct DesktopInputJournal {
    struct Record {
        let sequence: UInt32
        let body: Data
        let sent: Int64
    }
    private(set) var records: [Record] = []
    private(set) var last: UInt32 = 0

    mutating func append(_ body: Data, now: Int64 = DesktopTiming.now) -> UInt32? {
        guard records.count < 24, last < .max, (1...74).contains(body.count) else { return nil }
        last += 1
        records.append(Record(sequence: last, body: body, sent: now))
        return last
    }

    mutating func confirm(_ sequence: UInt32) -> Bool {
        guard records.first?.sequence == sequence else { return false }
        records.removeFirst()
        return true
    }

    func replay() -> Data {
        var bytes = Data()
        for record in records {
            bytes.append(0x87)
            withUnsafeBytes(of: record.sequence.bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(UInt8(record.body.count))
            bytes.append(record.body)
        }
        return bytes
    }
}

/// All operations run on ScrcpyConnection's serial control queue. No second
/// ADB tunnel. A failed link stays on ADB until the next desktop session.
final class DesktopDirectInput: @unchecked Sendable {
    private let host: IPv4Address
    private let queue: DispatchQueue
    private let key = P256.KeyAgreement.PrivateKey()
    private let fallback: @Sendable (Data) -> Void
    private let status: @Sendable (Bool) -> Void
    private var cipher: DesktopInputCipher?
    private var socket: NWConnection?
    private var journal = DesktopInputJournal()
    private var watchdog: DispatchSourceTimer?
    private var stopped = false
    private(set) var ready = false

    static func address(_ serial: String) -> IPv4Address? {
        let parts = serial.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0,
              let ip = IPv4Address(String(parts[0])) else { return nil }
        let b = ip.rawValue
        guard b[0] == 10 || b[0] == 172 && (16...31).contains(b[1]) || b[0] == 192 && b[1] == 168 else { return nil }
        return ip
    }

    init(host: IPv4Address, queue: DispatchQueue, fallback: @escaping @Sendable (Data) -> Void,
         status: @escaping @Sendable (Bool) -> Void) {
        self.host = host
        self.queue = queue
        self.fallback = fallback
        self.status = status
    }

    func offer() -> Data {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if !self.ready || self.journal.records.first.map({ DesktopTiming.now - $0.sent >= 250_000 }) == true {
                self.stop(recover: true)
            } else {
                self.armWatchdog()
            }
        }
        timer.schedule(deadline: .now() + 3)
        timer.resume()
        watchdog = timer
        return Data([0x86]) + host.rawValue + key.publicKey.x963Representation
    }

    func accept(port: UInt16, peer: Data) {
        guard !stopped, socket == nil else { return }
        guard port >= 1024, let remotePort = NWEndpoint.Port(rawValue: port),
              let crypto = try? DesktopInputCipher(local: key, peer: peer),
              let hello = try? crypto.frame(Data(), sequence: 0) else {
            stop(recover: true)
            return
        }
        cipher = crypto
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .responsiveData
        let socket = NWConnection(host: .ipv4(host), port: remotePort, using: params)
        self.socket = socket
        socket.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.stop(recover: true) }
        }
        socket.start(queue: queue)
        write(hello, to: socket)
        receiveAck(0, on: socket)
    }

    private func receiveAck(_ sequence: UInt32, on socket: NWConnection) {
        socket.receive(minimumIncompleteLength: 16, maximumLength: 16) { [weak self, weak socket] bytes, _, eof, error in
            guard let self, let socket, !self.stopped, let cipher = self.cipher else { return }
            guard let bytes, bytes.count == 16, (try? cipher.verify(bytes, sequence: sequence)) != nil,
                  sequence == 0 || self.journal.confirm(sequence) else {
                self.stop(recover: true)
                return
            }
            if !self.ready { self.ready = true; self.status(true) }
            if eof || error != nil || sequence == .max { self.stop(recover: true); return }
            self.armWatchdog()
            self.receiveAck(sequence + 1, on: socket)
        }
    }

    // Arm only while work is outstanding. A minimized window needs no ping.
    private func armWatchdog() {
        guard let first = journal.records.first else { watchdog?.schedule(deadline: .distantFuture); return }
        let remaining = max(0, first.sent + 250_000 - DesktopTiming.now)
        watchdog?.schedule(deadline: .now() + .microseconds(Int(remaining)), leeway: .milliseconds(5))
    }

    private func write(_ data: Data, to socket: NWConnection) {
        socket.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.stop(recover: true) }
        })
    }

    func send(_ data: Data) -> Bool {
        guard ready, let socket, let cipher else { return false }
        guard let id = journal.append(data) else { stop(recover: true); return false }
        // Once journaled, fallback owns this event too.
        guard let protected = try? cipher.frame(data, sequence: id) else { stop(recover: true); return true }
        write(protected, to: socket)
        if journal.records.count == 1 { armWatchdog() }
        return true
    }

    func stop(recover: Bool) {
        guard !stopped else { return }
        stopped = true
        ready = false
        watchdog?.cancel()
        watchdog = nil
        socket?.cancel()
        socket = nil
        cipher = nil
        if recover {
            status(false)
            if !journal.records.isEmpty { fallback(journal.replay()) }
        }
        journal = DesktopInputJournal()
    }
}
