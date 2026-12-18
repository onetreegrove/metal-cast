import Foundation
import VideoToolbox
import CoreMedia
import MetalCastCore

/// The desktop submits serially on its own video queue. Two requests may
/// overlap. If VT falls behind, the next submission must finish inline.
struct DesktopDecodeWindow {
    private(set) var pending = 0
    private var lastOutput: UInt = 0

    mutating func submit(referenceOnly: Bool) -> VTDecodeFrameFlags {
        var flags: VTDecodeFrameFlags = pending < 2 ? [._EnableAsynchronousDecompression] : []
        if referenceOnly { flags.insert(._DoNotOutputFrame) }
        pending += 1
        return flags
    }

    mutating func complete(output: UInt?) -> Bool {
        pending -= 1
        guard let output, output > lastOutput else { return false }
        lastOutput = output
        return true
    }
}

public final class VTDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var decompressionSession: VTDecompressionSession?
    private var lastFormatDesc: CMVideoFormatDescription?
    private var lastRecoveryTime: CFAbsoluteTime = 0
    private var isInvalidated = false
    public var onPixelBuffer: ((CVPixelBuffer) -> Void)?
    package var onTimedPixelBuffer: ((CVPixelBuffer, DesktopTiming.Picture?) -> Void)?
    private var pictures = [UInt: DesktopTiming.Picture]()
    public var onFrameDecoded: ((_ decodeLatencyMs: Double) -> Void)?

    public enum Mode: String, Sendable {
        case hardware = "硬件解码"
        case software = "软件解码"
        case unknown = "解码方式未知"
    }
    public var onModeChanged: (@Sendable (Mode) -> Void)?
    public var onFailure: (@Sendable (OSStatus) -> Void)?
    private let softwareOnly: Bool
    private let lowLatency: Bool
    private var window = DesktopDecodeWindow()
    private let outputLock = NSLock()
    private var errors = 0
    private var reportedFailure = false

    public init(softwareOnly: Bool = false, lowLatency: Bool = false) {
        self.softwareOnly = softwareOnly
        self.lowLatency = lowLatency
    }

    // VT may fail synchronously on submission or asynchronously on output.
    // Deliver at most one recovery request, and never drain VT from a callback.
    private func decoderFailed(_ status: OSStatus, creating: Bool = false) {
        lock.lock()
        guard !isInvalidated, !reportedFailure, let handler = onFailure else {
            lock.unlock()
            return
        }
        errors += 1
        let fatal = creating || status == kVTInvalidSessionErr || status == kVTVideoDecoderMalfunctionErr
            || status == kVTVideoDecoderNotAvailableNowErr || errors >= 3
        if fatal { reportedFailure = true }
        lock.unlock()
        if fatal { handler(status) }
    }

    private static func mode(of session: VTDecompressionSession) -> Mode {
        var value: Unmanaged<CFBoolean>?
        guard VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                    allocator: nil, valueOut: &value) == noErr,
              let hardware = value?.takeRetainedValue() else { return .unknown }
        return CFBooleanGetValue(hardware) ? .hardware : .software
    }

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
        onTimedPixelBuffer = nil
        pictures.removeAll()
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
        onTimedPixelBuffer = nil
        pictures.removeAll()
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
                guard let refCon = decompressionOutputRefCon else { return }
                let decoder = Unmanaged<VTDecoder>.fromOpaque(refCon).takeUnretainedValue()
                // Retire even failed and reference-only requests. Serialize the
                // freshness check with delivery, independently of the VT lock.
                if decoder.lowLatency { decoder.outputLock.lock() }
                defer { if decoder.lowLatency { decoder.outputLock.unlock() } }
                var picture: DesktopTiming.Picture?
                if decoder.lowLatency {
                    let token = sourceFrameRefCon.map { UInt(bitPattern: $0) }
                    let deliver = decoder.lock.withLock {
                        if let token { picture = decoder.pictures.removeValue(forKey: token) }
                        return decoder.window.complete(output: status == noErr && imageBuffer != nil ? token : nil)
                    }
                    if status == noErr && !deliver { return }
                }
                guard status == noErr else { decoder.decoderFailed(status); return }
                guard let buffer = imageBuffer else { return }
                decoder.lock.lock()
                decoder.errors = 0
                let handler = decoder.isInvalidated ? nil : decoder.onPixelBuffer
                let timedHandler = decoder.isInvalidated ? nil : decoder.onTimedPixelBuffer
                let latencyHandler = decoder.isInvalidated ? nil : decoder.onFrameDecoded
                decoder.lock.unlock()
                if let latencyHandler, let sourceFrameRefCon {
                    let startNs = UInt64(UInt(bitPattern: sourceFrameRefCon))
                    let nowNs = DispatchTime.now().uptimeNanoseconds
                    let latencyMs = nowNs >= startNs ? min(500.0, Double(nowNs - startNs) / 1_000_000.0) : 0.0
                    latencyHandler(latencyMs)
                }
                handler?(buffer)
                timedHandler?(buffer, picture)
            },
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )

        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: !softwareOnly] as CFDictionary,
            imageBufferAttributes: destinationImageBufferAttributes as CFDictionary,
            outputCallback: &outputCallback,
            decompressionSessionOut: &session
        )

        if status == noErr, let created = session {
            // Some software decoders omit the optional "using hardware"
            // property. In a software-only session hardware was disabled at creation.
            let reported = Self.mode(of: created)
            let mode: Mode = softwareOnly && reported == .unknown ? .software : reported
            lock.lock()
            if isInvalidated {
                lock.unlock()
                VTDecompressionSessionInvalidate(created)
            } else {
                self.decompressionSession = created
                let handler = onModeChanged
                lock.unlock()
                handler?(mode)
            }
        } else {
            print("[VTDecoder] Failed to create decompression session: \(status)")
            decoderFailed(status, creating: true)
        }
    }

    /// Pushes a CMSampleBuffer to the current VideoToolbox session.
    public func decode(sampleBuffer: CMSampleBuffer) {
        decode(sampleBuffer: sampleBuffer, referenceOnly: false)
    }

    package func decode(sampleBuffer: CMSampleBuffer, referenceOnly: Bool, picture: DesktopTiming.Picture? = nil) {
        lock.lock()
        guard !isInvalidated, let session = decompressionSession else { lock.unlock(); return }
        let flags: VTDecodeFrameFlags = lowLatency ? window.submit(referenceOnly: referenceOnly)
            : [._EnableAsynchronousDecompression, ._1xRealTimePlayback]
        let startToken = UInt(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds) | 1
        if lowLatency, !referenceOnly, let picture { pictures[startToken] = picture }
        lock.unlock()
        let frameRefcon = referenceOnly ? nil : UnsafeMutableRawPointer(bitPattern: startToken)

        var flagOut: VTDecodeInfoFlags = []
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: flags,
            frameRefcon: frameRefcon,
            infoFlagsOut: &flagOut
        )

        if status != noErr && lowLatency {
            // VT guarantees no callback on a synchronous submission error.
            lock.withLock {
                pictures[startToken] = nil
                _ = window.complete(output: nil)
            }
            decoderFailed(status)
        } else if status != noErr, onFailure != nil {
            decoderFailed(status)
        } else if status == kVTInvalidSessionErr || status == kVTVideoDecoderMalfunctionErr {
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
