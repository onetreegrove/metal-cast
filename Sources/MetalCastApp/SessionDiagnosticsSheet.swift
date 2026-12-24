import MetalCastCore
import SwiftUI

struct FrameProgress {
    let video: ContinuousClock.Instant?
    let decoded: ContinuousClock.Instant?
    let presented: ContinuousClock.Instant?

    enum State { case waiting, idle, decoding, presenting, flowing }

    func state(at now: ContinuousClock.Instant) -> State {
        guard let video else { return .waiting }
        // scrcpy can legitimately stop emitting frames on a static screen.
        let cutoff = now - .seconds(3)
        guard video >= cutoff else { return .idle }
        guard let decoded, decoded >= cutoff else { return .decoding }
        guard let presented, presented >= cutoff else { return .presenting }
        return .flowing
    }
}

/// The stream samples once per second. Empty windows on a static screen
/// count towards idle time but do not dilute decoder or active FPS averages.
struct StreamHistory {
    private(set) var samples = [LiveStreamTelemetry]()

    mutating func add(_ value: LiveStreamTelemetry) {
        if samples.count == 60 { samples.removeFirst() }
        samples.append(value)
    }

    var summary: String {
        let active = samples.filter { $0.fps > 0 }
        guard !active.isEmpty else { return "等待新画面，静止画面可能暂停送帧" }
        let fps = active.reduce(0.0) { $0 + $1.fps } / Double(active.count)
        let peak = samples.map(\.bitrateMbps).max() ?? 0
        let worst = active.map(\.decodeLatencyMs).max() ?? 0
        return String(format: "有画面更新 %d/%d 秒  ·  平均 %.1f fps  ·  峰值 %.2f Mbps  ·  最高平均解码 %.1f ms",
                      active.count, samples.count, fps, peak, worst)
    }
}

struct SessionDiagnosticsSheet: View {
    @ObservedObject var mirror: MirrorSession
    @ObservedObject var session = SessionManager.shared
    @Environment(\.dismiss) private var dismiss

    private struct PipelineStage: Identifiable {
        let id: Int
        let title: String
        let detail: String
        let tone: MCPillTone
    }

    private enum Probe {
        case checking, unknown
        case user(Int)
    }

    @State private var probe = Probe.checking

    private func checkTarget() async {
        while !Task.isCancelled && mirror.isCurrent {
            let next: Probe
            if let user = try? await session.appService.activeAppUser(on: mirror.device) {
                next = .user(user)
            } else {
                next = .unknown
            }
            guard !Task.isCancelled, mirror.isCurrent else { return }
            probe = next
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
    }

    private var stages: [PipelineStage] {
        let t = mirror.liveTelemetry
        let online = session.isBound(mirror)
        let active = mirror.isCurrent
        let transport = "\(mirror.device.serial) · \(mirror.device.isWifi ? "Wi-Fi" : "USB")\(mirror.device.transportId.map { " · tid:\($0)" } ?? "")"
        var spaceText = "待检测"
        var spaceTone = MCPillTone.neutral
        switch probe {
        case .checking: spaceText = "检测中…"
        case .unknown: spaceText = "无法读取 Android 用户"
        case .user(let user):
            spaceText = "当前用户 \(user)"
            spaceTone = .success
        }

        let now = ContinuousClock.now
        let progress = mirror.frameProgress
        let flow = progress.state(at: now)
        func age(_ time: ContinuousClock.Instant?) -> String {
            guard let time else { return "暂无记录" }
            let seconds = time.duration(to: now).components.seconds
            return seconds < 1 ? "刚刚" : "\(seconds) 秒前"
        }
        let control: (String, MCPillTone)
        if !active { control = ("已停止", .neutral) }
        else if mirror.options.readOnlyMode { control = ("只读模式，控制已关闭", .neutral) }
        else if !mirror.hasControlChannel { control = ("等待控制握手…", .warning) }
        else if !mirror.canControl { control = ("已连接，等待输入就绪", .warning) }
        else { control = (mirror.ownsClipboard ? "已连接 · 剪贴板焦点" : "已连接", .success) }

        let display = mirror.displayID == 0 ? "主屏幕" : "MuMu 应用屏"
        let limits = mirror.usesMuMuPacing || mirror.usesWirelessPacing
            ? " · 自适应上限 \(mirror.options.selectedFps) fps / \(Double(mirror.options.selectedBitrate) / 1_000_000) Mbps"
            : ""
        let wireless = mirror.usesWirelessPacing ? mirror.connection?.wirelessReport : nil
        let delay = wireless.map { " · 回执峰值 \($0.peakAckMs) ms · 待确认 \($0.outstanding) 帧" } ?? ""
        let target = wireless.map { " · 无线自适应 \($0.fpsLimit) fps / \(ProjectionValues(bitrate: UInt32($0.bitrate)).rateTitle)" } ?? limits
        let inactive = !active || flow == .idle
        let decoded = flow == .flowing || flow == .presenting
        return [
            .init(id: 1, title: "1. ADB 传输通道", detail: online ? transport + delay : "连接已变化",
                  tone: !online ? .danger : (!inactive && (wireless?.peakAckMs ?? 0) >= 250 ? .warning : .success)),
            .init(id: 2, title: "2. Android 用户空间", detail: active ? spaceText : "已停止", tone: active ? spaceTone : .neutral),
            .init(id: 3, title: "3. 目标显示屏幕", detail: active ? "\(display) #\(mirror.displayID)\(target)" : "已停止", tone: .neutral),
            .init(id: 4, title: "4. VideoToolbox 解码", detail: "\(t.codecName) · 收包 \(age(progress.video)) · 解码 \(age(progress.decoded))",
                  tone: inactive ? .neutral : (decoded ? .success : .warning)),
            .init(id: 5, title: "5. Metal 画面呈现", detail: "最近呈现 \(age(progress.presented))",
                  tone: inactive ? .neutral : (flow == .flowing ? .success : .warning)),
            .init(id: 6, title: "6. 控制通道状态", detail: control.0, tone: control.1)
        ]
    }

    private var adviceText: String {
        guard mirror.isCurrent else { return "当前会话已结束，请返回设备页查看连接状态。" }
        switch mirror.frameProgress.state(at: .now) {
        case .waiting: return "尚未收到视频数据。请检查连接，必要时仅重连当前窗口。"
        case .idle: return "近期没有新视频数据，静止画面也可能出现这种情况。操作设备后若仍无变化，请检查连接。"
        case .decoding: return "近期收到视频数据，尚未检测到对应解码输出。可尝试降低画质或更换编码。"
        case .presenting: return "近期有解码输出，尚未检测到画面呈现。请先确认窗口可见且未最小化。"
        case .flowing: break
        }
        if let report = mirror.connection?.wirelessReport {
            let rate = mirror.liveTelemetry.bitrateMbps.formatted(.number.precision(.fractionLength(2)))
            let audio = mirror.connection?.audioCodec.map { " · 音频 " + $0.rawValue } ?? ""
            return "视频实收 \(rate) Mbps\(audio)。帧回执包含采集、编码、传输和客户端处理。" +
                (report.peakAckMs >= 250 ? " 当前延迟较高，建议靠近路由器或改用 USB。" : "")
        }
        if mirror.options.readOnlyMode { return "画面正在更新。只读模式已关闭输入，如需控制请修改设备设置。" }
        if !mirror.canControl { return "画面正在更新，控制通道尚未就绪。" }
        return "近期已收到、解码并呈现视频帧，控制通道已就绪。"
    }

    var body: some View {
        MCSheetContainer(
            title: "单窗管线连接诊断",
            showBrandMark: true,
            width: 640,
            bodyPadding: 20,
            close: { dismiss() },
            badge: {
                MCPillBadge("仅作用于此窗口", tone: .neutral)
            },
            headerActions: {
                EmptyView()
            },
            content: {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(MCTheme.controlWell)
                            Image(systemName: "iphone")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(MCTheme.textPrimary)
                        }
                        .frame(width: 38, height: 38)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(mirror.device.model ?? "Android") · \(mirror.displayID == 0 ? "主屏" : "MuMu 应用屏")")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(MCTheme.textPrimary)
                            Text("\(mirror.device.mirrorTitle) · \(mirror.device.serial)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MCTheme.textSecondary)
                        }

                        Spacer()

                        MCPillBadge(
                            mirror.phase.rawValue,
                            tone: mirror.isStreaming ? .success : .warning,
                            showDot: mirror.isStreaming
                        )
                    }

                    if let notice = mirror.codecNotice {
                        Label(notice, systemImage: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(MCTheme.accent)
                    }

                    MCCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                                if index > 0 {
                                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                                }
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(dotColor(for: stage.tone))
                                        .frame(width: 8, height: 8)
                                    Text(stage.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(MCTheme.textPrimary)
                                    Spacer(minLength: 10)
                                    Text(stage.detail)
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(textColor(for: stage.tone))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("最近一分钟 · 解码帧率")
                            .font(.system(size: 12, weight: .semibold))
                        let history = mirror.telemetryHistory
                        Canvas { context, size in
                            let step = size.width / 60
                            let ceiling = max(1, history.samples.map(\.fps).max() ?? 0)
                            for (index, sample) in history.samples.enumerated() {
                                let height = max(1, sample.fps / ceiling * size.height)
                                let x = CGFloat(60 - history.samples.count + index) * step
                                let bar = CGRect(x: x, y: size.height - height, width: max(1, step - 2), height: height)
                                context.fill(Path(bar), with: .color(sample.fps > 0 ? MCTheme.accent : MCTheme.borderSubtle))
                            }
                        }
                        .frame(height: 24)
                        .accessibilityHidden(true)
                        Text(history.summary)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(MCTheme.textSecondary)
                    }

                    Text(adviceText)
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textSecondary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                                .fill(MCTheme.cardSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                                .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
                        )
                }
            },
            footerLeading: {
                Button("显示窗口") {
                    mirror.focus()
                    dismiss()
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
                .disabled(!mirror.isStreaming)
            },
            footerTrailing: {
                Button("关闭") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))

                Button("仅重连此窗口") {
                    session.reconnectSingleSession(mirror)
                    dismiss()
                }
                .buttonStyle(MCButtonStyle(.primary))
                .disabled(!mirror.isCurrent)
            }
        )
        .task {
            probe = .checking
            await checkTarget()
        }
    }

    private func dotColor(for tone: MCPillTone) -> Color {
        switch tone {
        case .success: return MCTheme.success
        case .warning: return MCTheme.warning
        case .danger: return MCTheme.danger
        case .accent: return MCTheme.accent
        case .neutral: return MCTheme.textTertiary
        }
    }

    private func textColor(for tone: MCPillTone) -> Color {
        switch tone {
        case .success: return MCTheme.success
        case .warning: return MCTheme.warning
        case .danger: return MCTheme.danger
        case .accent: return MCTheme.accent
        case .neutral: return MCTheme.textSecondary
        }
    }
}
