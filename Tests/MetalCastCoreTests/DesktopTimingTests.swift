import Foundation
import Testing
@testable import MetalCastCore

@Suite("Desktop input and frame correlation")
struct DesktopTimingTests {
    @Test("Neither a later tap nor a restored window can finish a stale measurement")
    func boundaries() throws {
        let t = DesktopTiming()
        t.enable()
        let first = try #require(t.begin(.up, queued: 1, sent: 1))
        t.acknowledge(first, arrived: 2, injected: 3, at: 4)
        let next = try #require(t.begin(.down, queued: 10, sent: 10))
        let f = try #require(t.picture(pts: 14, encoded: 15, received: 16))
        f.decoded(at: 17).presented(at: 18)
        t.acknowledge(next, arrived: 11, injected: 12, at: 19)
        #expect(t.report(at: 20).visible.map(\.kind) == [.down])
        let last = try #require(t.begin(.up, queued: 20, sent: 20))
        t.acknowledge(last, arrived: 21, injected: 22, at: 23)
        let pending = try #require(t.picture(pts: 24, encoded: 25, received: 26)).decoded(at: 27)
        t.endPresentationInterval()
        pending.presented(at: 28)
        #expect(t.report(at: 30).visible.map(\.kind) == [.down])
    }

    @Test("The first decoded and the first presented picture may differ and precede the ACK")
    func association() throws {
        let t = DesktopTiming()
        #expect(t.begin(.down, queued: 100, sent: 200) == nil)
        t.enable()
        let id = try #require(t.begin(.down, queued: 100_000, sent: 102_000))
        // Android's monotonic clock has an unrelated origin.
        let before = try #require(t.picture(pts: 1_106_999, encoded: 1_109_000, received: 113_000))
        before.decoded(at: 114_000).presented(at: 120_000)
        let old = try #require(t.picture(pts: 1_110_000, encoded: 1_112_000, received: 116_000))
        _ = old.decoded(at: 118_000)
        let new = try #require(t.picture(pts: 1_120_000, encoded: 1_125_000, received: 132_000))
        let decoded = new.decoded(at: 134_000)
        t.acknowledge(id, arrived: 1_106_000, injected: 1_107_000, at: 140_000)
        let partial = t.report(at: 141_000)
        #expect(partial.visible.isEmpty && partial.samples.first?.total == 18)
        decoded.presented(at: 150_000)
        decoded.presented(at: 162_000)
        let sample = try #require(t.report(at: 165_000).visible.first)
        #expect(sample.total == 50 && sample.queue == 2 && sample.inject == 1)
        #expect(sample.capture == 13 && sample.encode == 5 && sample.decode == 2 && sample.present == 16)
        #expect(sample.uplink + sample.downlink == 11)
        #expect(t.report(at: 31_000_000).samples.isEmpty)
    }

    @Test("Invalid timestamps and rejected input cannot claim a frame, and motion samples are bounded")
    func missing() throws {
        let t = DesktopTiming()
        t.enable()
        let id = try #require(t.begin(.drag, queued: 500, sent: 600))
        #expect(t.begin(.drag, queued: 700, sent: 800) == nil)
        let release = try #require(t.begin(.up, queued: 900, sent: 1000))
        t.acknowledge(release, arrived: 2000, injected: 0, at: 3000)
        t.acknowledge(id, arrived: 3000, injected: 2000, at: 3000)
        #expect(t.picture(pts: 500, encoded: 499) == nil)
        #expect(t.picture(pts: 1, encoded: 5_000_000) == nil)
        let missing = t.report(at: 2_001_000)
        #expect(missing.timeouts == 1 && missing.rejected == 1 && missing.samples.isEmpty)
        for _ in 0..<200 { _ = t.begin(.down, queued: 1000, sent: 1100) }
        #expect(t.report(at: 3_000_000).timeouts == 96)
    }

    @Test("Pressure requires three separate late transports, not slow Android drawing")
    func pressure() throws {
        let t = DesktopTiming()
        t.enable()
        for i in 0..<5 {
            let base = Int64(i + 1) * 200_000
            let id = try #require(t.begin(.drag, queued: base, sent: base))
            t.acknowledge(id, arrived: base + 2000, injected: base + 2500, at: base + 4500)
            let f = try #require(t.picture(pts: base + 90_000, encoded: base + 95_000,
                                          received: base + (i < 2 ? 99_000 : 162_000)))
            _ = f.decoded(at: base + 170_000)
            #expect(t.transportPressure(at: base + 175_000) == (i == 4))
        }
        #expect(!t.transportPressure(at: 4_000_000))
    }

    @Test("Partial timing replies do not consume the following control message")
    func protocolBoundaries() {
        let raw = Data([0x85, 0xff, 0, 0, 42]) + Data(repeating: 0, count: 7) + Data([1])
            + Data(repeating: 0, count: 7) + Data([2, 0x84])
        for n in 0..<21 { #expect(DeviceMessage.parse(from: raw.prefix(n)).bytesConsumed == 0) }
        let result = DeviceMessage.parse(from: raw)
        guard case .desktopInput(0xff00002a, 1, 2) = result.message else {
            Issue.record("Wrong timing packet"); return
        }
        #expect(result.bytesConsumed == 21)
    }

    @Test("Wi-Fi merges only unsent moves and always sends the final point before release")
    func backpressure() {
        var flow = DesktopMotionWrites()
        func push(_ action: ControlMessage.TouchAction, _ x: Int64, width: UInt16 = 360) -> [Int64] {
            let msg = ControlMessage.injectTouch(action: action, pointerId: .max - 1,
                position: .init(x: Int32(x), y: 20), resolution: .init(width: width, height: 720))
            let packet = DesktopMotionWrites.Packet(msg, data: msg.serialize(), queued: x)
            return flow.enqueue(packet, replaceable: true).map(\.queued)
        }
        #expect(push(.down, 1) == [1])
        for x in 2...50 { #expect(push(.move, Int64(x)).isEmpty) }
        #expect(push(.up, 51) == [50, 51] && flow.merged == 48)
        #expect(push(.down, 52) == [52])
        #expect(push(.move, 53).isEmpty)
        #expect(push(.move, 54, width: 400) == [53, 54])
        #expect(push(.move, 55, width: 400).isEmpty)
        for _ in 0..<3 { _ = flow.completed() }
        let last = flow.completed()
        #expect(last?.queued == 55)
    }
}
