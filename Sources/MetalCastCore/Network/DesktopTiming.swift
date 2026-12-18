import Foundation

/// Monotonic microseconds. No pixels, pointer positions or application data
/// are retained. Each desktop connection owns its own bounded history.
package final class DesktopTiming: @unchecked Sendable {
    package enum Kind: String, Sendable {
        case down = "按下", up = "松开", drag = "拖动", scroll = "滚动"
    }

    fileprivate struct Stamp: Sendable {
        var pts, encoded, received, decoded: Int64
        var presented: Int64?
    }

    /// Travels with the actual sample through VT and the latest-frame slot.
    /// A skipped or superseded picture never gets a presentation timestamp.
    package struct Picture: Sendable {
        fileprivate let owner: DesktopTiming
        fileprivate var stamp: Stamp

        package func decoded(at time: Int64 = DesktopTiming.now) -> Self {
            var result = self
            result.stamp.decoded = time
            owner.record(result.stamp)
            return result
        }

        package func presented(at time: Int64) {
            guard time >= stamp.decoded else { return }
            var stamp = stamp
            stamp.presented = time
            owner.record(stamp)
        }
    }

    private struct Input {
        let sequence: UInt32
        let kind: Kind
        let queued, sent: Int64
        var arrived, injected, ack: Int64?
        var decoded, presented: Stamp?
        var nextPress: Int64?
        var closed = false

        // Video may beat the ACK for the following gesture. A later tap
        // must not supply the "response" for a tap on a static screen.
        mutating func endGesture(at pts: Int64) {
            nextPress = min(nextPress ?? .max, pts)
            if let decoded, decoded.pts >= pts { self.decoded = nil }
            if let presented, presented.pts >= pts { self.presented = nil }
        }

        mutating func match(_ frame: Stamp) {
            guard !closed, frame.pts < (nextPress ?? .max), let injected, injected > 0,
                  frame.pts >= injected, frame.pts - injected <= 2_000_000,
                  frame.received >= sent, let arrived, frame.encoded - arrived <= frame.received - sent else { return }
            if frame.decoded < (decoded?.decoded ?? .max) { decoded = frame }
            if let shown = frame.presented, shown < (presented?.presented ?? .max) { presented = frame }
        }
    }

    package struct Sample: Sendable {
        package let kind: Kind
        // All values in ms. Only the split of the two transport legs uses
        // clock synchronization. Their sum uses differences on each host.
        package let queue, uplink, inject, capture, encode, downlink, decode: Double
        package let present: Double?
        package var total: Double { queue + uplink + inject + capture + encode + downlink + decode + (present ?? 0) }
        package var longestStage: String {
            let stages = [("发送排队", queue), ("上下行传输", uplink + downlink), ("注入", inject),
                          ("等帧", capture), ("编码", encode), ("解码", decode), ("呈现", present ?? 0)]
            return stages.max { $0.1 < $1.1 }!.0
        }
    }

    package struct Report: Sendable {
        package let supported: Bool
        package let direct: Bool?
        package let rtt: Double?
        package let timeouts, rejected, merged: Int
        package let samples: [Sample]
        package var visible: [Sample] { samples.filter { $0.present != nil } }
    }

    package static var now: Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1000) }
    private let lock = NSLock()
    private var enabled = false
    private var direct: Bool?
    private var sequence: UInt32 = 0
    private var inputs = [Input]()
    private var recent = [Stamp]()
    private var lastMotion: Int64?
    private var merged = 0

    package func enable() { lock.withLock { enabled = true } }
    func setDirect(_ ready: Bool) { lock.withLock { direct = ready } }
    func mergedMotion() { lock.withLock { merged += 1 } }

    /// A frame shown after restoring a hidden window cannot measure an
    /// earlier interaction. Keep completed measurements for diagnostics.
    package func endPresentationInterval() {
        lock.withLock {
            for i in inputs.indices { inputs[i].closed = true }
            recent.removeAll(keepingCapacity: true)
            lastMotion = nil
        }
    }

    /// Measure both transport legs together without assuming symmetric Wi-Fi.
    /// Do not charge a slow app, the codec, or two inputs for the same frame.
    package func transportPressure(at now: Int64 = DesktopTiming.now) -> Bool {
        lock.withLock {
            var pictures = Set<Int64>()
            var late = 0
            for input in inputs.reversed() {
                if now - input.sent > 1_500_000 { break }
                guard !input.closed, let frame = input.decoded, let arrived = input.arrived,
                      pictures.insert(frame.encoded).inserted else { continue }
                if frame.received - input.sent - (frame.encoded - arrived) >= 60_000 { late += 1 }
                if pictures.count == 5 { break }
            }
            return late >= 3
        }
    }

    func begin(_ kind: Kind, queued: Int64, sent: Int64 = DesktopTiming.now) -> UInt32? {
        lock.withLock {
            guard enabled, sent >= queued else { return nil }
            if kind == .drag || kind == .scroll {
                if let lastMotion, sent - lastMotion < 80_000 { return nil }
                lastMotion = sent
            } else {
                lastMotion = nil
            }
            sequence = sequence == .max ? 1 : sequence + 1
            if inputs.count >= 96 { inputs.removeFirst() }
            inputs.append(Input(sequence: sequence, kind: kind, queued: queued, sent: sent))
            return sequence
        }
    }

    func acknowledge(_ id: UInt32, arrived: Int64, injected: Int64, at now: Int64 = DesktopTiming.now) {
        lock.withLock {
            guard let i = inputs.lastIndex(where: { $0.sequence == id }), inputs[i].ack == nil,
                  now >= inputs[i].sent, arrived > 0,
                  injected == 0 || (injected >= arrived && injected - arrived <= now - inputs[i].sent) else { return }
            inputs[i].arrived = arrived
            inputs[i].injected = injected
            inputs[i].ack = now
            if inputs[i].kind == .down, injected > 0 {
                for j in 0..<i { inputs[j].endGesture(at: arrived) }
            }
            // ADB control and video are independent streams.
            for frame in recent where frame.received >= inputs[i].sent { inputs[i].match(frame) }
        }
    }

    func picture(pts: Int64, encoded: Int64, received: Int64 = DesktopTiming.now) -> Picture? {
        // Some vendor encoders use a relative PTS or emit synthetic repeats
        // dated in the future. Never mix those with Android monotonic time.
        guard pts > 0, encoded >= pts, encoded - pts <= 2_000_000 else { return nil }
        return Picture(owner: self, stamp: Stamp(pts: pts, encoded: encoded, received: received, decoded: 0))
    }

    private func record(_ frame: Stamp) {
        lock.withLock {
            guard frame.decoded >= frame.received else { return }
            if recent.count >= 96 { recent.removeFirst() }
            recent.append(frame)
            for i in inputs.indices.reversed() {
                if frame.received - inputs[i].sent > 4_000_000 { break }
                if inputs[i].presented == nil { inputs[i].match(frame) }
            }
        }
    }

    package func report(at now: Int64 = DesktopTiming.now) -> Report {
        let (enabled, direct, events, merged) = lock.withLock {
            (self.enabled, self.direct, inputs.filter { now - $0.sent <= 30_000_000 }, self.merged)
        }
        let clocks = events.compactMap { e -> (rtt: Int64, offset: Int64)? in
            guard let a = e.arrived, let b = e.injected, b > 0, let ack = e.ack else { return nil }
            let rtt = ack - e.sent - (b - a)
            return (rtt, a - e.sent - rtt / 2)
        }
        let offset = clocks.min { $0.rtt < $1.rtt }?.offset ?? 0
        func ms(_ us: Int64) -> Double { Double(us) / 1000 }
        let samples = events.compactMap { e -> Sample? in
            guard let f = e.presented ?? e.decoded, let a = e.arrived, let b = e.injected else { return nil }
            let transport = f.received - e.sent - (f.encoded - a)
            let up = min(transport, max(0, a - e.sent - offset))
            return Sample(kind: e.kind, queue: ms(e.sent - e.queued), uplink: ms(up), inject: ms(b - a),
                          capture: ms(f.pts - b), encode: ms(f.encoded - f.pts), downlink: ms(transport - up),
                          decode: ms(f.decoded - f.received), present: f.presented.map { ms($0 - f.decoded) })
        }
        return Report(supported: enabled, direct: direct, rtt: clocks.last.map { ms($0.rtt) },
                      timeouts: events.filter { $0.ack == nil && now - $0.sent >= 2_000_000 }.count,
                      rejected: events.filter { $0.injected == 0 }.count, merged: merged, samples: samples)
    }
}
