#if DEBUG
import CoreVideo
import Foundation
import MetalCastCore
import Testing

/// Read only the fixture's brightness and position on the *presented* image.
/// Uses the same host clock as CAMetalDrawable.presentedTime. No screenshots.
final class DesktopInteractionProbe: @unchecked Sendable {
    struct Frame {
        let time: Int64
        let white: Bool
        let position: Int
    }

    private let lock = NSLock()
    private var frames = [Frame]()

    func record(_ image: CVPixelBuffer, at time: Int64) {
        guard CVPixelBufferGetPlaneCount(image) == 2,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let height = CVPixelBufferGetHeightOfPlane(image, 0)
        let width = CVPixelBufferGetWidthOfPlane(image, 0)
        let white = pixels.load(fromByteOffset: height / 2 * stride + width / 2, as: UInt8.self) > 128
        var position = 0
        for i in 0..<8 {
            let x = (2 * i + 1) * width / 16
            if pixels.load(fromByteOffset: height / 4 * stride + x, as: UInt8.self) > 128 { position |= 1 << i }
        }
        lock.withLock { frames.append(Frame(time: time, white: white, position: position)) }
    }

    func take() -> [Frame] {
        lock.withLock {
            defer { frames.removeAll(keepingCapacity: true) }
            return frames.sorted { $0.time < $1.time }
        }
    }

    static func summary(_ name: String, _ samples: [Double]) {
        let a = samples.sorted(), n = a.count
        guard n > 0 else { print("[Bench] \(name) n=0"); return }
        print(String(format: "[Bench] %@ n=%d median=%.2f p95=%.2f max=%.2f", name, n,
                     (a[(n - 1) / 2] + a[n / 2]) / 2, a[(95 * n - 1) / 100], a[n - 1]))
    }

    static func stages(_ name: String, _ events: [DesktopTiming.Sample]) {
        summary(name + ".wait", events.map(\.capture))
        summary(name + ".encode", events.map(\.encode))
        summary(name + ".transport", events.map { $0.uplink + $0.downlink })
        summary(name + ".upEst", events.map(\.uplink))
        summary(name + ".present", events.compactMap(\.present))
    }
}
#endif
