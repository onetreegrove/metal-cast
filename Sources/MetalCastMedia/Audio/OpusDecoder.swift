import AVFoundation

/// Android's default Opus encoder produces 20 ms packets at 48 kHz stereo.
/// The converter and its buffers belong to one stream and one serial queue.
public final class OpusDecoder: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let packet: AVAudioCompressedBuffer
    private let pcm: AVAudioPCMBuffer
    private let queue = DispatchQueue(label: "com.metalcast.opus", qos: .userInteractive)
    private let slots = DispatchSemaphore(value: 3)
    private static let maxBytes = 4096

    public init?() {
        var desc = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatOpus,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0,
            mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &desc),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                         channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output),
              let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 5760) else { return nil }
        converter.primeMethod = .none
        self.converter = converter
        self.packet = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: Self.maxBytes)
        self.pcm = pcm
    }

    /// Do not let codec work block the control socket or build a playback backlog.
    @discardableResult
    public func enqueue(_ data: Data, output: @escaping @Sendable (Data) -> Void) -> Bool {
        guard !data.isEmpty, data.count <= Self.maxBytes, slots.wait(timeout: .now()) == .success else { return false }
        queue.async { [self] in
            defer { slots.signal() }
            if let decoded = decode(data) { output(decoded) }
        }
        return true
    }

    private func decode(_ data: Data) -> Data? {
        data.copyBytes(to: packet.data.assumingMemoryBound(to: UInt8.self), count: data.count)
        packet.packetCount = 1
        packet.byteLength = UInt32(data.count)
        packet.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 960, mDataByteSize: packet.byteLength)
        pcm.frameLength = 0
        var supplied = false
        let result = converter.convert(to: pcm, error: nil) { [packet] _, status in
            guard !supplied else { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return packet
        }
        if result == .error { converter.reset(); return nil }
        guard pcm.frameLength > 0, let samples = pcm.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(pcm.frameLength) * 4)
    }
}
