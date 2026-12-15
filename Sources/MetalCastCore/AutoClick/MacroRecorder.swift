import Foundation

public enum InputSource: Equatable, Sendable {
    case user, gameMap
    case autoClick(UUID)
}

/// The owner serializes capture with manual input. Playback never enters the recorder.
public final class MacroRecorder {
    public private(set) var count = 0
    private let orientation: ScriptOrientation, recordGame: Bool, recordText: Bool
    private var events: [TouchEvent] = [], fingers: [UInt64: Int] = [:], last: [Int: TouchEvent] = [:]
    private var origin: Int?
    public private(set) var failure: ScriptError?
    private var textBytes = 0, simultaneous = 0
    public init(orientation: ScriptOrientation, game: Bool, text: Bool) {
        self.orientation = orientation
        recordGame = game
        recordText = text
    }
    public func capture(_ message: ControlMessage, source: InputSource, at ms: Int) {
        guard failure == nil, source == .user || (source == .gameMap && recordGame) else { return }
        let t = max(0, ms - (origin ?? ms))
        func point(_ p: ControlMessage.Point, _ size: ControlMessage.Size) -> NormPoint? {
            guard size.width > 0, size.height > 0 else { return nil }
            return NormPoint(
                x: min(1, max(0, Double(p.x) / Double(size.width))),
                y: min(1, max(0, Double(p.y) / Double(size.height))))
        }
        let event: TouchEvent
        switch message {
        case .injectTouch(let action, let pointer, let p, let size):
            guard let pos = point(p, size) else { return }
            let f: Int
            if action == .down {
                guard fingers[pointer] == nil else { return }
                guard let free = (0..<10).first(where: { !fingers.values.contains($0) }) else {
                    failure = ScriptError("录制超过 10 个同时触点")
                    return
                }
                f = free
            } else {
                guard let active = fingers[pointer] else { return }
                f = active
            }
            let kind: TouchEvent.Kind = action == .down ? .down : action == .move ? .move : .up
            event = TouchEvent(t: t, kind: kind, finger: f, pos: pos, jitterable: kind != .move)
        case .injectScroll(let p, let size, let h, let v):
            guard let pos = point(p, size) else { return }
            event = TouchEvent(
                t: t, kind: .scroll, pos: pos,
                scroll: ScrollDelta(h: max(-1, Double(h) / 32767), v: max(-1, Double(v) / 32767)))
        case .injectKeycode(.down, let code, let meta):
            event = TouchEvent(t: t, kind: .key, keycode: code, metaState: meta == 0 ? nil : meta)
        case .injectText(let value) where recordText:
            event = TouchEvent(t: t, kind: .text, text: value, textMode: .inject)
        case .setClipboard(let value, true) where recordText:
            event = TouchEvent(t: t, kind: .text, text: value, textMode: .paste)
        default: return
        }
        if let text = event.text, event.textMode?.acceptsEventText(text) != true {
            failure = ScriptError("文本为空或超过单条输入限制，已停止录制")
            return
        }
        // Reserve space for an up per open contact before committing any part of this event.
        let contacts = fingers.count + (event.kind == .down ? 1 : event.kind == .up ? -1 : 0)
        let atSameTime = events.last?.t == t ? simultaneous + 1 : 1
        // Include JSON escaping (e.g. control characters can expand sixfold).
        let bytes = event.text.map { (try? JSONEncoder().encode($0).count) ?? Int.max } ?? 0
        guard events.count + 1 + contacts <= TouchScript.maxEvents, atSameTime <= TouchScript.maxSimultaneous,
            t <= TouchScript.maxDuration - 500 - (contacts > 0 ? 1 : 0), bytes <= ScriptStore.maximumTextBytes - textBytes
        else {
            failure = ScriptError("录制已超过脚本限制")
            return
        }
        if origin == nil { origin = ms }
        if case .injectTouch(let action, let pointer, _, _) = message, let finger = event.finger {
            fingers[pointer] = action == .up ? nil : finger
            last[finger] = action == .up ? nil : event
        }
        simultaneous = atSameTime
        textBytes += bytes
        events.append(event)
        count = events.count
    }
    public func finish(at ms: Int) throws -> TouchScript {
        guard let origin, let end = events.last else { throw failure ?? ScriptError("没有可保存的输入事件") }
        var result = events
        for f in last.keys.sorted() {
            guard var up = last[f] else { continue }
            up.kind = .up
            up.jitterable = true
            up.t = min(TouchScript.maxDuration - 500, max(end.t + 1, ms - origin))
            result.append(up)
        }
        let script = TouchScript(
            events: sampled(result), duration: (result.last?.t ?? 0) + 500, orientation: orientation)
        try script.validate()
        return script
    }

    private func sampled(_ raw: [TouchEvent]) -> [TouchEvent] {
        var hasLaterMove = Set<Int>()
        var finalMoves = Set<Int>()
        for i in raw.indices.reversed() {
            let event = raw[i]
            guard let finger = event.finger else { continue }
            if event.kind == .move {
                if hasLaterMove.insert(finger).inserted { finalMoves.insert(i) }
            } else {
                hasLaterMove.remove(finger)
            }
        }
        var previous: [Int: TouchEvent] = [:]
        var result: [TouchEvent] = []
        for (i, event) in raw.enumerated() {
            if let finger = event.finger {
                if event.kind == .move, !finalMoves.contains(i), let prev = previous[finger], prev.kind == .move,
                    let a = prev.pos, let b = event.pos, event.t - prev.t < 8, hypot(a.x - b.x, a.y - b.y) < 0.002
                {
                    continue
                }
                previous[finger] = event
            }
            result.append(event)
        }
        return result
    }
}
