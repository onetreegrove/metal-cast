// Compile with MetalRenderer.swift and -D DEBUG. This uses an actual AppKit
// run loop and a non-activating gray panel, without ADB or a device.
import MetalKit

private final class Presentations: @unchecked Sendable {
    private let lock = NSLock()
    private var times = [UInt64: Int64]()

    func record(_ id: UInt64, _ micros: Int64) { lock.withLock { times[id] = micros } }
    func time(_ id: UInt64) -> Int64? { lock.withLock { times[id] } }
}

@main
@MainActor
struct DesktopPresentation {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await measure()
                app.terminate(nil)
            } catch {
                print("Presentation test failed: " + String(describing: error))
                exit(1)
            }
        }
        app.run()
    }

    enum Failure: Error { case unavailable, hidden, insufficientFrames, mismatchedTimestamp }

    static func measure() async throws {
        guard let screen = NSScreen.main else { throw Failure.unavailable }
        let rect = CGRect(x: screen.visibleFrame.maxX - 180, y: screen.visibleFrame.minY + 20, width: 160, height: 90)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        let view = MTKView(frame: .init(origin: .zero, size: rect.size))
        panel.contentView = view
        guard let renderer = MetalRenderer(metalView: view) else { throw Failure.unavailable }
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        let result = CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         attributes as CFDictionary, &pixelBuffer)
        guard result == kCVReturnSuccess, let buffer = pixelBuffer else { throw Failure.unavailable }
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), plane == 0 ? 80 : 128, bytes)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); renderer.clear() }
        for _ in 0..<25 where !panel.occlusionState.contains(.visible) {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard panel.occlusionState.contains(.visible) else { throw Failure.hidden }

        let callbacks = Presentations()
        var nextID: UInt64 = 0
        for burst in [false, true] {
            renderer.setFrameRate(burst ? .desktop : .unlimited)
            var sent = [UInt64: Double]()
            var latency = [Double]()
            let start = CACurrentMediaTime()
            var index = 0
            var last: UInt64 = 0
            while CACurrentMediaTime() - start < 2.25 {
                let now = CACurrentMediaTime()
                if index < 120, now - start >= Double(index) / 60 {
                    if burst && index.isMultiple(of: 24) { renderer.expectInputResponse(fps: 60) }
                    nextID += 1
                    let id = nextID
                    renderer.enqueueFrame(buffer) { callbacks.record(id, $0) }
                    index += 1
                    if index > 15, let id = renderer.previewSource()?.id { sent[id] = now }
                }
                if let frame = renderer.lastTestPresentation, frame.id > last, let time = sent[frame.id] {
                    guard callbacks.time(frame.id) == Int64(frame.time * 1_000_000) else {
                        throw Failure.mismatchedTimestamp
                    }
                    last = frame.id
                    latency.append((frame.time - time) * 1000)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            latency.sort()
            guard sent.count == 105, latency.count > 30, last == sent.keys.max() else { throw Failure.insufficientFrames }
            let median = (latency[(latency.count - 1) / 2] + latency[latency.count / 2]) / 2
            let p95 = latency[(latency.count * 95 - 1) / 100]
            print("[Present] burst=\(burst) delivered=\(latency.count)/105 median_ms=\(median) p95_ms=\(p95)")
        }
    }
}
