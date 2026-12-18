import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@Suite("Desktop Wi-Fi adaptation and resource monitoring")
struct DesktopNetworkTests {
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
        #expect(link.percent == 55 && !link.limitFrames)
    }

    @Test("Network packets require a separate server capability and preserve frame boundaries")
    @MainActor func protocolV1() throws {
        let encoder = DesktopEncoder()
        _ = encoder.receive("[server] INFO: MetalCast desktop encoder v1 ready\n")
        #expect(!encoder.supportsNetwork)
        _ = encoder.receive("[server] INFO: MetalCast desktop net")
        _ = encoder.receive("work v1 ready\n")
        #expect(encoder.supportsNetwork)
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
