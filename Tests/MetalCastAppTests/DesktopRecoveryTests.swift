import Foundation
import Testing
@testable import MetalCastCore
@testable import MetalCastApp

@Suite("Desktop recovery")
struct DesktopRecoveryTests {
    @Test("A flapping stream exhausts its retry budget even if it keeps completing handshakes")
    func retryBudget() throws {
        let start = ContinuousClock.now
        var retry = DesktopRetry()
        for delay in [1, 3, 8] {
            retry = try #require(retry.next(at: start))
            #expect(retry.delay == .seconds(delay))
            retry.connected(at: start)
        }
        #expect(retry.next(at: start + .seconds(59)) == nil)
        #expect(retry.next(at: start + .seconds(60))?.attempt == 1)
    }

    @Test("Idle and hidden panes do not trigger a watchdog even after a long sleep")
    func quietStreams() {
        var health = DesktopHealth()
        let start = ContinuousClock.now
        let frame = FrameProgress(video: start, decoded: start, presented: nil)
        #expect(health.check(frame, hidden: false, now: start + .seconds(600)) == .none)
        health.probe(at: start + .seconds(601))
        #expect(health.check(frame, hidden: true, now: start + .seconds(650)) == .none)
        #expect(health.check(frame, hidden: false, now: start + .seconds(660)) == .none)
    }

    @Test("A wake probe distinguishes a silent link from an unresponsive decoder and a healthy static display")
    func wakeProbe() {
        let start = ContinuousClock.now
        let before = start - .seconds(1)
        for (packet, frame, expected) in [(before, before, DesktopHealth.Action.reconnect),
                                           (start, before, .decoder), (start, start, .none)] {
            let progress = FrameProgress(video: packet, decoded: frame, presented: nil)
            var health = DesktopHealth()
            health.probe(at: start)
            #expect(health.check(progress, hidden: false, now: start + .seconds(5)) == .none)
            #expect(health.check(progress, hidden: false, now: start + .seconds(6)) == expected)
            #expect(health.check(progress, hidden: false, now: start + .seconds(10)) == .none)
        }
    }

    @Test("Only sustained decoder stalls cause a downgrade")
    func badDecoder() {
        let start = ContinuousClock.now
        var health = DesktopHealth()
        for second in 0...5 {
            let now = start + .seconds(second)
            let frame = FrameProgress(video: now, decoded: nil, presented: nil)
            #expect(health.check(frame, hidden: false, now: now) == (second == 3 ? .decoder : .none))
        }
        let frame = FrameProgress(video: start, decoded: start, presented: nil)
        #expect(health.check(frame, hidden: false, now: start + .seconds(8)) == .none)
    }

    @Test("Rebinding accepts a new transport only for one unambiguous online candidate")
    func binding() {
        let original = ADBDevice(serial: "phone", state: .device, model: "a", transportId: "1")
        let next = ADBDevice(serial: "phone", state: .device, model: "a", transportId: "2")
        #expect(DesktopReturn.candidate(for: original, in: [next]) == next)
        #expect(DesktopReturn.candidate(for: original, in: [original, next]) == nil)
        for invalid in [
            ADBDevice(serial: "phone", state: .device, model: "b", transportId: "2"),
            ADBDevice(serial: "phone", state: .device, model: "a"),
            ADBDevice(serial: "other", state: .device, model: "a", transportId: "1"),
            ADBDevice(serial: "phone", state: .unauthorized, model: "a", transportId: "2")
        ] {
            #expect(DesktopReturn.candidate(for: original, in: [invalid]) == nil)
        }
    }
}
