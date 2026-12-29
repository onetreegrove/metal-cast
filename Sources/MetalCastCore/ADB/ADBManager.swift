import Foundation

public actor ADBManager {
    public static let shared = ADBManager()

    public static let defaultCommandTimeout: TimeInterval = 5.0
    public static let tcpipCommandTimeout: TimeInterval = 8.0
    public static let wifiConnectTimeout: TimeInterval = 5.0
    public static let wifiSwitchConnectTimeout: TimeInterval = 4.0
    public static let wifiPairTimeout: TimeInterval = 15.0
    public static let scrcpyVersion = "4.1"

    let runner: ADBProcessRunner
    private let validateTarget: (@MainActor @Sendable (ADBDevice) -> Bool)?

    public init(runner: ADBProcessRunner = .shared,
                validateTarget: (@MainActor @Sendable (ADBDevice) -> Bool)? = nil) {
        self.runner = runner
        self.validateTarget = validateTarget
    }

    /// A panel may outlive its transport. Recheck at each command boundary, including
    /// the second half of restart and any command issued after a launcher lookup.
    public nonisolated func scoped(to validate: @escaping @MainActor @Sendable (ADBDevice) -> Bool) -> ADBManager {
        ADBManager(runner: runner, validateTarget: validate)
    }

    func validateAppBinding(_ device: ADBDevice, transport: String) async throws {
        try Task.checkCancellation()
        guard let validateTarget else { return }
        guard await validateTarget(device) else { throw CancellationError() }
        let identity = try await runCommand(args: ["-t", transport, "get-serialno"], timeout: 3,
                                            timeoutMessage: "校验设备身份超时")
        try Task.checkCancellation()
        guard identity.exitCode == 0,
              identity.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == device.serial,
              await validateTarget(device) else {
            throw ADBError.commandFailed("设备连接或操作权限已变化")
        }
    }

    nonisolated func runCommand(
        args: [String],
        timeout: TimeInterval,
        timeoutMessage: String
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        do {
            return try await runner.run(args: args, timeout: timeout)
        } catch let error as ADBFileError {
            if case .adbServerStartFailed(let detail) = error, detail.contains("超时") {
                throw ADBError.commandFailed(timeoutMessage)
            }
            throw error
        }
    }

    /// Queries connected ADB devices with detailed properties
    public func getDevices(requireCompleteList: Bool = false) async throws -> [ADBDevice] {
        let result = try await runCommand(
            args: ["devices", "-l"],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "获取设备列表超时"
        )
        guard result.exitCode == 0 else {
            throw ADBError.commandFailed(result.stderr)
        }

        let lines = result.stdout.components(separatedBy: .newlines)
        let devices = lines.compactMap { ADBDevice.parse(deviceLine: $0) }
        if requireCompleteList {
            let rows = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard rows.first?.trimmingCharacters(in: .whitespaces) == "List of devices attached",
                  rows.count == devices.count + 1, !devices.contains(where: { $0.state == .unknown }) else {
                throw ADBError.commandFailed("ADB 设备列表不完整，请刷新后重试")
            }
        }
        return devices
    }

    // A serial may survive a reconnect. A bound command must stay on the original transport.
    private static func target(_ serial: String, _ transportId: String?) -> [String] {
        if let transportId, !transportId.isEmpty { return ["-t", transportId] }
        return ["-s", serial]
    }

    public struct ClipboardNoticeState: Sendable {
        fileprivate let user: UInt32
        fileprivate let wasDefault: Bool
    }

    // Android 12+ shows a clipboard access toast for every IME commit sent as a paste.
    // Keep the original setting for this Android user, even if the foreground user changes.
    public func silenceClipboardNotices(on device: ADBDevice) async -> ClipboardNoticeState? {
        let command = """
        [ "$(getprop ro.build.version.sdk)" -ge 31 ] || exit 0
        user=$(am get-current-user) || exit 1
        old=$(settings --user "$user" get secure clipboard_show_access_notifications) || exit 1
        case "$old" in
          null|1) settings --user "$user" put secure clipboard_show_access_notifications 0 && echo "$user $old" ;;
        esac
        """
        guard let result = try? await runner.run(
            args: Self.target(device.serial, device.transportId) + ["shell", command], timeout: 3
        ), result.exitCode == 0 else { return nil }
        let fields = result.stdout.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, let user = UInt32(fields[0]), fields[1] == "null" || fields[1] == "1" else {
            return nil
        }
        return ClipboardNoticeState(user: user, wasDefault: fields[1] == "null")
    }

    public func restoreClipboardNotices(_ state: ClipboardNoticeState, on device: ADBDevice) async {
        let settings = "settings --user \(state.user)"
        let key = "secure clipboard_show_access_notifications"
        let restore = state.wasDefault ? "delete \(key)" : "put \(key) 1"
        let command = """
        if [ "$(\(settings) get \(key))" = 0 ]; then \(settings) \(restore); fi
        """
        _ = try? await runner.run(args: Self.target(device.serial, device.transportId) + ["shell", command], timeout: 3)
    }

    /// Reject missing, empty and incomplete packages before touching an existing device service.
    public func pushServer(serial: String, transportId: String? = nil, localPath: String, remotePath: String,
                           timeout: TimeInterval? = nil) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: localPath), options: .mappedIfSafe)
        guard data.starts(with: [0x50, 0x4b, 0x03, 0x04]),
              data.range(of: Data("classes.dex".utf8)) != nil,
              data.suffix(65_557).range(of: Data([0x50, 0x4b, 0x05, 0x06])) != nil else {
            throw ADBError.pushFailed("scrcpy-server 资源为空或不完整，请检查安装包")
        }
        try await push(serial: serial, transportId: transportId, localPath: localPath, remotePath: remotePath, timeout: timeout)
    }

    /// Pushes a local file to the remote Android device
    public func push(serial: String, transportId: String? = nil, localPath: String, remotePath: String,
                     timeout: TimeInterval? = nil) async throws {
        let result = try await runner.run(args: Self.target(serial, transportId) + ["push", localPath, remotePath],
                                          timeout: timeout)
        guard result.exitCode == 0 else {
            throw ADBError.pushFailed(result.stderr)
        }
    }

    public nonisolated static func mirrorServerPath(id: UUID) -> String {
        "/data/local/tmp/metalcast-\(id.uuidString).jar"
    }

    /// Listing is a short-lived, separate server invocation. Never reuse an active mirror's jar.
    public func listMirrorApps(on device: ADBDevice, serverPath: String) async throws -> [AndroidApp] {
        let target = Self.target(device.serial, device.transportId)
        let sdk = try await runCommand(args: target + ["shell", "getprop", "ro.build.version.sdk"],
                                       timeout: 8, timeoutMessage: "读取 Android 版本超时")
        guard sdk.exitCode == 0, let api = Int(sdk.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ADBError.commandFailed("无法读取 Android 版本，请检查设备连接")
        }
        guard api >= 29 else { throw ADBError.commandFailed("读取应用名称列表需要 Android 10 或更高版本") }
        let result = try await listServerInfo(on: device, serverPath: serverPath, option: "list_apps=true",
                                              timeout: 45, timeoutMessage: "读取应用列表超时，请检查设备并重试")
        guard result.exitCode == 0, result.stdout.contains("List of apps:") else {
            throw ADBError.commandFailed("无法读取可启动的应用，请检查设备授权后重试")
        }
        return AndroidApp.parseList(result.stdout)
    }

    public func listVideoEncoders(on device: ADBDevice, serverPath: String) async throws -> VideoEncoders {
        let result = try await listServerInfo(on: device, serverPath: serverPath, option: "list_encoders=true",
                                              timeout: 5, timeoutMessage: "查询视频编码器超时")
        guard result.exitCode == 0, let encoders = VideoEncoders(listing: result.stdout) else {
            throw ADBError.commandFailed("无法读取设备的视频编码器列表")
        }
        return encoders
    }

    private func listServerInfo(on device: ADBDevice, serverPath: String, option: String,
                                timeout: TimeInterval, timeoutMessage: String) async throws
        -> (exitCode: Int32, stdout: String, stderr: String) {
        let id = UUID()
        let path = Self.mirrorServerPath(id: id)
        let result: (exitCode: Int32, stdout: String, stderr: String)
        do {
            try await pushServer(serial: device.serial, transportId: device.transportId,
                                 localPath: serverPath, remotePath: path, timeout: timeout)
            try Task.checkCancellation()
            result = try await runCommand(
                args: Self.target(device.serial, device.transportId) + ["shell", "CLASSPATH=\(path)", "app_process", "/",
                                "com.genymobile.scrcpy.Server", Self.scrcpyVersion, option],
                timeout: timeout, timeoutMessage: timeoutMessage)
        } catch {
            await Task.detached { try? await self.removeMirrorServer(from: device, id: id) }.value
            throw error
        }
        // Cleanup must also run if the caller was cancelled just after the query returned.
        await Task.detached { try? await self.removeMirrorServer(from: device, id: id) }.value
        return result
    }

    /// scrcpy normally unlinks its classpath on startup. Cover interrupted launches as well.
    public func removeMirrorServer(from device: ADBDevice, id: UUID) async throws {
        let result = try await runCommand(
            args: Self.target(device.serial, device.transportId) + ["shell", "rm", "-f", Self.mirrorServerPath(id: id)],
            timeout: Self.defaultCommandTimeout, timeoutMessage: "清理投屏服务文件超时")
        guard result.exitCode == 0 else { throw ADBError.commandFailed(result.stderr) }
    }

    /// Sets up adb reverse tunnel (e.g. localabstract:scrcpy -> tcp:27183)
    public func reverse(serial: String, transportId: String? = nil, remoteSocket: String, localPort: UInt16) async throws {
        let result = try await runCommand(
            args: Self.target(serial, transportId) + [
                "reverse",
                "localabstract:\(remoteSocket)",
                "tcp:\(localPort)"
            ],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "建立 ADB 反向代理超时"
        )
        guard result.exitCode == 0 else {
            throw ADBError.reverseFailed(result.stderr)
        }
    }

    /// Removes adb reverse tunnel
    public func removeReverse(serial: String, transportId: String? = nil, remoteSocket: String) async throws {
        let result = try await runCommand(
            args: Self.target(serial, transportId) + [
                "reverse", "--remove",
                "localabstract:\(remoteSocket)"
            ],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "移除 ADB 反向代理超时"
        )
        guard result.exitCode == 0 else { throw ADBError.reverseFailed(result.stderr) }
    }

    /// Sets up adb forward tunnel
    public func forward(serial: String, localPort: UInt16, remoteSocket: String) async throws {
        let result = try await runCommand(
            args: [
                "-s", serial, "forward",
                "tcp:\(localPort)",
                "localabstract:\(remoteSocket)"
            ],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "建立 ADB 端口转发超时"
        )
        guard result.exitCode == 0 else {
            throw ADBError.forwardFailed(result.stderr)
        }
    }

    /// Removes adb forward tunnel
    public func removeForward(serial: String, localPort: UInt16) async throws {
        _ = try await runCommand(
            args: [
                "-s", serial, "forward", "--remove",
                "tcp:\(localPort)"
            ],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "移除 ADB 端口转发超时"
        )
    }

    public static func formatEndpointTarget(ip: String, port: Int) -> String {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(":") && !trimmed.hasPrefix("[") {
            return "[\(trimmed)]:\(port)"
        }
        return "\(trimmed):\(port)"
    }

    /// Connects to a device via Wi-Fi IP and Port
    public func connectWifi(
        ip: String,
        port: Int = 5555,
        timeout: TimeInterval = ADBManager.wifiConnectTimeout
    ) async throws -> Bool {
        let target = Self.formatEndpointTarget(ip: ip, port: port)

        // Clear any stale offline/unauthorized transport first so `adb connect` does not short-circuit
        // with "already connected to <target>" on a dead transport.
        if let existing = (try? await getDevices())?.first(where: { $0.serial == target }) {
            if existing.state == .device {
                return true
            }
            try? await disconnectWifi(ip: ip, port: port)
        }

        let result: (exitCode: Int32, stdout: String, stderr: String)
        do {
            result = try await runCommand(
                args: ["connect", target],
                timeout: timeout,
                timeoutMessage: "连接 \(target) 超时，请确认手机与 Mac 处于同一 Wi-Fi 局域网且未被 VPN/代理隔离"
            )
        } catch {
            // `adb connect` leaves a zombie `offline` transport in the server if killed mid-handshake.
            // Run cleanup in an uncancelled detached task so caller cancellation does not skip `adb disconnect`.
            await Task.detached { [self] in
                try? await self.disconnectWifi(ip: ip, port: port)
            }.value
            throw error
        }

        let combined = "\(result.stdout)\n\(result.stderr)"
        guard result.exitCode == 0, combined.contains("connected") else {
            return false
        }

        if let matched = (try? await getDevices())?.first(where: { $0.serial == target }) {
            switch matched.state {
            case .device:
                return true
            case .unauthorized:
                throw ADBError.commandFailed("无线设备 \(target) 尚未授权调试，请在手机上点击「允许调试」")
            default:
                try? await disconnectWifi(ip: ip, port: port)
                return false
            }
        }

        return false
    }

    /// Disconnects a Wi-Fi device
    public func disconnectWifi(ip: String, port: Int = 5555) async throws {
        let target = Self.formatEndpointTarget(ip: ip, port: port)
        let result = try await runCommand(
            args: ["disconnect", target],
            timeout: 3.0,
            timeoutMessage: "断开无线设备 \(target) 超时"
        )
        guard result.exitCode == 0 else {
            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            throw ADBError.commandFailed("断开 \(target) 失败，\(detail)")
        }
    }

    /// Discovers nearby wireless ADB devices via mDNS services
    public func getMdnsServices() async throws -> [DiscoveredWirelessDevice] {
        let result = try await runCommand(
            args: ["mdns", "services"],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "扫描局域网无线调试广播超时"
        )
        guard result.exitCode == 0 else {
            throw ADBError.commandFailed(result.stderr.isEmpty ? "无法搜索附近设备" : result.stderr)
        }

        var list: [DiscoveredWirelessDevice] = []
        var seenIds = Set<String>()
        let lines = result.stdout.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("List of discovered") {
                continue
            }
            let tabParts = trimmed
                .split(separator: "\t", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let parts: [String]
            if tabParts.count >= 3 {
                parts = tabParts
            } else {
                parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            }
            guard parts.count >= 3 else { continue }
            let name = parts[0]
            let type = parts[1]
            let addr = parts[2]
            let deviceId = "\(name)_\(type)_\(addr)"
            guard seenIds.insert(deviceId).inserted else { continue }
            let device = DiscoveredWirelessDevice(
                id: deviceId,
                name: name,
                serviceType: type,
                address: addr
            )
            list.append(device)
        }
        return list
    }

    public struct ADBPairResult: Sendable, Equatable {
        public let success: Bool
        public let message: String
        public let pairedGuid: String?

        public init(success: Bool, message: String, pairedGuid: String? = nil) {
            self.success = success
            self.message = message
            self.pairedGuid = pairedGuid
        }
    }

    /// Extracts the ADB pairing GUID from `adb pair` output, e.g. `Successfully paired to ... [guid=adb-xxx-yyy]`.
    public static func parsePairingGuid(from output: String) -> String? {
        let pattern = #"\[guid=([^\]]+)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output) else {
            return nil
        }
        let guid = String(output[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return guid.isEmpty ? nil : guid
    }

    public static func normalizedPairingCode(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count == 6, trimmed.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return trimmed
    }

    /// Pairs with an Android 11+ wireless debugging device using IP, pairing port, and pairing code.
    public func pairDeviceDetailed(ip: String, port: Int, code: String) async throws -> ADBPairResult {
        let target = Self.formatEndpointTarget(ip: ip, port: port)
        return try await pairDeviceDetailed(address: target, code: code)
    }

    /// Pairs with an Android 11+ wireless debugging device using `host:port` and a 6-digit code.
    public func pairDeviceDetailed(address: String, code: String) async throws -> ADBPairResult {
        let normalizedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedAddress.isEmpty, let normalizedCode = Self.normalizedPairingCode(code) else {
            return ADBPairResult(success: false, message: "请输入有效的配对地址与 6 位数字配对码")
        }

        let result = try await runCommand(
            args: ["pair", normalizedAddress, normalizedCode],
            timeout: Self.wifiPairTimeout,
            timeoutMessage: "无线配对超时，请检查配对地址与 6 位配对码是否有效"
        )
        let combined = [result.stdout, result.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let isSuccess = result.exitCode == 0 && combined.localizedCaseInsensitiveContains("Successfully paired")
        let guid = isSuccess ? Self.parsePairingGuid(from: combined) : nil
        return ADBPairResult(success: isSuccess, message: combined, pairedGuid: guid)
    }

    /// Pairs with an Android 11+ wireless debugging device using a 6-digit code
    public func pairDevice(address: String, code: String) async throws -> (success: Bool, message: String) {
        let res = try await pairDeviceDetailed(address: address, code: code)
        return (res.success, res.message)
    }

    /// Enables TCP/IP debugging on a currently connected USB device
    public func enableTcpip(serial: String, transportId: String? = nil, port: Int = 5555) async throws -> Bool {
        let result = try await runCommand(
            args: Self.target(serial, transportId) + ["tcpip", "\(port)"],
            timeout: Self.tcpipCommandTimeout,
            timeoutMessage: "开启设备 tcpip \(port) 超时，请检查 USB 连接与调试授权"
        )
        return result.exitCode == 0
    }

    /// Retrieves the device's local Wi-Fi IPv4 address
    public func getDeviceWifiIP(serial: String, transportId: String? = nil) async throws -> String? {
        // Try method 1: ip -f inet addr show wlan0
        let res1 = try await runCommand(
            args: Self.target(serial, transportId) + ["shell", "ip -f inet addr show wlan0"],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "获取手机 Wi-Fi IP 超时，请检查 USB 连接状态"
        )
        if res1.exitCode == 0 {
            let pattern = #"inet\s+(\d+\.\d+\.\d+\.\d+)"#
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: res1.stdout, range: NSRange(res1.stdout.startIndex..., in: res1.stdout)),
               let range = Range(match.range(at: 1), in: res1.stdout) {
                return String(res1.stdout[range])
            }
        }

        // Try method 2: getprop dhcp.wlan0.ipaddress
        let res2 = try await runCommand(
            args: Self.target(serial, transportId) + ["shell", "getprop dhcp.wlan0.ipaddress"],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "获取手机 Wi-Fi IP 超时，请检查 USB 连接状态"
        )
        if res2.exitCode == 0 {
            let ip2 = res2.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ip2.isEmpty && ip2.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil {
                return ip2
            }
        }

        // Try method 3: ip route (prefer wlan interfaces over cellular/VPN)
        let res3 = try await runCommand(
            args: Self.target(serial, transportId) + ["shell", "ip route"],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "获取手机 Wi-Fi IP 超时，请检查 USB 连接状态"
        )
        if res3.exitCode == 0 {
            let pattern3 = #"src\s+(\d+\.\d+\.\d+\.\d+)"#
            if let regex = try? NSRegularExpression(pattern: pattern3) {
                let routeLines = res3.stdout.components(separatedBy: .newlines)
                let orderedLines = routeLines.filter { $0.contains("wlan") } + routeLines.filter { !$0.contains("wlan") }
                for line in orderedLines {
                    if let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                       let range = Range(match.range(at: 1), in: line) {
                        return String(line[range])
                    }
                }
            }
        }

        return nil
    }

    /// One-click helper: switches a USB device to Wi-Fi connection seamlessly
    public func switchToWireless(serial: String, transportId: String? = nil, port: Int = 5555,
                                 willSwitch: (@MainActor @Sendable (String) throws -> Void)? = nil) async throws -> String {
        guard let ip = try await getDeviceWifiIP(serial: serial, transportId: transportId) else {
            throw NSError(domain: "MetalCast", code: -1, userInfo: [NSLocalizedDescriptionKey: "未能获取手机当前 Wi-Fi IP 地址，请确认手机已连入与 Mac 相同的 Wi-Fi 局域网"])
        }

        // The tracker can publish the new transport before "adb connect" returns.
        try await willSwitch?(Self.formatEndpointTarget(ip: ip, port: port))
        try Task.checkCancellation()
        let tcpipSuccess = try await enableTcpip(serial: serial, transportId: transportId, port: port)
        guard tcpipSuccess else {
            throw NSError(domain: "MetalCast", code: -2, userInfo: [NSLocalizedDescriptionKey: "执行 adb tcpip \(port) 失败，请确保 USB 调试已授权"])
        }

        // Wait for ADB daemon on device to restart in TCP mode (with bounded timeout & retry)
        var connected = false
        var lastError: Error?
        for attempt in 1...3 {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: attempt == 1 ? 1_200_000_000 : 1_000_000_000)
            try Task.checkCancellation()

            print("🔄 [ADBManager] 尝试连接无线设备 \(ip):\(port) (第 \(attempt)/3 次)...")
            do {
                if try await connectWifi(ip: ip, port: port, timeout: Self.wifiSwitchConnectTimeout) {
                    connected = true
                    break
                }
            } catch is CancellationError {
                await Task.detached { [self] in
                    try? await self.disconnectWifi(ip: ip, port: port)
                }.value
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        guard connected else {
            try? await disconnectWifi(ip: ip, port: port)
            let detail = lastError.map { "（\($0.localizedDescription)）" } ?? ""
            throw NSError(domain: "MetalCast", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法连接无线设备 \(ip):\(port)\(detail)，请检查手机是否与 Mac 处于同一 Wi-Fi 子网并允许无线访问"])
        }

        return ip
    }

    /// Computes the next locked rotation (`0` = portrait, `1` = landscape 90°) for a toggle action.
    public static func nextLockedRotation(
        isCurrentlyLandscape: Bool,
        lastRequestedRotation: Int?
    ) -> Int {
        if let last = lastRequestedRotation {
            let targetWasLandscape = (last == 1 || last == 3)
            if targetWasLandscape != isCurrentlyLandscape {
                return targetWasLandscape ? 0 : 1
            }
        }
        return isCurrentlyLandscape ? 0 : 1
    }

    /// Disables auto-rotate and locks display rotation (`0` = 0°, `1` = 90°, `2` = 180°, `3` = 270°).
    public func setLockedDeviceRotation(serial: String, transportId: String? = nil, rotation: Int) async throws {
        let normalized = ((rotation % 4) + 4) % 4
        let wmResult = try await runCommand(
            args: Self.target(serial, transportId) + ["shell", "wm", "user-rotation", "lock", "\(normalized)"],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "切换手机屏幕方向超时"
        )
        let wmOutput = "\(wmResult.stdout)\n\(wmResult.stderr)".lowercased()
        if wmResult.exitCode == 0 && !wmOutput.contains("error") && !wmOutput.contains("unknown command") {
            return
        }

        let fallbackResult = try await runCommand(
            args: Self.target(serial, transportId) + [
                "shell",
                "settings put system accelerometer_rotation 0 && settings put system user_rotation \(normalized)"
            ],
            timeout: Self.defaultCommandTimeout,
            timeoutMessage: "切换手机屏幕方向超时"
        )
        guard fallbackResult.exitCode == 0 else {
            let detail = fallbackResult.stderr.isEmpty ? fallbackResult.stdout : fallbackResult.stderr
            throw ADBError.commandFailed(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Bind even serial-only callers to a concrete transport before choosing a user.
    func installDevice(serial: String, transportId: String?) async throws -> ADBDevice {
        if let transportId, !transportId.isEmpty {
            return ADBDevice(serial: serial, state: .device, transportId: transportId)
        }
        let matches = try await getDevices().filter { $0.serial == serial && $0.state == .device }
        guard matches.count == 1, let match = matches.first else { throw ADBError.commandFailed("无法确认安装设备") }
        return match
    }

    public func activeAppUser(on device: ADBDevice) async throws -> Int {
        let target = try await installDevice(serial: device.serial, transportId: device.transportId)
        return try await currentAppUser(target)
    }

    public func installApk(serial: String, transportId: String? = nil, apkPath: String, user: Int? = nil) async throws {
        let device = try await installDevice(serial: serial, transportId: transportId)
        let target: Int
        if let user { target = user } else { target = try await currentAppUser(device) }
        try await changePackage(.install(URL(fileURLWithPath: apkPath)), on: device, user: target)
    }

    /// Builds the argument vector passed to `adb` for launching `scrcpy-server`.
    public static func buildServerArgs(
        serial: String,
        transportId: String? = nil,
        serverRemotePath: String = "/data/local/tmp/scrcpy-server.jar",
        version: String = ADBManager.scrcpyVersion,
        maxSize: UInt16 = 0,
        bitRate: UInt32 = 16_000_000,
        maxFps: UInt16 = 120,
        tunnelForward: Bool = false,
        control: Bool = true,
        powerOn: Bool = true,
        audio: Bool = true,
        audioCodec: String = "raw",
        audioSource: String = "output",
        audioDup: Bool = false,
        videoCodec: String = "h264",
        stayAwake: Bool = true,
        powerOffOnClose: Bool = false,
        showTouches: Bool = false,
        clipboardAutosync: Bool = true,
        captureOrientation: String? = nil,
        displayID: Int = 0,
        serverCopy: (source: UUID, destination: UUID)? = nil,
        scid: UInt32? = nil
    ) -> [String] {
        var args = Self.target(serial, transportId) + ["shell"]
        // scrcpy unlinks its classpath. Only copy between session-owned UUID paths.
        let classpath: String
        if let serverCopy {
            classpath = Self.mirrorServerPath(id: serverCopy.destination)
            args += ["cp", Self.mirrorServerPath(id: serverCopy.source), classpath, "&&"]
        } else {
            classpath = serverRemotePath
        }
        args += [
            "CLASSPATH=\(classpath)",
            "app_process", "/",
            "com.genymobile.scrcpy.Server",
            version,
            "video_bit_rate=\(bitRate)",
            "video_codec=\(videoCodec)",
            "audio=\(audio)",
            "control=\(control)",
            "log_level=info"
        ]

        if audio {
            args.append("audio_codec=\(audioCodec)")
            if audioDup && audioSource != "mic" {
                args.append("audio_source=playback")
                args.append("audio_dup=true")
            } else if audioSource != "output" {
                args.append("audio_source=\(audioSource)")
            }
        }

        if !powerOn { args.append("power_on=false") }
        if control {
            args.append("stay_awake=\(stayAwake)")
            if powerOffOnClose {
                args.append("power_off_on_close=true")
            }
            if showTouches {
                args.append("show_touches=true")
            }
            if !clipboardAutosync {
                args.append("clipboard_autosync=false")
            }
        }

        if let captureOrientation, !captureOrientation.isEmpty {
            args.append("capture_orientation=\(captureOrientation)")
        }

        if displayID > 0 { args.append("display_id=\(displayID)") }
        if let scid = scid {
            let hexScid = String(format: "%08x", scid)
            args.append("scid=\(hexScid)")
        }

        if maxSize > 0 {
            args.append("max_size=\(maxSize)")
        }
        if maxFps > 0 {
            args.append("max_fps=\(maxFps)")
        }
        if tunnelForward {
            args.append("tunnel_forward=true")
        }

        return args
    }

    /// Launches the scrcpy-server on device using app_process
    public func executeServer(
        serial: String,
        transportId: String? = nil,
        serverRemotePath: String = "/data/local/tmp/scrcpy-server.jar",
        version: String = ADBManager.scrcpyVersion,
        maxSize: UInt16 = 0,
        bitRate: UInt32 = 16_000_000,
        maxFps: UInt16 = 120,
        tunnelForward: Bool = false,
        control: Bool = true,
        powerOn: Bool = true,
        audio: Bool = true,
        audioCodec: String = "raw",
        audioSource: String = "output",
        audioDup: Bool = false,
        videoCodec: String = "h264",
        stayAwake: Bool = true,
        powerOffOnClose: Bool = false,
        showTouches: Bool = false,
        clipboardAutosync: Bool = true,
        captureOrientation: String? = nil,
        displayID: Int = 0,
        serverCopy: (source: UUID, destination: UUID)? = nil,
        scid: UInt32? = nil,
        onExit: (@Sendable (Int32) -> Void)? = nil,
        onLog: (@Sendable (String) -> Void)? = nil
    ) throws -> Process {
        try Task.checkCancellation()
        let args = Self.buildServerArgs(
            serial: serial,
            transportId: transportId,
            serverRemotePath: serverRemotePath,
            version: version,
            maxSize: maxSize,
            bitRate: bitRate,
            maxFps: maxFps,
            tunnelForward: tunnelForward,
            control: control,
            powerOn: powerOn,
            audio: audio,
            audioCodec: audioCodec,
            audioSource: audioSource,
            audioDup: audioDup,
            videoCodec: videoCodec,
            stayAwake: stayAwake,
            powerOffOnClose: powerOffOnClose,
            showTouches: showTouches,
            clipboardAutosync: clipboardAutosync,
            captureOrientation: captureOrientation,
            displayID: displayID,
            serverCopy: serverCopy,
            scid: scid
        )

        return try runner.spawn(args: args, onExit: onExit, onOutput: onLog)
    }
}

public enum ADBError: LocalizedError, Sendable {
    case appUserChanged
    case commandFailed(String)
    case pushFailed(String)
    case reverseFailed(String)
    case forwardFailed(String)

    public var errorDescription: String? {
        switch self {
        case .appUserChanged: return "Android 用户已切换，已取消操作并请求刷新应用列表"
        case .commandFailed(let msg): return "ADB 命令执行失败: \(msg)"
        case .pushFailed(let msg): return "ADB 推送文件失败: \(msg)"
        case .reverseFailed(let msg): return "ADB 反向代理失败: \(msg)"
        case .forwardFailed(let msg): return "ADB 端口转发失败: \(msg)"
        }
    }
}
