import Foundation
import MetalCastCore

/// Opt-in for this projection only. A reservation is discarded on Stop, Quit,
/// generation changes, settings changes or loss of a verifiable device identity.
@MainActor
final class WirelessKeepAlive {
    private final class Watch {
        var session: MirrorSession
        let options: MirrorLaunchOptions
        var identity: WirelessIdentity?
        var retryReason: VideoEncoderFailure?
        var stock: Bool
        var pending = false
        var failures = 0
        var misses = 0
        var task: Task<Void, Never>?

        init(session: MirrorSession, options: MirrorLaunchOptions) {
            self.session = session
            self.options = options
            retryReason = session.retryReason
            stock = session.wirelessFallback
        }
        deinit { task?.cancel() }
    }

    private weak var owner: SessionManager?
    private var watches: [String: Watch] = [:]
    private(set) var warning: String?
    var pendingSerials: [String] { watches.compactMap { $1.pending ? $0 : nil }.sorted() }

    init(owner: SessionManager) { self.owner = owner }

    func dismissWarning() {
        owner?.objectWillChange.send()
        warning = nil
    }

    static func retryDelay(_ failures: Int) -> Int {
        [1, 2, 4, 8, 16, 30][min(max(0, failures), 5)]
    }

    func identityConfirmed(for session: MirrorSession) -> Bool {
        isEnabled(for: session) && watches[session.device.serial]?.identity != nil
    }

    func isEnabled(for session: MirrorSession) -> Bool {
        watches[session.device.serial]?.session === session
    }

    private func safe(_ session: MirrorSession) -> Bool {
        !session.autoClickActive && !session.isRecordingVideo && !session.usesMuMuPacing &&
            (!session.options.isAudioEnabled || session.options.audioSource != .mic)
    }

    func canEnable(_ session: MirrorSession) -> Bool {
        guard let owner, session.isCurrent, session.isStreaming, session.device.isRemoteVideoTransport,
              session.device.transportId != nil, safe(session),
              owner.preferences.bindingIssue(for: session.device) == nil else { return false }
        let settings = owner.preferences.load(for: session.device)
        return settings.readOnlyMode == session.options.readOnlyMode &&
            settings.clipboardAllowed == session.options.clipboardAllowed &&
            settings.isAudioEnabled == session.options.isAudioEnabled &&
            settings.audioSource == session.options.audioSource
    }

    func enable(_ session: MirrorSession) {
        let serial = session.device.serial
        guard let owner, !owner.terminating, canEnable(session), watches[serial] == nil,
              owner.wirelessTarget(serial: serial)?.device.id == session.device.id else { return }
        let watch = Watch(session: session, options: owner.preferences.load(for: session.device))
        dismissWarning()
        watches[serial] = watch
        schedule(serial, watch, delay: 0)
    }

    func cancelWindow(_ device: ADBDevice) {
        if watches[device.serial]?.session.device.id == device.id { cancel(device.serial) }
    }

    func cancel(_ serial: String, reason: String? = nil) {
        guard let watch = watches.removeValue(forKey: serial) else { return }
        watch.task?.cancel()
        owner?.objectWillChange.send()
        if let reason { warning = "已停止持续重连。\(reason)" }
    }

    func cancelAll() {
        for serial in Array(watches.keys) { cancel(serial) }
    }

    /// Fallback during recovery must pass the identity and permission checks
    /// again, just like an ordinary retry after a connection loss.
    func fallback(_ session: MirrorSession, codec: VideoEncoderFailure? = nil, stock: Bool = false) -> Bool {
        guard let watch = watches[session.device.serial], watch.session === session else { return false }
        if let codec { watch.retryReason = codec }
        if stock { watch.stock = true }
        session.stop(failure: "正在核对原设备并重试兼容模式…", recoverWireless: true)
        return true
    }

    func stopping(_ session: MirrorSession, reconnect: Bool) {
        let serial = session.device.serial
        guard let watch = watches[serial], watch.session === session else { return }
        guard reconnect, safe(session), watch.identity != nil else {
            cancel(serial, reason: reconnect ? "设备身份未确认，或有录屏、麦克风或自动任务，请手动重连。" : nil)
            return
        }
        owner?.setGroupControlEnabled(false)
        owner?.objectWillChange.send()
        watch.pending = true
        schedule(serial, watch, delay: Self.retryDelay(watch.failures))
    }

    private func schedule(_ serial: String, _ watch: Watch, delay: Int) {
        watch.task?.cancel()
        watch.task = Task { [weak self, weak watch] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let watch, let self, !Task.isCancelled, self.watches[serial] === watch else { return }
            await self.poll(serial, watch)
        }
    }

    private func poll(_ serial: String, _ watch: Watch) async {
        guard let owner, !owner.terminating, owner.generation == watch.session.generation else {
            cancel(serial)
            return
        }
        let old = watch.session
        let matches = owner.devices.filter { $0.serial == serial }
        guard matches.count <= 1, !matches.contains(where: { $0.state != .device && $0.state != .offline }) else {
            cancel(serial, reason: "设备不唯一或需要重新授权。")
            return
        }
        if watch.pending {
            watch.failures = min(6, watch.failures + 1)
            guard owner.session(for: old.device) == nil, owner.cleanupOperation == nil else {
                schedule(serial, watch, delay: 2)
                return
            }
            if owner.wirelessTarget(serial: serial) == nil {
                try? await owner.appService.retryEndpoint(serial)
                guard !Task.isCancelled, watches[serial] === watch else { return }
                try? await owner.refreshAfterTransportChange(generation: old.generation)
                guard !Task.isCancelled, watches[serial] === watch else { return }
            }
        }
        guard let target = owner.wirelessTarget(serial: serial),
              target.device.model == old.device.model, target.device.product == old.device.product else {
            if matches.contains(where: { $0.state == .device }) { cancel(serial, reason: "设备型号已变化。") }
            else { schedule(serial, watch, delay: Self.retryDelay(watch.failures)) }
            return
        }
        let scoped = owner.appService.scoped { [weak owner] device in
            owner?.resolve(target)?.id == device.id
        }
        let identity: WirelessIdentity?
        do {
            identity = try await scoped.wirelessIdentity(target.device)
        } catch {
            guard !Task.isCancelled, watches[serial] === watch else { return }
            watch.misses += 1
            if !watch.pending && watch.identity == nil {
                cancel(serial, reason: "无法核对当前手机身份。")
            } else if !watch.pending && watch.misses >= 2 && old.isStreaming {
                old.stop(failure: "无线保活超时", recoverWireless: true)
            } else {
                schedule(serial, watch, delay: watch.pending ? Self.retryDelay(watch.failures) : 15)
            }
            return
        }
        guard !Task.isCancelled, watches[serial] === watch else { return }
        guard let identity, watch.identity == nil || watch.identity == identity,
              let device = owner.resolve(target), owner.generation == old.generation,
              owner.preferences.load(for: device) == watch.options,
              owner.preferences.bindingIssue(for: device) == nil else {
            cancel(serial, reason: "设备身份、Android 用户或投屏设置已变化，需手动确认。")
            return
        }
        watch.misses = 0
        watch.identity = identity
        if watch.pending {
            guard let next = owner.resumeWireless(device, previous: old, reason: watch.retryReason,
                                                   stock: watch.stock) else {
                cancel(serial, reason: "当前设备已被占用或连接条件已变更。")
                return
            }
            watch.pending = false
            watch.session = next
            owner.objectWillChange.send()
        } else if old.isStreaming {
            watch.failures = 0
        }
        schedule(serial, watch, delay: 15)
    }
}
