import CoreVideo
import Foundation
import MetalCastMedia
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Desktop memory")
struct DesktopMemoryTests {
    @Test("Only hidden panes are reclaimed, with shorter grace periods under pressure")
    func pressure() {
        for level in [DesktopMemoryPressure.normal, .warning, .critical] {
            #expect(level.delay(for: .foreground) == nil)
            #expect(level.delay(for: .background) == nil)
        }
        #expect(DesktopMemoryPressure(.normal).delay(for: .minimized) == .seconds(2))
        #expect(DesktopMemoryPressure(.normal).delay(for: .occluded) == .seconds(45))
        #expect(DesktopMemoryPressure(.warning).delay(for: .occluded) == .seconds(5))
        #expect(DesktopMemoryPressure(.warning).delay(for: .minimized) == .zero)
        #expect(DesktopMemoryPressure([.warning, .critical]).delay(for: .occluded) == .zero)
    }

    @Test("Discarding a static decoder forces a new key frame and fences old callbacks")
    func detachedDecoder() {
        let gate = DesktopVideoGate()
        let first = VTDecoder(), second = VTDecoder()
        var outputs = 0
        gate.install(first)
        gate.deliver(from: first) { outputs += 1 }
        #expect(!gate.setSuspended(true))
        gate.detach()
        gate.deliver(from: first) { outputs += 1 }
        gate.install(second)
        #expect(gate.setSuspended(false))
        #expect(!gate.accepts(config: false, keyFrame: false))
        #expect(gate.accepts(config: true, keyFrame: false))
        #expect(gate.accepts(config: false, keyFrame: true))
        gate.deliver(from: first) { outputs += 1 }
        gate.deliver(from: second) { outputs += 1 }
        #expect(outputs == 2)
    }

    @Test("Tiny previews own their pixels, preserve row order and reuse one image per frame")
    func preview() async throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 1080, 1920, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        let frame = try #require(buffer)
        try #require(CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess)
        let y = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!
        let half = CVPixelBufferGetBytesPerRowOfPlane(frame, 0) * 960
        memset(y, 16, half)
        memset(y.advanced(by: half), 235, half)
        memset(CVPixelBufferGetBaseAddressOfPlane(frame, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(frame, 1) * 960)
        CVPixelBufferUnlockBaseAddress(frame, [])

        let cache = DesktopSnapshot()
        let image = try #require(await cache.preview(of: frame, frame: 1))
        #expect(image.width == 180 && image.height == 320)
        #expect(image.bytesPerRow * image.height == 230_400)
        let pixels = try #require(image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(pixels))
        #expect(bytes[0] < 3 && bytes[3] == 255)
        #expect(bytes[image.bytesPerRow * 319] > 252)
        let same = await cache.preview(of: frame, frame: 1)
        #expect(same === image)
        try #require(CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess)
        memset(CVPixelBufferGetBaseAddressOfPlane(frame, 0)!, 235, 2 * half)
        CVPixelBufferUnlockBaseAddress(frame, [])
        let next = try #require(await cache.preview(of: frame, frame: 2))
        #expect(next !== image && bytes[0] < 3)
        let nextPixels = try #require(next.dataProvider?.data)
        #expect(CFDataGetBytePtr(nextPixels)?[0] == 255)
        let outstanding = cache.generate(frame, frame: 3)
        let duplicate = cache.generate(frame, frame: 3)
        cache.purge()
        #expect(outstanding.isCancelled && duplicate.isCancelled)
        #expect(await outstanding.value == nil)
        #expect(cache.image == nil)
    }
}
