import Foundation
import AppKit
import MetalKit
import CoreMedia
import VideoToolbox
import MetalCastCore
import MetalCastMedia

private final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var disconnected = false

    func markDisconnected() { lock.withLock { disconnected = true } }
    var failed: Bool { lock.withLock { disconnected } }

    func increment() -> Int {
        lock.lock()
        count += 1
        let value = count
        lock.unlock()
        return value
    }

    func value() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@main
struct MetalCastCLI {
    static func main() async {
        print("==================================================")
        print("    MetalCast 核心引擎里程碑 (M1 & M2) 验证测试    ")
        print("==================================================")

        let rendererReady = await MainActor.run {
            let testView = MTKView(frame: CGRect(x: 0, y: 0, width: 720, height: 1600))
            return MetalRenderer(metalView: testView) != nil
        }
        if rendererReady {
            print("🎨 [MetalRenderer] 初始化成功！")
        } else {
            print("❌ [MetalRenderer] 初始化失败")
            exit(EXIT_FAILURE)
        }

        guard let server = ScrcpyServer.bundled() else {
            print("未找到完整的 scrcpy 服务包")
            exit(EXIT_FAILURE)
        }
        let code = await run(runner: .shared, server: server.stock, version: server.version.rawValue)
        exit(code)
    }

    static func run(runner: ADBProcessRunner, server: URL, version: String = ADBManager.scrcpyVersion) async -> Int32 {
        let manager = ADBManager(runner: runner)
        var activeConnection: ScrcpyConnection?
        var activeServerProcess: Process?
        var activeDecoder: VTDecoder?
        var activeSerial: String?
        var activeSocketName: String?

        func cleanup() async {
            activeConnection?.stop()
            activeConnection = nil
            activeDecoder?.invalidate()
            activeDecoder = nil
            if let proc = activeServerProcess, proc.isRunning {
                proc.terminate()
            }
            activeServerProcess = nil
            if let serial = activeSerial, let socket = activeSocketName {
                activeSerial = nil
                activeSocketName = nil
                await Task.detached {
                    try? await manager.removeReverse(serial: serial, remoteSocket: socket)
                }.value
            }
        }

        do {
            print(">>> [ADB] 正在扫描已连接的 Android 设备...")
            print(">>> [ADB] 使用 \(try runner.resolveExecutableAdbURL().path)")
            let devices = try await manager.getDevices()

            guard let device = devices.first(where: { $0.state == .device }) else {
                print("⚠️ [ADB] 未发现可用的 Android 设备 (状态为 device)。")
                return EXIT_FAILURE
            }

            print("✅ [ADB] 锁定目标设备: \(device.model ?? "Android") (序列号: \(device.serial))")

            let serverLocalPath = server.path
            let serverRemotePath = "/data/local/tmp/scrcpy-server.jar"
            print(">>> [ADB] 正在向设备推送服务端: \(serverRemotePath) ...")
            try await manager.pushServer(serial: device.serial, localPath: serverLocalPath, remotePath: serverRemotePath)
            print("✅ [ADB] 服务端推送成功！")

            let scid = UInt32.random(in: 0x10000000...0x7FFFFFFF)
            let socketName = String(format: "scrcpy_%08x", scid)
            let localPort = UInt16.random(in: 27200...28000)
            print(">>> [ADB] 配置反向隧道: localabstract:\(socketName) -> tcp:\(localPort) ...")
            try await manager.reverse(serial: device.serial, remoteSocket: socketName, localPort: localPort)
            activeSerial = device.serial
            activeSocketName = socketName
            print("✅ [ADB] 反向隧道建立成功！")

            // 3. 准备解码流水线 (Annex-B -> VTDecoder)
            let parser = AnnexBParser()
            let decoder = VTDecoder()
            activeDecoder = decoder

            let frameCounter = FrameCounter()

            decoder.onPixelBuffer = { pixelBuffer in
                let count = frameCounter.increment()
                let w = CVPixelBufferGetWidth(pixelBuffer)
                let h = CVPixelBufferGetHeight(pixelBuffer)
                if count % 30 == 0 || count == 1 {
                    print("🎬 [VideoToolbox] 成功解码第 \(count) 帧画面! 分辨率: \(w)x\(h) (NV12)")
                }
            }

            parser.onFormatDescription = { formatDesc in
                let dimensions = CMVideoFormatDescriptionGetDimensions(formatDesc)
                print("📐 [AnnexBParser] 提取到 SPS/PPS 参数集, 物理尺寸: \(dimensions.width)x\(dimensions.height)")
                decoder.updateFormatDescription(formatDesc)
            }

            parser.onSampleBuffer = { sampleBuffer in
                decoder.decode(sampleBuffer: sampleBuffer)
            }

            // 4. 启动本地 TCP 监听
            let connection = ScrcpyConnection(port: localPort, audioEnabled: false, controlEnabled: false)
            activeConnection = connection
            connection.onDeviceName = { name, codec, w, h in
                print("🎉 [Scrcpy] 成功握手设备: \(name) (\(codec), \(w)x\(h))")
            }

            connection.onVideoData = { chunk in
                parser.parsePacket(chunk)
            }

            connection.onDisconnected = {
                frameCounter.markDisconnected()
                print("🛑 [Scrcpy] 设备连接中断。")
            }

            try await connection.startListening()
            print("✅ [Network] 本地 TCP 服务监听已就绪")

            // 5. 启动设备端 scrcpy-server
            print(">>> [Server] 正在拉起 Android 端 scrcpy-server ...")
            let serverProcess = try await manager.executeServer(
                serial: device.serial,
                serverRemotePath: serverRemotePath,
                version: version,
                maxSize: 0,
                bitRate: 16_000_000,
                maxFps: 60,
                control: false,
                audio: false,
                clipboardAutosync: false,
                scid: scid,
                onExit: { _ in frameCounter.markDisconnected() },
                onLog: { log in
                    let clean = log.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        print("📱 [Server Log] \(clean)")
                    }
                }
            )
            activeServerProcess = serverProcess

            print("等待首帧，最长 12 秒")
            for _ in 0..<120 {
                if frameCounter.value() > 0 || frameCounter.failed { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !frameCounter.failed, frameCounter.value() > 0, serverProcess.isRunning else {
                print("未收到首帧或连接提前中断")
                await cleanup()
                return EXIT_FAILURE
            }
            let initial = frameCounter.value()
            print("开始采集 6 秒的视频帧率")
            for _ in 0..<60 {
                if frameCounter.failed { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let totalFrames = frameCounter.value() - initial
            let failed = frameCounter.failed || !serverProcess.isRunning
            await cleanup()
            if failed {
                print("采样期间连接中断")
                return EXIT_FAILURE
            }

            guard totalFrames > 0 else {
                print("采样期没有新增视频帧，请在设备画面变化时重试")
                return EXIT_FAILURE
            }

            print("\n==================================================")
            print("🏁 测试结束统计:")
            print("   首帧后 6 秒解码帧数: \(totalFrames) 帧")
            print("   平均实时帧率: \(totalFrames / 6) FPS")
            print("   解码器: VideoToolbox NV12")
            print("==================================================")
            return EXIT_SUCCESS
        } catch {
            print("❌ [Error] 发生异常: \(error.localizedDescription)")
            await cleanup()
            return EXIT_FAILURE
        }
    }
}
