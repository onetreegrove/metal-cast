import Foundation
import CoreMedia
import MetalCastCore
import MetalCastMedia

enum DesktopVisibility {
    case foreground, background, occluded, minimized

    var encoderMode: ControlMessage.DesktopVideoMode {
        switch self {
        case .foreground: return .foreground
        case .background: return .background
        case .occluded: return .occluded
        case .minimized: return .minimized
        }
    }

    var suspended: Bool { self == .occluded || self == .minimized }

    // Subtract actual covered rectangles. A bounding box over several windows
    // would freeze video in gaps between them.
    static func covered(_ video: CGRect, by windows: [CGRect]) -> Bool {
        guard !video.isEmpty else { return false }
        var remaining = [video]
        for window in windows where window.intersects(video) {
            var next: [CGRect] = []
            for area in remaining {
                let overlap = area.intersection(window)
                if overlap.isEmpty { next.append(area); continue }
                if overlap.minY > area.minY {
                    next.append(CGRect(x: area.minX, y: area.minY, width: area.width, height: overlap.minY - area.minY))
                }
                if overlap.maxY < area.maxY {
                    next.append(CGRect(x: area.minX, y: overlap.maxY, width: area.width, height: area.maxY - overlap.maxY))
                }
                if overlap.minX > area.minX {
                    next.append(CGRect(x: area.minX, y: overlap.minY, width: overlap.minX - area.minX, height: overlap.height))
                }
                if overlap.maxX < area.maxX {
                    next.append(CGRect(x: overlap.maxX, y: overlap.minY, width: area.maxX - overlap.maxX, height: overlap.height))
                }
            }
            if next.isEmpty { return true }
            remaining = next
        }
        return false
    }

    static func pollInterval(visible: Bool, idle: Duration) -> Duration {
        guard visible else { return .seconds(12) }
        return idle < .seconds(6) ? .seconds(1) : .seconds(4)
    }
}

/// Only the patched server understands the private control bytes. A stock
/// scrcpy server would close the control socket on an unknown command.
@MainActor
final class DesktopEncoder {
    private(set) var supported = false
    private(set) var supportsNetwork = false
    private(set) var supportsTiming = false
    private(set) var supportsDirect = false
    private(set) var requested: DesktopVisibility = .foreground
    private var log = ""
    private(set) var pending: Task<Void, Never>?

    /// adb may split a server log line across several reads.
    func receive(_ fragment: String) -> Bool {
        log += fragment
        defer { log = String(log.suffix(80)) }
        if log.contains("[server] INFO: MetalCast desktop network v1 ready") { supportsNetwork = true }
        if log.contains("[server] INFO: MetalCast desktop timing v1 ready") { supportsTiming = true }
        if log.contains("[server] INFO: MetalCast direct input v1 ready") { supportsDirect = true }
        let wasSupported = supported
        if log.contains("[server] WARN: MetalCast desktop encoder v1 disabled") {
            cancel()
            supported = false
            requested = .foreground
            log = ""
        } else if log.contains("[server] INFO: MetalCast desktop encoder v1 ready") {
            supported = true
        }
        return supported != wasSupported
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }

    func update(_ visibility: DesktopVisibility, needsKeyFrame: Bool, send: @escaping @MainActor (ControlMessage) -> Void) {
        cancel()
        guard supported, visibility != requested else {
            if needsKeyFrame { send(.resetVideo) }
            return
        }
        // Every change reconfigures MediaCodec and produces a fresh key frame.
        // Upgrades are immediate. Coalesce brief focus changes and drag overlaps.
        if needsKeyFrame || visibility == .foreground || (requested.suspended && !visibility.suspended) {
            requested = visibility
            send(.desktopVideo(visibility.encoderMode))
            return
        }
        let deadline = ContinuousClock.now + .milliseconds(500)
        pending = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.requested = visibility
            send(.desktopVideo(visibility.encoderMode))
        }
    }
}

/// The socket must keep draining. Never feed dependent frames to VideoToolbox
/// after skipping their reference frames, including across rapid hide/show cycles.
final class DesktopVideoGate: @unchecked Sendable {
    private let lock = NSLock()
    private var suspendAt: ContinuousClock.Instant?
    private enum Reference { case intact, skipped, requested }
    private var reference = Reference.intact
    private weak var decoder: VTDecoder?
    private var format: CMVideoFormatDescription?

    func install(_ decoder: VTDecoder) {
        lock.withLock {
            self.decoder = decoder
            format = nil
        }
    }

    /// Detach before invalidating asynchronously. Even if a static display
    /// sent nothing while hidden, a new decoder needs a fresh reference frame.
    func detach() {
        lock.withLock {
            decoder = nil
            format = nil
            suspendAt = .now
            reference = .skipped
        }
    }

    // Called serially by the socket reader. AnnexBParser suppresses duplicate
    // format notifications, so initialize each decoder from its first sample.
    func decode(_ sample: CMSampleBuffer, referenceOnly: Bool = false, picture: DesktopTiming.Picture? = nil) {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return }
        lock.lock()
        guard let decoder, reference == .intact else { lock.unlock(); return }
        let changed = format !== description
        format = description
        lock.unlock()
        if changed { decoder.updateFormatDescription(description) }
        decoder.decode(sampleBuffer: sample, referenceOnly: referenceOnly, picture: picture)
    }

    func deliver(from source: VTDecoder, _ action: () -> Void) {
        lock.withLock {
            if decoder === source { action() }
        }
    }

    /// Returns true once per interrupted stream to request a fresh encoder frame.
    func setSuspended(_ suspended: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock {
            if suspended {
                if suspendAt == nil { suspendAt = now + .milliseconds(500) }
                return false
            }
            suspendAt = nil
            guard reference == .skipped else { return false }
            reference = .requested
            return true
        }
    }

    func accepts(config: Bool, keyFrame: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        if config { return true }
        return lock.withLock {
            if let suspendAt, now >= suspendAt {
                reference = .skipped
                return false
            }
            if keyFrame { reference = .intact }
            return reference == .intact
        }
    }
}
