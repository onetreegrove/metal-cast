import AVFoundation
import Testing
@testable import MetalCastMedia

@Suite("Recording integrity")
struct RecordingTests {
    final class Samples: @unchecked Sendable {
        var format: CMVideoFormatDescription?
        var frames = [CMSampleBuffer]()
        let parser = AnnexBParser()
        let packet: Data
        init() throws {
            packet = try Data(contentsOf: #require(Bundle.module.url(forResource: "1", withExtension: "h264", subdirectory: "Fixtures")))
            parser.onFormatDescription = { [weak self] in self?.format = $0 }
            parser.onSampleBuffer = { [weak self] in self?.frames.append($0) }
        }
    }

    private func finish(_ recorder: MP4Recorder) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            recorder.stop { continuation.resume(with: $0) }
        }
    }

    @Test func simultaneousAndEmptyRecordingsNeverOverwrite() async throws {
        let data = try Samples()
        data.parser.parsePacket(data.packet)
        let format = try #require(data.format)
        let sample = try #require(data.frames.first)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("same.mp4")
        let original = Data("keep".utf8)
        try original.write(to: url)
        let first = MP4Recorder(), second = MP4Recorder()
        for recorder in [first, second] {
            try recorder.start(outputURL: url, formatDescription: format)
            recorder.append(sampleBuffer: sample)
        }
        async let one = finish(first)
        async let two = finish(second)
        let files = try await [one, two]
        #expect(files[0] != files[1])
        for file in files {
            let tracks = try await AVURLAsset(url: file).loadTracks(withMediaType: .video)
            #expect(tracks.count == 1)
        }
        try first.start(outputURL: url, formatDescription: format)
        await #expect(throws: Error.self) { try await finish(first) }
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 3)
    }
}

extension RecordingTests {
    @Test func sourceTimingSurvivesBurstyDelivery() async throws {
        let data = try Samples()
        for pts in [5_000_000, 5_040_000, 5_080_000] {
            data.parser.parsePacket(data.packet, presentationTimeUs: Int64(pts))
        }
        try #require(data.frames.count == 3)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = MP4Recorder()
        try recorder.start(outputURL: url, formatDescription: #require(data.format))
        for frame in data.frames { recorder.append(sampleBuffer: frame) }
        let file = try await finish(recorder)
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        try #require(reader.startReading())
        var millis = [Int]()
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            try #require(time.isNumeric)
            millis.append(Int((time.seconds * 1000).rounded()))
        }
        #expect(millis == [0, 40, 80])
    }
}
