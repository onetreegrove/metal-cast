import Foundation
import CoreMedia

public enum VideoCodec: String, Sendable {
    case h264 = "h264"
    case h265 = "h265"
}

public final class AnnexBParser: @unchecked Sendable {
    private let lock = NSLock()
    private var _codec: VideoCodec
    public var codec: VideoCodec {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _codec
        }
        set {
            lock.lock()
            if _codec != newValue {
                _codec = newValue
                buffer = Data()
                readOffset = 0
                streamSlices.removeAll()
                streamBytes = 0
                vps = nil
                sps = nil
                pps = nil
                paramSetsDirty = false
                currentFormatDesc = nil
            }
            lock.unlock()
        }
    }

    private var buffer = Data()
    private var readOffset = 0
    private var streamSlices: [Data] = []
    private var streamBytes = 0
    private static let maxPacketBytes = 8 * 1024 * 1024
    private var vps: Data? // For H.265 (HEVC)
    private var sps: Data?
    private var pps: Data?
    private var paramSetsDirty = false

    private var _onFormatDescription: (@Sendable (CMVideoFormatDescription) -> Void)?
    public var onFormatDescription: (@Sendable (CMVideoFormatDescription) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onFormatDescription
        }
        set {
            lock.lock()
            _onFormatDescription = newValue
            let existing = currentFormatDesc
            lock.unlock()
            if let existing { newValue?(existing) }
        }
    }

    private var _onSampleBuffer: (@Sendable (CMSampleBuffer) -> Void)?
    public var onSampleBuffer: (@Sendable (CMSampleBuffer) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onSampleBuffer
        }
        set {
            lock.lock()
            _onSampleBuffer = newValue
            lock.unlock()
        }
    }

    private var currentFormatDesc: CMVideoFormatDescription?

    public init(codec: VideoCodec = .h264) {
        self._codec = codec
    }

    /// Consumes a complete framed Annex-B packet (one video frame / config unit from ScrcpyConnection),
    /// All VCL units in a framed packet belong to one access unit.
    public func parsePacket(_ packet: Data, presentationTimeUs: Int64? = nil) {
        guard !packet.isEmpty else { return }

        var pendingFormatDescs: [CMVideoFormatDescription] = []
        var slices: [Data] = []

        lock.lock()
        var cursor = 0
        while let (startCodeLen, startIndex) = findStartCode(in: packet, offset: cursor) {
            let nalStart = startIndex + startCodeLen
            let nalEnd: Int
            if let (_, nextIndex) = findStartCode(in: packet, offset: nalStart) {
                nalEnd = nextIndex
                cursor = nextIndex
            } else {
                nalEnd = packet.count
                cursor = packet.count
            }

            if nalEnd > nalStart {
                let absStart = packet.startIndex + nalStart
                let absEnd = packet.startIndex + nalEnd
                let nalData = packet[absStart..<absEnd]
                let unit = Data(nalData)
                if processNALULocked(unit, formatDescs: &pendingFormatDescs) {
                    slices.append(unit)
                }
            }
        }
        flushPendingFormatDescriptionLocked(into: &pendingFormatDescs)

        let sample = currentFormatDesc.flatMap { createSampleBuffer(from: slices, formatDesc: $0, presentationTimeUs: presentationTimeUs) }
        let formatCallback = _onFormatDescription
        let sampleCallback = _onSampleBuffer
        lock.unlock()

        for desc in pendingFormatDescs {
            formatCallback?(desc)
        }
        if let sample {
            sampleCallback?(sample)
        }
    }

    /// Raw Annex-B has no packet delimiter. Signal the final chunk to emit the last picture.
    public func parse(chunk: Data, endOfStream: Bool = false) {
        var pendingFormatDescs: [CMVideoFormatDescription] = []
        var pendingSamples: [CMSampleBuffer] = []

        lock.lock()
        buffer.append(chunk)

        while true {
            guard let (startCodeLen, startIndex) = findStartCode(in: buffer, offset: readOffset) else {
                // If buffer is large without any start code, discard garbage to avoid memory leak
                // Keep last 3 bytes in case a 4-byte start code was split across chunks
                if buffer.count - readOffset > 4 * 1024 * 1024 {
                    let tail = buffer.suffix(3)
                    buffer.removeAll(keepingCapacity: true)
                    buffer.append(tail)
                    readOffset = 0
                }
                break
            }

            // Advance past junk data preceding the first start code
            if startIndex > readOffset {
                readOffset = startIndex
            }

            let nextIndex: Int
            if let next = findStartCode(in: buffer, offset: readOffset + startCodeLen) {
                nextIndex = next.index
            } else if endOfStream {
                nextIndex = buffer.count
            } else {
                if buffer.count - readOffset > Self.maxPacketBytes {
                    buffer = Data(buffer.suffix(3))
                    readOffset = 0
                    streamSlices.removeAll()
                    streamBytes = 0
                }
                break
            }

            let absStart = buffer.startIndex + readOffset + startCodeLen
            let absEnd = buffer.startIndex + nextIndex
            let nalData = Data(buffer[absStart..<absEnd])
            // Raw Annex-B lacks packet boundaries. A parameter set, access unit
            // delimiter or the first slice of a new picture closes the prior one.
            if startsAccessUnit(nalData) {
                finishPictureLocked(into: &pendingSamples)
            }
            if processNALULocked(nalData, formatDescs: &pendingFormatDescs) {
                if streamBytes + 4 + nalData.count <= Self.maxPacketBytes {
                    streamSlices.append(nalData)
                    streamBytes += 4 + nalData.count
                } else {
                    // Drop an oversized access unit until the next boundary.
                    streamSlices.removeAll()
                    streamBytes = Self.maxPacketBytes
                }
            }

            readOffset = nextIndex
        }

        if endOfStream {
            finishPictureLocked(into: &pendingSamples)
            readOffset = buffer.count
        }
        if readOffset == buffer.count {
            if buffer.count > 512 * 1024 {
                buffer = Data()
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
            readOffset = 0
        } else if readOffset >= 256 * 1024 && readOffset * 2 >= buffer.count {
            buffer = Data(buffer[(buffer.startIndex + readOffset)...])
            readOffset = 0
        }

        flushPendingFormatDescriptionLocked(into: &pendingFormatDescs)

        let formatCallback = _onFormatDescription
        let sampleCallback = _onSampleBuffer
        lock.unlock()

        for desc in pendingFormatDescs {
            formatCallback?(desc)
        }
        for sample in pendingSamples {
            sampleCallback?(sample)
        }
    }

    /// Zero-copy search for NAL start code (0x000001 or 0x00000001)
    private func findStartCode(in data: Data, offset: Int) -> (len: Int, index: Int)? {
        guard data.count >= offset + 3 else { return nil }

        return data.withUnsafeBytes { rawBuffer -> (len: Int, index: Int)? in
            guard let bytes = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let count = data.count

            for i in offset..<(count - 2) {
                if bytes[i] == 0 && bytes[i + 1] == 0 {
                    if bytes[i + 2] == 1 {
                        return (3, i)
                    }
                    if i + 3 < count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                        return (4, i)
                    }
                }
            }
            return nil
        }
    }

    private func flushPendingFormatDescriptionLocked(into formatDescs: inout [CMVideoFormatDescription]) {
        guard paramSetsDirty || currentFormatDesc == nil else { return }
        if let desc = tryBuildFormatDescriptionLocked() {
            formatDescs.append(desc)
        }
    }

    private func finishPictureLocked(into samples: inout [CMSampleBuffer]) {
        if let format = currentFormatDesc, let sample = createSampleBuffer(from: streamSlices, formatDesc: format) {
            samples.append(sample)
        }
        streamSlices.removeAll(keepingCapacity: true)
        streamBytes = 0
    }

    private func startsAccessUnit(_ nalu: Data) -> Bool {
        guard let head = nalu.first else { return false }
        switch _codec {
        case .h264:
            let type = head & 0x1f
            // first_mb_in_slice == 0 has Exp-Golomb code '1'.
            return [7, 8, 9].contains(type) || ([1, 5].contains(type) && nalu.count > 1 && nalu[1] & 0x80 != 0)
        case .h265:
            let type = (head >> 1) & 0x3f
            return [32, 33, 34, 35].contains(type) || (type <= 31 && nalu.count > 2 && nalu[2] & 0x80 != 0)
        }
    }

    /// Returns true for slices that belong to the current picture.
    private func processNALULocked(_ nalu: Data, formatDescs: inout [CMVideoFormatDescription]) -> Bool {
        guard !nalu.isEmpty else { return false }

        switch _codec {
        case .h264:
            let nalType = nalu[0] & 0x1F
            switch nalType {
            case 7: // SPS
                if sps != nalu {
                    sps = nalu
                    paramSetsDirty = true
                }
            case 8: // PPS
                if pps != nalu {
                    pps = nalu
                    paramSetsDirty = true
                }
            case 1, 5: // Non-IDR (1) or IDR (5) Slice
                flushPendingFormatDescriptionLocked(into: &formatDescs)
                return currentFormatDesc != nil
            default:
                break
            }

        case .h265:
            let nalType = (nalu[0] >> 1) & 0x3F
            switch nalType {
            case 32: // VPS (Video Parameter Set)
                if vps != nalu {
                    vps = nalu
                    paramSetsDirty = true
                }
            case 33: // SPS
                if sps != nalu {
                    sps = nalu
                    paramSetsDirty = true
                }
            case 34: // PPS
                if pps != nalu {
                    pps = nalu
                    paramSetsDirty = true
                }
            case 0...31: // VCL Slices (IDR, CRA, Non-IDR)
                flushPendingFormatDescriptionLocked(into: &formatDescs)
                return currentFormatDesc != nil
            default:
                break
            }
        }
        return false
    }

    private func tryBuildFormatDescriptionLocked() -> CMVideoFormatDescription? {
        switch _codec {
        case .h264:
            guard let sps = sps, let pps = pps else { return nil }
            var created: CMVideoFormatDescription?
            sps.withUnsafeBytes { spsPtr in
                pps.withUnsafeBytes { ppsPtr in
                    guard let spsBase = spsPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let ppsBase = ppsPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }

                    let parameterSets = [spsBase, ppsBase]
                    let parameterSetSizes = [sps.count, pps.count]

                    var newFormatDesc: CMVideoFormatDescription?
                    let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: parameterSets,
                        parameterSetSizes: parameterSetSizes,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &newFormatDesc
                    )

                    if status == noErr, let desc = newFormatDesc {
                        if let existing = self.currentFormatDesc,
                           CMFormatDescriptionEqual(existing, otherFormatDescription: desc) {
                            self.paramSetsDirty = false
                            return
                        }
                        self.currentFormatDesc = desc
                        self.paramSetsDirty = false
                        created = desc
                    }
                }
            }
            return created

        case .h265:
            guard let vps = vps, let sps = sps, let pps = pps else { return nil }
            var created: CMVideoFormatDescription?
            vps.withUnsafeBytes { vpsPtr in
                sps.withUnsafeBytes { spsPtr in
                    pps.withUnsafeBytes { ppsPtr in
                        guard let vpsBase = vpsPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let spsBase = spsPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let ppsBase = ppsPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }

                        let parameterSets = [vpsBase, spsBase, ppsBase]
                        let parameterSetSizes = [vps.count, sps.count, pps.count]

                        var newFormatDesc: CMVideoFormatDescription?
                        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: parameterSets,
                            parameterSetSizes: parameterSetSizes,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &newFormatDesc
                        )

                        if status == noErr, let desc = newFormatDesc {
                            if let existing = self.currentFormatDesc,
                               CMFormatDescriptionEqual(existing, otherFormatDescription: desc) {
                                self.paramSetsDirty = false
                                return
                            }
                            self.currentFormatDesc = desc
                            self.paramSetsDirty = false
                            created = desc
                        } else {
                            print("❌ [AnnexBParser] 构建 HEVC 格式描述失败: \(status)")
                        }
                    }
                }
            }
            return created
        }
    }

    private func createSampleBuffer(from slices: [Data], formatDesc: CMVideoFormatDescription, presentationTimeUs: Int64? = nil) -> CMSampleBuffer? {
        guard !slices.isEmpty else { return nil }
        let totalLength = slices.reduce(0) { $0 + 4 + $1.count }
        var blockBuffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalLength,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalLength,
            flags: 0,
            blockBufferOut: &blockBuffer
        )

        guard status == kCMBlockBufferNoErr, let block = blockBuffer else { return nil }

        var offset = 0
        for nalu in slices {
            guard var lengthPrefix = UInt32(exactly: nalu.count)?.bigEndian,
                  CMBlockBufferReplaceDataBytes(with: &lengthPrefix, blockBuffer: block,
                                                offsetIntoDestination: offset, dataLength: 4) == noErr else { return nil }
            offset += 4
            let copied = nalu.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress else { return false }
                return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block,
                    offsetIntoDestination: offset, dataLength: nalu.count) == noErr
            }
            guard copied else { return nil }
            offset += nalu.count
        }

        var sampleBuffer: CMSampleBuffer?
        // Raw Annex-B streams have no packet clock. Framed streams carry device microseconds.
        let currentTime = presentationTimeUs.map { CMTime(value: $0, timescale: 1_000_000) }
            ?? CMClockGetTime(CMClockGetHostTimeClock())
        var sampleTiming = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: currentTime,
            decodeTimeStamp: .invalid
        )

        var sampleSize = totalLength
        CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &sampleTiming,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        if let sampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0,
           let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary?.self) {
            let isSync = slices.contains(where: { isKeyFrameNALU($0) })
            let notSyncValue: CFBoolean = isSync ? kCFBooleanFalse : kCFBooleanTrue
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(notSyncValue).toOpaque()
            )
        }

        return sampleBuffer
    }

    private func isKeyFrameNALU(_ nalu: Data) -> Bool {
        guard let head = nalu.first else { return false }
        switch _codec {
        case .h264:
            return (head & 0x1F) == 5 // IDR slice
        case .h265:
            let nalType = (head >> 1) & 0x3F
            return nalType == 19 || nalType == 20 || nalType == 21 // IDR_W_RADL, IDR_N_LP, CRA_NUT
        }
    }
}
