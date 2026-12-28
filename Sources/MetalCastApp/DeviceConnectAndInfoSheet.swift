import MetalCastCore
import SwiftUI

struct AddDeviceState {
    enum Tab { case nearby, manualIP, pairCode, usbToWifi }

    var tab: Tab = .nearby {
        didSet {
            if oldValue != tab { result = nil }
        }
    }
    var connectInput = WirelessEndpointInput(host: "", port: WirelessEndpointSnapshot.defaultConnectPort)
    var pairInput = WirelessEndpointInput(host: "", port: "") {
        didSet {
            // Splitting a pasted host:port into two fields keeps the same endpoint.
            if let endpoint = pairInput.endpoint, endpoint == oldValue.endpoint { return }
            if pairInput.host != oldValue.host || pairInput.port != oldValue.port { pairingCode = "" }
        }
    }
    var pairingCode = ""
    var pairedHost: String?
    var result: SessionManager.WirelessConnectionResult?

    init(target: DiscoveredWirelessDevice? = nil) {
        guard let target else { return }
        select(target)
    }

    mutating func select(_ target: DiscoveredWirelessDevice) {
        guard let endpoint = WirelessEndpoint(address: target.address) else {
            result = .failed("设备地址无效，请重新搜索。")
            return
        }
        let input = WirelessEndpointInput(host: endpoint.ip, port: String(endpoint.port))
        if target.isPairing {
            tab = .pairCode
            pairInput = input
            pairingCode = ""
        } else {
            tab = .manualIP
            connectInput = input
            pairedHost = nil
        }
    }

    mutating func finishPairing(_ outcome: SessionManager.WirelessPairOutcome) {
        if outcome.didPair { pairingCode = "" }
        switch outcome {
        case .failed(let message):
            result = .failed(message)
        case .pairedOnly(_, let host, _):
            // The pairing port cannot be used as the wireless debugging port.
            tab = .manualIP
            pairedHost = host
            connectInput = WirelessEndpointInput(host: host, port: "")
            result = nil
        case .pairedAndConnected(_, let target):
            result = .connected(target)
        }
    }

    @MainActor
    func connectedDevice(in session: SessionManager) -> ADBDevice? {
        guard case .connected(let target) = result else { return nil }
        return session.resolve(target)
    }
}

enum DeviceHelpState {
    case hidden, hovering, pinned

    mutating func hover(_ inside: Bool) {
        if self != .pinned { self = inside ? .hovering : .hidden }
    }

    mutating func toggle() {
        self = self == .pinned ? .hidden : .pinned
    }
}

@MainActor
final class DeviceWindowActions: ObservableObject {
    @Published var help = DeviceHelpState.hidden
    @Published private(set) var progress: String?
    private var task: Task<Void, Never>?
    private var closed = false

    func start(_ message: String, operation: @escaping @MainActor () async -> Void) {
        guard !closed, task == nil else { return }
        progress = message
        task = Task { [weak self] in
            defer {
                self?.task = nil
                self?.progress = nil
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func close() {
        closed = true
        task?.cancel()
    }
}

private struct DeviceHelpPreference: PreferenceKey {
    struct Hint {
        let message: String
        let anchor: Anchor<CGRect>
    }

    static var defaultValue: Hint? { nil }

    static func reduce(value: inout Hint?, nextValue: () -> Hint?) {
        value = nextValue() ?? value
    }
}

private struct DeviceHelpIcon: View {
    let message: String
    @Binding var state: DeviceHelpState
    private var visible: Bool { state != .hidden }

    var body: some View {
        Button { state.toggle() } label: {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(visible ? MCTheme.accent : MCTheme.textSecondary)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { state.hover($0) }
        .onDisappear { if visible { state = .hidden } }
        .accessibilityLabel("操作说明")
        .accessibilityHint(message)
        .anchorPreference(key: DeviceHelpPreference.self, value: .bounds) { bounds in
            visible ? .init(message: message, anchor: bounds) : nil
        }
    }
}

struct AddDeviceSheet: View {
    static let windowSize = NSSize(width: 580, height: 260)

    @ObservedObject var session: SessionManager
    @ObservedObject var actions: DeviceWindowActions
    let dismiss: () -> Void
    let onManageDevice: (ADBDevice) -> Void
    @State private var form: AddDeviceState
    @State private var initialTarget: DiscoveredWirelessDevice?

    init(session: SessionManager, actions: DeviceWindowActions, target: DiscoveredWirelessDevice? = nil,
         dismiss: @escaping () -> Void, onManageDevice: @escaping (ADBDevice) -> Void) {
        self.dismiss = dismiss
        self.session = session
        self.actions = actions
        self.onManageDevice = onManageDevice
        _form = State(initialValue: AddDeviceState(target: target))
        _initialTarget = State(initialValue: target)
    }

    private var usbDevices: [ADBDevice] {
        session.devices.filter { !$0.isWifi && $0.state == .device }
    }

    private var showingEmptyState: Bool {
        form.tab == .nearby ? session.discoveredWirelessDevices.isEmpty : usbDevices.isEmpty
    }

    private var hasPendingUSBDevice: Bool {
        session.devices.contains { !$0.isWifi && $0.state == .unauthorized }
    }

    var body: some View {
        VStack(spacing: 0) {
            MCDialogHeader(title: "添加设备", close: dismiss, closeShortcut: .cancelAction) {
                if form.tab == .nearby {
                    Button {
                        form.result = nil
                        Task { await session.scanWirelessDevices() }
                    } label: {
                        Label(session.isScanningWireless ? "搜索中…" : "重新搜索", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    .disabled(session.isScanningWireless || actions.progress != nil)
                }
            }

            VStack(spacing: 14) {
                MCSegmentedControl(
                    options: [
                        .init("附近设备 (\(session.discoveredWirelessDevices.count))", value: .nearby),
                        .init("手动输入 IP", value: .manualIP),
                        .init("6 位配对码", value: .pairCode),
                        .init("USB 切无线", value: .usbToWifi)
                    ],
                    selection: $form.tab
                )
                .disabled(actions.progress != nil)

                switch form.tab {
                case .manualIP:
                    endpointForm(pairing: false, input: $form.connectInput)
                case .pairCode:
                    endpointForm(pairing: true, input: $form.pairInput)
                case .nearby, .usbToWifi:
                    GeometryReader { area in
                        ScrollView {
                            Group {
                                if form.tab == .nearby { nearbyTab } else { usbToWifiTab }
                            }
                            .frame(maxWidth: .infinity, minHeight: area.size.height,
                                   alignment: showingEmptyState ? .center : .topLeading)
                            .disabled(actions.progress != nil)
                        }
                        .id(form.tab)
                    }
                    operationStatus
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.cardSurface)
        // Draw above the tab content so ScrollView cannot clip the hint.
        .overlayPreferenceValue(DeviceHelpPreference.self) { hint in
            if let hint {
                GeometryReader { area in
                    let icon = area[hint.anchor]
                    let width: CGFloat = 308
                    let left = min(max(12, icon.midX - width / 2), area.size.width - width - 12)
                    Text(hint.message)
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textPrimary)
                        .lineSpacing(3)
                        .padding(12)
                        .frame(width: width, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(MCTheme.controlWell, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MCTheme.borderStrong))
                        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .frame(height: max(0, icon.minY - 6))
                        .offset(x: left)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: form.tab) { _ in actions.help = .hidden }
        .onAppear {
            guard let target = initialTarget else { return }
            initialTarget = nil
            guard session.discoveredWirelessDevices.contains(target) else {
                form = AddDeviceState()
                form.result = .failed("设备广播已变化，请重新搜索。")
                return
            }
            if !target.isPairing, let endpoint = form.connectInput.endpoint {
                connect(endpoint, tls: target.isTlsConnect)
            }
        }
    }

    private func emptyState<Action: View>(
        icon: String, title: String, message: String, warning: Bool = false,
        @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(warning ? MCTheme.warning : MCTheme.accent)
                .frame(width: 36, height: 36)
                .background(warning ? MCTheme.warningSoft : MCTheme.accentSoft, in: Circle())
            HStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                DeviceHelpIcon(message: message, state: $actions.help)
            }
            action()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var nearbyTab: some View {
        if session.discoveredWirelessDevices.isEmpty {
            let failed = session.wirelessScanFailed
            emptyState(
                icon: failed ? "wifi.exclamationmark" : "wifi",
                title: session.isScanningWireless ? "正在搜索附近设备…" : (failed ? "搜索附近设备失败" : "暂未发现附近设备"),
                message: failed ? "请检查网络后重新搜索，也可以手动输入 IP 或使用配对码。"
                    : "请将手机和 Mac 连接到同一 Wi-Fi，\n然后在手机的「开发者选项」中开启「无线调试」。",
                warning: failed
            ) {
                Button("使用 6 位配对码") { form.tab = .pairCode }
                    .buttonStyle(MCButtonStyle(.primary))
            }
        } else {
            VStack(spacing: 8) {
                ForEach(session.discoveredWirelessDevices) { item in
                    deviceRow(item.displayName, subtitle: item.address, icon: "wifi") {
                        Button(item.isPairing ? "配对…" : "连接") {
                            if item.isPairing {
                                form.select(item)
                            } else if let endpoint = WirelessEndpoint(address: item.address) {
                                connect(endpoint, tls: item.isTlsConnect)
                            }
                        }
                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                        .disabled(WirelessEndpoint(address: item.address) == nil || session.isScanningWireless)
                    }
                }
            }
        }
    }

    private func endpointForm(pairing: Bool, input: Binding<WirelessEndpointInput>) -> some View {
        let history = session.wirelessEndpointHistory
        let lastHost = pairing ? history.initialPairIP : history.initialConnectIP
        let code = ADBManager.normalizedPairingCode(form.pairingCode)
        let needsPort = !pairing && form.pairedHost == input.wrappedValue.host && form.result == nil
        let instructions = pairing
            ? "在手机「无线调试」中选择「使用配对码配对设备」（Android 11 及以上）。"
            : "支持直接粘贴 IP:端口，IPv6 地址请使用 [地址]:端口。"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                field(pairing ? "配对 IP" : "设备 IP", placeholder: "例如 192.168.1.31", text: input.host, help: instructions)
                field(pairing ? "配对端口" : "调试端口", placeholder: "端口", text: input.port)
                    .frame(width: 112)
                if pairing {
                    field("6 位配对码", placeholder: "6 位数字", text: $form.pairingCode)
                        .frame(width: 124)
                }
            }
            .padding(.top, 4)
            .disabled(actions.progress != nil)

            Spacer(minLength: 8)
            Rectangle().fill(MCTheme.border).frame(height: 1)
            Group {
                if actions.progress != nil || form.connectedDevice(in: session) != nil {
                    operationStatus
                } else {
                    HStack {
                        if let result = form.result {
                            feedback(result)
                        } else if needsPort {
                            formWarning("已配对，尚未连接。请输入手机「无线调试」主页显示的调试端口。")
                        } else if pairing && !form.pairingCode.isEmpty && code == nil {
                            formWarning("配对码必须是 6 位数字。")
                        } else if input.wrappedValue.host.isEmpty && !lastHost.isEmpty {
                            Button {
                                input.wrappedValue = WirelessEndpointInput(host: lastHost, port: pairing ? history.initialPairPort : history.initialConnectPort)
                            } label: {
                                Label("填入上次地址", systemImage: "clock.arrow.circlepath")
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MCTheme.accent)
                        }
                        Spacer()
                        Button {
                            input.wrappedValue.finishEditingHost()
                            guard let endpoint = input.wrappedValue.endpoint else { return }
                            if pairing {
                                guard let code else { return }
                                pair(endpoint, code: code)
                            } else {
                                connect(endpoint)
                            }
                        } label: {
                            Text(pairing ? "配对并连接" : "连接").frame(minWidth: 64)
                        }
                        .buttonStyle(MCButtonStyle(.primary))
                        .fixedSize()
                        .disabled(input.wrappedValue.endpoint == nil || (pairing && (code == nil || session.isPairingWireless)))
                    }
                }
            }
            .frame(minHeight: 30, maxHeight: form.result == nil ? 30 : 44)
            .padding(.top, 12)
        }
        .onChange(of: input.wrappedValue.host) { host in
            if !pairing, host != form.pairedHost { form.pairedHost = nil }
            form.result = nil
        }
        .onChange(of: input.wrappedValue.port) { _ in form.result = nil }
        .onChange(of: form.pairingCode) { _ in
            if pairing && !form.pairingCode.isEmpty { form.result = nil }
        }
    }

    private func formWarning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.system(size: 12))
            .foregroundStyle(MCTheme.warning)
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>, help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                if let help { DeviceHelpIcon(message: help, state: $actions.help) }
            }
            .frame(height: 20)
            TextField(title, text: text, prompt: Text(placeholder).foregroundColor(MCTheme.textTertiary))
                .mcInputField(height: 36)
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private var usbToWifiTab: some View {
        if usbDevices.isEmpty {
            let pending = hasPendingUSBDevice
            emptyState(
                icon: "cable.connector",
                title: pending ? "请在手机上允许 USB 调试" : "暂未检测到 USB 设备",
                message: pending ? "请在手机上允许这台 Mac 进行 USB 调试。"
                    : "请用数据线将手机连接到 Mac，\n然后在手机的「开发者选项」中开启「USB 调试」。",
                warning: pending
            ) {
                Button("重新检测") {
                    form.result = nil
                    actions.start("正在检测 USB 设备…") {
                        await session.refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                    }
                }
                .buttonStyle(MCButtonStyle(.secondary))
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("切换到无线连接后，即可拔掉 USB 数据线。")
                    .font(.system(size: 12))
                    .foregroundStyle(MCTheme.textSecondary)
                if hasPendingUSBDevice {
                    banner("请在手机上允许 USB 调试。", tone: .warning)
                }
                VStack(spacing: 8) {
                    ForEach(usbDevices) { device in
                        deviceRow(device.model ?? "Android 设备", subtitle: device.serial, icon: "cable.connector") {
                            Button("切换到无线") {
                                form.result = nil
                                actions.start("正在切换到无线连接…") {
                                    let result = await session.switchToWireless(device, confirm: confirmWirelessSwitch)
                                    guard !Task.isCancelled else { return }
                                    form.result = result
                                }
                            }
                            .buttonStyle(MCButtonStyle(.primary, compact: true))
                            .disabled(session.isSwitchingWireless || session.packageOperations.contains(device.id)
                                      || session.sessions(for: device).contains { $0.phase == .stopping })
                        }
                    }
                }
            }
        }
    }

    private func deviceRow<Action: View>(_ title: String, subtitle: String, icon: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(MCTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(MCTheme.textSecondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer()
            action().fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
        .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control))
    }

    @ViewBuilder
    private var operationStatus: some View {
        if let progress = actions.progress {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(progress).font(.system(size: 12)).lineLimit(1)
                Spacer()
            }
        } else if let result = form.result {
            feedback(result)
        }
    }

    @ViewBuilder
    private func feedback(_ result: SessionManager.WirelessConnectionResult) -> some View {
        switch result {
        case .failed(let message):
            ViewThatFits(in: .vertical) {
                banner(message, tone: .danger).fixedSize(horizontal: false, vertical: true)
                ScrollView { banner(message, tone: .danger) }
            }
            .frame(maxHeight: 46)
        case .connected(let target):
            let serial = target.device.serial
            if let device = session.resolve(target) {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(MCTheme.success)
                    Text("已连接 \(device.model ?? serial)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if session.preferences.load(for: device).readOnlyMode {
                        Text("只读").font(.caption).foregroundStyle(MCTheme.textSecondary)
                    }
                    Spacer()
                    Button("打开设备并投屏") {
                        guard let live = session.resolve(target) else { return }
                        dismiss()
                        onManageDevice(live)
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                }
            } else {
                banner("设备 \(serial) 当前不在线，请检查连接。", tone: .warning)
            }
        }
    }

    private func banner(_ text: String, tone: MCPillTone) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(tone.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tone.background, in: RoundedRectangle(cornerRadius: MCRadius.control))
    }

    private func connect(_ endpoint: WirelessEndpoint, tls: Bool = false) {
        form.result = nil
        actions.start("正在连接 \(endpoint.ip)…") {
            let result = await session.connectWireless(endpoint, tls: tls)
            guard !Task.isCancelled else { return }
            form.result = result
        }
    }

    private func pair(_ endpoint: WirelessEndpoint, code: String) {
        form.result = nil
        let address = ADBManager.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port)
        actions.start("正在配对并连接…") {
            let outcome = await session.pairAndConnectWirelessDevice(address: address, code: code)
            guard !Task.isCancelled else { return }
            form.finishPairing(outcome)
        }
    }
}

@MainActor
func confirmWirelessSwitch(_ mirrors: [MirrorSession]) -> Bool {
    guard let first = mirrors.first else { return true }
    let names = mirrors.map(\.title).joined(separator: "、")
    let alreadyWireless = first.device.isWifi
    return MCAlert.confirm(
        title: alreadyWireless ? "停止无线投屏并启用设备只读保护？" : "停止 \(mirrors.count) 个窗口并将 \(first.device.deviceDisplayName) 切换到无线连接？",
        symbol: "wifi.exclamationmark",
        tone: .danger,
        details: [
            MCAlertDetailRow(label: "受影响窗口", value: names),
            MCAlertDetailRow(label: "目标设备", value: first.device.deviceDisplayName, tag: first.device.transportBadge)
        ],
        callout: MCAlertCallout(
            tone: .danger,
            text: "投屏、连点和录制都会停止。切换后需重新投屏。"
        ),
        confirmTitle: alreadyWireless ? "停止并启用只读" : "停止并切换",
        destructive: true
    )
}

struct DeviceDetailsSheet: View {
    @ObservedObject var session: SessionManager
    @ObservedObject var actions: DeviceWindowActions
    let device: ADBDevice
    let dismiss: () -> Void
    let onManageDevice: (ADBDevice) -> Void

    private var reconnecting: Bool { actions.progress != nil }
    @State private var reconnectError: String?
    @State private var reconnectedTarget: SessionManager.WirelessTarget?

    private var currentDevice: ADBDevice? {
        if let reconnectedTarget { return session.resolve(reconnectedTarget) }
        return session.devices.first { $0.id == device.id }
    }

    var body: some View {
        let current = currentDevice
        let displayed = current ?? reconnectedTarget?.device ?? device
        let online = current?.state == .device
        let fileReady = online && displayed.transportId?.isEmpty == false

        MCSheetContainer(
            title: "设备详情",
            showBrandMark: true,
            width: 420,
            close: dismiss,
            badge: {
                MCPillBadge(statusText(current?.state), tone: online ? .success : .warning, showDot: online)
            },
            headerActions: {
                EmptyView()
            },
            content: {
                VStack(alignment: .leading, spacing: 14) {
                    MCCard(padding: 0) {
                        VStack(spacing: 0) {
                            infoRow("设备名称", value: displayed.model ?? "Android 设备")
                            divider
                            infoRow("传输通道", value: "\(displayed.isWifi ? "Wi-Fi" : "USB")\(displayed.transportId.map { " · tid:\($0)" } ?? "")", mono: true)
                            divider
                            infoRow("ADB 序列号", value: displayed.serial, mono: true)
                            if online {
                                divider
                                infoRow("双开引擎", value: cloneEngineText(for: session.cachedCatalog(for: displayed)))
                                divider
                                infoRow("文件服务", value: fileReady ? "可用" : "缺少 transport_id", success: fileReady)
                            }
                        }
                    }

                    if !online {
                        if reconnecting {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在重新连接…").font(.system(size: 12))
                            }
                        } else if let reconnectError {
                            Text(reconnectError)
                                .font(.system(size: 12))
                                .foregroundStyle(MCTheme.danger)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(MCTheme.dangerSoft, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                        } else if current?.state == .unauthorized {
                            Text("请在手机上允许调试。")
                                .font(.system(size: 12))
                                .foregroundStyle(MCTheme.textSecondary)
                        } else if current == nil || current?.state == .offline {
                            Text(displayed.isWifi ? "请确认手机与 Mac 在同一网络，并已开启无线调试。" : "请重新插入 USB 数据线并允许调试。")
                                .font(.system(size: 12))
                                .foregroundStyle(MCTheme.textSecondary)
                        }
                    }
                }
            },
            footerLeading: {
                Text("Esc 关闭")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textTertiary)
            },
            footerTrailing: {
                Button("关闭") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))
                if let current, online {
                    Button("打开设备并投屏") {
                        guard let live = currentDevice, live.id == current.id, live.state == .device else { return }
                        dismiss()
                        onManageDevice(live)
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                } else if current == nil || current?.state == .offline || current?.state == .unauthorized {
                    let canReconnect = displayed.isWifi && current?.state != .unauthorized
                    Button(canReconnect ? "重新连接" : "刷新状态") {
                        reconnect(displayed, wireless: canReconnect)
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(reconnecting)
                }
            }
        )
    }

    private func reconnect(_ target: ADBDevice, wireless: Bool) {
        reconnectError = nil
        actions.start("正在重新连接…") {
            guard wireless else {
                await session.refreshDevices(updateStatusMessage: false, includeWirelessScan: false)
                guard !Task.isCancelled else { return }
                reconnectedTarget = session.wirelessTarget(serial: target.serial)
                return
            }
            let endpoint = await session.reconnectEndpoint(serial: target.serial)
            guard !Task.isCancelled else { return }
            guard let endpoint else {
                reconnectError = "未找到这台设备的无线调试地址，请检查手机后重试。"
                return
            }
            let result = await session.connectWireless(endpoint)
            guard !Task.isCancelled else { return }
            switch result {
            case .failed(let message): reconnectError = message
            case .connected(let target): reconnectedTarget = target
            }
        }
    }

    private func statusText(_ state: ADBDevice.DeviceState?) -> String {
        switch state {
        case .device: return "已连接"
        case .unauthorized: return "待授权"
        case .offline: return "离线"
        case .recovery: return "恢复模式"
        case .bootloader: return "引导模式"
        case .unknown: return "未知状态"
        case nil: return "已断开"
        }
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

    private func infoRow(_ label: String, value: String, mono: Bool = false, success: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(MCTheme.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .system(size: 11.5, weight: .semibold, design: .monospaced) : .system(size: 12, weight: .semibold))
                .foregroundStyle(success ? MCTheme.success : MCTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var divider: some View {
        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
    }
}
