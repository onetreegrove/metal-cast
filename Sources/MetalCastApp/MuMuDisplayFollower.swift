import Foundation
import MetalCastCore

/// MuMu creates a physical-looking external display per app. Keep the primary
/// scrcpy connection for the launcher, audio, power and clipboard sync.
@MainActor
final class MuMuDisplayFollower {
    private weak var session: MirrorSession?
    private let adb: ADBManager
    private let device: ADBDevice
    private var monitor: Process?
    private var homeTask: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private let probes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var app: AppStream?
    private var failedDisplay: Int?

    init(session: MirrorSession, adb: ADBManager) {
        self.session = session
        device = session.device
        self.adb = adb.scoped { [weak session] device in
            session?.isCurrent == true && session?.device.id == device.id
        }
        task = Task { [weak self] in await self?.follow() }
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
                probes.continuation.yield(())
            } catch {
                if active { session?.activeMTKView?.showFeedback("MuMu 无法返回桌面") }
            }
        }
    }

    func stop() -> Task<Void, Never>? {
        session?.activeMTKView?.inputController.onManualRelease = nil
        homeTask?.cancel()
        task?.cancel()
        return task
    }

    private var active: Bool { !Task.isCancelled && session?.isCurrent == true }

    private func follow() async {
        guard (try? await adb.hasMuMuCloner(device)) == true, active else { return }
        let signals = probes.continuation
        // Some builds buffer logcat. Probe immediately after a launcher gesture too.
        session?.activeMTKView?.inputController.onManualRelease = { [weak self] in
            guard let self, self.app == nil else { return }
            self.failedDisplay = nil
            signals.yield(())
        }
        monitor = try? await adb.watchMuMuFocus(device) { signals.yield(()) }
        // Recover missed events or devices without an accessible event buffer.
        let fallback = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.monitor?.isRunning == true ? 6 : 1))
                signals.yield(())
            }
        }
        signals.yield(())
        for await _ in probes.stream {
            try? await Task.sleep(for: .milliseconds(120))
            guard active else { break }
            if let target = try? await adb.focusedMuMuDisplay(device), active {
                await update(target)
            } else if app?.disconnected == true {
                await closeApp()
            }
        }
        fallback.cancel()
        signals.finish()
        if let monitor, monitor.isRunning { monitor.terminate() }
        await homeTask?.value
        await closeApp()
    }

    private func closeApp() async {
        guard let app else { return }
        self.app = nil
        if let session, session.isCurrent { session.showMuMuDisplay(nil, connection: nil, displayID: 0) }
        app.connection.stop()
        app.video?.stop()
        if let process = app.process, process.isRunning { process.terminate() }
        // The session still owns the slot during teardown. Run cleanup even if
        // the task that was waiting for push/reverse was cancelled.
        await Task { [weak session, adb, device] in
            guard let session, session.owner?.isBound(session) == true else { return }
            if let socket = app.socket {
                try? await adb.removeReverse(serial: device.serial, transportId: device.transportId, remoteSocket: socket)
            }
            if session.owner?.isBound(session) == true {
                try? await adb.removeMirrorServer(from: device, id: app.id)
            }
        }.value
    }

    private func update(_ target: Int) async {
        if let failedDisplay, target != failedDisplay { self.failedDisplay = nil }
        if app?.displayID == target {
            guard app?.disconnected == true else { return }
            // Do not relaunch a crashing server in a tight loop.
            failedDisplay = target
        }
        await closeApp()
        guard target > 0, failedDisplay != target, active,
              let session, let workspace = session.workspace, let path = MirrorSession.resolveServerPath() else { return }
        let options = session.options
        let stream = AppStream(displayID: target, control: !options.readOnlyMode)
        app = stream
        let connection = stream.connection
        stream.video = MirrorVideoStream(session: session, workspace: workspace, connection: connection) { [weak stream] in
            stream?.receivedFrame = true
        }
        let signals = probes.continuation
        let disconnected: @Sendable () -> Void = { [weak stream] in
            Task { @MainActor in
                stream?.disconnected = true
                signals.yield(())
            }
        }
        connection.onDisconnected = disconnected
        let remote = ADBManager.mirrorServerPath(id: stream.id)
        // Use a disjoint range from the desktop server on this transport.
        let scid = UInt32.random(in: 1...0x0fffffff)
        let socket = String(format: "scrcpy_%08x", scid)
        do {
            try await adb.pushServer(serial: device.serial, transportId: device.transportId,
                                     localPath: path, remotePath: remote, timeout: 10)
            guard active else { return }
            let port = try await connection.startListening(deferChannelTimeout: true)
            guard active else { return }
            stream.socket = socket
            try await adb.reverse(serial: device.serial, transportId: device.transportId, remoteSocket: socket, localPort: port)
            guard active else { return }
            stream.process = try await adb.executeServer(
                serial: device.serial, transportId: device.transportId, serverRemotePath: remote,
                maxSize: options.selectedResolution, bitRate: options.selectedBitrate, maxFps: options.selectedFps,
                control: !options.readOnlyMode, powerOn: false, audio: false, videoCodec: options.selectedCodec,
                stayAwake: false, clipboardAutosync: false, captureOrientation: options.captureOrientation.serverArg,
                displayID: target, scid: scid, onExit: { _ in disconnected() })
            let deadline = ContinuousClock.now + .seconds(8)
            while active && !stream.disconnected && !stream.ready && .now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            guard active else { return }
            // Opening an app can create or remove multiple displays while the encoder starts.
            guard try await adb.focusedMuMuDisplay(device) == target, active else {
                probes.continuation.yield(())
                await closeApp()
                return
            }
            guard !stream.disconnected, stream.ready else { throw ADBError.commandFailed("应用画面未就绪") }
            session.showMuMuDisplay(stream.video, connection: connection, displayID: target)
        } catch {
            if active {
                print("[MuMu] 应用屏 \(target) 连接失败: \(error.localizedDescription)")
                failedDisplay = target
                session.activeMTKView?.showFeedback("MuMu 应用屏连接失败，已保留桌面")
            }
            await closeApp()
        }
    }

    @MainActor
    private final class AppStream {
        let id = UUID()
        let displayID: Int
        let connection: ScrcpyConnection
        var socket: String?
        var process: Process?
        var video: MirrorVideoStream?
        var receivedFrame = false
        var disconnected = false
        var ready: Bool { receivedFrame && (!connection.controlEnabled || connection.playbackControl.ready) }

        init(displayID: Int, control: Bool) {
            self.displayID = displayID
            connection = ScrcpyConnection(port: 0, audioEnabled: false, controlEnabled: control)
        }
    }
}
