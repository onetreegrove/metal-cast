import Foundation
import Network

/// For screens that Android can reassign independently of the video socket.
/// A delayed verification must not grant another full second of input.
public final class DisplayInputLease: @unchecked Sendable {
    private let lock = NSLock()
    private var deadline: ContinuousClock.Instant?
    private var generation: UInt64 = 0

    public init() {}

    public func confirm(checkedAt: ContinuousClock.Instant) {
        lock.withLock {
            let now = ContinuousClock.now
            if (deadline ?? now) <= now { generation &+= 1 }
            deadline = checkedAt + .seconds(1)
        }
    }

    public func invalidate() {
        lock.withLock { deadline = nil }
    }

    func token(at time: ContinuousClock.Instant = .now) -> UInt64? {
        lock.withLock {
            guard let deadline, time < deadline else { return nil }
            return generation
        }
    }

    public var isValid: Bool { token() != nil }
}

public final class ScrcpyConnection: @unchecked Sendable {
    public let port: UInt16
    public let audioEnabled: Bool
    public let controlEnabled: Bool
    public let playbackControl = PlaybackControl()
    private let inputLease: DisplayInputLease?
    public var inputAllowed: Bool { controlEnabled && inputLease?.isValid != false }

    private var listener: NWListener?
    private var videoConnection: NWConnection?
    private var audioConnection: NWConnection?
    private var controlConnection: NWConnection?

    private let queue = DispatchQueue(label: "com.macscrcpy.connection", qos: .userInteractive)

    // Parse and submit desktop video on its own serial queue. A slow keyframe
    // must not block control writes or RTT replies. Keep one receive in flight.
    private let videoQueue: DispatchQueue
    private var videoStopped = false

    public var onDeviceName: (@Sendable (_ name: String, _ codec: String, _ width: Int, _ height: Int) -> Void)?
    /// Called on the receive queue before copying a complete media or codec config packet.
    public var admitVideoPacket: (@Sendable (_ bytes: Int, _ config: Bool, _ keyFrame: Bool) -> Bool)?
    public var onVideoData: (@Sendable (Data) -> Void)?
    package var onDesktopVideoData: (@Sendable (Data, Bool, DesktopTiming.Picture?) -> Void)?
    package let desktopTiming: DesktopTiming?
    private var motion: DesktopMotionWrites?
    private var directHost: IPv4Address?
    private var direct: DesktopDirectInput?
    private var adbGesture = false
    public var onAudioData: (@Sendable (Data) -> Void)?
    public var onDeviceMessage: (@Sendable (DeviceMessage) -> Void)?
    public var onControlReady: (@Sendable () -> Void)?
    public var onAudioUnavailable: (@Sendable () -> Void)?
    public var onDisconnected: (@Sendable () -> Void)?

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

    public init(port: UInt16 = 27183, audioEnabled: Bool = true, controlEnabled: Bool = true,
                inputLease: DisplayInputLease? = nil, independentVideo: Bool = false, wirelessDesktop: Bool = false) {
        desktopTiming = independentVideo ? DesktopTiming() : nil
        motion = independentVideo && wirelessDesktop && inputLease == nil ? DesktopMotionWrites() : nil
        videoQueue = independentVideo ? DispatchQueue(label: "com.macscrcpy.desktop.video", qos: .userInteractive) : queue
        self.inputLease = inputLease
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
                self.handleDisconnect()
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
                        // Native MuMu screens never accept queued macro playback.
                        if self.inputLease != nil {
                            self.onControlReady?()
                            return
                        }
                        self.playbackControl.connected(write: { [weak self] data, done in
                            connection.send(content: data, completion: .contentProcessed { error in
                                if error != nil { self?.handleDisconnect() }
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
                self.negotiateInputIfReady()
            }
        }
    }

    private func readVideoStream(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self, !self.videoStopped else { return }

            if let data = content, !data.isEmpty {
                self.videoBuffer.append(data)
                self.parseVideoBuffer()
            }

            if isComplete || error != nil {
                print("[Video Socket #1] 连接关闭或出错: \(String(describing: error))")
                self.queue.async { [weak self] in self?.handleDisconnect() }
            } else {
                self.readVideoStream(connection)
            }
        }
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

    // Never wait for another read. A partial packet, a codec config or a
    // display resize is not proof that the current picture can be superseded.
    static func hasNextPicture(in buffer: Data, offset: Int) -> Bool {
        guard offset >= 0, buffer.count - offset >= 12 else { return false }
        return buffer.withUnsafeBytes { raw in
            guard raw[offset] & 0xc0 == 0 else { return false }
            let size = Int(raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self).bigEndian)
            return size > 0 && size <= 8 * 1024 * 1024 && buffer.count - offset - 12 >= size
        }
    }

    private func parseVideoBuffer() {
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

            // Sanity check: Video packet payload length must be reasonable (e.g. <= 8MB)
            guard packetLen >= 0 && packetLen <= 8 * 1024 * 1024 else {
                print("❌ [ScrcpyConnection] 异常视频包长度: \(packetLen) 字节，丢弃并重置视频缓冲区")
                videoBuffer.removeAll()
                videoReadOffset = 0
                break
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

            var payloadStart = videoBuffer.startIndex + videoReadOffset + 12
            let payloadEnd = payloadStart + packetLen
            videoReadOffset += 12 + packetLen
            let config = (ptsFlags & (1 << 62)) != 0
            let keyFrame = (ptsFlags & (1 << 61)) != 0
            if admitVideoPacket?(packetLen, config, keyFrame) == false { continue }
            if let onDesktopVideoData {
                let referenceOnly = !config && Self.hasNextPicture(in: videoBuffer, offset: videoReadOffset)
                var picture: DesktopTiming.Picture?
                if !config && ptsFlags & (1 << 60) != 0 {
                    guard packetLen > 8 else { continue }
                    let output = videoBuffer.withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: payloadStart - videoBuffer.startIndex, as: Int64.self).bigEndian
                    }
                    payloadStart += 8
                    if !referenceOnly {
                        picture = desktopTiming?.picture(pts: Int64(ptsFlags & ((1 << 60) - 1)), encoded: output)
                    }
                }
                onDesktopVideoData(Data(videoBuffer[payloadStart..<payloadEnd]), referenceOnly, picture)
            } else {
                onVideoData?(Data(videoBuffer[payloadStart..<payloadEnd]))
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
            let codecStr = String(data: codecRaw, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
            print("🎵 [ScrcpyConnection] 接收到音频流 Codec 标识: '\(codecStr)'")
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
                print("❌ [ScrcpyConnection] 异常音频包长度: \(packetLen) 字节，丢弃并重置音频缓冲区")
                audioBuffer.removeAll()
                audioReadOffset = 0
                break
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
            onAudioData?(payload)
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
                self.handleDisconnect()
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
            if case .desktopInput(let sequence, let arrived, let injected) = msg {
                desktopTiming?.acknowledge(sequence, arrived: arrived, injected: injected)
            } else if case .desktopDirect(let port, let peer) = msg {
                direct?.accept(port: port, peer: peer)
            } else {
                onDeviceMessage?(msg)
            }
        }
    }

    // The log banner and ADB reverse connections may arrive in either order.
    package func offerDirectInput(serial: String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["METALCAST_ADB_INPUT"] == "1" { return }
        #endif
        queue.async { [weak self] in
            guard let self, self.directHost == nil, self.motion != nil, !self.hasDisconnected else { return }
            self.directHost = DesktopDirectInput.address(serial)
            self.negotiateInputIfReady()
        }
    }

    private func negotiateInputIfReady() {
        guard let directHost, direct == nil, controlConnection != nil, !hasDisconnected else { return }
        let link = DesktopDirectInput(host: directHost, queue: queue, fallback: { [weak self] in
            self?.writeProtocol($0)
        }, status: { [weak self] ready in
            self?.desktopTiming?.setDirect(ready)
        })
        self.direct = link
        writeProtocol(link.offer())
    }

    // Auxiliary protocol writes do not participate in motion completion accounting.
    private func writeProtocol(_ data: Data) {
        guard !hasDisconnected, let controlConnection else { return }
        controlConnection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.handleDisconnect() }
        })
    }

    #if DEBUG
    package func interruptDirectInputForTest() {
        queue.async { [weak self] in self?.direct?.stop(recover: true) }
    }
    #endif

    /// Sends a control message to the Android device
    public func sendControlMessage(_ message: ControlMessage, completion: (@Sendable (Bool) -> Void)? = nil) {
        sendInput(message, queued: nil, completion: completion)
    }

    package func sendInput(_ message: ControlMessage, queued eventTime: Int64?, completion: (@Sendable (Bool) -> Void)? = nil) {
        let queued = eventTime ?? DesktopTiming.now
        let token = inputLease?.token()
        guard inputLease == nil || token != nil else { completion?(false); return }
        let data = message.serialize()
        guard !data.isEmpty else { completion?(false); return }
        queue.async { [weak self] in
            guard let self, !self.hasDisconnected, let control = self.controlConnection,
                  self.inputLease?.token() == token else {
                completion?(false)
                return
            }
            guard self.desktopTiming != nil else {
                self.sendData(data, to: control, completion: completion)
                return
            }
            let packet = DesktopMotionWrites.Packet(message, data: data, queued: queued)
            if var flow = self.motion {
                let merged = flow.merged
                let batch = flow.enqueue(packet, replaceable: completion == nil)
                self.motion = flow
                if flow.merged != merged { self.desktopTiming?.mergedMotion() }
                guard !batch.isEmpty else { return }
                self.write(batch, to: control, completion: completion)
            } else {
                self.write([packet], to: control, completion: completion)
            }
        }
    }

    private func write(_ batch: [DesktopMotionWrites.Packet], to control: NWConnection,
                       completion: (@Sendable (Bool) -> Void)? = nil) {
        var data = Data()
        for packet in batch {
            if let kind = packet.kind, let id = desktopTiming?.begin(kind, queued: packet.queued) {
                data.append(0x85)
                var sequence = id.bigEndian
                withUnsafeBytes(of: &sequence) { data.append(contentsOf: $0) }
            }
            data.append(packet.data)
        }
        // Only pointer events use the direct path. A gesture begun on ADB
        // must finish there even if the handshake completes mid-drag.
        let pointer = batch.allSatisfy { $0.kind != nil || $0.motion }
        if pointer && !adbGesture && completion == nil && direct?.send(data) == true {
            if let pending = motion?.completed() { write([pending], to: control) }
            return
        }
        for packet in batch {
            if packet.kind == .down { adbGesture = true }
            if packet.kind == .up { adbGesture = false }
        }
        sendData(data, to: control, completion: completion)
    }

    private func sendData(_ data: Data, to control: NWConnection, completion: (@Sendable (Bool) -> Void)?) {
        control.send(content: data, completion: .contentProcessed { [weak self, weak control] error in
            completion?(error == nil)
            guard let self, let control, self.controlConnection === control, !self.hasDisconnected else { return }
            if error != nil { self.handleDisconnect(); return }
            if let pending = self.motion?.completed() { self.write([pending], to: control) }
        })
    }

    private func handleDisconnect() {
        guard !hasDisconnected else { return }
        hasDisconnected = true
        direct?.stop(recover: false)
        direct = nil
        playbackControl.disconnected()
        onDisconnected?()
    }

    public func stop() {
        playbackControl.disconnected()
        queue.async { [self] in
            channelTimeout?.cancel()
            channelTimeout = nil
            playbackControl.disconnected()
            direct?.stop(recover: false)
            direct = nil
            listener?.cancel()
            listener = nil
            videoConnection?.cancel()
            videoConnection = nil
            audioConnection?.cancel()
            audioConnection = nil
            controlConnection?.cancel()
            controlConnection = nil
            motion = nil
            incomingConnections.forEach { $0.cancel() }
            incomingConnections.removeAll()
            videoQueue.async { [self] in
                videoStopped = true
                videoBuffer.removeAll()
                videoReadOffset = 0
                isHeaderReceived = false
                admitVideoPacket = nil
                onVideoData = nil
                onDesktopVideoData = nil
                onDeviceName = nil
            }
            audioBuffer.removeAll()
            audioReadOffset = 0
            controlBuffer.removeAll()
            isAudioHeaderReceived = false
            isAudioDisabledByDevice = false
            hasDisconnected = true
            onControlReady = nil
            onAudioUnavailable = nil
            onAudioData = nil
            onDisconnected = nil
            onDeviceMessage = nil
        }
    }
}
