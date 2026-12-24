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
        init(codec: VideoCodec = .h264) throws {
            parser.codec = codec
            packet = try Data(contentsOf: #require(Bundle.module.url(forResource: "1", withExtension: codec.rawValue, subdirectory: "Fixtures")))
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
    @Test("Preserve frames across an encoder clock restart", arguments: [VideoCodec.h264, .h265])
    func clockRestart(_ codec: VideoCodec) async throws {
        let data = try Samples(codec: codec)
        for pts in [5_000_000, 5_040_000, 5_080_000, 0, 40_000, 80_000, 0, 40_000] {
            data.parser.parsePacket(data.packet, presentationTimeUs: Int64(pts))
        }
        try #require(data.frames.count == 8)
        let times = try await recordedMillis(data)
        #expect(times == [0, 40, 80, 120, 160, 200, 240, 280])
    }

    @Test func latePacketDoesNotStretchNextInterval() async throws {
        let data = try Samples()
        for pts in [5_000_000, 5_040_000, 5_020_000, 5_080_000, 5_080_000, 5_120_000] {
            data.parser.parsePacket(data.packet, presentationTimeUs: Int64(pts))
        }
        let times = try await recordedMillis(data)
        #expect(times == [0, 40, 80, 120, 160, 200])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["METALCAST_TEST_RECORDING_DISK"] != nil))
    func fullScratchDisk() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["METALCAST_TEST_RECORDING_DISK"])
        let disk = URL(fileURLWithPath: path, isDirectory: true)
        let info = try disk.resourceValues(forKeys: [.volumeNameKey, .volumeTotalCapacityKey])
        try #require(info.volumeName == "MetalCastRecordingTest")
        try #require((info.volumeTotalCapacity ?? Int.max) <= 16 * 1024 * 1024)
        let sample = try Samples()
        sample.parser.parsePacket(sample.packet)
        let frame = try #require(sample.frames.first)
        let output = disk.appendingPathComponent("\(UUID()).mp4")
        let recorder = MP4Recorder()
        try recorder.start(outputURL: output, formatDescription: #require(sample.format))
        let filler = disk.appendingPathComponent(UUID().uuidString)
        let fd = open(filler.path, O_WRONLY | O_EXCL | O_CREAT, 0o600)
        try #require(fd >= 0)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: filler)
            try? FileManager.default.removeItem(at: output)
        }
        let bytes = [UInt8](repeating: 1, count: 4096)
        var full = false
        for _ in 0..<4097 {
            if write(fd, bytes, bytes.count) < 0 {
                full = errno == ENOSPC
                break
            }
        }
        try #require(full)
        for _ in 0..<128 { recorder.append(sampleBuffer: frame) }
        await #expect(throws: Error.self) { try await finish(recorder) }
        #expect(!recorder.isRecording)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: disk.path)
        #expect(!remaining.contains(where: { $0.hasPrefix(".MetalCast-") }))
    }

    @Test func failedDestinationLeavesOriginalIntactAndRecorderReusable() async throws {
        let data = try Samples()
        data.parser.parsePacket(data.packet)
        let format = try #require(data.format)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let blocker = dir.appendingPathComponent("existing")
        let original = Data("keep".utf8)
        try original.write(to: blocker)
        let recorder = MP4Recorder()
        #expect(throws: Error.self) {
            try recorder.start(outputURL: blocker.appendingPathComponent("fail.mp4"), formatDescription: format)
        }
        #expect(!recorder.isRecording)
        #expect(try Data(contentsOf: blocker) == original)
        let output = dir.appendingPathComponent("retry.mp4")
        try recorder.start(outputURL: output, formatDescription: format)
        recorder.append(sampleBuffer: try #require(data.frames.first))
        let saved = try await finish(recorder)
        #expect(saved == output)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
    }

    @Test func sourceTimingSurvivesBurstyDelivery() async throws {
        let data = try Samples()
        for pts in [5_000_000, 5_040_000, 5_080_000] {
            data.parser.parsePacket(data.packet, presentationTimeUs: Int64(pts))
        }
        try #require(data.frames.count == 3)
        let times = try await recordedMillis(data)
        #expect(times == [0, 40, 80])
    }

    private func recordedMillis(_ data: Samples) async throws -> [Int] {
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
        return millis
    }
}
