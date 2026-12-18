import CoreMedia
import Foundation
import Testing
@testable import MetalCastMedia

@Suite("Media")
struct MediaTests {
    @Test("Interactive redraw requires a new foreground frame and expires after a slow response")
    func interactivePacing() {
        var pacer = MetalFramePacer()
        func immediate(frame: UInt64, now: UInt64) -> Bool { pacer.takeImmediateDraw(frame: frame, now: now) }
        pacer.expectResponse(after: 10, now: 0)
        #expect(!immediate(frame: 10, now: 5))
        #expect(immediate(frame: 11, now: 20_000_000))
        #expect(!immediate(frame: 12, now: 21_000_000))
        pacer.expectResponse(after: 12, now: 22_000_000)
        #expect(!immediate(frame: 13, now: 400_000_000))
        pacer.expectResponse(after: 13, now: 410_000_000)
        pacer.mode = .background
        pacer.expectResponse(after: 14, now: 420_000_000)
        pacer.mode = .unlimited
        #expect(!immediate(frame: 15, now: 430_000_000))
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
