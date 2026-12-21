import Foundation
import VideoToolbox
import CoreMedia

public final class VTDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var decompressionSession: VTDecompressionSession?
    private var lastFormatDesc: CMVideoFormatDescription?
    private var lastRecoveryTime: CFAbsoluteTime = 0
    private var isInvalidated = false
    public var onPixelBuffer: ((CVPixelBuffer) -> Void)?
    public var onFrameDecoded: ((_ decodeLatencyMs: Double) -> Void)?

    public init() {}

    deinit {
        invalidate()
    }

    public func invalidate() {
        lock.lock()
        isInvalidated = true
        let session = decompressionSession
        decompressionSession = nil
        lastFormatDesc = nil
        onPixelBuffer = nil
        onFrameDecoded = nil
        lock.unlock()

        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
    }

    /// Invalidates the decoder off the caller's thread so UI teardown never blocks waiting for async frames.
    public func invalidateAsync() {
        lock.lock()
        isInvalidated = true
        let session = decompressionSession
        decompressionSession = nil
        lastFormatDesc = nil
        onPixelBuffer = nil
        onFrameDecoded = nil
        lock.unlock()

        guard let session else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
            _ = self
        }
    }

    /// Configures or resets the decompression session when resolution/format changes
    public func updateFormatDescription(_ formatDesc: CMVideoFormatDescription) {
        lock.lock()
        guard !isInvalidated else {
            lock.unlock()
            return
        }
        lastFormatDesc = formatDesc
        let oldSession = decompressionSession
        decompressionSession = nil
        lock.unlock()

        if let oldSession {
            VTDecompressionSessionWaitForAsynchronousFrames(oldSession)
            VTDecompressionSessionInvalidate(oldSession)
        }

        let destinationImageBufferAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, // NV12
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferOpenGLCompatibilityKey: false
        ]

        var outputCallback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { (decompressionOutputRefCon, sourceFrameRefCon, status, _, imageBuffer, _, _) in
                guard let refCon = decompressionOutputRefCon, status == noErr, let buffer = imageBuffer else { return }
                let decoder = Unmanaged<VTDecoder>.fromOpaque(refCon).takeUnretainedValue()
                decoder.lock.lock()
                let handler = decoder.isInvalidated ? nil : decoder.onPixelBuffer
                let latencyHandler = decoder.isInvalidated ? nil : decoder.onFrameDecoded
                decoder.lock.unlock()
                if let latencyHandler, let sourceFrameRefCon {
                    let startNs = UInt64(UInt(bitPattern: sourceFrameRefCon))
                    let nowNs = DispatchTime.now().uptimeNanoseconds
                    let latencyMs = nowNs >= startNs ? min(500.0, Double(nowNs - startNs) / 1_000_000.0) : 0.0
                    latencyHandler(latencyMs)
                }
                handler?(buffer)
            },
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )

        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: nil,
            imageBufferAttributes: destinationImageBufferAttributes as CFDictionary,
            outputCallback: &outputCallback,
            decompressionSessionOut: &session
        )

        if status == noErr, let created = session {
            var displaced: VTDecompressionSession?
            lock.lock()
            if isInvalidated {
                displaced = created
            } else {
                displaced = self.decompressionSession
                self.decompressionSession = created
            }
            lock.unlock()
            if let displaced {
                VTDecompressionSessionInvalidate(displaced)
            }
        } else {
            print("[VTDecoder] Failed to create decompression session: \(status)")
        }
    }

    /// Pushes a CMSampleBuffer to hardware decoder
    public func decode(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let session = isInvalidated ? nil : decompressionSession
        lock.unlock()
        guard let session else { return }

        let flags: VTDecodeFrameFlags = [
            ._EnableAsynchronousDecompression,
            ._1xRealTimePlayback
        ]

        let startToken = UInt(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds) | 1
        let frameRefcon = UnsafeMutableRawPointer(bitPattern: startToken)

        var flagOut: VTDecodeInfoFlags = []
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: flags,
            frameRefcon: frameRefcon,
            infoFlagsOut: &flagOut
        )

        if status == kVTInvalidSessionErr || status == kVTVideoDecoderMalfunctionErr {
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            let shouldRecover = !isInvalidated && (now - lastRecoveryTime >= 0.5)
            let fmt = lastFormatDesc
            if shouldRecover && fmt != nil {
                lastRecoveryTime = now
            }
            lock.unlock()

            if shouldRecover, let fmt {
                updateFormatDescription(fmt)
                lock.lock()
                let newSession = isInvalidated ? nil : decompressionSession
                lock.unlock()
                if let newSession {
                    let retryToken = UInt(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds) | 1
                    let retryRefcon = UnsafeMutableRawPointer(bitPattern: retryToken)
                    var retryFlags: VTDecodeInfoFlags = []
                    VTDecompressionSessionDecodeFrame(
                        newSession,
                        sampleBuffer: sampleBuffer,
                        flags: flags,
                        frameRefcon: retryRefcon,
                        infoFlagsOut: &retryFlags
                    )
                }
            }
        }
    }
}
