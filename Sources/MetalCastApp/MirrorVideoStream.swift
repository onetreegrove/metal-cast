import CoreMedia
import MetalCastCore
import MetalCastMedia
import Foundation

/// The decoder runs off the main thread. Switching the visible stream must also
/// exclude late frames from the old decoder, even though the session ID stays the same.
final class MirrorVideoStream: @unchecked Sendable {
    let telemetry = StreamTelemetryAccumulator()
    let recorder = MP4Recorder()
    private let decoder = VTDecoder()
    private let lock = NSLock()
    private var visible = false
    private var latest: CVPixelBuffer?
    private weak var workspace: DeviceWorkspaceWindowController?
    private let sessionID: UUID
    @MainActor private(set) var format: CMVideoFormatDescription?

    @MainActor
    init(session: MirrorSession, workspace: DeviceWorkspaceWindowController, connection: ScrcpyConnection,
         firstFrame: @escaping @MainActor () -> Void) {
        self.workspace = workspace
        self.sessionID = session.id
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
        }
        decoder.onFrameDecoded = { [telemetry] latency in
            _ = telemetry.recordDecodedFrame(latencyMs: latency)
        }
        decoder.onPixelBuffer = { [weak self] frame in
            guard let self else { return }
            let first = self.lock.withLock {
                let first = self.latest == nil
                self.latest = frame
                if self.visible { self.workspace?.renderFrame(frame, sessionID: self.sessionID) }
                return first
            }
            if first { DispatchQueue.main.async { firstFrame() } }
        }
        connection.onVideoPacket = { [telemetry] chunk, pts in
            telemetry.recordVideoBytes(chunk.count)
            parser.parsePacket(chunk, presentationTimeUs: pts)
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
            if show, let latest { workspace?.renderFrame(latest, sessionID: sessionID) }
        }
        if show { applySizeIfVisible() }
    }

    @MainActor func stop() {
        setVisible(false)
        decoder.invalidateAsync()
    }
}
