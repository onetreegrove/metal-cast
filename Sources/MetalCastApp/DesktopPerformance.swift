import Foundation

enum DesktopVisibility {
    case foreground, background, occluded, minimized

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

/// The socket must keep draining. Never feed dependent frames to VideoToolbox
/// after skipping their reference frames, including across rapid hide/show cycles.
final class DesktopVideoGate: @unchecked Sendable {
    private let lock = NSLock()
    private var suspendAt: ContinuousClock.Instant?
    private enum Reference { case intact, skipped, requested }
    private var reference = Reference.intact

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
