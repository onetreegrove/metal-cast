import AppKit
import CoreMedia
import MetalCastCore
import MetalCastMedia

@MainActor
public final class SessionManager: ObservableObject {
    public static let shared = SessionManager()

    @Published public var devices: [ADBDevice] = []
    @Published public var selectedDevice: ADBDevice?
    @Published public var discoveredWirelessDevices: [DiscoveredWirelessDevice] = []
    @Published public var isScanningWireless = false
    @Published public var isSwitchingWireless = false
    @Published public var isRunning = false
    @Published public private(set) var mirroringSerial: String?
    @Published public var statusMessage = "就绪"

    @Published public var selectedResolution: UInt16 = 0 // 0 = 原生
    @Published public var selectedFps: UInt16 = 0        // 0 = 自适应
    @Published public var selectedBitrate: UInt32 = 16_000_000
    @Published public var selectedCodec: String = "h264" // "h264" 或 "h265"
    @Published public var isAudioEnabled: Bool = true    // 低延迟音频转发开关
    @Published public var screenOffOnStart: Bool = false
    @Published public var stayAwake: Bool = true
    @Published public var alwaysOnTop: Bool = false {
        didSet {
            mirrorWindowController?.setAlwaysOnTop(alwaysOnTop)
        }
    }

    private var activeConnection: ScrcpyConnection?
    private var activeProcess: Process?
    private var mirrorWindowController: MirrorWindowController?
    private var currentSocketName: String?
    private var currentSerial: String?
    private var currentParser: AnnexBParser?
    private var currentDecoder: VTDecoder?
    private var audioPlayer: AudioPlayer?
    private var deviceTracker: ADBDeviceTracker?
    private var trackingTask: Task<Void, Never>?
    private var isStartingTracking = false
    private var sessionGeneration: UInt64 = 0

    public init() {}

    private func resolveServerPath() -> String? {
        let candidates: [String?] = [
            Bundle.main.resourcePath.map { "\($0)/scrcpy-server" },
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/scrcpy-server").path,
            URL(fileURLWithPath: #file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/scrcpy-server").path
        ]

        for path in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    public func startDeviceTrackingIfNeeded() async {
        guard trackingTask == nil && !isStartingTracking else { return }
        isStartingTracking = true
        defer { isStartingTracking = false }
        do {
            // Reuse the shared ADBDeviceTracker owned by ADBFileService to avoid duplicate track-devices connections.
            let tracker = try await ADBFileService.shared.ensureTrackerStarted()
            self.deviceTracker = tracker
            let stream = await tracker.events()
            guard trackingTask == nil else { return }

            trackingTask = Task { [weak self] in
                for await event in stream {
                    guard let self else { break }
                    switch event {
                    case .snapshot(_, let list, _):
                        self.applyDeviceList(list)
                    case .disconnected(_, let reason):
                        self.statusMessage = "ADB 设备跟踪已断开: \(reason)"
                    }
                }
            }
        } catch {
            self.statusMessage = error.localizedDescription
        }
    }

    public func refreshDevices(updateStatusMessage: Bool = true, includeWirelessScan: Bool = true) async {
        await startDeviceTrackingIfNeeded()
        do {
            let list: [ADBDevice]
            if let tracker = deviceTracker {
                list = try await tracker.refreshOnce().devices
            } else {
                list = try await ADBManager.shared.getDevices()
            }
            applyDeviceList(list)
            if updateStatusMessage {
                self.statusMessage = "扫描完成: 发现 \(list.count) 台设备"
            }
        } catch {
            if updateStatusMessage {
                self.statusMessage = "扫描设备失败: \(error.localizedDescription)"
            }
        }
        if includeWirelessScan {
            await scanWirelessDevices()
        }
    }

    private func applyDeviceList(_ list: [ADBDevice]) {
        self.devices = list
        if let current = selectedDevice,
           let matched = list.first(where: { $0.selectionKey == current.selectionKey }) {
            self.selectedDevice = matched
        } else if selectedDevice == nil || !list.contains(where: { $0.selectionKey == selectedDevice?.selectionKey }) {
            self.selectedDevice = list.first(where: { $0.state == .device })
        }
    }

    public func scanWirelessDevices() async {
        guard !isScanningWireless else { return }
        isScanningWireless = true
        defer { isScanningWireless = false }

        do {
            let list = try await ADBManager.shared.getMdnsServices()
            self.discoveredWirelessDevices = list
        } catch {
            print("⚠️ [Session] 扫描无线设备失败: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func connectWifi(ip: String, port: Int = 5555) async -> Bool {
        do {
            statusMessage = "正在通过 Wi-Fi 连接 \(ip):\(port) ..."
            let success = try await ADBManager.shared.connectWifi(ip: ip, port: port)
            if success {
                await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                statusMessage = "Wi-Fi 连接成功: \(ip):\(port)"
                return true
            } else {
                await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                statusMessage = "Wi-Fi 连接未响应，请检查手机 IP 与端口"
                return false
            }
        } catch {
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            statusMessage = "Wi-Fi 连接失败: \(error.localizedDescription)"
            return false
        }
    }

    public func pairWirelessDevice(address: String, code: String) async -> Bool {
        statusMessage = "正在配对设备 \(address) ..."
        do {
            let res = try await ADBManager.shared.pairDevice(address: address, code: code)
            if res.success {
                await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                statusMessage = "🎉 配对成功: \(address)"
                return true
            } else {
                statusMessage = "配对失败: \(res.message)"
                return false
            }
        } catch {
            statusMessage = "配对异常: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    public func connectDiscoveredWirelessDevice(_ device: DiscoveredWirelessDevice) async -> Bool {
        await connectWifi(ip: device.ip, port: device.port)
    }

    public func switchSelectedDeviceToWireless() async {
        guard !isSwitchingWireless else { return }
        guard let device = selectedDevice, !device.isWifi else { return }

        isSwitchingWireless = true
        defer { isSwitchingWireless = false }

        statusMessage = "正在为 \(device.model ?? device.serial) 切换无线免插线模式..."
        do {
            let ip = try await ADBManager.shared.switchToWireless(serial: device.serial)
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            let wifiSerial = "\(ip):5555"
            if let wifiDevice = devices.first(where: { $0.serial == wifiSerial && $0.state == .device }) {
                selectedDevice = wifiDevice
            }
            statusMessage = "🎉 成功切换为无线投屏模式 (\(wifiSerial))！现在可以拔下 USB 数据线。"
        } catch is CancellationError {
            statusMessage = "已取消切换无线模式"
        } catch {
            await refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
            statusMessage = "切换无线模式失败: \(error.localizedDescription)"
        }
    }

    public func setAudioMuted(_ isMuted: Bool) {
        audioPlayer?.isMuted = isMuted
    }

    public func startMirroring() async {
        guard let device = selectedDevice, device.state == .device else {
            statusMessage = "请先选择已连接且授权的 Android 设备"
            return
        }

        guard !isRunning else { return }
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isRunning = true
        mirroringSerial = device.serial
        currentSerial = device.serial
        statusMessage = "正在初始化推流服务..."

        do {
            // 1. 推送 scrcpy-server.jar
            guard let serverLocalPath = resolveServerPath() else {
                statusMessage = "未找到 scrcpy-server 资源文件"
                isRunning = false
                mirroringSerial = nil
                currentSerial = nil
                return
            }

            let serverRemotePath = "/data/local/tmp/scrcpy-server.jar"
            try await ADBManager.shared.push(serial: device.serial, localPath: serverLocalPath, remotePath: serverRemotePath)
            guard isRunning && sessionGeneration == gen else { return }

            // 2. 建立隧道
            let scid = UInt32.random(in: 0x10000000...0x7FFFFFFF)
            let socketName = String(format: "scrcpy_%08x", scid)
            let localPort: UInt16 = UInt16.random(in: 27200...28000)

            try await ADBManager.shared.reverse(serial: device.serial, remoteSocket: socketName, localPort: localPort)
            guard isRunning && sessionGeneration == gen else {
                Task { try? await ADBManager.shared.removeReverse(serial: device.serial, remoteSocket: socketName) }
                return
            }
            currentSocketName = socketName

            // 3. 构建解码流水线与音频输出
            let targetVideoCodec: VideoCodec = (selectedCodec == "h265") ? .h265 : .h264
            let parser = AnnexBParser(codec: targetVideoCodec)
            let decoder = VTDecoder()
            var localAudioPlayer: AudioPlayer?
            if isAudioEnabled {
                localAudioPlayer = AudioPlayer()
            }

            // 4. 建立 TCP 服务
            let connection = ScrcpyConnection(port: localPort, audioEnabled: isAudioEnabled)
            connection.onVideoData = { chunk in
                parser.parsePacket(chunk)
            }

            if let audioP = localAudioPlayer {
                connection.onAudioData = { chunk in
                    audioP.enqueue(data: chunk)
                }
            }

            connection.onDeviceMessage = { msg in
                if case .clipboard(let text) = msg {
                    Task { @MainActor in
                        ClipboardManager.shared.handleDeviceClipboard(text)
                    }
                }
            }

            connection.onDisconnected = { [weak self] in
                print("🛑 [Session] 收到设备连接中断通知")
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.stopMirroring(finalStatus: "连接已中断")
                }
            }

            parser.onSampleBuffer = { [weak decoder] sample in
                decoder?.decode(sampleBuffer: sample)
            }

            do {
                try await connection.startListening()
            } catch {
                connection.stop()
                decoder.invalidateAsync()
                localAudioPlayer?.stopAsync()
                throw error
            }
            guard isRunning && sessionGeneration == gen else {
                connection.stop()
                decoder.invalidateAsync()
                localAudioPlayer?.stopAsync()
                Task { try? await ADBManager.shared.removeReverse(serial: device.serial, remoteSocket: socketName) }
                return
            }

            // 5. 启动 Android 端 Server
            let proc: Process
            do {
                proc = try await ADBManager.shared.executeServer(
                    serial: device.serial,
                    serverRemotePath: serverRemotePath,
                    maxSize: selectedResolution,
                    bitRate: selectedBitrate,
                    maxFps: selectedFps,
                    control: true,
                    audio: isAudioEnabled,
                    audioCodec: "raw",
                    videoCodec: selectedCodec,
                    stayAwake: stayAwake,
                    scid: scid,
                    onLog: { log in
                        let clean = log.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            print("📱 [Server Log] \(clean)")
                        }
                    }
                )
            } catch {
                connection.stop()
                decoder.invalidateAsync()
                localAudioPlayer?.stopAsync()
                throw error
            }

            guard isRunning && sessionGeneration == gen else {
                if proc.isRunning { proc.terminate() }
                connection.stop()
                decoder.invalidateAsync()
                localAudioPlayer?.stopAsync()
                Task { try? await ADBManager.shared.removeReverse(serial: device.serial, remoteSocket: socketName) }
                return
            }

            self.currentParser = parser
            self.currentDecoder = decoder
            self.audioPlayer = localAudioPlayer
            self.activeConnection = connection
            self.activeProcess = proc

            let winController = MirrorWindowController(serial: device.serial, deviceName: device.model ?? "Android")
            winController.setAlwaysOnTop(alwaysOnTop)
            self.mirrorWindowController = winController

            winController.onClose = { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.stopMirroring()
                }
            }

            decoder.onPixelBuffer = { [weak winController] pixelBuffer in
                winController?.renderFrame(pixelBuffer)
            }

            parser.onFormatDescription = { [weak winController, weak decoder] formatDesc in
                let dim = CMVideoFormatDescriptionGetDimensions(formatDesc)
                print("📐 [Session] 提取到视频格式描述: \(dim.width)x\(dim.height)")
                decoder?.updateFormatDescription(formatDesc)
                DispatchQueue.main.async {
                    winController?.updateResolution(width: Int(dim.width), height: Int(dim.height))
                }
            }

            winController.attachConnection(connection)

            connection.onDeviceName = { [weak winController] name, codec, w, h in
                print("🎉 [Session] 成功握手设备: \(name) (\(codec), \(w)x\(h))")
                DispatchQueue.main.async {
                    winController?.updateResolution(width: w, height: h)
                }
            }

            // 6. 激活剪贴板监控
            ClipboardManager.shared.startMonitoring(connection: connection)

            winController.showWindow(nil)
            winController.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)

            statusMessage = "投屏运行中 (音频: \(isAudioEnabled ? "开启" : "关闭"), 编码: \(selectedCodec.uppercased()))"

            // 7. 熄屏参数处理
            if screenOffOnStart {
                Task { @MainActor [weak self, weak winController] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, let winController,
                          self.isRunning,
                          self.sessionGeneration == gen,
                          self.mirrorWindowController === winController,
                          let conn = self.activeConnection else { return }
                    conn.sendControlMessage(.setScreenPower(on: false))
                    winController.setScreenPowerVisual(isOff: true)
                }
            }

        } catch {
            guard isRunning && sessionGeneration == gen else { return }
            stopMirroring(finalStatus: "启动失败: \(error.localizedDescription)")
        }
    }

    public func updateActiveKeyMapProfile() {
        if let winController = mirrorWindowController {
            let activeProf = KeyMapManager.shared.activeProfile
            let name = KeyMapManager.shared.activePreset?.displayName ?? ""
            winController.setKeyMapProfile(activeProf, name: name)
        }
    }

    public func stopMirroring(finalStatus: String = "已断开连接") {
        guard let reverseTarget = performStopMirroring(finalStatus: finalStatus) else { return }
        Task {
            try? await ADBManager.shared.removeReverse(serial: reverseTarget.serial, remoteSocket: reverseTarget.socket)
        }
    }

    public func stopMirroringAndAwaitCleanup(finalStatus: String = "已断开连接", timeout: TimeInterval = 2.0) async {
        guard let reverseTarget = performStopMirroring(finalStatus: finalStatus) else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await ADBManager.shared.removeReverse(serial: reverseTarget.serial, remoteSocket: reverseTarget.socket)
            }
            group.addTask {
                let ns = UInt64(max(0.1, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
            await group.next()
            group.cancelAll()
        }
    }

    private func performStopMirroring(finalStatus: String) -> (serial: String, socket: String)? {
        guard isRunning else { return nil }
        sessionGeneration &+= 1
        isRunning = false
        mirroringSerial = nil
        print("🛑 [Session] 正在停止投屏会话...")

        audioPlayer?.stopAsync()
        audioPlayer = nil

        ClipboardManager.shared.stopMonitoring()

        activeConnection?.stop()
        activeConnection = nil

        currentDecoder?.invalidateAsync()
        currentDecoder = nil

        currentParser?.onFormatDescription = nil
        currentParser?.onSampleBuffer = nil
        currentParser = nil

        let processToTerminate = activeProcess
        activeProcess = nil
        if let processToTerminate, processToTerminate.isRunning {
            processToTerminate.terminate()
        }

        let serial = currentSerial
        let socket = currentSocketName
        currentSerial = nil
        currentSocketName = nil

        if let winController = mirrorWindowController {
            mirrorWindowController = nil
            winController.teardown()
            if winController.window?.isVisible == true {
                winController.close()
            }
        }

        statusMessage = finalStatus
        if let serial, let socket {
            return (serial, socket)
        }
        return nil
    }
}
