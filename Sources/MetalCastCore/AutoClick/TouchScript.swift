import Foundation

public struct ScriptError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public struct NormPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
    var valid: Bool { (0...1).contains(x) && (0...1).contains(y) }
}

public enum ScriptOrientation: String, Codable, Sendable { case portrait, landscape }
public enum TextMode: String, Codable, Sendable {
    case auto, inject, paste

    func acceptsEventText(_ value: String) -> Bool {
        !value.isEmpty && self != .auto && value.utf8.count <= (self == .inject ? 300 : 262_130)
    }
}
public enum SwipeCurve: String, Codable, Sendable { case linear, easeInOut }
public struct ScrollDelta: Codable, Equatable, Sendable {
    public var h: Double
    public var v: Double
}

public struct TouchEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case down, move, up, key, scroll, text }
    public var t: Int
    public var kind: Kind
    public var finger: Int?
    public var pos: NormPoint?
    public var keycode: UInt32?
    public var metaState: UInt32?
    public var scroll: ScrollDelta?
    public var text: String?
    public var textMode: TextMode?
    public var jitterable = false
}

public struct TouchScript: Codable, Equatable, Sendable {
    public var events: [TouchEvent]
    public var duration: Int
    public var orientation: ScriptOrientation
    static let maxDuration = 14_400_000
    static let maxEvents = 100_000
    static let maxSimultaneous = 64

    func validate() throws {
        guard (10...Self.maxDuration).contains(duration), (1...Self.maxEvents).contains(events.count) else {
            throw ScriptError("每轮需有 1～100000 个事件，时长为 10 毫秒～4 小时")
        }
        var active: [Int: Bool] = [:]
        var previous = 0
        var simultaneous = 0
        for (i, e) in events.enumerated() {
            let error = ScriptError("事件 \(i + 1)：时间、参数或手指状态无效")
            guard (previous...duration).contains(e.t) else { throw error }
            simultaneous = previous == e.t ? simultaneous + 1 : 1
            guard simultaneous <= Self.maxSimultaneous else { throw ScriptError("事件 \(i + 1)：同刻事件过多") }
            previous = e.t
            let isTouch = [.down, .move, .up].contains(e.kind)
            guard (e.finger != nil) == isTouch, (e.pos != nil) == (isTouch || e.kind == .scroll),
                (e.keycode != nil) == (e.kind == .key), e.metaState == nil || e.kind == .key,
                (e.scroll != nil) == (e.kind == .scroll), (e.text != nil) == (e.kind == .text),
                (e.textMode != nil) == (e.kind == .text)
            else { throw error }
            switch e.kind {
            case .down, .move, .up:
                guard let f = e.finger, (0..<10).contains(f), e.pos?.valid == true else { throw error }
                if e.kind == .down {
                    guard active.updateValue(e.jitterable, forKey: f) == nil else { throw error }
                } else {
                    guard let jitterable = active[f] else { throw error }
                    if e.kind == .up {
                        guard e.jitterable == jitterable else { throw error }
                        active.removeValue(forKey: f)
                    }
                }
            case .key: guard e.keycode != nil else { throw error }
            case .scroll:
                guard e.pos?.valid == true, let s = e.scroll, (-1...1).contains(s.h), (-1...1).contains(s.v) else {
                    throw error
                }
            case .text:
                guard let value = e.text, e.textMode?.acceptsEventText(value) == true else { throw error }
            }
        }
        guard active.isEmpty else { throw ScriptError("轮末仍有未抬起的手指") }
    }

    /// Overlapping fingers and intervening keys belong to a single, interruptible gesture.
    public var gestureRanges: [Range<Int>] {
        var ranges: [Range<Int>] = []
        var depth = 0
        var start = 0
        for i in events.indices {
            let event = events[i]
            if event.kind == .down { depth += 1 }
            if event.kind == .up { depth -= 1 }
            if depth == 0 {
                if i + 1 < events.count, event.kind != .up, events[i + 1].t == event.t,
                    events[i + 1].kind != .down
                {
                    continue
                }
                ranges.append(start..<(i + 1))
                start = i + 1
            }
        }
        return ranges
    }
}

public enum ClickStep: Codable, Equatable, Sendable {
    case tap(pos: NormPoint, press: Int = 40)
    case longPress(pos: NormPoint, press: Int = 800)
    case swipe(from: NormPoint, to: NormPoint, duration: Int = 300, curve: SwipeCurve = .easeInOut)
    case wait(ms: Int)
    case key(code: UInt32)
    case text(value: String, mode: TextMode = .auto)
    case multiTap(points: [NormPoint], press: Int = 40)
}

public struct ClickTask: Codable, Equatable, Sendable {
    public var steps: [ClickStep]
    public var stepGap: Int
    public init(steps: [ClickStep] = [], stepGap: Int = 100) {
        self.steps = steps
        self.stepGap = stepGap
    }

    public func compile(orientation: ScriptOrientation) throws -> TouchScript {
        let limit = TouchScript.maxDuration
        guard (0...limit).contains(stepGap), steps.count <= TouchScript.maxEvents else {
            throw ScriptError("步骤数或步间隔超限")
        }
        var t = 0
        var events: [TouchEvent] = []
        for (i, step) in steps.enumerated() {
            let error = ScriptError("步骤 \(i + 1)：坐标、时长或事件数超限")
            func press(_ points: [NormPoint], _ ms: Int) throws {
                guard (1...5).contains(points.count), points.allSatisfy(\.valid), (1...limit).contains(ms) else {
                    throw error
                }
                for (f, p) in points.enumerated() {
                    events.append(TouchEvent(t: t, kind: .down, finger: f, pos: p, jitterable: true))
                }
                t += ms
                for (f, p) in points.enumerated() {
                    events.append(TouchEvent(t: t, kind: .up, finger: f, pos: p, jitterable: true))
                }
            }
            switch step {
            case .tap(let p, let ms), .longPress(let p, let ms): try press([p], ms)
            case .multiTap(let points, let ms): try press(points, ms)
            case .wait(let ms):
                guard (0...limit).contains(ms) else { throw error }
                t += ms
            case .key(let code): events.append(TouchEvent(t: t, kind: .key, keycode: code))
            case .text(let value, let mode):
                let resolved = mode == .auto ? (value.utf8.allSatisfy { $0 < 128 } ? TextMode.inject : .paste) : mode
                events.append(TouchEvent(t: t, kind: .text, text: value, textMode: resolved))
            case .swipe(let from, let to, let ms, let curve):
                guard (1...limit).contains(ms), from.valid, to.valid,
                    events.count + (ms - 1) / 8 + 2 <= TouchScript.maxEvents
                else { throw error }
                events.append(TouchEvent(t: t, kind: .down, finger: 0, pos: from))
                for dt in stride(from: 8, to: ms, by: 8) {
                    let x = Double(dt) / Double(ms)
                    let k = curve == .linear ? x : x * x * (3 - 2 * x)
                    let p = NormPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
                    events.append(TouchEvent(t: t + dt, kind: .move, finger: 0, pos: p))
                }
                t += ms
                events.append(TouchEvent(t: t, kind: .up, finger: 0, pos: to))
            }
            t += stepGap
            guard t <= limit, events.count <= TouchScript.maxEvents else { throw error }
        }
        let script = TouchScript(events: events, duration: max(10, t), orientation: orientation)
        try script.validate()
        return script
    }
}

public enum StopCondition: Codable, Equatable, Sendable {
    case infinite
    case rounds(count: Int)
    case duration(seconds: Int)
    case until(time: Date)
}

public struct RunOptions: Codable, Equatable, Sendable {
    public var stop: StopCondition = .infinite
    public var roundGap = 0, timeJitter = 0, maxRuntime = 14_400, startAdvance = 0
    public var speed = 1.0, posJitter = 0.0
    public var compressIdle: Int?
    public var startAt: Date?
    public init() {}
    /// Truncates sub-second fractional precision to match ISO-8601 storage.
    public static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }
    /// Rounds up to the next whole minute at least `seconds` ahead (seconds == 00).
    public static func defaultScheduledTime(after seconds: TimeInterval, from now: Date = Date()) -> Date {
        Date(timeIntervalSince1970: ceil((now.timeIntervalSince1970 + seconds) / 60) * 60)
    }
    func validate() throws {
        let error = ScriptError("运行参数无效，请检查轮数、间隔、倍速和停止条件")
        guard (0.25...4).contains(speed), (0...0.05).contains(posJitter),
            [roundGap, timeJitter, startAdvance, compressIdle ?? 0, maxRuntime].allSatisfy({
                (0...Int(Int32.max)).contains($0)
            })
        else { throw error }
        switch stop {
        case .rounds(let n), .duration(let n): guard (1...Int(Int32.max)).contains(n) else { throw error }
        default: break
        }
    }
}

public struct AutoScriptDocument: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case clickTask, macro }
    public var schemaVersion = 1, id = UUID(), name: String, kind: Kind
    public var clickTask: ClickTask?, macro: TouchScript?
    public var run = RunOptions(), createdAt = Date(), updatedAt = Date()
    public struct DeviceHint: Codable, Equatable, Sendable {
        public var model: String, width: Int, height: Int
        public init(model: String, width: Int, height: Int) {
            self.model = model
            self.width = width
            self.height = height
        }
    }
    public var deviceHint: DeviceHint?
    public init(name: String, task: ClickTask = ClickTask()) {
        self.name = name
        kind = .clickTask
        clickTask = task
    }
    public init(name: String, macro: TouchScript) {
        self.name = name
        kind = .macro
        self.macro = macro
    }
    public func script(orientation: ScriptOrientation) throws -> TouchScript {
        guard schemaVersion == 1, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScriptError("不支持的版本或名称为空")
        }
        try run.validate()
        switch (kind, clickTask, macro) {
        case (.clickTask, let task?, nil) where run.speed == 1 && run.compressIdle == nil:
            return try task.compile(orientation: orientation)
        case (.macro, nil, let script?):
            try script.validate()
            return script
        default: throw ScriptError("脚本类型、内容与运行参数不匹配")
        }
    }
}
