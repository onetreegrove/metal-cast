import Foundation

extension TouchScript {
    /// Presentation only: folding a burst of typing does not merge wire messages or change their timestamps.
    public var timelineRanges: [Range<Int>] {
        var rows: [Range<Int>] = []
        for group in gestureRanges {
            if events[group.lowerBound].kind == .down {
                rows.append(group)
                continue
            }
            for i in group {
                if events[i].kind == .text, let last = rows.last,
                    events[last.lowerBound].kind == .text, events[i].textMode == events[i - 1].textMode,
                    events[i].t - events[i - 1].t < 800
                {
                    rows[rows.count - 1] = last.lowerBound..<(i + 1)
                } else {
                    rows.append(i..<(i + 1))
                }
            }
        }
        return rows
    }
    public func minimumActionInterval(options: RunOptions) -> Double {
        let ranges = gestureRanges
        var minimum = Double.infinity
        var end = 0
        for (i, range) in ranges.enumerated() {
            let start = events[range.lowerBound].t
            if i > 0 {
                minimum = min(minimum, Double(min(start - end, options.compressIdle ?? Int.max)) / options.speed)
            }
            end = events[range.upperBound - 1].t
        }
        let tail = duration - end + (events.first?.t ?? 0)
        return min(
            minimum, Double(min(tail, options.compressIdle ?? Int.max)) / options.speed + Double(options.roundGap))
            - Double(options.timeJitter) * 2
    }
    public mutating func changeGap(before range: Range<Int>, to milliseconds: Int) throws {
        guard !range.isEmpty, events.indices.contains(range.lowerBound), (0...Self.maxDuration).contains(milliseconds)
        else { throw ScriptError("等待时长无效") }
        let previous = range.lowerBound == 0 ? 0 : events[range.lowerBound - 1].t
        let delta = previous + milliseconds - events[range.lowerBound].t
        guard duration + delta <= Self.maxDuration else { throw ScriptError("单轮时长超过 4 小时") }
        for i in range.lowerBound..<events.count { events[i].t += delta }
        duration = max(10, duration + delta)
    }
    public func asClickTask() throws -> ClickTask {
        try validate()
        var steps: [ClickStep] = []
        var end = 0
        for range in gestureRanges {
            let group = events[range]
            let first = group.first!
            let last = group.last!
            if first.t > end { steps.append(.wait(ms: first.t - end)) }
            end = last.t
            if first.kind != .down {
                for event in group {
                    switch event.kind {
                    case .key where event.metaState ?? 0 == 0: steps.append(.key(code: event.keycode!))
                    case .text: steps.append(.text(value: event.text!, mode: event.textMode!))
                    default: throw ScriptError("含滚动或修饰键的宏请使用原始回放")
                    }
                }
                continue
            }
            let down = group.filter { $0.kind == .down }
            let up = group.filter { $0.kind == .up }
            let press = max(1, last.t - first.t)
            guard group.allSatisfy({ [.down, .move, .up].contains($0.kind) }) else { throw ScriptError("复合手势请使用原始回放") }
            if down.count > 1 {
                guard down.count <= 5, down.count + up.count == group.count, down.allSatisfy({ $0.t == first.t }),
                    up.allSatisfy({ $0.t == last.t })
                else { throw ScriptError("重叠手势无法转换为顺序步骤") }
                steps.append(.multiTap(points: down.compactMap(\.pos), press: press))
            } else if group.contains(where: { $0.kind == .move }) || first.pos != last.pos {
                steps.append(.swipe(from: first.pos!, to: last.pos!, duration: press, curve: .linear))
            } else if press >= 500 {
                steps.append(.longPress(pos: first.pos!, press: press))
            } else {
                steps.append(.tap(pos: first.pos!, press: press))
            }
        }
        if duration > end { steps.append(.wait(ms: duration - end)) }
        return ClickTask(steps: steps, stepGap: 0)
    }
}
