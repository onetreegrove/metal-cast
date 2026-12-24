import Foundation
import MetalCastCore

/// Only a manual down can enroll a follower. A new display or device never
/// receives the tail of another device's gesture. Bypass recording and recursion.
@MainActor
final class GroupInputRouter {
    private struct Touch {
        weak var connection: ScrcpyConnection?
        let resolution: ControlMessage.Size
        var point: ControlMessage.Point
    }

    private var touches: [UUID: Touch] = [:]
    static let pointer = UInt64(Int64.max) - 1

    func release(_ id: UUID) {
        guard let touch = touches.removeValue(forKey: id), let connection = touch.connection,
              connection.inputAllowed else { return }
        connection.sendControlMessage(.injectTouch(action: .up, pointerId: Self.pointer,
            position: touch.point, resolution: touch.resolution))
    }

    func releaseAll() {
        for id in Array(touches.keys) { release(id) }
    }

    static func map(_ p: ControlMessage.Point, from source: ControlMessage.Size,
                    to target: ControlMessage.Size) -> ControlMessage.Point? {
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else { return nil }
        func scale(_ value: Int32, _ from: UInt16, _ to: UInt16) -> Int32 {
            let bounded = min(max(0, Int64(value)), Int64(from) - 1)
            let denominator = max(1, Int64(from) - 1)
            return Int32((bounded * (Int64(to) - 1) + denominator / 2) / denominator)
        }
        return .init(x: scale(p.x, source.width, target.width), y: scale(p.y, source.height, target.height))
    }

    func route(_ message: ControlMessage, to sessions: [MirrorSession]) {
        if case .injectTouch(.down, _, _, _) = message { releaseAll() }
        for id in Array(touches.keys) where !sessions.contains(where: { $0.id == id }) { release(id) }
        for target in sessions {
            let id = target.id
            guard let input = target.activeMTKView?.inputController, !input.isTouching,
                  let link = input.connection, link.inputAllowed else { release(id); continue }
            let size = input.resolutionSize
            switch message {
            case let .injectTouch(action, _, point, source):
                guard let mapped = Self.map(point, from: source, to: size) else { release(id); continue }
                if action != .down {
                    guard let prior = touches[id], prior.connection === link,
                          prior.resolution.width == size.width, prior.resolution.height == size.height else {
                        release(id)
                        continue
                    }
                }
                touches[id] = Touch(connection: link, resolution: size, point: mapped)
                if action == .up {
                    release(id)
                    input.onManualRelease?()
                } else {
                    link.sendControlMessage(.injectTouch(action: action, pointerId: Self.pointer,
                        position: mapped, resolution: size), coalesceMove: true)
                }
            case let .injectScroll(point, source, x, y):
                guard let mapped = Self.map(point, from: source, to: size) else { continue }
                link.sendControlMessage(.injectScroll(position: mapped, resolution: size, hScroll: x, vScroll: y))
            case let .injectKeycode(action, key, meta) where [19,20,21,22,23,61,66,67,92,93,111,112,122,123,187].contains(key):
                // Keyboard navigation is delivered as an atomic tap. System controls
                // (Home, Back, volume) already use broadcastGroupAction.
                if action == .down {
                    link.sendControlMessage(.injectKeycode(action: .down, keycode: key, metaState: meta))
                    link.sendControlMessage(.injectKeycode(action: .up, keycode: key, metaState: meta))
                }
            default: break
            }
        }
    }
}
