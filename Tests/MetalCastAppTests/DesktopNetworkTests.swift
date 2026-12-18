import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@Suite("Desktop Wi-Fi adaptation and resource monitoring")
struct DesktopNetworkTests {
    @Test("Input relief expires, respects weak-link ceilings and resets on pause")
    @MainActor func inputRelief() {
        let net = DesktopNetwork()
        let now = ContinuousClock.now
        net.adjustForInput(pressure: true, now: now)
        #expect(net.effectivePercent == 75 && net.link.percent == 100)
        net.adjustForInput(pressure: false, now: now + .seconds(2))
        #expect(net.relieving)
        net.adjustForInput(pressure: false, now: now + .seconds(3))
        #expect(net.effectivePercent == 100 && !net.relieving)
        net.recordRTT(300)
        net.adjustForInput(pressure: true, now: now + .seconds(4))
        #expect(net.effectivePercent == 50)
        net.pause()
        #expect(net.effectivePercent == 100 && !net.relieving)
    }

    @Test("Brief spikes are ignored, persistent latency cuts budget and recovery is gradual")
    func hysteresis() {
        var link = DesktopLink()
        link.record(milliseconds: 140)
        #expect(link.percent == 100)
        link.record(milliseconds: 10)
        link.record(milliseconds: 140)
        #expect(link.percent == 100)
        link.record(milliseconds: 140)
        #expect(link.percent == 75)
        link.record(milliseconds: 310)
        #expect(link.percent == 37 && !link.limitFrames)
        for _ in 0..<8 { link.record(milliseconds: nil) }
        #expect(link.percent == 10 && link.timeouts == 8 && link.rtt == nil)
        for _ in 0..<4 { link.record(milliseconds: 10) }
        #expect(link.percent == 10)
        link.record(milliseconds: 10)
        #expect(link.percent == 20 && link.limitFrames)
        for _ in 0..<100 { link.record(milliseconds: 5) }
        #expect(link.percent == 100 && !link.limitFrames)
    }

    @Test("Reconfiguration invalidates latency samples without discarding congestion limits")
    func transitions() {
        var link = DesktopLink()
        link.record(milliseconds: 320)
        link.record(milliseconds: nil)
        #expect(link.limitFrames && link.percent == 25)
        link.invalidateSample()
        #expect(link.summary == "测量中" && link.jitter == 0 && link.timeouts == 1)
        #expect(link.percent == 25 && link.limitFrames)
        for _ in 0..<15 { link.record(milliseconds: 12) }
        #expect(link.percent == 65 && !link.limitFrames)
    }

    @Test("An old Wi-Fi burst does not hold the frame cap after the queue drains")
    func burstRecovery() {
        var link = DesktopLink()
        // Rounded control echoes from the shaped dual-window Wi-Fi run.
        for sample in [787, 143, 517, 113, 89, 535, 148, 117, 334, 98] {
            link.record(milliseconds: Double(sample))
        }
        #expect(link.percent == 10 && link.limitFrames)
        let normal = [30, 11, 14, 45, 26, 27, 54, 24, 18, 10, 55, 29, 21, 12]
        for (i, sample) in normal.enumerated() {
            link.record(milliseconds: Double(sample))
            // The last 98 ms echo is the single allowed outlier.
            if i == 2 { #expect(link.percent == 10) }
            if i == 3 { #expect(link.percent == 20 && link.jitter > 25) }
            if i == 11 { #expect(link.percent == 40 && link.limitFrames) }
        }
        #expect(link.percent == 50 && !link.limitFrames)
        link.invalidateSample()
        for _ in 0..<17 { link.record(milliseconds: 30) }
        #expect(link.percent == 100)
    }

    @Test("Jitter, timeouts and reconfiguration cannot spend stale recovery samples")
    func intermittentLink() {
        var link = DesktopLink()
        link.record(milliseconds: 400)
        for i in 0..<50 { link.record(milliseconds: i.isMultiple(of: 2) ? 5 : 78) }
        #expect(link.percent == 50)
        for interrupt in [Double?.some(320), nil] {
            link.invalidateSample()
            for _ in 0..<4 { link.record(milliseconds: 18) }
            link.record(milliseconds: interrupt)
            let reduced = link.percent
            for _ in 0..<4 { link.record(milliseconds: 18) }
            #expect(link.percent == reduced)
            link.record(milliseconds: 18)
            #expect(link.percent == reduced + 10)
        }
    }

    @Test("Occasional slow echoes require two fresh clean replies and sustained congestion still cuts the budget")
    func isolatedSpikes() {
        var link = DesktopLink()
        link.record(milliseconds: 427)
        for sample in [43, 11, 23, 36, 83, 22] { link.record(milliseconds: Double(sample)) }
        #expect(link.percent == 50)
        link.record(milliseconds: 15)
        #expect(link.percent == 60)
        // Two different outliers in one window cannot qualify as recovery.
        for sample in [106, 12, 149, 38, 50] { link.record(milliseconds: Double(sample)) }
        #expect(link.percent == 60)
        link.record(milliseconds: 132)
        link.record(milliseconds: 237)
        #expect(link.percent == 45)
        for _ in 0..<4 { link.record(milliseconds: 20) }
        #expect(link.percent == 45)
        link.invalidateSample()
        link.record(milliseconds: 20)
        #expect(link.percent == 45)
    }

    @Test("Network packets require a separate server capability and preserve frame boundaries")
    @MainActor func protocolV1() throws {
        let encoder = DesktopEncoder()
        _ = encoder.receive("[server] INFO: MetalCast desktop encoder v1 ready\n")
        #expect(!encoder.supportsNetwork)
        _ = encoder.receive("[server] INFO: MetalCast desktop net")
        _ = encoder.receive("work v1 ready\n")
        #expect(encoder.supportsNetwork)
        #expect(!encoder.supportsTiming)
        _ = encoder.receive("[server] INFO: MetalCast desktop timing v")
        _ = encoder.receive("1 ready\n")
        #expect(encoder.supportsTiming)
        #expect(!encoder.supportsDirect)
        _ = encoder.receive("[server] INFO: MetalCast direct in")
        _ = encoder.receive("put v1 ready\n")
        #expect(encoder.supportsDirect)
        let command = ControlMessage.desktopNetwork(sequence: 0xFF112233, percent: 50)
        #expect(command.serialize() == Data([132, 255, 17, 34, 51, 50]))
        #expect(ControlMessage.desktopNetwork(sequence: 1, percent: 0).serialize().isEmpty)
        #expect(ControlMessage.desktopNetwork(sequence: 1, percent: 101).serialize().isEmpty)
        let packet = Data([132, 255, 17, 34, 51, 0, 122, 18, 0, 1, 2])
        for n in 0..<9 {
            #expect(DeviceMessage.parse(from: packet.prefix(n)).bytesConsumed == 0)
        }
        let result = DeviceMessage.parse(from: packet)
        guard case .desktopNetwork(let seq, let rate) = result.message else {
            Issue.record("Invalid desktop reply")
            return
        }
        #expect(seq == 0xFF112233 && rate == 8_000_000 && result.bytesConsumed == 9)
        let error = DeviceMessage.parse(from: Data([132, 0, 0, 0, 1, 255, 255, 255, 255]))
        guard case .desktopNetwork(1, -1) = error.message else {
            Issue.record("A vendor rejection must preserve its signed error code")
            return
        }
    }

    @Test("Trend memory is bounded and normal startup or a changed workload does not trigger alerts")
    func growth() {
        var monitor = DesktopTrend()
        let one = DesktopTrend.Load(windows: 1, decoders: 1, pixels: 400_000)
        let two = DesktopTrend.Load(windows: 2, decoders: 2, pixels: 800_000)
        for n in 0..<1000 {
            let value = DesktopUsage(residentMiB: n == 0 ? 100 : 400, descriptors: 100, threads: 12)
            #expect(monitor.sample(value, load: one).isEmpty)
        }
        #expect(monitor.history.count == 21)
        for n in 0...20 {
            let value = DesktopUsage(residentMiB: n * 12, descriptors: n * 2, threads: n + 10)
            let warnings = monitor.sample(value, load: two)
            #expect(warnings.count == (n == 20 ? 3 : 0))
        }
        #expect(monitor.sample(.init(residentMiB: 500, descriptors: 90, threads: 70), load: one).isEmpty)
        #expect(monitor.history.count == 1)
    }

    @Test("Real process counters are readable and weak retirement checks never hold the object")
    @MainActor func references() throws {
        let current = try #require(DesktopUsage.read())
        #expect(current.residentMiB > 0 && current.descriptors > 0 && current.threads > 0)
        let monitor = DesktopResources()
        let start = SuspendingClock.now
        var object: NSObject? = NSObject()
        monitor.retired(object, kind: "decoder", now: start)
        #expect(monitor.overdue(now: start + .seconds(89)).isEmpty)
        #expect(monitor.overdue(now: start + .seconds(90)) == ["decoder"])
        object = nil
        #expect(monitor.overdue(now: start + .seconds(91)).isEmpty)
    }
}
