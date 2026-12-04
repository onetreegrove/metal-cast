import Foundation

public enum BatchResult: Equatable { case sent, busy(DispatchGroup), expired, unavailable }

/// NWConnection.send is thread safe. Submit directly under this lock rather than enqueuing
/// irrevocable work behind video decoding. A generation owns only its own touch IDs.
public final class PlaybackControl: @unchecked Sendable {
    typealias Write = (Data, @escaping () -> Void) -> Void
    private let lock = NSLock()
    private var write: Write?, abort: (() -> Void)?
    private struct Contact {
        let position: ControlMessage.Point, size: ControlMessage.Size

        func release(pointer: UInt64, resolution: ControlMessage.Size?) -> ControlMessage {
            let target = resolution ?? size
            func scale(_ pixel: Int32, from: UInt16, to: UInt16) -> Int32 {
                guard from != to, from > 0, to > 0 else { return pixel }
                return Int32(min(Double(to - 1), max(0, (Double(pixel) * Double(to) / Double(from)).rounded())))
            }
            let point = ControlMessage.Point(x: scale(position.x, from: size.width, to: target.width),
                                             y: scale(position.y, from: size.height, to: target.height))
            return .injectTouch(action: .up, pointerId: pointer, position: point, resolution: target)
        }
    }
    private var run: UUID?, held: [UInt64: Contact] = [:]
    private var pending = DispatchGroup(), closing = false

    func connected(write: @escaping Write, abort: @escaping () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        self.write = write
        self.abort = abort
    }
    func disconnected() {
        lock.lock()
        defer { lock.unlock() }
        write = nil
        abort = nil
        run = nil
        held.removeAll()
    }
    public var ready: Bool {
        lock.lock()
        defer { lock.unlock() }
        return write != nil && !closing
    }
    public func open() throws -> UUID {
        lock.lock()
        defer { lock.unlock() }
        guard write != nil, run == nil, !closing else { throw ScriptError("设备控制连接未就绪") }
        let id = UUID()
        run = id
        pending = DispatchGroup()
        return id
    }
    public func submit(_ messages: [ControlMessage], run id: UUID, before deadline: Double) -> BatchResult {
        lock.lock()
        defer { lock.unlock() }
        guard run == id, let write else { return .unavailable }
        guard ScriptRunner.monotonicMS() < deadline else { return .expired }
        guard pending.wait(timeout: .now()) == .success else { return .busy(pending) }
        var data = Data()
        for message in messages { data.append(message.serialize()) }
        guard ScriptRunner.monotonicMS() < deadline else { return .expired }
        for case .injectTouch(let action, let pointer, let pos, let size) in messages {
            if action == .up {
                held.removeValue(forKey: pointer)
            } else {
                held[pointer] = Contact(position: pos, size: size)
            }
        }
        let group = pending
        group.enter()
        write(data) { group.leave() }
        return .sent
    }
    /// Called outside the network callback queue. Waiting is bounded, even when a peer disappears.
    @discardableResult public func close(_ id: UUID, resolution: ControlMessage.Size? = nil) -> Bool {
        lock.lock()
        guard run == id else {
            lock.unlock()
            return true
        }
        run = nil
        closing = true
        let group = pending
        if let write, !held.isEmpty {
            let data = held.keys.sorted().reduce(into: Data()) { bytes, pointer in
                bytes.append(held[pointer]!.release(pointer: pointer, resolution: resolution).serialize())
            }
            group.enter()
            write(data) { group.leave() }
        }
        held.removeAll()
        lock.unlock()
        let ok = group.wait(timeout: .now() + .milliseconds(250)) == .success
        lock.lock()
        let cancel = ok ? nil : abort
        if !ok {
            write = nil
            abort = nil
        }
        closing = false
        lock.unlock()
        cancel?()
        return ok
    }
}

extension TouchEvent {
    public func messages(width: UInt16, height: UInt16) -> [ControlMessage] {
        let size = ControlMessage.Size(width: width, height: height)
        func pixel(_ p: NormPoint) -> ControlMessage.Point {
            .init(
                x: Int32(min(Double(width) - 1, (p.x * Double(width)).rounded())),
                y: Int32(min(Double(height) - 1, (p.y * Double(height)).rounded())))
        }
        switch kind {
        case .down, .move, .up:
            guard let pos, let finger else { return [] }
            return [
                .injectTouch(
                    action: kind == .down ? .down : kind == .up ? .up : .move, pointerId: UInt64(60 + finger),
                    position: pixel(pos), resolution: size)
            ]
        case .scroll:
            guard let pos, let scroll else { return [] }
            return [
                .injectScroll(
                    position: pixel(pos), resolution: size, hScroll: Int16((scroll.h * 32767).rounded()),
                    vScroll: Int16((scroll.v * 32767).rounded()))
            ]
        case .key:
            guard let keycode else { return [] }
            return [
                .injectKeycode(action: .down, keycode: keycode, metaState: metaState ?? 0),
                .injectKeycode(action: .up, keycode: keycode, metaState: metaState ?? 0),
            ]
        case .text:
            guard let text else { return [] }
            return [textMode == .paste ? .setClipboard(text: text, paste: true) : .injectText(text: text)]
        }
    }
}
