import AVFoundation
import CoreMedia
import Foundation
import Darwin

/// Zero-reencode MP4 passthrough recorder fed directly from the scrcpy H.264/H.265 `CMSampleBuffer` stream.
public final class MP4Recorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.metalcast.mp4.recorder")
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var outputURL: URL?
    private var startPTS: CMTime?
    private var lastRebasedPTS: CMTime?
    private var frameCount: Int = 0
    private var active = false

    public var isRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public init() {}

    public func start(outputURL: URL, formatDescription: CMVideoFormatDescription) throws {
        var setupError: Error?
        queue.sync {
            if self.active { return }
            let temporary = outputURL.deletingLastPathComponent()
                .appendingPathComponent(".MetalCast-\(UUID().uuidString).mp4")
            do {
                let writer = try AVAssetWriter(outputURL: temporary, fileType: .mp4)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formatDescription)
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else {
                    throw NSError(domain: "MetalCast.MP4Recorder", code: -1,
                                  userInfo: [NSLocalizedDescriptionKey: "无法添加视频录制轨道"])
                }
                writer.add(input)
                guard writer.startWriting() else {
                    throw writer.error ?? NSError(domain: "MetalCast.MP4Recorder", code: -2,
                                                  userInfo: [NSLocalizedDescriptionKey: "无法启动 MP4 写入"])
                }
                self.writer = writer
                self.videoInput = input
                self.outputURL = outputURL
                self.startPTS = nil
                self.lastRebasedPTS = nil
                self.frameCount = 0
                self.lock.lock()
                self.active = true
                self.lock.unlock()
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                setupError = error
            }
        }
        if let setupError { throw setupError }
    }

    public func append(sampleBuffer: CMSampleBuffer) {
        guard isRecording else { return }
        nonisolated(unsafe) let sample = sampleBuffer
        queue.async { [weak self] in
            guard let self, let writer = self.writer, let input = self.videoInput,
                  writer.status == .writing else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isValid else { return }

            if self.startPTS == nil {
                guard Self.isSyncSample(sample) else { return }
                self.startPTS = pts
                writer.startSession(atSourceTime: .zero)
            }
            guard let origin = self.startPTS, input.isReadyForMoreMediaData else { return }
            let rebasedPTS = CMTimeSubtract(pts, origin)
            guard rebasedPTS.seconds >= 0 else { return }
            if let last = self.lastRebasedPTS, CMTimeCompare(rebasedPTS, last) <= 0 {
                return
            }
            let duration = CMSampleBufferGetDuration(sample)
            var timing = CMSampleTimingInfo(
                duration: duration.isValid ? duration : CMTime(value: 1, timescale: 60),
                presentationTimeStamp: rebasedPTS,
                decodeTimeStamp: .invalid
            )
            var copy: CMSampleBuffer?
            let status = CMSampleBufferCreateCopyWithNewTiming(
                allocator: kCFAllocatorDefault,
                sampleBuffer: sample,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleBufferOut: &copy
            )
            guard status == noErr, let copy else { return }
            if input.append(copy) {
                self.lastRebasedPTS = rebasedPTS
                self.frameCount += 1
            }
        }
    }

    public func stop(completion: @escaping @Sendable (Result<URL, Error>) -> Void) {
        queue.async { [self] in
            guard let writer = self.writer, let input = self.videoInput, let url = self.outputURL else {
                self.lock.lock()
                self.active = false
                self.lock.unlock()
                completion(.failure(NSError(domain: "MetalCast.MP4Recorder", code: -4,
                                            userInfo: [NSLocalizedDescriptionKey: "当前未在录屏"])))
                return
            }
            let wroteFrames = self.frameCount > 0
            self.lock.lock()
            self.active = false
            self.lock.unlock()
            self.writer = nil
            self.videoInput = nil
            self.outputURL = nil
            self.startPTS = nil
            self.lastRebasedPTS = nil
            self.frameCount = 0

            guard wroteFrames else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: writer.outputURL)
                completion(.failure(NSError(domain: "MetalCast.MP4Recorder", code: -5,
                                            userInfo: [NSLocalizedDescriptionKey: "尚未捕获关键帧，录屏未保存（请稍等画面变化后重试）"])))
                return
            }
            input.markAsFinished()
            writer.finishWriting {
                let temporary = writer.outputURL
                if writer.status == .completed {
                    do {
                        completion(.success(try Self.publish(temporary, to: url)))
                    } catch {
                        try? FileManager.default.removeItem(at: temporary)
                        completion(.failure(error))
                    }
                } else {
                    try? FileManager.default.removeItem(at: temporary)
                    let err = writer.error ?? NSError(domain: "MetalCast.MP4Recorder", code: -6,
                                                      userInfo: [NSLocalizedDescriptionKey: "保存 MP4 失败"])
                    completion(.failure(err))
                }
            }
        }
    }

    /// The temporary file is in the destination directory. RENAME_EXCL prevents
    /// two writers from publishing over one another even if they finish together.
    static func publish(_ temporary: URL, to requested: URL) throws -> URL {
        let stem = requested.deletingPathExtension()
        for index in 1...999 {
            let target = index == 1 ? requested : stem.deletingLastPathComponent()
                .appendingPathComponent("\(stem.lastPathComponent) (\(index))")
                .appendingPathExtension(requested.pathExtension)
            if renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            if code != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func isSyncSample(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        return !notSync
    }
}
