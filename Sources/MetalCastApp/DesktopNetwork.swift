import AppKit
import MetalCastCore

/// The probe travels through the same ADB transport as input and video.
/// Do not infer packet loss from a low frame rate on a static display.
struct DesktopLink: Equatable {
    private(set) var rtt: Double?
    private(set) var jitter: Double = 0
    private(set) var timeouts = 0
    private(set) var percent: UInt8 = 100
    private(set) var limitFrames = false
    private var lastTimedOut = false
    private var congested = 0
    private var recovery = [Double]()

    var summary: String {
        guard let rtt else { return lastTimedOut ? "探测超时" : "测量中" }
        return "\(Int(rtt.rounded())) ms"
    }

    mutating func invalidateSample() {
        rtt = nil
        jitter = 0
        lastTimedOut = false
        congested = 0
        recovery.removeAll(keepingCapacity: true)
    }

    mutating func record(milliseconds sample: Double?) {
        lastTimedOut = sample == nil
        let previous = rtt
        rtt = sample
        if let sample, let previous {
            jitter += (abs(sample - previous) - jitter) / 4
        } else {
            jitter = 0
        }
        guard let sample else {
            timeouts += 1
            reduce(severe: true)
            return
        }
        if sample >= 250 {
            reduce(severe: true)
            return
        }
        let slow = sample >= 120 || (sample >= 80 && jitter >= 45)
        congested = slow ? congested + 1 : 0
        if congested >= 2 {
            reduce(severe: false)
            return
        }
        guard percent < 100 else { return }
        // A burst can dominate the jitter EWMA long after the queue drains.
        // Require four low RTTs in a 50 ms band and two recent low replies.
        recovery.append(sample)
        guard recovery.count == 5 else { return }
        let low = recovery.filter { $0 < 80 }.sorted()
        let grouped = zip(low, low.dropFirst(3)).contains { first, fourth in fourth - first <= 50 }
        guard grouped, recovery.suffix(2).allSatisfy({ $0 < 80 }) else {
            recovery.removeFirst()
            return
        }
        percent = min(100, percent + 10)
        if percent >= 50 { limitFrames = false }
        // Each following step requires at least three new measurements.
        recovery.removeFirst(percent == 100 ? 5 : 3)
    }

    private mutating func reduce(severe: Bool) {
        congested = 0
        recovery.removeAll(keepingCapacity: true)
        percent = UInt8(max(10, Int(percent) * (severe ? 50 : 75) / 100))
        if percent <= 25 { limitFrames = true }
    }
}

/// One regular probe per desktop. Siblings receive additional packets only
/// when their encoder budget changes. No extra ADB processes or timers.
@MainActor
final class DesktopNetwork: ObservableObject {
    private struct Probe {
        let sequence: UInt32
        let sent: ContinuousClock.Instant
        let percent: UInt8
        let measure: Bool
    }
    private struct Budget {
        let percent: UInt8
        let rate: Int32
    }
    enum State: String {
        case idle = "等待可见窗口"
        case measuring = "自适应"
        case unsupported = "服务端不支持"
        case fixed = "编码器使用固定码率"
    }

    @Published private(set) var link = DesktopLink()
    @Published private(set) var state = State.idle
    @Published private(set) var target: Int32?
    @Published private(set) var receivedMbps = 0.0
    private var pending = [UUID: Probe]()
    private var budgets = [UUID: Budget]()
    private var sequence: UInt32 = 0
    private var nextPoll = ContinuousClock.now
    private var nextProbe = ContinuousClock.now
    private var measuredPane: UUID?
    private var reliefUntil: ContinuousClock.Instant?
    @Published private(set) var relieving = false
    var effectivePercent: UInt8 { relieving ? min(link.percent, 75) : link.percent }

    func adjustForInput(pressure: Bool, now: ContinuousClock.Instant) {
        if pressure { reliefUntil = now + .seconds(3) }
        let active = reliefUntil.map { now < $0 } ?? false
        if active != relieving { relieving = active }
    }

    private func resetRelief() {
        reliefUntil = nil
        if relieving { relieving = false }
    }

    var summary: String {
        switch state {
        case .idle, .unsupported: return state.rawValue
        case .fixed: return "\(link.summary) · 固定码率"
        case .measuring: return "\(link.summary) · \(effectivePercent)%"
        }
    }

    func confirmedRate(for id: UUID) -> Int32? {
        budgets[id].flatMap { $0.rate > 0 ? $0.rate : nil }
    }

    func clear(_ id: UUID) {
        budgets[id] = nil
        pending[id] = nil
        if measuredPane == id {
            resetRelief()
            link.invalidateSample()
            measuredPane = nil
            target = nil
            receivedMbps = 0
            state = .idle
        }
        nextPoll = .now
    }

    func pause() {
        resetRelief()
        pending.removeAll()
        budgets.removeAll()
        measuredPane = nil
        link = DesktopLink()
        state = .idle
        target = nil
        receivedMbps = 0
        nextPoll = .now
        nextProbe = .now
    }

    /// Treat replies outside the deadline the same as a missing reply,
    /// including when delivery of the main-actor timer itself was delayed.
    func recordRTT(_ milliseconds: Double?) {
        link.record(milliseconds: milliseconds.flatMap { $0 >= 0 && $0 < 3000 ? $0 : nil })
    }

    func tick(_ root: MirrorSession, now: ContinuousClock.Instant = .now) {
        guard root.isCurrent, root.isStreaming, root.device.isWifi, root.desktopOwner?.macSleeping == false,
              now >= nextPoll else { return }
        nextPoll = now + .milliseconds(800)
        let window = root.presentWindow ? root.mirrorWindowController?.window : nil
        let hidden = window.map { $0.isMiniaturized || !$0.occlusionState.contains(.visible) } ?? false
        let visible = hidden ? [] : root.desktopPanes.filter {
            $0.isCurrent && $0.isStreaming && !$0.desktopVisibility.suspended && $0.connection != nil
        }
        let eligible = visible.filter { $0.desktopEncoder.supportsNetwork }
        guard let primary = eligible.first(where: { $0 === root.activePane }) ?? eligible.first else {
            let next: State = visible.isEmpty ? .idle : .unsupported
            if state != next {
                pause()
                state = next
            }
            return
        }
        for pane in eligible {
            if let probe = pending[pane.id], now >= probe.sent + .seconds(3) {
                pending[pane.id] = nil
                if measuredPane == pane.id && primary === pane { recordRTT(nil) }
            }
        }
        // Reuse the visibility-aware encoder cap only under sustained pressure.
        // A mode change can invalidate the old budget and selected probe.
        for pane in eligible { pane.setNetworkFrameLimit(link.limitFrames) }
        // A hidden, replaced or no longer selected window cannot penalize its peers.
        if measuredPane != primary.id {
            resetRelief()
            if let id = measuredPane { pending[id] = nil }
            measuredPane = primary.id
            nextProbe = now
        }
        receivedMbps = primary.liveTelemetry.bitrateMbps
        adjustForInput(pressure: primary.connection?.desktopTiming?.transportPressure() == true, now: now)
        let percent = effectivePercent
        target = confirmedRate(for: primary.id)
        state = budgets[primary.id]?.rate == -1 ? .fixed : .measuring
        for pane in eligible where pending[pane.id] == nil {
            let budget = budgets[pane.id]
            let dirty = budget?.percent != percent && budget?.rate != -1
            // A rate change can block in MediaCodec.setParameters. Use only
            // steady-state echoes for RTT; don't feed setup costs back into pacing.
            let measure = primary === pane && now >= nextProbe && !dirty
            guard measure || dirty else { continue }
            if measure { nextProbe = now + .seconds(2) }
            sequence &+= 1
            pending[pane.id] = Probe(sequence: sequence, sent: now, percent: percent, measure: measure)
            pane.connection?.sendControlMessage(.desktopNetwork(sequence: sequence, percent: percent))
        }
    }

    func receive(from pane: MirrorSession, sequence: UInt32, bitrate: Int32, at now: ContinuousClock.Instant) {
        guard pane.isCurrent, !pane.desktopVisibility.suspended, let probe = pending[pane.id],
              probe.sequence == sequence, now >= probe.sent else { return }
        pending[pane.id] = nil
        // Zero means a resize or visibility change is still reconfiguring the encoder.
        budgets[pane.id] = bitrate == 0 ? nil : Budget(percent: probe.percent, rate: bitrate)
        guard measuredPane == pane.id else { return }
        target = bitrate > 0 ? bitrate : nil
        state = bitrate == -1 ? .fixed : .measuring
        if probe.measure && bitrate != 0 {
            let delta = probe.sent.duration(to: now).components
            recordRTT(Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15)
        }
    }
}
