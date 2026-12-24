import Foundation

/// Confined to the connection queue. Only consecutive manual moves of the same
/// contact may replace each other. Write the final position before any boundary.
struct WirelessDragBuffer {
    private struct Contact: Equatable {
        let id: UInt64
        let width, height: UInt16
    }
    private var contact: Contact?
    private var pending: ControlMessage?
    private var next = DispatchTime(uptimeNanoseconds: 0)
    var deadline: DispatchTime? { pending == nil ? nil : next }

    mutating func offer(_ message: ControlMessage, manual: Bool, now: DispatchTime, congested: Bool) -> Data? {
        guard manual, case .injectTouch(.move, let id, _, let size) = message else {
            let last = pending
            self = Self()
            return Self.serialize(last, before: message)
        }
        let current = Contact(id: id, width: size.width, height: size.height)
        if current != contact {
            let last = pending
            pending = nil
            contact = current
            next = now + Self.interval(congested)
            return Self.serialize(last, before: message)
        }
        pending = message
        return drain(now: now, congested: congested)
    }

    mutating func drain(now: DispatchTime, congested: Bool) -> Data? {
        guard now >= next, let message = pending else { return nil }
        pending = nil
        next = now + Self.interval(congested)
        return message.serialize()
    }

    private static func interval(_ congested: Bool) -> DispatchTimeInterval {
        .nanoseconds(1_000_000_000 / (congested ? 30 : 60))
    }

    private static func serialize(_ last: ControlMessage?, before message: ControlMessage) -> Data {
        guard let last else { return message.serialize() }
        return last.serialize() + message.serialize()
    }
}
