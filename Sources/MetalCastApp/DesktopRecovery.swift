import AppKit
import MetalCastCore
import MetalCastMedia

/// Carried only across replacements of the same stream. A handshake alone
/// must not reset the budget on a flapping link.
struct DesktopRetry {
    private static let delays: [Duration] = [.seconds(1), .seconds(3), .seconds(8)]
    private(set) var attempt = 0
    private var healthySince: ContinuousClock.Instant?
    var delay: Duration { attempt == 0 ? .zero : Self.delays[attempt - 1] }
    var message: String { "正在重连（\(attempt)/\(Self.delays.count)）" }

    mutating func connected(at now: ContinuousClock.Instant = .now) { healthySince = now }

    func next(at now: ContinuousClock.Instant = .now) -> Self? {
        let stable = healthySince.map { $0.duration(to: now) >= .seconds(60) } ?? false
        let index = stable ? 0 : attempt
        guard index < Self.delays.count else { return nil }
        var retry = Self()
        retry.attempt = index + 1
        return retry
    }
}

/// Static screens may be silent indefinitely. Only incoming frames without
/// decoded output, or an unanswered explicit wake request, indicate a stall.
struct DesktopHealth {
    enum Action { case none, decoder, reconnect }
    private var waitingSince: ContinuousClock.Instant?
    private var stalledSince: ContinuousClock.Instant?

    mutating func probe(at now: ContinuousClock.Instant = .now) { waitingSince = now }
    mutating func check(_ progress: FrameProgress, hidden: Bool, now: ContinuousClock.Instant = .now) -> Action {
        if hidden {
            self = Self()
            return .none
        }
        if let start = waitingSince {
            if let frame = progress.decoded, frame >= start {
                waitingSince = nil
            } else if now >= start + .seconds(6) {
                self = Self()
                return (progress.video.map { $0 >= start } == true) ? .decoder : .reconnect
            }
        }
        guard let video = progress.video, video >= now - .seconds(2),
              progress.decoded.map({ $0 < now - .seconds(2) }) ?? true else {
            stalledSince = nil
            return .none
        }
        if let start = stalledSince, now >= start + .seconds(3) {
            self = Self()
            return .decoder
        }
        if stalledSince == nil { stalledSince = now }
        return .none
    }
}

/// A short-lived, in-memory request. No live connections, leases, clipboard
/// ownership or input state survive the loss of an ADB binding.
struct DesktopReturn {
    let budget: DesktopRetry
    let original: ADBDevice
    let bootID: UUID
    let user: Int
    let host: DesktopConfiguration?
    let projection: AppProjection?
    let server: ScrcpyServer?
    let snapshot: DesktopSessionSnapshot?
    let frame: CGRect?

    @MainActor init?(_ root: MirrorSession) {
        // Either the ADB snapshot or the socket EOF may arrive first.
        guard root.isDesktop, root.isStreaming || root.recoveringDesktop || root.replacement != nil,
              let user = root.desktopUser, let bootID = root.desktopBootID,
              let budget = root.returnRetry.next() else { return nil }
        self.budget = budget
        let snapshot = root.canvas?.sessionSnapshot()
        guard root.projection != nil || snapshot?.windows.isEmpty == false else { return nil }
        original = root.device
        self.user = user
        self.bootID = bootID
        host = root.desktopHost
        projection = root.projection
        server = root.server
        self.snapshot = snapshot
        frame = root.mirrorWindowController?.window?.frame ?? root.recoveryFrame
    }

    static func candidate(for original: ADBDevice, in list: [ADBDevice]) -> ADBDevice? {
        let matches = list.filter { $0.serial == original.serial }
        guard matches.count == 1, let target = matches.first, target.state == .device,
              target.transportId?.isEmpty == false, target.product == original.product,
              target.model == original.model else { return nil }
        return target
    }
}

extension MirrorSession {
    var decoderLabel: String {
        if desktopHost != nil { return "按窗口解码" }
        if desktopDecoderReleased { return "解码器已释放" }
        return decoderMode?.rawValue ?? "等待解码"
    }

    var recoveringDesktop: Bool { desktopRetry.attempt > 0 && phase == .starting }

    /// Same transport only. A different ADB generation requires a new root
    /// and independently verified identity before any app can be launched.
    func launchReplacement(present: Bool) async {
        do {
            try await Task.sleep(for: desktopRetry.delay)
            guard let owner = desktopOwner, let user = desktopUser else { stop(); return }
            while owner.macSleeping || (desktopParent?.desktopPanes.filter {
                $0.recoveringDesktop && $0.recoveryLaunching
            }.count ?? 0) >= DesktopWorkspace.restoreConcurrency {
                try await Task.sleep(for: .milliseconds(200))
            }
            guard isCurrent, !Task.isCancelled, owner.canChooseApp(on: device) else { stop(); return }
            recoveryLaunching = true
            while true {
                let current = try await owner.appService.activeAppUser(on: device)
                guard isCurrent, !Task.isCancelled else { return }
                guard current == user else { owner.appUserChanged(on: device); return }
                if !owner.macSleeping { break }
                while owner.macSleeping { try await Task.sleep(for: .milliseconds(200)) }
            }
            guard isCurrent, !Task.isCancelled, owner.canChooseApp(on: device) else { stop(); return }
            await launch(presentWindow: present, powerOn: false)
        } catch {
            if !Task.isCancelled && isCurrent { serverFailed("重新校验设备失败，\(error.localizedDescription)") }
        }
    }
}
