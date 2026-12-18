import Combine
import Darwin
import Foundation

/// Process-wide evidence, not proof that a particular stream owns an allocation.
struct DesktopUsage: Equatable {
    let residentMiB: Int
    let descriptors: Int
    let threads: Int

    static func read() -> Self? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        guard proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let estimate = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        guard estimate > 0 else { return nil }
        let capacity = min(Int(estimate) + stride * 32, stride * 16_384)
        var buffer = Data(count: capacity)
        let bytes = buffer.withUnsafeMutableBytes { raw in
            proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(capacity))
        }
        guard bytes > 0 else { return nil }
        return Self(residentMiB: Int(info.pti_resident_size / 1_048_576),
                    descriptors: Int(bytes) / stride, threads: Int(info.pti_threadnum))
    }
}

struct DesktopTrend {
    struct Load: Equatable {
        let windows: Int
        let decoders: Int
        let pixels: Int
    }

    private var load: Load?
    private(set) var history: [DesktopUsage] = []

    // 21 samples, 30 seconds apart. A one-time allocation or a burst during
    // startup is not a leak. Require growth in four of five two-minute spans.
    mutating func sample(_ usage: DesktopUsage, load next: Load) -> [String] {
        if load != next {
            history.removeAll(keepingCapacity: true)
            load = next
        }
        history.append(usage)
        if history.count > 21 { history.removeFirst() }
        guard history.count == 21 else { return [] }
        func growing(_ field: KeyPath<DesktopUsage, Int>, by threshold: Int) -> Bool {
            guard usage[keyPath: field] - history[0][keyPath: field] >= threshold else { return false }
            return (1...5).filter { index in
                history[4 * index][keyPath: field] > history[4 * index - 4][keyPath: field]
            }.count >= 4
        }
        var warnings: [String] = []
        if growing(\.residentMiB, by: 192) { warnings.append("常驻内存") }
        if growing(\.descriptors, by: 24) { warnings.append("文件描述符") }
        if growing(\.threads, by: 16) { warnings.append("线程") }
        return warnings
    }
}

@MainActor
final class DesktopResources: ObservableObject {
    @Published private(set) var usage: DesktopUsage?
    @Published private(set) var warning: String?
    private var trend = DesktopTrend()
    #if DEBUG
    var trendSamples: Int { trend.history.count }
    #endif
    private var timer: Task<Void, Never>?

    private struct Retired {
        weak var object: AnyObject?
        let kind: String
        let deadline: SuspendingClock.Instant
    }
    private var retired: [Retired] = []

    /// Never keep a decoder, renderer, window or socket alive just to inspect it.
    func retired(_ object: AnyObject?, kind: String, now: SuspendingClock.Instant = .now) {
        guard let object else { return }
        retired.removeAll { $0.object == nil }
        if retired.count >= 256 { retired.removeFirst() }
        retired.append(Retired(object: object, kind: kind, deadline: now + .seconds(90)))
    }

    func overdue(now: SuspendingClock.Instant = .now) -> [String] {
        retired.removeAll { $0.object == nil }
        return Set(retired.compactMap { $0.deadline <= now ? $0.kind : nil }).sorted()
    }

    func start(_ owner: SessionManager) {
        guard timer == nil else { return }
        timer = Task { [weak self, weak owner] in
            while !Task.isCancelled {
                guard self?.inspect(owner) == true else { return }
                do { try await Task.sleep(for: .seconds(30), clock: .suspending) } catch { return }
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        trend = DesktopTrend()
        retired.removeAll()
    }

    private func inspect(_ owner: SessionManager?) -> Bool {
        guard let owner else { return false }
        guard !owner.macSleeping else { trend = DesktopTrend(); return true }
        let roots = owner.sessions.values.filter(\.isDesktop)
        let streams = owner.sessions.values.flatMap { $0.desktopHost == nil ? [$0] : $0.desktopPanes }
        let decoding = streams.filter { $0.isStreaming && !$0.desktopDecoderReleased }
        let pixels = decoding.reduce(0) { $0 + $1.liveTelemetry.width * $1.liveTelemetry.height }
        let load = DesktopTrend.Load(windows: streams.count, decoders: decoding.count, pixels: pixels)
        var reasons = [String]()
        usage = DesktopUsage.read()
        if let usage, !roots.isEmpty {
            let growth = trend.sample(usage, load: load)
            if !growth.isEmpty { reasons.append("近 10 分钟持续增长的资源有" + growth.joined(separator: "、")) }
        } else { trend = DesktopTrend() }
        let held = overdue()
        if !held.isEmpty { reasons.append(held.joined(separator: "、") + "在停止 90 秒后仍被引用") }
        let next = reasons.isEmpty ? nil : reasons.joined(separator: "。")
        if warning != next {
            warning = next
            if let next {
                print("[Desktop] 疑似资源泄漏，\(next)")
                for root in roots {
                    root.mirrorWindowController?.desktopWorkspace?.record("请检查资源占用", next, symbol: "exclamationmark.triangle")
                }
            }
        }
        // Finish the grace period after the last desktop closes, then stop polling.
        if roots.isEmpty && !retired.contains(where: { $0.deadline > .now }) {
            stop()
            return false
        }
        return true
    }

    deinit { timer?.cancel() }
}
