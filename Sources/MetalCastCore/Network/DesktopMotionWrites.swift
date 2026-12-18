import Foundation

/// Runs on the control connection queue. Keep one replaceable position
/// behind outstanding local writes. Never delay a button or a scroll.
struct DesktopMotionWrites {
    struct Packet: Sendable {
        let data: Data
        let queued: Int64
        let kind: DesktopTiming.Kind?
        let motion: Bool

        init(_ message: ControlMessage, data: Data, queued: Int64) {
            self.data = data
            self.queued = queued
            switch message {
            case .injectTouch(.down, _, _, _), .injectMouse(.secondaryDown, _, _): kind = .down
            case .injectTouch(.up, _, _, _), .injectMouse(.secondaryUp, _, _): kind = .up
            case .injectTouch(.move, _, _, _), .injectMouse(.secondaryDrag, _, _): kind = .drag
            case .injectScroll: kind = .scroll
            default: kind = nil
            }
            if case .injectMouse(.hover, _, _) = message { motion = true }
            else { motion = kind == .drag }
        }

        // The 32-byte touch record differs only at x and y. Do not
        // coalesce across a different pointer, button or display size.
        func replaces(_ previous: Packet) -> Bool {
            motion && previous.motion && data.prefix(10) == previous.data.prefix(10)
                && data.suffix(14) == previous.data.suffix(14)
        }
    }

    private var outstanding = 0
    private var pending: Packet?
    private(set) var merged = 0

    mutating func enqueue(_ packet: Packet, replaceable: Bool) -> [Packet] {
        if replaceable, packet.motion, outstanding > 0, pending.map({ packet.replaces($0) }) ?? true {
            if pending != nil { merged += 1 }
            pending = packet
            return []
        }
        outstanding += 1
        guard let previous = pending else { return [packet] }
        pending = nil
        if previous.kind == nil && packet.kind == .down {
            merged += 1
            return [packet]
        }
        return [previous, packet]
    }

    mutating func completed() -> Packet? {
        outstanding -= 1
        guard outstanding == 0, let packet = pending else { return nil }
        pending = nil
        outstanding += 1
        return packet
    }
}
