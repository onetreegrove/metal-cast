import Foundation
import AudioToolbox

public final class AudioPlayer: @unchecked Sendable {
    private var audioQueue: AudioQueueRef?
    private var isRunning = false
    private var isStopped = false
    private let lock = NSLock()
    private var bufferPool: [AudioQueueBufferRef] = []
    private var allocatedBufferCount = 0
    private let maxBuffers: Int
    private let bufferSize: UInt32 = 32768 // 32KB per buffer
    private var _isMuted: Bool = false
    private var _volume: Float = 1.0
    public var isMuted: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isMuted
        }
        set {
            lock.lock()
            _isMuted = newValue
            updateVolumeLocked()
            lock.unlock()
        }
    }
    public var volume: Float {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _volume
        }
        set {
            lock.lock()
            _volume = newValue
            updateVolumeLocked()
            lock.unlock()
        }
    }

    public init(lowLatency: Bool = false) {
        maxBuffers = lowLatency ? 6 : 16
        setupAudioQueue()
    }

    deinit {
        stop()
    }

    private func setupAudioQueue() {
        var format = AudioStreamBasicDescription(
            mSampleRate: 48000.0,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )

        let callback: AudioQueueOutputCallback = { userData, inAQ, inBuffer in
            guard let userData = userData else { return }
            let player = Unmanaged<AudioPlayer>.fromOpaque(userData).takeUnretainedValue()
            player.handleBufferCompleted(buffer: inBuffer)
        }

        let status = AudioQueueNewOutput(
            &format,
            callback,
            Unmanaged.passUnretained(self).toOpaque(),
            nil,
            nil,
            0,
            &audioQueue
        )

        guard status == noErr, let queue = audioQueue else {
            print("❌ [AudioPlayer] 初始化 AudioQueue 失败: \(status)")
            return
        }

        // Pre-allocate 6 buffers in pool
        lock.lock()
        for _ in 0..<6 {
            var buffer: AudioQueueBufferRef?
            if AudioQueueAllocateBuffer(queue, bufferSize, &buffer) == noErr, let buf = buffer {
                bufferPool.append(buf)
                allocatedBufferCount += 1
            }
        }
        lock.unlock()
    }

    private func handleBufferCompleted(buffer: AudioQueueBufferRef) {
        lock.lock()
        guard !isStopped, audioQueue != nil else {
            lock.unlock()
            return
        }
        bufferPool.append(buffer)
        lock.unlock()
    }

    private func updateVolumeLocked() {
        guard !isStopped, let queue = audioQueue else { return }
        let effectiveVol: Float = _isMuted ? 0.0 : max(0.0, min(1.0, _volume))
        AudioQueueSetParameter(queue, kAudioQueueParam_Volume, effectiveVol)
    }

    public func enqueue(data: Data) {
        guard !data.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        guard !isStopped, let queue = audioQueue else { return }

        var offset = 0
        var enqueuedAny = false
        while offset < data.count {
            let buffer: AudioQueueBufferRef
            if let pooled = bufferPool.popLast() {
                buffer = pooled
            } else if allocatedBufferCount < maxBuffers {
                var dynamicBuffer: AudioQueueBufferRef?
                let remaining = UInt32(data.count - offset)
                let allocSize = max(bufferSize, remaining)
                let allocStatus = AudioQueueAllocateBuffer(queue, allocSize, &dynamicBuffer)
                guard allocStatus == noErr, let buf = dynamicBuffer else { break }
                allocatedBufferCount += 1
                buffer = buf
            } else {
                // Drop incoming audio once all maxBuffers are in flight to cap latency and memory.
                break
            }

            let capacity = Int(buffer.pointee.mAudioDataBytesCapacity)
            let copyLength = min(capacity, data.count - offset)
            guard copyLength > 0 else {
                bufferPool.append(buffer)
                break
            }
            data.withUnsafeBytes { rawPtr in
                guard let baseAddress = rawPtr.baseAddress else { return }
                memcpy(buffer.pointee.mAudioData, baseAddress.advanced(by: offset), copyLength)
            }
            buffer.pointee.mAudioDataByteSize = UInt32(copyLength)

            let status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            if status != noErr {
                print("⚠️ [AudioPlayer] AudioQueueEnqueueBuffer 失败: \(status)")
                bufferPool.append(buffer)
                break
            }
            enqueuedAny = true
            offset += copyLength
        }

        if enqueuedAny && !isRunning {
            let startStatus = AudioQueueStart(queue, nil)
            if startStatus == noErr {
                isRunning = true
                print("🔊 [AudioPlayer] 音频输出队列已启动 (48kHz Stereo)")
            }
        }
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped, let queue = audioQueue, !isRunning else { return }
        AudioQueueStart(queue, nil)
        isRunning = true
    }

    public func pause() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped, let queue = audioQueue, isRunning else { return }
        AudioQueuePause(queue)
        isRunning = false
    }

    public func stop() {
        let queue = beginStop()

        // Stop and dispose outside `lock` so AudioQueueStop(true) waiting on
        // AudioQueueOutputCallback cannot deadlock with handleBufferCompleted.
        if let queue {
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
        }
    }

    /// Marks the player stopped immediately and tears down the underlying AudioQueue off the caller's thread.
    public func stopAsync() {
        guard let queue = beginStop() else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
            _ = self
        }
    }

    private func beginStop() -> AudioQueueRef? {
        lock.lock()
        let queue = audioQueue
        audioQueue = nil
        isStopped = true
        isRunning = false
        bufferPool.removeAll()
        allocatedBufferCount = 0
        lock.unlock()
        return queue
    }
}
