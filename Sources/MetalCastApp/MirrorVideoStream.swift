import CoreMedia
import MetalCastCore
import MetalCastMedia
import Foundation

/// ADB can deliver several frames within one display refresh. Show the first
/// immediately and distribute at most two more over the next 50 ms.
struct MuMuFrameDelivery<Frame> {
    private var pending: [Frame] = []
    private var next: DispatchTime?

    var deadline: DispatchTime? { pending.isEmpty ? nil : next }

    mutating func offer(_ frame: Frame, now: DispatchTime, interactive: Bool) -> Frame? {
        guard !interactive, let next, now < next else {
            pending.removeAll(keepingCapacity: true)
            self.next = now + .milliseconds(25)
            return frame
        }
        if pending.count == 2 { pending.removeFirst() }
        pending.append(frame)
        return nil
    }

    mutating func drain(now: DispatchTime, interactive: Bool) -> Frame? {
        guard let deadline, now >= deadline else { return nil }
        if interactive || now >= deadline + .milliseconds(25) {
            let newest = pending.last
            pending.removeAll(keepingCapacity: true)
            next = now + .milliseconds(25)
            return newest
        }
        next = deadline + .milliseconds(25)
        return pending.removeFirst()
    }
}

/// The decoder runs off the main thread. Switching the visible stream must also
/// exclude late frames from the old decoder, even though the session ID stays the same.
final class MirrorVideoStream: @unchecked Sendable {
    let telemetry = StreamTelemetryAccumulator()
    let recorder = MP4Recorder()
    private let decoder = VTDecoder()
    private let lock = NSLock()
    private var visible = false
    private var latest: CVPixelBuffer?
    private weak var muMuConnection: ScrcpyConnection?
    private var delivery = MuMuFrameDelivery<CVPixelBuffer>()
    private weak var workspace: DeviceWorkspaceWindowController?
    private let sessionID: UUID
    @MainActor private(set) var format: CMVideoFormatDescription?

    @MainActor
    init(session: MirrorSession, workspace: DeviceWorkspaceWindowController, connection: ScrcpyConnection,
         firstFrame: @escaping @MainActor () -> Void) {
        self.workspace = workspace
        self.sessionID = session.id
        if session.usesMuMuPacing { muMuConnection = connection }
        let parser = AnnexBParser(codec: session.options.selectedCodec == "h265" ? .h265 : .h264)
        parser.onSampleBuffer = { [weak decoder, recorder] sample in
            recorder.append(sampleBuffer: sample)
            decoder?.decode(sampleBuffer: sample)
        }
        parser.onFormatDescription = { [weak self] format in
            guard let self else { return }
            let dim = CMVideoFormatDescriptionGetDimensions(format)
            self.telemetry.recordResolution(width: Int(dim.width), height: Int(dim.height))
            DispatchQueue.main.async { [weak self] in
                self?.format = format
                self?.applySizeIfVisible()
            }
            self.decoder.updateFormatDescription(format)
            // The decoder has drained the old format. Never replay a frame
            // from the previous orientation after accepting the new one.
            self.lock.withLock { self.delivery = MuMuFrameDelivery() }
        }
        decoder.onFrameDecoded = { [telemetry] latency in
            _ = telemetry.recordDecodedFrame(latencyMs: latency)
        }
        decoder.onPixelBuffer = { [weak self] frame in
            guard let self else { return }
            let first = self.lock.withLock {
                let first = self.latest == nil
                self.latest = frame
                if self.visible { self.deliver(frame) }
                return first
            }
            if first { DispatchQueue.main.async { firstFrame() } }
        }
        connection.onVideoPacket = { [telemetry] chunk, pts in
            telemetry.recordVideoBytes(chunk.count)
            parser.parsePacket(chunk, presentationTimeUs: pts)
        }
    }

    // Called under lock. A deadline also identifies the pending burst, so
    // timers left over from a switch cannot submit the previous display.
    private func deliver(_ frame: CVPixelBuffer) {
        guard let connection = muMuConnection else {
            workspace?.renderFrame(frame, sessionID: sessionID)
            return
        }
        let waiting = delivery.deadline != nil
        if let ready = delivery.offer(frame, now: .now(), interactive: connection.hasRecentMuMuInput) {
            workspace?.renderFrame(ready, sessionID: sessionID)
        } else if !waiting {
            scheduleDelivery()
        }
    }

    private func scheduleDelivery() {
        guard let deadline = delivery.deadline else { return }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: deadline) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard self.visible, self.delivery.deadline == deadline else { return }
                let interactive = self.muMuConnection?.hasRecentMuMuInput == true
                if let ready = self.delivery.drain(now: .now(), interactive: interactive) {
                    self.workspace?.renderFrame(ready, sessionID: self.sessionID)
                }
                self.scheduleDelivery()
            }
        }
    }

    @MainActor private func applySizeIfVisible() {
        guard lock.withLock({ visible }), let format else { return }
        let dim = CMVideoFormatDescriptionGetDimensions(format)
        workspace?.updateResolution(width: Int(dim.width), height: Int(dim.height))
    }

    @MainActor func setVisible(_ show: Bool) {
        lock.withLock {
            visible = show
            delivery = MuMuFrameDelivery()
            if show, let latest { deliver(latest) }
        }
        if show { applySizeIfVisible() }
    }

    @MainActor func stop() {
        setVisible(false)
        decoder.invalidateAsync()
    }
}
