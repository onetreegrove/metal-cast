import Foundation
import Network

public final class ScrcpyConnection: @unchecked Sendable {
    public let port: UInt16
    public let audioEnabled: Bool
    public let controlEnabled: Bool
    public enum Feedback: Sendable { case none, muMu, wireless }
    public enum DisconnectReason: String, Sendable {
        case video = "视频通道已关闭"
        case control = "控制通道已关闭"
        case feedback = "画面回执发送失败"
        case handshake = "等待投屏通道超时"
        case malformedVideo = "视频包长度异常"
    }
    private var firstDisconnect: DisconnectReason?
    public var disconnectReason: DisconnectReason? { callbackLock.withLock { firstDisconnect } }

    public struct WirelessReport: Equatable, Sendable {
        public let peakAckMs: Int
        public let outstanding: Int
        public let fpsLimit: Int
        public let bitrate: Int
    }
    private enum VideoFeedback: UInt8 { case received = 1, pause = 2, resume = 3, audioReceived = 4 }
    private let feedback: Feedback
    private var lastReport: WirelessReport?
    public var wirelessReport: WirelessReport? { callbackLock.withLock { lastReport } }
    public let playbackControl = PlaybackControl()
    public var inputAllowed: Bool { controlEnabled }

    private var listener: NWListener?
    private var videoConnection: NWConnection?
    private var audioConnection: NWConnection?
    private var controlConnection: NWConnection?

    private let queue = DispatchQueue(label: "com.macscrcpy.connection", qos: .userInteractive)

    // Parsing and decoder backpressure must not stall control writes or audio.
    private let videoQueue = DispatchQueue(label: "com.macscrcpy.video", qos: .userInteractive)
    private var videoStopped = false

    private let callbackLock = NSLock()
    private var lastControlWrite: ContinuousClock.Instant?

    /// Bypass burst smoothing while the user is waiting for a response.
    public var hasRecentMuMuInput: Bool {
        guard feedback == .muMu, let last = callbackLock.withLock({ lastControlWrite }) else { return false }
        return last.duration(to: .now) < .milliseconds(350)
    }

    private func noteControlWrite() {
        guard feedback == .muMu else { return }
        callbackLock.withLock { lastControlWrite = .now }
    }
    private var _onDeviceName: (@Sendable (_ name: String, _ codec: String, _ width: Int, _ height: Int) -> Void)?
    private var _onVideoPacket: (@Sendable (Data, Int64?) -> Void)?
    public var onVideoPacket: (@Sendable (Data, Int64?) -> Void)? {
        get { callbackLock.withLock { _onVideoPacket } }
        set { callbackLock.withLock { _onVideoPacket = newValue } }
    }
    // scrcpy 4.x reserves bits 63, 62 and 61 for session, config and key frames.
    static func presentationTimeUs(_ flags: UInt64) -> Int64? {
        guard flags >> 62 == 0 else { return nil }
        return Int64(flags & ((1 << 61) - 1))
    }

    private var _onVideoData: (@Sendable (Data) -> Void)?
    public enum AudioCodec: String, Sendable { case opus = "Opus", pcm = "PCM" }
    private var _audioCodec: AudioCodec?
    public var audioCodec: AudioCodec? { callbackLock.withLock { _audioCodec } }
    private var _onOpusData: (@Sendable (Data) -> Void)?
    public var onOpusData: (@Sendable (Data) -> Void)? {
        get { callbackLock.withLock { _onOpusData } }
        set { callbackLock.withLock { _onOpusData = newValue } }
    }
    private var _onAudioData: (@Sendable (Data) -> Void)?
    private var _onDeviceMessage: (@Sendable (DeviceMessage) -> Void)?
    private var _onControlReady: (@Sendable () -> Void)?
    private var _onAudioUnavailable: (@Sendable () -> Void)?
    private var _onDisconnected: (@Sendable () -> Void)?

    public var onDeviceName: (@Sendable (_ name: String, _ codec: String, _ width: Int, _ height: Int) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onDeviceName }
        set { callbackLock.lock(); _onDeviceName = newValue; callbackLock.unlock() }
    }
    public var onVideoData: (@Sendable (Data) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onVideoData }
        set { callbackLock.lock(); _onVideoData = newValue; callbackLock.unlock() }
    }
    public var onAudioData: (@Sendable (Data) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onAudioData }
        set { callbackLock.lock(); _onAudioData = newValue; callbackLock.unlock() }
    }
    public var onDeviceMessage: (@Sendable (DeviceMessage) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onDeviceMessage }
        set { callbackLock.lock(); _onDeviceMessage = newValue; callbackLock.unlock() }
    }
    public var onControlReady: (@Sendable () -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onControlReady }
        set { callbackLock.lock(); _onControlReady = newValue; callbackLock.unlock() }
    }
    public var onAudioUnavailable: (@Sendable () -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onAudioUnavailable }
        set { callbackLock.lock(); _onAudioUnavailable = newValue; callbackLock.unlock() }
    }
    public var onDisconnected: (@Sendable () -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onDisconnected }
        set { callbackLock.lock(); _onDisconnected = newValue; callbackLock.unlock() }
    }

    private var incomingConnections: [NWConnection] = []
    private var expectedConnections: Int { 1 + (audioEnabled ? 1 : 0) + (controlEnabled ? 1 : 0) }
    private var channelTimeout: DispatchWorkItem?
    private var videoBuffer = Data()
    private var videoReadOffset = 0
    private var audioBuffer = Data()
    private var audioReadOffset = 0
    private var controlBuffer = Data()
    private var isHeaderReceived = false
    private var isAudioHeaderReceived = false
    private var isAudioDisabledByDevice = false
    private var hasDisconnected = false

    public convenience init(port: UInt16 = 27183, audioEnabled: Bool = true, controlEnabled: Bool = true,
                            muMuFeedback: Bool) {
        self.init(port: port, audioEnabled: audioEnabled, controlEnabled: controlEnabled,
                  feedback: muMuFeedback ? .muMu : .none)
    }

    public init(port: UInt16 = 27183, audioEnabled: Bool = true, controlEnabled: Bool = true,
                feedback: Feedback = .none) {
        self.feedback = feedback
        self.port = port
        self.audioEnabled = audioEnabled
        self.controlEnabled = controlEnabled
    }

    /// Starts listening for incoming connections from scrcpy-server and awaits listener readiness.
    @discardableResult
    public func startListening(deferChannelTimeout: Bool = false) async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        // Keep the OS-assigned port bound until all channels have connected.
        let nwPort = port == 0 ? .any : NWEndpoint.Port(rawValue: port)!

        // adb reverse connects locally. Never expose the ordered channels on LAN interfaces.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let newListener = try NWListener(using: parameters)

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleIncomingConnection(connection)
        }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            final class ListenerResumeBox: @unchecked Sendable {
                private let lock = NSLock()
                private var didResume = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !didResume else { return false }
                    didResume = true
                    return true
                }
            }
            let resumeBox = ListenerResumeBox()

            @Sendable func finish(_ result: Result<UInt16, Error>) {
                guard resumeBox.claim() else { return }
                continuation.resume(with: result)
            }

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self = self else {
                    finish(.failure(CancellationError()))
                    return
                }
                switch state {
                case .ready:
                    guard let bound = newListener?.port?.rawValue, bound != 0 else {
                        finish(.failure(CancellationError()))
                        return
                    }
                    if !deferChannelTimeout { self.armChannelTimeout() }
                    finish(.success(bound))
                case .failed(let error):
                    print("[ScrcpyConnection] 监听器失败: \(error)")
                    finish(.failure(error))
                case .cancelled:
                    finish(.failure(CancellationError()))
                default:
                    break
                }
            }

            queue.async { [self] in
                guard !hasDisconnected else {
                    finish(.failure(CancellationError()))
                    return
                }
                listener = newListener
                newListener.start(queue: queue)
            }
        }
    }

    /// For dynamic ports, adb reverse runs after listen and before the server is launched.
    public func armChannelTimeout() {
        queue.async { [weak self] in
            guard let self, !self.hasDisconnected, self.incomingConnections.count < self.expectedConnections else { return }
            self.channelTimeout?.cancel()
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.incomingConnections.count < self.expectedConnections else { return }
                self.handleDisconnect(.handshake)
                self.stop()
            }
            self.channelTimeout = timeout
            self.queue.asyncAfter(deadline: .now() + 15, execute: timeout)
        }
    }

    private func handleIncomingConnection(_ connection: NWConnection) {
        queue.async { [weak self] in
            guard let self, !self.hasDisconnected, self.incomingConnections.count < self.expectedConnections else {
                connection.cancel()
                return
            }
            self.incomingConnections.append(connection)
            let index = self.incomingConnections.count
            if index == self.expectedConnections {
                self.channelTimeout?.cancel()
                self.listener?.cancel()
                self.listener = nil
            }
            print("[ScrcpyConnection] 建立新 Socket 连接 #\(index)")
            let isControl = self.controlEnabled && index == (self.audioEnabled ? 3 : 2)
            if isControl {
                connection.stateUpdateHandler = { [weak self, weak connection] state in
                    guard let self, let connection, !self.hasDisconnected else { return }
                    if case .ready = state {
                        self.playbackControl.connected(write: { [weak self] data, done in
                            self?.noteControlWrite()
                            connection.send(content: data, completion: .contentProcessed { error in
                                if error != nil { self?.handleDisconnect(.control) }
                                done()
                            })
                        })
                        self.onControlReady?()
                    }
                }
            }
            connection.start(queue: index == 1 ? self.videoQueue : self.queue)

            if index == 1 {
                self.videoConnection = connection
                self.readVideoStream(connection)
            } else if self.audioEnabled && index == 2 {
                self.audioConnection = connection
                self.readAudioStream(connection)
            } else if self.controlEnabled && ((!self.audioEnabled && index == 2) || (self.audioEnabled && index == 3)) {
                self.controlConnection = connection
                self.readControlStream(connection)
            }
        }
    }

    // The dedicated MuMu server reads feedback on the reverse direction of
    // the video socket. This never opens or uses an Android input channel.
    public func setMuMuCapturePaused(_ paused: Bool) {
        guard feedback == .muMu else { return }
        queue.async { [weak self] in
            guard let self, !self.hasDisconnected, let video = self.videoConnection else { return }
            self.sendFeedback(paused ? .pause : .resume, on: video)
        }
    }

    private func sendFeedback(_ message: VideoFeedback, pts: Int64? = nil, on video: NWConnection) {
        // Keep command and timestamp in a single write, even with concurrent audio ACKs.
        var data = Data([message.rawValue])
        if let pts {
            withUnsafeBytes(of: pts.bigEndian) { data.append(contentsOf: $0) }
        }
        video.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.queue.async { [weak self] in self?.handleDisconnect(.feedback) } }
        })
    }

    private func readVideoStream(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self, !self.videoStopped else { return }

            if let data = content, !data.isEmpty {
                self.videoBuffer.append(data)
                self.parseVideoBuffer(connection)
            }

            if isComplete || error != nil {
                print("[Video Socket #1] 连接关闭或出错: \(String(describing: error))")
                self.videoDisconnected(.video)
            } else if !self.videoStopped {
                self.readVideoStream(connection)
            }
        }
    }

    private func videoDisconnected(_ reason: DisconnectReason) {
        videoStopped = true
        queue.async { [weak self] in self?.handleDisconnect(reason) }
    }

    private static func compactBufferIfNeeded(_ buffer: inout Data, offset: inout Int) {
        if offset == buffer.count {
            if buffer.count > 512 * 1024 {
                buffer = Data()
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
            offset = 0
        } else if offset >= 256 * 1024 && offset * 2 >= buffer.count {
            buffer = Data(buffer[(buffer.startIndex + offset)...])
            offset = 0
        }
    }

    private func parseVideoBuffer(_ connection: NWConnection) {
        // 1. Initial 80-byte header: 64B DeviceName + 4B CodecID + 4B Flags + 4B Width + 4B Height
        if !isHeaderReceived {
            guard videoBuffer.count - videoReadOffset >= 80 else { return }

            let base = videoBuffer.startIndex + videoReadOffset
            let nameData = videoBuffer[base..<(base + 64)]
            let deviceName = String(data: nameData, encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(["\0", " "])) ?? "Android Device"

            let codecData = videoBuffer[(base + 64)..<(base + 68)]
            let codecStr = String(data: codecData, encoding: .ascii)?.trimmingCharacters(in: CharacterSet(["\0", " "])) ?? "h264"

            let width = Int(Data(videoBuffer[(base + 72)..<(base + 76)]).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            let height = Int(Data(videoBuffer[(base + 76)..<(base + 80)]).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })

            videoReadOffset += 80
            isHeaderReceived = true
            print("📱 [ScrcpyConnection] 设备: \(deviceName), 编码: \(codecStr), 尺寸: \(width)x\(height)")
            onDeviceName?(deviceName, codecStr, width, height)
        }

        // 2. Framed video packets: 12B Header (8B PTS/flags + 4B Length) + Payload
        while videoBuffer.count - videoReadOffset >= 12 {
            let currentOffset = videoReadOffset
            let (ptsFlags, packetLen): (UInt64, Int) = videoBuffer.withUnsafeBytes { rawPtr in
                let pts = rawPtr.loadUnaligned(fromByteOffset: currentOffset, as: UInt64.self).bigEndian
                let len = Int(rawPtr.loadUnaligned(fromByteOffset: currentOffset + 8, as: UInt32.self).bigEndian)
                return (pts, len)
            }

            // The wireless server reserves a fixed-size session record. Its final
            // word is bitrate, not a payload length. Never deliver or acknowledge it.
            if feedback == .wireless && ptsFlags >> 32 == 0x804d4301 {
                videoReadOffset += 12
                let report = WirelessReport(peakAckMs: Int(ptsFlags >> 16 & 0xffff),
                                            outstanding: Int(ptsFlags >> 8 & 0xff),
                                            fpsLimit: Int(ptsFlags & 0xff), bitrate: packetLen)
                callbackLock.withLock { lastReport = report }
                continue
            }

            // Sanity check: Video packet payload length must be reasonable (e.g. <= 8MB)
            guard packetLen >= 0 && packetLen <= 8 * 1024 * 1024 else {
                print("❌ [ScrcpyConnection] 异常视频包长度: \(packetLen) 字节，断开连接以避免流失步")
                videoBuffer.removeAll()
                videoReadOffset = 0
                videoDisconnected(.malformedVideo)
                return
            }

            // Session metadata packet (flag 1<<63): 12 bytes total, no extra payload
            if (ptsFlags & (UInt64(1) << 63)) != 0 {
                videoReadOffset += 12
                print("[ScrcpyConnection] 收到会话尺寸更新包 (Session Metadata)")
                continue
            }

            guard videoBuffer.count - videoReadOffset >= 12 + packetLen else {
                // Incomplete packet payload, wait for next socket read
                break
            }

            let payloadStart = videoBuffer.startIndex + videoReadOffset + 12
            let payloadEnd = payloadStart + packetLen
            let payload = Data(videoBuffer[payloadStart..<payloadEnd])
            videoReadOffset += 12 + packetLen
            let pts = Self.presentationTimeUs(ptsFlags)
            onVideoPacket?(payload, pts)
            onVideoData?(payload)
            if feedback != .none, let pts {
                sendFeedback(.received, pts: feedback == .wireless ? pts : nil, on: connection)
            }
        }

        Self.compactBufferIfNeeded(&videoBuffer, offset: &videoReadOffset)
    }

    private func readAudioStream(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self = self else { return }

            if let data = content, !data.isEmpty {
                self.audioBuffer.append(data)
                self.parseAudioBuffer()
            }

            if self.isAudioDisabledByDevice || isComplete || error != nil {
                print("⚠️ [Audio Socket] 音频流关闭，视频与控制流继续保持: \(String(describing: error))")
                if self.audioConnection === connection {
                    self.onAudioUnavailable?()
                    self.audioConnection?.cancel()
                    self.audioConnection = nil
                }
            } else {
                self.readAudioStream(connection)
            }
        }
    }

    private func parseAudioBuffer() {
        // 1. Initial 4-byte header: Codec ID (raw / aac / opus / 0x00000000)
        if !isAudioHeaderReceived {
            guard audioBuffer.count - audioReadOffset >= 4 else { return }
            let base = audioBuffer.startIndex + audioReadOffset
            let codecRaw = audioBuffer[base..<(base + 4)]
            audioReadOffset += 4
            isAudioHeaderReceived = true

            // Server reports capture disabled (0) or configuration error (1).
            if codecRaw.elementsEqual([0, 0, 0, 0]) || codecRaw.elementsEqual([0, 0, 0, 1]) {
                print("⚠️ [ScrcpyConnection] 设备端显式禁用了音频流 (系统低于 Android 11 或捕获失败)")
                isAudioDisabledByDevice = true
                audioBuffer.removeAll()
                audioReadOffset = 0
                return
            }
            let codec: AudioCodec
            if codecRaw.elementsEqual([0, 114, 97, 119]) {
                codec = .pcm
            } else if codecRaw.elementsEqual("opus".utf8), onOpusData != nil {
                codec = .opus
            } else {
                // Never play compressed bytes as PCM.
                isAudioDisabledByDevice = true
                return
            }
            callbackLock.withLock { _audioCodec = codec }
            print("[ScrcpyConnection] Audio: \(codec.rawValue)")
        }

        // 2. Framed audio packets: 12B Header (8B PTS/flags + 4B Length) + Payload
        while audioBuffer.count - audioReadOffset >= 12 {
            let currentOffset = audioReadOffset
            let (ptsFlags, packetLen): (UInt64, Int) = audioBuffer.withUnsafeBytes { rawPtr in
                let pts = rawPtr.loadUnaligned(fromByteOffset: currentOffset, as: UInt64.self).bigEndian
                let len = Int(rawPtr.loadUnaligned(fromByteOffset: currentOffset + 8, as: UInt32.self).bigEndian)
                return (pts, len)
            }

            // Sanity check: Audio packet payload length must be reasonable (e.g. <= 1MB)
            guard packetLen >= 0 && packetLen <= 1024 * 1024 else {
                print("❌ [ScrcpyConnection] 异常音频包长度: \(packetLen) 字节，停用音频流以防失步")
                isAudioDisabledByDevice = true
                audioBuffer.removeAll()
                audioReadOffset = 0
                return
            }

            // Check config packet flag (bit 1 of 8-byte header: 1 << 62)
            let isConfig = (ptsFlags & (UInt64(1) << 62)) != 0
            if isConfig {
                if audioBuffer.count - audioReadOffset >= 12 + packetLen {
                    audioReadOffset += 12 + packetLen
                    continue
                } else {
                    break
                }
            }

            guard audioBuffer.count - audioReadOffset >= 12 + packetLen else {
                break
            }

            let payloadStart = audioBuffer.startIndex + audioReadOffset + 12
            let payloadEnd = payloadStart + packetLen
            let payload = Data(audioBuffer[payloadStart..<payloadEnd])
            audioReadOffset += 12 + packetLen
            if audioCodec == .opus {
                onOpusData?(payload)
            } else {
                onAudioData?(payload)
            }
            if feedback == .wireless, let videoConnection {
                sendFeedback(.audioReceived, on: videoConnection)
            }
        }

        Self.compactBufferIfNeeded(&audioBuffer, offset: &audioReadOffset)
    }

    private func readControlStream(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] content, _, isComplete, error in
            guard let self = self else { return }

            if let data = content, !data.isEmpty {
                self.controlBuffer.append(data)
                self.parseControlBuffer()
            }

            if isComplete || error != nil {
                self.handleDisconnect(.control)
            } else {
                self.readControlStream(connection)
            }
        }
    }

    private func parseControlBuffer() {
        while true {
            let result = DeviceMessage.parse(from: controlBuffer)
            guard let msg = result.message, result.bytesConsumed > 0 else { break }
            controlBuffer.removeSubrange(0..<result.bytesConsumed)
            if case .unknown(let t) = msg {
                print("⚠️ [ScrcpyConnection] 未知设备消息类型 (0x\(String(format: "%02X", t)))，清空控制缓冲区以防止失步")
                controlBuffer.removeAll()
                break
            }
            onDeviceMessage?(msg)
        }
    }

    private var dragBuffer = WirelessDragBuffer()
    private var dragTimer: DispatchTime?
    private var congested: Bool { (wirelessReport?.peakAckMs ?? 0) >= 200 }

    /// Only manual moves without individual delivery callbacks can be coalesced.
    public func sendControlMessage(_ message: ControlMessage, coalesceMove: Bool = false,
                                   completion: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self, !self.hasDisconnected, let control = self.controlConnection else {
                completion?(false)
                return
            }
            let data: Data
            if self.feedback == .wireless || self.feedback == .muMu {
                let bytes = self.dragBuffer.offer(message, manual: coalesceMove && completion == nil,
                                                  now: .now(), congested: self.congested)
                self.scheduleDrag()
                guard let bytes else { return }
                data = bytes
            } else {
                data = message.serialize()
            }
            self.writeControl(data, to: control, completion: completion)
        }
    }

    private func scheduleDrag() {
        guard let deadline = dragBuffer.deadline else { dragTimer = nil; return }
        guard dragTimer != deadline else { return }
        dragTimer = deadline
        queue.asyncAfter(deadline: deadline) { [weak self] in
            guard let self, self.dragTimer == deadline, !self.hasDisconnected,
                  let control = self.controlConnection else { return }
            self.dragTimer = nil
            if let data = self.dragBuffer.drain(now: .now(), congested: self.congested) {
                self.writeControl(data, to: control)
            }
            self.scheduleDrag()
        }
    }

    private func writeControl(_ data: Data, to control: NWConnection,
                              completion: (@Sendable (Bool) -> Void)? = nil) {
        guard !data.isEmpty else { completion?(false); return }
        noteControlWrite()
        control.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                print("[ScrcpyConnection] Send failed: \(error)")
                self?.handleDisconnect(.control)
            }
            completion?(error == nil)
        })
    }

    private func handleDisconnect(_ reason: DisconnectReason) {
        guard !hasDisconnected else { return }
        callbackLock.withLock { firstDisconnect = reason }
        hasDisconnected = true
        dragBuffer = WirelessDragBuffer()
        dragTimer = nil
        playbackControl.disconnected()
        onDisconnected?()
    }

    public func stop() {
        playbackControl.disconnected()
        queue.async { [self] in
            channelTimeout?.cancel()
            channelTimeout = nil
            playbackControl.disconnected()
            listener?.cancel()
            listener = nil
            videoConnection?.cancel()
            videoConnection = nil
            audioConnection?.cancel()
            audioConnection = nil
            dragBuffer = WirelessDragBuffer()
            dragTimer = nil
            controlConnection?.cancel()
            controlConnection = nil
            incomingConnections.forEach { $0.cancel() }
            incomingConnections.removeAll()
            videoQueue.async { [self] in
                videoStopped = true
                videoBuffer.removeAll()
                videoReadOffset = 0
                isHeaderReceived = false
            }
            audioBuffer.removeAll()
            audioReadOffset = 0
            controlBuffer.removeAll()
            isAudioHeaderReceived = false
            isAudioDisabledByDevice = false
            hasDisconnected = true
            onControlReady = nil
            onAudioUnavailable = nil
            onVideoPacket = nil
            onVideoData = nil
            onAudioData = nil
            onOpusData = nil
            onDeviceName = nil
            onDisconnected = nil
            onDeviceMessage = nil
        }
    }
}
