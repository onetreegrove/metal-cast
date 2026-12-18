import CoreMedia
import Foundation
import Testing
import VideoToolbox
@testable import MetalCastMedia

@Suite("Media")
struct MediaTests {
    @Test("A consistently slow display returns to normal pacing before retrying")
    func displayRecovery() {
        var policy = MetalPresentationPolicy()
        policy.record(submitted: 1, presented: 1.050)
        policy.record(submitted: 2, presented: 2.020)
        policy.record(submitted: 3, presented: 3.050)
        policy.record(submitted: 4, presented: 4.050)
        #expect(policy.eligible(5))
        policy.record(submitted: 5, presented: 5.050)
        #expect(!policy.eligible(6))
        #expect(policy.eligible(21))
    }

    @Test("Input promotes fresh frames, extends the burst and cancels a pending idle redraw")
    func interactivePacing() throws {
        var pacer = MetalFramePacer()
        pacer.mode = .desktop
        func draw(_ time: UInt64) -> Bool { pacer.beginDraw(now: time) }
        func request(_ time: UInt64) -> (ticket: UInt64, deadline: UInt64)? { pacer.request(now: time) }
        func immediate(frame: UInt64, now: UInt64) -> Bool { pacer.takeImmediateDraw(frame: frame, now: now) }
        #expect(draw(0))
        let idle = try #require(request(1_000_000))
        #expect(idle.deadline == 1_000_000_000 / 30)
        pacer.expectResponse(after: 10, now: 2_000_000, fps: 120)
        #expect(!immediate(frame: 10, now: 3_000_000))
        let fresh = try #require(request(4_000_000))
        #expect(fresh.ticket != idle.ticket && fresh.deadline == 4_000_000)
        pacer.expectResponse(after: 11, now: 5_000_000, fps: 120)
        #expect(immediate(frame: 11, now: 20_000_000))
        #expect(draw(20_000_000))
        #expect(!immediate(frame: 11, now: 21_000_000))
        #expect(request(21_000_000)?.deadline == 21_000_000)
        #expect(draw(22_000_000))
        #expect(request(23_000_000)?.deadline == 21_000_000 + 1_000_000_000 / 120)
        #expect(immediate(frame: 12, now: 30_000_000))
        pacer.expectResponse(after: 12, now: 600_000_000)
        #expect(immediate(frame: 13, now: 700_000_000))
        #expect(!immediate(frame: 14, now: 1_250_000_000))
        pacer.expectResponse(after: 14, now: 1_260_000_000)
        pacer.mode = .background
        pacer.expectResponse(after: 15, now: 1_270_000_000)
        pacer.mode = .desktop
        #expect(!immediate(frame: 16, now: 1_280_000_000))
    }

    @Test("Passive high-rate video returns to AppKit cadence, while constrained streams cannot boost")
    func desktopVideoPacing() {
        var pacer = MetalFramePacer()
        pacer.mode = .desktop
        for index in 0..<4 {
            let now = UInt64(index) * 16_666_666
            let request = pacer.request(now: now)
            if index == 3 { #expect(request?.deadline == now) }
            if let request, request.deadline <= now { _ = pacer.beginDraw(now: now) }
            if index == 2 { _ = pacer.beginDraw(now: now) }
        }
        for mode in [MetalRenderer.FrameRate.unlimited, .suspended, .background] {
            pacer.mode = mode
            pacer.expectResponse(after: 1, now: 100_000_000)
            let immediate = pacer.takeImmediateDraw(frame: 2, now: 110_000_000)
            #expect(!immediate)
        }
    }

    @Test("Desktop VT has at most two asynchronous submissions and late callbacks never replace newer frames")
    func desktopDecodePressure() {
        var window = DesktopDecodeWindow()
        func finish(_ token: UInt?) -> Bool { window.complete(output: token) }
        func submit(_ referenceOnly: Bool) -> VTDecodeFrameFlags { window.submit(referenceOnly: referenceOnly) }
        #expect(submit(true) == [._EnableAsynchronousDecompression, ._DoNotOutputFrame])
        #expect(submit(false) == [._EnableAsynchronousDecompression])
        #expect(submit(false).isEmpty)
        #expect(finish(3))
        #expect(!finish(nil))
        #expect(!finish(2))
        #expect(window.pending == 0)
        #expect(submit(false) == [._EnableAsynchronousDecompression])
        #expect(finish(4))
    }

    @Test("Background redraws coalesce, deliver the trailing frame, and wake without waiting on stale work")
    func pacing() throws {
        var pacer = MetalFramePacer()
        func request(_ time: UInt64) -> (ticket: UInt64, deadline: UInt64)? { pacer.request(now: time) }
        func draw(_ time: UInt64) -> Bool { pacer.beginDraw(now: time) }
        #expect(request(0)?.deadline == 0)
        #expect(draw(0))
        pacer.mode = .background
        let trailing = try #require(request(1_000_000))
        #expect(trailing.deadline == 1_000_000_000 / 24)
        #expect(request(10_000_000) == nil)
        #expect(pacer.pending == trailing.ticket)
        #expect(draw(trailing.deadline))
        let queued = try #require(request(50_000_000))
        pacer.mode = .suspended
        #expect(pacer.pending == nil)
        #expect(request(51_000_000) == nil)
        #expect(!draw(52_000_000))
        pacer.mode = .unlimited
        let resumed = try #require(request(53_000_000))
        #expect(resumed.deadline == 53_000_000 && resumed.ticket != queued.ticket)
    }

    private final class Received: @unchecked Sendable {
        var formats = 0
        var samples: [CMSampleBuffer] = []
    }

    // Each fixture is one synthetic 640x480 testsrc2 picture encoded with
    // libx264/libx265. The number in the file name is the slice count.
    private func fixture(_ codec: VideoCodec, _ count: Int) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: String(count), withExtension: codec.rawValue,
                                                subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test("Software fallback creates a new session and produces an actual H.264 frame")
    func softwareDecode() throws {
        let decoder = VTDecoder(softwareOnly: true)
        defer { decoder.invalidate() }
        let frame = DispatchSemaphore(value: 0)
        let mode = DispatchSemaphore(value: 0)
        decoder.onModeChanged = { if $0 == .software { mode.signal() } }
        decoder.onPixelBuffer = { _ in frame.signal() }
        let parser = AnnexBParser(codec: .h264)
        parser.onFormatDescription = { decoder.updateFormatDescription($0) }
        parser.onSampleBuffer = { decoder.decode(sampleBuffer: $0) }
        parser.parsePacket(try fixture(.h264, 1))
        #expect(mode.wait(timeout: .now() + 2) == .success)
        #expect(frame.wait(timeout: .now() + 2) == .success)
    }

    @Test("A burst of superseded pictures delivers only its trailing image through VideoToolbox")
    func desktopDecodeBurst() throws {
        let decoder = VTDecoder(softwareOnly: true, lowLatency: true)
        let frame = DispatchSemaphore(value: 0)
        decoder.onPixelBuffer = { _ in frame.signal() }
        let parser = AnnexBParser(codec: .h264)
        parser.onFormatDescription = { decoder.updateFormatDescription($0) }
        let packet = try fixture(.h264, 1)
        for i in 0..<12 {
            parser.parsePacket(packet) { decoder.decode(sampleBuffer: $0, referenceOnly: i < 11) }
        }
        #expect(frame.wait(timeout: .now() + 2) == .success)
        decoder.invalidate()
        #expect(frame.wait(timeout: .now()) == .timedOut)
    }

    @Test("VideoToolbox reports one failure for a bad codec, even across repeated format changes")
    func creationFailure() throws {
        let decoder = VTDecoder()
        let failure = DispatchSemaphore(value: 0)
        decoder.onFailure = { _ in failure.signal() }
        var format: CMVideoFormatDescription?
        let result = CMVideoFormatDescriptionCreate(allocator: nil, codecType: 0x7A7A7A7A, width: 64,
                                                    height: 64, extensions: nil, formatDescriptionOut: &format)
        try #require(result == noErr)
        let unsupported = try #require(format)
        decoder.updateFormatDescription(unsupported)
        decoder.updateFormatDescription(unsupported)
        decoder.invalidate()
        decoder.updateFormatDescription(unsupported)
        #expect(failure.wait(timeout: .now()) == .success)
        #expect(failure.wait(timeout: .now()) == .timedOut)
    }

    @Test("One packet produces one length-prefixed sample", arguments: [VideoCodec.h264, .h265], [1, 4])
    func packet(codec: VideoCodec, slices: Int) throws {
        let parser = AnnexBParser(codec: codec)
        let received = Received()
        parser.onFormatDescription = { _ in received.formats += 1 }
        parser.onSampleBuffer = { received.samples.append($0) }
        parser.parsePacket(try fixture(codec, slices))
        #expect(received.formats == 1)
        try #require(received.samples.count == 1)
        let sample = received.samples[0]
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        #expect(CMVideoFormatDescriptionGetDimensions(format).width == 640)
        let block = try #require(CMSampleBufferGetDataBuffer(sample))
        var offset = 0
        let size = CMBlockBufferGetDataLength(block)
        for _ in 0..<slices {
            var length: UInt32 = 0
            try #require(CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: 4, destination: &length) == noErr)
            try #require(length != 0)
            offset += 4 + Int(length.bigEndian)
        }
        #expect(offset == size)
    }

    @Test("Two fragmented multi-slice pictures include the trailing access unit", arguments: [VideoCodec.h264, .h265])
    func stream(codec: VideoCodec) throws {
        let parser = AnnexBParser(codec: codec)
        let received = Received()
        parser.onSampleBuffer = { received.samples.append($0) }
        let frame = try fixture(codec, 4)
        let bytes = frame + frame
        for index in stride(from: 0, to: bytes.count, by: 127) {
            let end = min(index + 127, bytes.count)
            parser.parse(chunk: bytes[index..<end], endOfStream: end == bytes.count)
        }
        #expect(received.samples.count == 2)
    }

    @Test("Late registration replays the cached configuration once")
    func cachedFormat() throws {
        let parser = AnnexBParser()
        let data = try fixture(.h264, 1)
        parser.parsePacket(data)
        let received = Received()
        parser.onFormatDescription = { _ in received.formats += 1 }
        parser.parsePacket(data)
        #expect(received.formats == 1)
    }

    @Test("Screenshots taken in the same second keep distinct files and report write errors")
    func screenshots() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date()
        let urls = try (1...3).map { try ScreenshotStore.write(Data([$0]), to: folder, date: date) }
        #expect(Set(urls).count == 3)
        #expect(try Data(contentsOf: urls[0]) == Data([1]))
        #expect(throws: Error.self) { try ScreenshotStore.write(Data(), to: urls[0]) }
    }
}
