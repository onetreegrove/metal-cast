import Foundation
import MetalCastCore

/// MuMu creates a physical-looking external display per app. Keep the primary
/// scrcpy connection for audio, power and clipboard, suspending desktop capture
/// while an app screen is active.
@MainActor
final class MuMuDisplayFollower {
    private weak var session: MirrorSession?
    private let adb: ADBManager
    private let device: ADBDevice
    private var homeTask: Task<Void, Never>?
    private var launcherProbe: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private let stagedID: UUID
    private var staged = true
    private var desktopPaused = false
    private enum Probe { case immediate, windowEvent }
    private let probes = AsyncStream<Probe>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var app: AppStream?
    private var policy = MuMuDisplayPolicy()

    init(session: MirrorSession, adb: ADBManager) {
        self.session = session
        stagedID = session.id
        device = session.device
        self.adb = adb.scoped { [weak session] device in
            session?.isCurrent == true && session?.device.id == device.id
        }
    }

    func desktopReady() {
        task = Task { [weak self] in await self?.follow() }
    }

    private func pauseDesktop(_ paused: Bool) {
        guard desktopPaused != paused else { return }
        desktopPaused = paused
        session?.connection?.setMuMuCapturePaused(paused)
    }

    private func restoreDesktop() {
        pauseDesktop(false)
        session?.showMuMuDisplay(nil, connection: nil, displayID: 0)
    }

    func returnHome(from id: Int) {
        guard session?.canControl == true, app?.displayID == id, homeTask == nil else { return }
        homeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.homeTask = nil }
            let scoped = self.adb.scoped { [weak self] _ in
                self?.session?.canControl == true && self?.app?.displayID == id
            }
            do {
                try await scoped.returnToMuMuLauncher(device)
                probes.continuation.yield(.immediate)
            } catch {
                if active { session?.activeMTKView?.showFeedback("MuMu 无法返回桌面") }
            }
        }
    }

    func stop() -> Task<Void, Never>? {
        session?.activeMTKView?.inputController.onManualRelease = nil
        launcherProbe?.cancel()
        homeTask?.cancel()
        opening?.cancel()
        retry?.cancel()
        task?.cancel()
        return task
    }

    private var active: Bool { !Task.isCancelled && session?.isCurrent == true }

    private func follow() async {
        guard active else { return }
        let signals = probes.continuation
        // Some builds buffer logcat. Probe immediately after a launcher gesture too.
        session?.activeMTKView?.inputController.onManualRelease = { [weak self] in
            guard let self, self.app == nil, self.session?.canControl == true else { return }
            self.policy = MuMuDisplayPolicy()
            signals.yield(.windowEvent)
            // A slow launch can still report desktop focus on the first probe.
            // Coalesce repeated taps and avoid waiting for the 6 s fallback.
            self.launcherProbe?.cancel()
            self.launcherProbe = Task { [weak self] in
                for delay in [350, 850] {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    guard let self, self.active, self.app == nil else { return }
                    signals.yield(.immediate)
                }
            }
        }
        let watching = Task { try? await adb.watchMuMuFocus(device) { signals.yield(.windowEvent) } }
        let fallback = Task {
            let monitor = await watching.value
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(monitor?.isRunning == true ? 6 : 1))
                signals.yield(.immediate)
            }
        }
        signals.yield(.immediate)
        for await reason in probes.stream {
            if reason == .windowEvent { try? await Task.sleep(for: .milliseconds(70)) }
            guard active else { break }
            // Only publish a stream if focus was sampled AFTER it became ready.
            let candidate = app?.ready == true ? app : nil
            let focus = try? await adb.focusedMuMuDisplay(device)
            guard active else { break }
            if let target = policy.observe(focus) {
                await update(target, confirmed: candidate)
            } else {
                scheduleProbe(after: .milliseconds(250))
            }
        }
        launcherProbe?.cancel()
        fallback.cancel()
        retry?.cancel()
        watching.cancel()
        signals.finish()
        if let process = await watching.value, process.isRunning { process.terminate() }
        await homeTask?.value
        await closeApp()
    }

    private func scheduleProbe(after delay: Duration) {
        retry?.cancel()
        retry = Task { [signals = probes.continuation] in
            do { try await Task.sleep(for: delay) } catch { return }
            signals.yield(.immediate)
        }
    }

    private func closeApp() async {
        guard let app else { return }
        self.app = nil
        opening?.cancel()
        await opening?.value
        opening = nil
        app.connection.stop()
        app.video?.stop()
        if let process = app.process, process.isRunning { process.terminate() }
        // A cancelled push or reverse can still leave resources on this transport.
        await Task { [weak session, adb, device] in
            guard let session, session.owner?.isBound(session) == true else { return }
            if let socket = app.socket {
                try? await adb.removeReverse(serial: device.serial, transportId: device.transportId, remoteSocket: socket)
            }
            if app.process != nil, session.owner?.isBound(session) == true {
                try? await adb.removeMirrorServer(from: device, id: app.id)
            }
        }.value
    }

    private func update(_ target: Int, confirmed: AppStream?) async {
        guard let session else { return }
        if target == 0 {
            if app != nil { session.beginMuMuSwitch() }
            await closeApp()
            restoreDesktop()
            return
        }
        launcherProbe?.cancel()
        if let app, app.displayID == target {
            if app.disconnected {
                if !app.presented { staged = false }
                session.beginMuMuSwitch()
                await closeApp()
                guard active else { return }
                if let delay = policy.failed() {
                    scheduleProbe(after: delay)
                } else {
                    restoreDesktop()
                    session.activeMTKView?.showFeedback("MuMu 应用屏连接失败，已保留桌面")
                }
            } else if confirmed === app, app.ready, !app.presented {
                app.presented = true
                opening?.cancel()
                session.showMuMuDisplay(app.video, connection: app.connection, displayID: target)
            }
            return
        }
        if let remaining = policy.remainingBackoff { scheduleProbe(after: remaining) }
        guard policy.canOpen, let workspace = session.workspace else { return }
        session.beginMuMuSwitch()
        pauseDesktop(true)
        await closeApp()
        guard active else { return }
        let stream = AppStream(displayID: target, control: !session.options.readOnlyMode)
        app = stream
        let signals = probes.continuation
        let connection = stream.connection
        stream.video = MirrorVideoStream(session: session, workspace: workspace, connection: connection) { [weak stream] in
            stream?.receivedFrame = true
            signals.yield(.immediate)
        }
        connection.onControlReady = { [weak stream] in
            Task { @MainActor in
                if stream?.receivedFrame == true { signals.yield(.immediate) }
            }
        }
        let disconnected: @Sendable () -> Void = { [weak stream] in
            Task { @MainActor in
                guard let stream, !stream.disconnected else { return }
                stream.disconnected = true
                signals.yield(.immediate)
            }
        }
        connection.onDisconnected = disconnected
        opening = Task {
            do {
                try await open(stream, options: session.options, disconnected: disconnected)
                if stream.ready { signals.yield(.immediate) }
                try await Task.sleep(for: .seconds(8))
                throw ADBError.commandFailed("应用画面未就绪")
            } catch {
                guard active else { return }
                print("[MuMu] 应用屏 \(target) 连接失败: \(error.localizedDescription)")
                disconnected()
            }
        }
    }

    private func stageServer() async throws {
        guard !staged else { return }
        guard let path = MirrorSession.resolveServerPath(muMu: true) else { throw ADBError.commandFailed("未找到投屏服务") }
        try await adb.pushServer(serial: device.serial, transportId: device.transportId,
                                 localPath: path, remotePath: ADBManager.mirrorServerPath(id: stagedID), timeout: 10)
        staged = true
    }

    private func open(_ stream: AppStream, options: MirrorLaunchOptions,
                      disconnected: @escaping @Sendable () -> Void) async throws {
        // Only late detection or a failed startup requires another upload.
        async let upload: Void = stageServer()
        let scid = UInt32.random(in: 1...0x0fffffff)
        let socket = String(format: "scrcpy_%08x", scid)
        let port = try await stream.connection.startListening(deferChannelTimeout: true)
        guard active else { throw CancellationError() }
        stream.socket = socket
        try await adb.reverse(serial: device.serial, transportId: device.transportId, remoteSocket: socket, localPort: port)
        try await upload
        guard active else { throw CancellationError() }
        stream.process = try await adb.executeServer(
            serial: device.serial, transportId: device.transportId,
            maxSize: options.selectedResolution, bitRate: options.selectedBitrate, maxFps: options.selectedFps,
            control: !options.readOnlyMode, powerOn: false, audio: false, videoCodec: options.selectedCodec,
            stayAwake: false, clipboardAutosync: false, captureOrientation: options.captureOrientation.serverArg,
            displayID: stream.displayID, serverCopy: (stagedID, stream.id), scid: scid, onExit: { _ in disconnected() })
    }

    @MainActor
    private final class AppStream {
        let id = UUID()
        let displayID: Int
        let connection: ScrcpyConnection
        var socket: String?
        var process: Process?
        var video: MirrorVideoStream?
        var presented = false
        var receivedFrame = false
        var disconnected = false
        var ready: Bool {
            process?.isRunning == true && receivedFrame && !disconnected &&
                (!connection.controlEnabled || connection.playbackControl.ready)
        }

        init(displayID: Int, control: Bool) {
            self.displayID = displayID
            connection = ScrcpyConnection(port: 0, audioEnabled: false, controlEnabled: control, muMuFeedback: true)
        }
    }
}

/// Ignore brief gaps in Android's window/display snapshots. Bound retries even
/// when logcat keeps reporting the same crashing app.
struct MuMuDisplayPolicy {
    private var target = 0
    private var misses = 0
    private var failures = 0
    private var retryAt: ContinuousClock.Instant?
    private static let delays: [Duration] = [.milliseconds(350), .seconds(1), .seconds(3)]

    mutating func observe(_ focus: Int?) -> Int? {
        if focus == nil {
            misses += 1
            if misses < 3 { return nil }
        } else {
            misses = 0
        }
        let next = focus ?? 0
        if next != target {
            target = next
            failures = 0
            retryAt = nil
        }
        return next
    }

    mutating func failed(now: ContinuousClock.Instant = .now) -> Duration? {
        failures += 1
        guard failures <= Self.delays.count else { return nil }
        let delay = Self.delays[failures - 1]
        retryAt = now + delay
        return delay
    }

    var remainingBackoff: Duration? {
        let now = ContinuousClock.now
        guard let retryAt, retryAt > now else { return nil }
        return now.duration(to: retryAt)
    }

    var canOpen: Bool { canOpen(at: .now) }
    func canOpen(at now: ContinuousClock.Instant) -> Bool {
        target > 0 && failures <= Self.delays.count && (retryAt.map { now >= $0 } ?? true)
    }
}

extension MirrorLaunchOptions {
    /// Runtime ceilings only. Never rewrite a saved profile or raise a lower limit.
    var muMuBudget: Self {
        var value = self
        value.selectedFps = selectedFps == 0 ? 30 : min(selectedFps, 30)
        value.selectedBitrate = min(selectedBitrate, 4_000_000)
        return value
    }
}
