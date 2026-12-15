import Foundation

public protocol ScriptSink: AnyObject {
    func open() throws -> UUID
    func submit(_ events: [TouchEvent], run: UUID, before: Double) -> BatchResult
    /// Releases the run's held contacts and invalidates it. Never blocks waiting for the network.
    func close(_ run: UUID, resolution: ControlMessage.Size?)
}

/// Power / App Nap assertions, injectable so tests can observe them.
public struct PowerActivity: @unchecked Sendable {
    public let begin: (ProcessInfo.ActivityOptions, String) -> NSObjectProtocol
    public let end: (NSObjectProtocol) -> Void
    public init(
        begin: @escaping (ProcessInfo.ActivityOptions, String) -> NSObjectProtocol,
        end: @escaping (NSObjectProtocol) -> Void
    ) {
        self.begin = begin
        self.end = end
    }
    public static let system = PowerActivity(
        begin: { ProcessInfo.processInfo.beginActivity(options: $0, reason: $1) },
        end: { ProcessInfo.processInfo.endActivity($0) })
}

private struct Gesture {
    let range: Range<Int>
    let start: Double, end: Double
    let canShift: Bool, canOffsetPoints: Bool
}

public final class ScriptRunner: @unchecked Sendable {
    public enum State: Equatable {
        case idle, waiting, running, paused
        case finished(String)
    }
    public struct Progress {
        public fileprivate(set) var state = State.idle
        public fileprivate(set) var round = 1, downs = 0, skipped = 0
        public fileprivate(set) var deviationMS = 0.0, elapsed = 0.0
        var firstRoundStartMS = 0.0
        public fileprivate(set) var lastPoint: NormPoint?
        public fileprivate(set) var pausedBeforeStart = false
        public var active: Bool { [.waiting, .running, .paused].contains(state) }
    }
    public static func monotonicMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }
    /// While waiting for a scheduled start, upgrade to a latency-critical assertion this long before it.
    static let criticalLeadMS = 10_000.0
    private enum Power { case none, standby, critical }
    private let queue = DispatchQueue(label: "metalcast.autoclick", qos: .userInteractive)
    private let sink: ScriptSink, now: () -> Double, wall: () -> Date, automatic: Bool
    private let powerActivity: PowerActivity?
    private var timer: DispatchSourceTimer?, activity: NSObjectProtocol?, power = Power.none
    private var progress = Progress(), script: TouchScript?, options = RunOptions(), run: UUID?
    private var groups: [Gesture] = []
    private var nextNonMotion: [Int] = []
    private var groupIndex = 0, cursor = 0, seed: UInt64 = 0
    private var base = 0.0, started = 0.0, duration = 0.0, pausedAt = 0.0
    private var limit = Double.infinity
    private var samples = 0
    private var waitingForWrite: UUID?

    public init(sink: ScriptSink) {
        self.sink = sink
        now = Self.monotonicMS
        wall = Date.init
        automatic = true
        powerActivity = .system
    }
    init(
        sink: ScriptSink, now: @escaping () -> Double, wall: @escaping () -> Date = Date.init,
        power: PowerActivity? = nil
    ) {
        self.sink = sink
        self.now = now
        self.wall = wall
        automatic = false
        powerActivity = power
    }
    deinit {
        timer?.cancel()
        if let activity { powerActivity?.end(activity) }
        if let run { sink.close(run, resolution: nil) }
    }
    public var snapshot: Progress {
        queue.sync {
            var snapshot = progress
            if snapshot.state == .running || (snapshot.state == .paused && !snapshot.pausedBeforeStart) {
                snapshot.elapsed = max(0, now() - started) / 1000
            }
            return snapshot
        }
    }
    public func start(_ script: TouchScript, options: RunOptions, seed: UInt64 = .random(in: .min ... .max)) throws {
        try queue.sync {
            guard !progress.active else { throw ScriptError("已有任务正在执行") }
            try options.validate()
            try script.validate()
            self.script = script
            self.options = options
            self.seed = seed
            progress = Progress()
            samples = 0
            prepare(script)
            groupIndex = 0
            cursor = 0
            started = 0
            limit = .infinity
            progress.state = .waiting
            if automatic {
                let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
                timer.setEventHandler { [weak self] in self?.advance() }
                self.timer = timer
                timer.resume()
            }
            advance()
            if case .finished(let message) = progress.state { throw ScriptError(message) }
        }
    }
    public func stop(_ reason: String = "已停止") { queue.sync { if progress.active { finish(reason) } } }
    public func pause(releasingAt resolution: ControlMessage.Size? = nil) {
        queue.sync {
            if progress.state == .waiting || progress.pausedBeforeStart {
                if resolution != nil {
                    finish("方向变化，已取消定时任务")
                } else if progress.state == .waiting {
                    progress.pausedBeforeStart = true
                    progress.state = .paused
                    setPower(.none)
                    schedule(.infinity)
                }
                return
            }
            guard progress.state == .running else { return }
            pausedAt = now()
            if groupIndex < groups.count, cursor > groups[groupIndex].range.lowerBound {
                // Discard the rest of the interrupted press, retaining only the gap after it.
                let remaining = max(0, base + end(groupIndex) - pausedAt)
                base -= remaining
                nextGroup()
                progress.skipped += 1
            }
            release(resolution: resolution)
            progress.state = .paused
            advance()
        }
    }
    public func resume() throws {
        try queue.sync {
            guard progress.state == .paused else { return }
            if let reason = stopReason() {
                finish(reason)
                return
            }
            if progress.pausedBeforeStart {
                progress.pausedBeforeStart = false
                progress.state = .waiting
                advance()
                return
            }
            run = try sink.open()
            base += now() - pausedAt
            progress.state = .running
            setPower(.critical)
            advance()
        }
    }
    public func clockChanged() { queue.async { if self.progress.active { self.advance() } } }
    func tick() { queue.sync { advance() } }  // Virtual-clock driver in tests.

    private func prepare(_ script: TouchScript) {
        groups = []
        let count = script.events.count
        nextNonMotion = Array(repeating: count, count: count + 1)
        for i in script.events.indices.reversed() {
            nextNonMotion[i] = script.events[i].kind == .move ? nextNonMotion[i + 1] : i
        }
        var previous = 0
        var normalized = 0.0
        let cap = options.compressIdle ?? Int.max
        for range in script.gestureRanges {
            let events = script.events[range]
            let first = events.first!.t
            let last = events.last!.t
            normalized += Double(min(cap, first - previous)) / options.speed
            let end = normalized + Double(last - first) / options.speed
            groups.append(
                Gesture(
                    range: range, start: normalized, end: end,
                    canShift: !events.contains { $0.kind == .text },
                    canOffsetPoints: !events.contains { $0.kind == .move }))
            normalized = end
            previous = last
        }
        duration = max(1, normalized + Double(min(cap, script.duration - previous)) / options.speed)
    }
    private func random(_ group: Int, _ salt: Int, round: Int) -> Double {
        var z =
            seed &+ UInt64(round) &* 0x9e37_79b9_7f4a_7c15 &+ UInt64(group) &* 0xbf58_476d_1ce4_e5b9
            &+ UInt64(salt)
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
    }
    private func shift(_ i: Int, round: Int) -> Double {
        guard options.timeJitter > 0, groups[i].canShift else { return 0 }
        let g = groups[i]
        let prev = i == 0 ? 0 : groups[i - 1].end
        let next = i + 1 == groups.count ? duration : groups[i + 1].start
        return min((next - g.end) / 2, max((prev - g.start) / 2, (2 * random(i, 0, round: round) - 1) * Double(options.timeJitter)))
    }
    private func end(_ i: Int) -> Double { groups[i].end + shift(i, round: progress.round) }
    private func eventOffset(_ index: Int, _ g: Gesture) -> Double {
        let events = script!.events
        let delta = Double(events[index].t - events[g.range.lowerBound].t) / options.speed
        return (g.start + delta) + shift(groupIndex, round: progress.round)
    }
    private func eventTime(_ index: Int, _ g: Gesture) -> Double { base + eventOffset(index, g) }

    /// Coincident groups keep their order but expire together at the next *distinct* boundary.
    /// Compression can put thousands of groups at one instant; don't scan them for every send.
    private func nextBoundary(after offset: Double, from index: Int, round: Int) -> Double? {
        guard index < groups.count else { return nil }
        let first = groups[index].start + shift(index, round: round)
        if first > offset { return first }
        var low = index, high = groups.count
        while low < high {
            let mid = low + (high - low) / 2
            if groups[mid].end + shift(mid, round: round) <= offset { low = mid + 1 } else { high = mid }
        }
        guard low < groups.count else { return nil }
        let delta = shift(low, round: round)
        let start = groups[low].start + delta
        return start > offset ? start : groups[low].end + delta
    }

    /// An active swipe can lift at its real endpoint even if its last move sample missed a wakeup.
    /// Never jump over a key, down, or earlier up in an overlapping gesture.
    private func skipMotionBeforeRelease(at time: Double, script: TouchScript) {
        guard groupIndex < groups.count, script.events[cursor].kind == .move else { return }
        let g = groups[groupIndex]
        guard time >= base + end(groupIndex), time - eventTime(cursor, g) < 200 else { return }
        let lastTime = script.events[g.range.upperBound - 1].t
        let i = nextNonMotion[cursor]
        if i < g.range.upperBound, script.events[i].kind == .up, script.events[i].t == lastTime { cursor = i }
    }
    private func nextGroup() {
        groupIndex += 1
        if groupIndex < groups.count { cursor = groups[groupIndex].range.lowerBound }
    }
    private func release(resolution: ControlMessage.Size? = nil, keepPower: Bool = false) {
        waitingForWrite = nil
        if !keepPower { setPower(.none) }
        guard let run else { return }
        self.run = nil
        sink.close(run, resolution: resolution)
    }
    /// `.userInitiated` keeps the Mac awake (idle sleep disabled) and opts out of App Nap;
    /// `.latencyCritical` additionally stops timer coalescing, needed only while touches are due.
    private func setPower(_ level: Power) {
        guard level != power else { return }
        let previous = activity
        power = level
        switch level {
        case .none: activity = nil
        case .standby: activity = powerActivity?.begin([.userInitiated], "MetalCast 连点器 · 等待定时启动")
        case .critical: activity = powerActivity?.begin([.userInitiated, .latencyCritical], "MetalCast 连点器")
        }
        if let previous { powerActivity?.end(previous) }
    }
    private func finish(_ reason: String) {
        release()
        timer?.cancel()
        timer = nil
        script = nil
        groups = []
        nextNonMotion = []
        progress.pausedBeforeStart = false
        progress.state = .finished(reason)
    }
    private func stopReason() -> String? {
        if case .until(let date) = options.stop, wall() >= date { return "已到停止时刻" }
        if now() >= limit { return "已到运行时限" }
        return nil
    }
    private func schedule(_ deadline: Double) {
        var target = min(deadline, limit)
        if case .until(let date) = options.stop {
            target = min(target, now() + max(0, date.timeIntervalSince(wall()) * 1000))
        }
        guard target.isFinite else {
            timer?.schedule(deadline: .distantFuture)
            return
        }
        let ns = Int(min(86_400_000, max(0, target - now())) * 1_000_000)
        timer?.schedule(deadline: .now() + .nanoseconds(ns), leeway: .nanoseconds(0))
    }
    private func discardGroup() throws {
        if cursor > groups[groupIndex].range.lowerBound {
            release(keepPower: true)
            run = try sink.open()
        }
        progress.skipped += 1
        nextGroup()
    }
    private func advance() {
        guard progress.active, let script else { return }
        if let reason = stopReason() {
            finish(reason)
            return
        }
        var time = now()
        do {
            if progress.state == .waiting {
                if let date = options.startAt {
                    let delay = date.timeIntervalSince(wall()) * 1000 - Double(options.startAdvance)
                    if delay > 0 {
                        // Hold an assertion for the whole wait, otherwise idle sleep cancels the task
                        // (willSleep) and App Nap may defer the start. Wake early to tighten it.
                        if delay > Self.criticalLeadMS {
                            setPower(.standby)
                            schedule(time + delay - Self.criticalLeadMS)
                        } else {
                            setPower(.critical)
                            schedule(time + delay)
                        }
                        return
                    }
                }
                run = try sink.open()
                setPower(.critical)
                time = now()
                started = time
                base = time
                progress.firstRoundStartMS = time
                progress.state = .running
                if options.maxRuntime > 0 { limit = started + Double(options.maxRuntime) * 1000 }
                if case .duration(let seconds) = options.stop { limit = min(limit, started + Double(seconds) * 1000) }
            }
            progress.elapsed = progress.pausedBeforeStart ? 0 : max(0, time - started) / 1000
            if progress.state == .paused {
                schedule(.infinity)
                return
            }
            let period = duration + Double(options.roundGap)
            let lastRound = options.stop == .rounds(count: progress.round)
            skipMotionBeforeRelease(at: time, script: script)
            // With a zero step/round gap the terminal up is due exactly at the round boundary.
            // Send it (including the actual swipe endpoint) on an ordinary timer wakeup.
            let terminalEventDue =
                groupIndex < groups.count && eventOffset(cursor, groups[groupIndex]) == period
                && time - (base + period) < 200 && (lastRound || time < base + 2 * period)
            if time >= base + period && !terminalEventDue {
                let elapsed = Int((time - base) / period)
                if groupIndex < groups.count {
                    let remaining = groups.count - groupIndex
                    try discardGroup()
                    progress.skipped += remaining - 1
                }
                progress.skipped += max(0, elapsed - 1) * groups.count
                if case .rounds(let n) = options.stop, progress.round + elapsed > n {
                    finish("已完成 \(n) 轮")
                    return
                }
                progress.round += elapsed
                base += Double(elapsed) * period
                groupIndex = 0
                cursor = 0
            }
            while groupIndex < groups.count {
                let g = groups[groupIndex]
                let offset = eventOffset(cursor, g)
                let deadline = base + offset
                if time < deadline {
                    schedule(deadline)
                    return
                }
                var following = nextBoundary(after: offset, from: groupIndex + 1, round: progress.round) ?? period
                if following <= offset {
                    if options.stop == .rounds(count: progress.round) {
                        following = offset + 200
                    } else {
                        following = period + (nextBoundary(after: 0, from: 0, round: progress.round + 1) ?? period)
                    }
                }
                var expiry = min(deadline + 200, base + following)
                var next = cursor + 1
                while next < g.range.upperBound && script.events[next].t == script.events[cursor].t { next += 1 }
                // A second finger may tap repeatedly during a long hold. Never burst-replay
                // a backlog of transitions just because that outer gesture is still active.
                if nextNonMotion[cursor] < next, nextNonMotion[next] < g.range.upperBound {
                    expiry = min(expiry, eventTime(nextNonMotion[next], g))
                }
                if time >= expiry {
                    try discardGroup()
                    continue
                }
                // Coalesce successive overdue motion samples, never keys or contact transitions.
                if script.events[cursor].kind == .move {
                    while next < g.range.upperBound, script.events[next].kind == .move, eventTime(next, g) <= time {
                        next += 1
                    }
                }
                let batch = adjustedBatch(script.events[cursor..<next], group: g)
                guard let run else { throw ScriptError("控制连接不可用") }
                var cutoff = min(expiry, limit)
                if case .until(let date) = options.stop {
                    cutoff = min(cutoff, time + date.timeIntervalSince(wall()) * 1000)
                }
                switch sink.submit(batch, run: run, before: cutoff) {
                case .busy(let pending):
                    if waitingForWrite != run {
                        waitingForWrite = run
                        pending.notify(queue: queue) { [weak self] in
                            guard let self, self.waitingForWrite == run else { return }
                            self.waitingForWrite = nil
                            self.advance()
                        }
                    }
                    schedule(expiry)
                    return
                case .unavailable: throw ScriptError("设备控制连接已断开")
                case .expired:
                    try discardGroup()
                    continue
                case .sent:
                    samples += 1
                    progress.deviationMS += (time - deadline - progress.deviationMS) / Double(samples)
                    for e in batch where e.kind == .down {
                        progress.downs += 1
                        progress.lastPoint = e.pos
                    }
                    cursor = next
                    if next == g.range.upperBound { nextGroup() }
                    if groupIndex < groups.count {
                        schedule(eventTime(cursor, groups[groupIndex]))
                    } else if case .rounds(let n) = options.stop, progress.round == n {
                        schedule(base + duration)
                    } else {
                        schedule(base + period)
                    }
                    return
                }
            }
            if case .rounds(let n) = options.stop, progress.round == n {
                if time >= base + duration { finish("已完成 \(n) 轮") } else { schedule(base + duration) }
            } else {
                schedule(base + period)
            }
        } catch { finish(error.localizedDescription) }
    }
    private func adjustedBatch(_ events: ArraySlice<TouchEvent>, group: Gesture) -> [TouchEvent] {
        var result: [TouchEvent] = []
        var latest: [Int: Int] = [:]
        for var e in events {
            if let f = e.finger, let p = e.pos, e.jitterable, group.canOffsetPoints, options.posJitter > 0 {
                let angle = random(groupIndex, f * 2 + 1, round: progress.round) * 2 * .pi
                let r = sqrt(random(groupIndex, f * 2 + 2, round: progress.round)) * options.posJitter
                e.pos = NormPoint(x: min(1, max(0, p.x + r * cos(angle))), y: min(1, max(0, p.y + r * sin(angle))))
            }
            if e.kind == .move, let f = e.finger {
                if let i = latest[f] {
                    result[i] = e
                    continue
                }
                latest[f] = result.count
            } else {
                latest.removeAll()
            }
            result.append(e)
        }
        return result
    }
}
