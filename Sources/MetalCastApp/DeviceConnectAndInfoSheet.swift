import MetalCastCore
import SwiftUI

/// Exact implementation of `Connect.dc.html` (10 添加与管理设备):
/// Left: 4-tab Wireless Connection workbench (附近广播 / IP 手动连接 / 6 位无线配对 / USB 切无线)
/// Right: Device Identity & Capabilities Inspector card
struct DeviceConnectAndInfoSheet: View {
    enum Tab: Int, CaseIterable, Hashable {
        case nearby = 0
        case manualIP = 1
        case pairCode = 2
        case usbToWifi = 3
    }

    @ObservedObject var session: SessionManager
    let inspectedDevice: ADBDevice?
    var onManageDevice: ((ADBDevice) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var activeTab: Tab
    @State private var connectInput = WirelessEndpointInput(host: "", port: WirelessEndpointSnapshot.defaultConnectPort)
    @State private var pairInput = WirelessEndpointInput(host: "", port: "")
    @State private var pairingCode = ""
    @State private var expandedPairingDeviceID: String?
    @State private var inlinePairingCode = ""
    @State private var feedbackMessage = ""
    @State private var feedbackIsError = false
    @State private var isSubmitting = false

    init(
        session: SessionManager,
        inspectedDevice: ADBDevice? = nil,
        initialTab: Tab = .nearby,
        onManageDevice: ((ADBDevice) -> Void)? = nil
    ) {
        self.session = session
        self.inspectedDevice = inspectedDevice
        self.onManageDevice = onManageDevice
        _activeTab = State(initialValue: initialTab)
    }

    private var targetDevice: ADBDevice? {
        inspectedDevice ?? session.selectedDevice ?? session.devices.first
    }

    private var usbDevices: [ADBDevice] {
        session.devices.filter { !$0.isWifi && $0.state == .device }
    }

    private var unauthorizedDevices: [ADBDevice] {
        session.devices.filter { $0.state == .unauthorized }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            // Left: Main Wireless & Device Connection Card
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    MCBrandMark(size: 24)
                    Text("无线连接与设备管理")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(MCTheme.textPrimary)
                    MCPillBadge(
                        session.isScanningWireless ? "mDNS 自动扫描中" : "mDNS 就绪",
                        tone: .accent,
                        showDot: session.isScanningWireless
                    )
                    Spacer()
                    MCAppearanceSwitcher()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(MCTheme.cardSubtle)

                Rectangle().fill(MCTheme.border).frame(height: 1)

                VStack(alignment: .leading, spacing: 14) {
                    MCSegmentedControl(
                        options: [
                            .init("附近广播 (\(session.discoveredWirelessDevices.count))", value: Tab.nearby),
                            .init("IP 手动连接", value: Tab.manualIP),
                            .init("6 位无线配对", value: Tab.pairCode),
                            .init("USB 切无线", value: Tab.usbToWifi)
                        ],
                        selection: $activeTab
                    )

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            switch activeTab {
                            case .nearby:
                                nearbyTab
                            case .manualIP:
                                manualIPTab
                            case .pairCode:
                                pairCodeTab
                            case .usbToWifi:
                                usbToWifiTab
                            }
                        }
                    }
                    .frame(minHeight: 240, maxHeight: 330)

                    if !feedbackMessage.isEmpty {
                        banner(feedbackMessage, tone: feedbackIsError ? .danger : .success)
                    } else if let pending = unauthorizedDevices.first {
                        banner("\(pending.model ?? pending.serial) 正在等待 USB 调试授权，请在手机弹窗勾选「一律允许」。", tone: .warning)
                    }
                }
                .padding(20)

                Rectangle().fill(MCTheme.border).frame(height: 1)

                HStack {
                    Button {
                        Task { await session.scanWirelessDevices() }
                    } label: {
                        Label("刷新广播", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    .disabled(session.isScanningWireless)

                    Spacer()

                    Button("完成") { dismiss() }
                        .buttonStyle(MCButtonStyle(.primary))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(MCTheme.cardSubtle)
            }
            .frame(width: 580)
            .background(MCTheme.cardSurface)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(MCTheme.borderStrong, lineWidth: 1)
            )

            // Right: Device Identity & Capabilities Inspector Card
            if let device = targetDevice {
                deviceIdentityInspector(for: device)
                    .frame(width: 320)
            }
        }
        .padding(20)
        .background(MCTheme.windowBackground)
        .onAppear {
            let history = session.wirelessEndpointHistory
            if connectInput.host.isEmpty {
                connectInput = WirelessEndpointInput(host: history.initialConnectIP, port: history.initialConnectPort)
            }
            if pairInput.host.isEmpty {
                pairInput = WirelessEndpointInput(host: history.initialPairIP, port: history.initialPairPort)
            }
            Task { await session.scanWirelessDevices() }
        }
    }

    // MARK: - Tab 1: mDNS Nearby Discovery

    private var nearbyTab: some View {
        Group {
            if session.discoveredWirelessDevices.isEmpty {
                MCCard(padding: 24) {
                    VStack(spacing: 8) {
                        Image(systemName: "wifi")
                            .font(.system(size: 24))
                            .foregroundStyle(MCTheme.textTertiary)
                        Text("暂未发现局域网无线调试设备")
                            .font(.system(size: 13, weight: .semibold))
                        Text("请确认手机与 Mac 在同一 Wi-Fi 下，并已在手机「开发者选项 → 无线调试」中开启开关。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MCTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                MCCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(session.discoveredWirelessDevices.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { Rectangle().fill(MCTheme.borderSubtle).frame(height: 1) }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(item.isPairing ? MCTheme.warning : MCTheme.success)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.displayName)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text("\(item.isPairing ? "_adb-tls-pairing" : "_adb-tls-connect") · \(item.address)")
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundStyle(MCTheme.textSecondary)
                                    }
                                    Spacer()
                                    if item.isPairing {
                                        Button(expandedPairingDeviceID == item.id ? "收起" : "输入配对码…") {
                                            if expandedPairingDeviceID == item.id {
                                                expandedPairingDeviceID = nil
                                            } else {
                                                expandedPairingDeviceID = item.id
                                                inlinePairingCode = ""
                                            }
                                        }
                                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                                    } else {
                                        Button("连接") {
                                            connectDiscovered(item)
                                        }
                                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                                        .disabled(isSubmitting)
                                    }
                                }

                                if item.isPairing && expandedPairingDeviceID == item.id {
                                    HStack(spacing: 8) {
                                        TextField("输入 6 位配对码", text: $inlinePairingCode)
                                            .mcInputField(height: 30)
                                        Button("配对并连接") {
                                            pairAndConnect(address: item.address, code: inlinePairingCode)
                                        }
                                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                                        .disabled(inlinePairingCode.trimmingCharacters(in: .whitespaces).count < 6 || isSubmitting)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Manual IP Connect

    private var manualIPTab: some View {
        MCCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("设备 IP 或 IP:端口（支持直接粘贴及 IPv6 [addr]:port）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MCTheme.textSecondary)

                HStack(spacing: 8) {
                    TextField("例如 10.0.0.42 或 10.0.0.42:5555", text: $connectInput.host)
                        .mcInputField(height: 34)
                    TextField("端口", text: $connectInput.port)
                        .mcInputField(height: 34)
                        .frame(width: 90)
                }

                HStack {
                    Button(isSubmitting ? "连接中…" : "发起连接") {
                        connectInput.finishEditingHost()
                        guard let endpoint = connectInput.endpoint else {
                            feedbackIsError = true
                            feedbackMessage = "请输入有效的 IP 地址和端口（1–65535）"
                            return
                        }
                        connectDirect(ip: endpoint.ip, port: endpoint.port)
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                    .disabled(connectInput.endpoint == nil || isSubmitting)
                    Spacer()
                    Text("自动记住最近连接地址")
                        .font(.system(size: 11))
                        .foregroundStyle(MCTheme.textTertiary)
                }
            }
        }
    }

    // MARK: - Tab 3: 6-Digit Wireless Pairing

    private var pairCodeTab: some View {
        MCCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Android 11+ 无线调试配对地址与 6 位配对码")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MCTheme.textSecondary)

                HStack(spacing: 8) {
                    TextField("配对 IP（如 192.168.1.31）", text: $pairInput.host)
                        .mcInputField(height: 34)
                    TextField("配对端口", text: $pairInput.port)
                        .mcInputField(height: 34)
                        .frame(width: 100)
                }

                TextField("6 位 WLAN 配对码", text: $pairingCode)
                    .mcInputField(height: 34)

                Text("配对成功后将自动监听 mDNS 广播并连接无线调试服务。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textSecondary)

                Button(isSubmitting || session.isPairingWireless ? "配对并连接中…" : "配对并自动连接") {
                    pairInput.finishEditingHost()
                    guard let endpoint = pairInput.endpoint else {
                        feedbackIsError = true
                        feedbackMessage = "请输入有效的配对 IP 与端口"
                        return
                    }
                    let target = ADBManager.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port)
                    pairAndConnect(address: target, code: pairingCode)
                }
                .buttonStyle(MCButtonStyle(.primary))
                .disabled(
                    pairInput.endpoint == nil ||
                    pairingCode.trimmingCharacters(in: .whitespaces).count < 6 ||
                    isSubmitting || session.isPairingWireless
                )
            }
        }
    }

    // MARK: - Tab 4: USB to Wireless

    private var usbToWifiTab: some View {
        MCCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("一键切无线（adb tcpip 5555）与同名合并保护")
                    .font(.system(size: 13.5, weight: .bold))
                Text("已通过 USB 连接的设备可一键切无线，自动登记 USB ↔ Wi-Fi 别名映射防止同机重复投屏。")
                    .font(.system(size: 12))
                    .foregroundStyle(MCTheme.textSecondary)

                if usbDevices.isEmpty {
                    Text("当前没有已授权的 USB 有线设备。")
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textTertiary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 8) {
                        ForEach(usbDevices) { dev in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dev.model ?? "Android 设备")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("USB · \(dev.serial)\(dev.transportId.map { " · tid:\($0)" } ?? "")")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(MCTheme.textSecondary)
                                }
                                Spacer()
                                Button(session.switchingSerial == dev.serial ? "切换中…" : "一键切无线") {
                                    Task {
                                        guard await session.requestWirelessSwitch(dev, confirm: confirmWirelessSwitch) else { return }
                                        feedbackIsError = session.statusMessage.contains("失败")
                                        feedbackMessage = session.statusMessage
                                    }
                                }
                                .buttonStyle(MCButtonStyle(.primary, compact: true))
                                .disabled(session.isSwitchingWireless || session.packageOperations.contains(dev.id)
                                          || session.sessions(for: dev).contains { $0.phase == .stopping })
                            }
                            .padding(10)
                            .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Right Inspector: Device Identity & Capabilities

    private func deviceIdentityInspector(for device: ADBDevice) -> some View {
        let catalog = session.cachedCatalog(for: device)
        let isMuMu = catalog?.profile == .muMu
        let fileReady = device.state == .device && device.transportId != nil

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("设备身份与能力识别")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(MCTheme.textPrimary)
                Spacer()
                MCPillBadge(device.state == .device ? "已校验" : device.state.rawValue, tone: device.state == .device ? .success : .warning)
            }

            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    infoRow("设备名称", value: device.model ?? "Android 设备")
                    divider
                    infoRow("传输通道", value: "\(device.isWifi ? "Wi-Fi" : "USB") · \(device.transportId.map { "tid:\($0)" } ?? "无 tid")", mono: true)
                    divider
                    infoRow("ADB 序列号", value: device.serial, mono: true)
                    divider
                    infoRow("应用投屏", value: isMuMu ? "MuMu 独立屏 / 虚拟屏" : "scrcpy 4.1 虚拟屏", accent: true)
                    divider
                    infoRow("双开引擎", value: cloneEngineText(for: catalog))
                    divider
                    infoRow("文件服务", value: fileReady ? "安全原子暂存可用" : "缺少 transport_id", success: fileReady)
                }
            }

            Text("USB 与无线并存时，通过 wirelessAliases 追踪同一实体设备，防止误开冲突会话。")
                .font(.system(size: 11.5))
                .foregroundStyle(MCTheme.textSecondary)
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))

            if let onManageDevice {
                Button {
                    onManageDevice(device)
                    dismiss()
                } label: {
                    HStack {
                        Spacer()
                        Text("前往管理 \(device.model ?? device.serial) →")
                        Spacer()
                    }
                }
                .buttonStyle(MCButtonStyle(.secondary))
            }
        }
        .padding(18)
        .background(MCTheme.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(MCTheme.borderStrong, lineWidth: 1)
        )
    }

    private func cloneEngineText(for catalog: AndroidAppCatalog?) -> String {
        guard let catalog else { return "按需探测（打开应用页识别）" }
        switch catalog.profile {
        case .muMu: return "MuMu 内置分身管理器"
        case .ready: return "工作资料 · Helper 就绪"
        case .needsSetup: return "支持工作资料（待初始化）"
        case .blocked, .unavailable: return "仅主用户空间"
        }
    }

    private func infoRow(_ label: String, value: String, mono: Bool = false, accent: Bool = false, success: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(MCTheme.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .system(size: 11.5, weight: .semibold, design: .monospaced) : .system(size: 12, weight: .semibold))
                .foregroundStyle(success ? MCTheme.success : accent ? MCTheme.accent : MCTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var divider: some View {
        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
    }

    private func banner(_ text: String, tone: MCPillTone) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(tone.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tone.background, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
    }

    // MARK: - Actions

    private func connectDiscovered(_ device: DiscoveredWirelessDevice) {
        isSubmitting = true
        feedbackMessage = ""
        Task {
            defer { isSubmitting = false }
            let ok = await session.connectDiscoveredWirelessDevice(device)
            feedbackIsError = !ok
            feedbackMessage = session.statusMessage
        }
    }

    private func connectDirect(ip: String, port: Int) {
        isSubmitting = true
        feedbackMessage = ""
        Task {
            defer { isSubmitting = false }
            let ok = await session.connectWifi(ip: ip, port: port)
            feedbackIsError = !ok
            feedbackMessage = session.statusMessage
        }
    }

    private func pairAndConnect(address: String, code: String) {
        isSubmitting = true
        feedbackMessage = ""
        Task {
            defer { isSubmitting = false }
            let outcome = await session.pairAndConnectWirelessDevice(address: address, code: code)
            switch outcome {
            case .failed(let msg):
                feedbackIsError = true
                feedbackMessage = msg
            case .pairedOnly(_, _, let msg):
                feedbackIsError = false
                feedbackMessage = msg
            case .pairedAndConnected(_, let target):
                feedbackIsError = false
                feedbackMessage = "配对并自动连接成功：\(target)"
                expandedPairingDeviceID = nil
                inlinePairingCode = ""
                pairingCode = ""
            }
        }
    }
}

@MainActor
func confirmWirelessSwitch(_ mirrors: [MirrorSession]) -> Bool {
    guard let first = mirrors.first else { return true }
    let alert = NSAlert()
    alert.messageText = "停止 \(mirrors.count) 个窗口并将 \(first.device.mirrorTitle) 切换到无线连接？"
    let names = mirrors.map(\.title).joined(separator: "\n")
    alert.informativeText = "\(names)\n投屏、连点和录制都会停止，虚拟屏内未保存的任务可能丢失。切换后需重新投屏。"
    alert.addButton(withTitle: "停止并切换")
    alert.addButton(withTitle: "取消")
    return alert.runModal() == .alertFirstButtonReturn
}
