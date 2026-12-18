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

struct SessionDiagnosticsSheet: View {
    @ObservedObject var mirror: MirrorSession
    @ObservedObject var session = SessionManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingVirtualFallback = false

    private struct PipelineStage: Identifiable {
        let id: Int
        let title: String
        let detail: String
        let tone: MCPillTone
    }

    private enum Probe {
        case checking, unknown, changed
        case result(user: Int, unlocked: Bool?, visible: Bool?)
    }

    @State private var probe = Probe.checking

    private func checkTarget() async {
        while !Task.isCancelled && mirror.isCurrent {
            let display = mirror.displayID
            let next: Probe
            do {
                let info = try await session.appService.inspectProjection(
                    on: mirror.device, app: mirror.foregroundApp, display: display
                )
                next = .result(user: info.user, unlocked: info.unlocked, visible: info.targetVisible)
            } catch ADBError.appUserChanged {
                next = .changed
            } catch {
                next = .unknown
            }
            guard !Task.isCancelled, mirror.isCurrent else { return }
            if display == mirror.displayID { probe = next }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
    }

    private var stages: [PipelineStage] {
        let t = mirror.liveTelemetry
        let online = session.isBound(mirror)
        let active = mirror.isCurrent
        let transport = "\(mirror.device.serial) · \(mirror.device.isWifi ? "Wi-Fi" : "USB")\(mirror.device.transportId.map { " · tid:\($0)" } ?? "")"
        let app = mirror.foregroundApp
        var spaceText = "待检测"
        var spaceTone = MCPillTone.neutral
        var displayText = mirror.displayModeDescription
        if let server = mirror.server {
            displayText += " · scrcpy \(server.version.rawValue)"
            if server.version == .current, let projection = mirror.projection, projection.screen != .muMuNative {
                displayText += " · " + ScrcpyServer.displayName(for: mirror.id)
            }
        }
        var displayTone = MCPillTone.neutral
        switch probe {
        case .checking: spaceText = "检测中…"
        case .changed:
            spaceText = "当前 Android 用户已变化"
            spaceTone = .danger
        case .unknown: spaceText = "无法读取 Android 用户"
        case let .result(user, unlocked, visible):
            if let app {
                spaceText = "\(app.space.badge ?? "原应用") · 用户 \(user)"
                switch unlocked {
                case true:
                    spaceText += " · 已解锁"
                    spaceTone = .success
                case false:
                    spaceText += " · 未解锁或已暂停"
                    spaceTone = .danger
                case nil: spaceText += " · 解锁状态未知"
                }
                switch visible {
                case true:
                    displayText += " · 已匹配"
                    displayTone = .success
                case false:
                    displayText += " · 未匹配到目标"
                    displayTone = .warning
                case nil: displayText += " · 待确认"
                }
            } else {
                spaceText = "当前用户 \(user)"
                spaceTone = .success
            }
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
        else if !mirror.displayLeaseValid { control = ("前台校验未通过，输入已暂停", .warning) }
        else if !mirror.canControl { control = ("已连接，等待输入就绪", .warning) }
        else { control = (mirror.ownsClipboard ? "已连接 · 剪贴板焦点" : "已连接", .success) }

        let inactive = !active || flow == .idle
        let decoded = flow == .flowing || flow == .presenting
        return [
            .init(id: 1, title: "1. ADB 传输通道", detail: online ? transport : "连接已变化", tone: online ? .success : .danger),
            .init(id: 2, title: "2. Android 用户与分身空间", detail: active ? spaceText : "已停止", tone: active ? spaceTone : .neutral),
            .init(id: 3, title: "3. 目标显示屏幕", detail: active ? displayText : "已停止", tone: active ? displayTone : .neutral),
            .init(id: 4, title: "4. VideoToolbox 解码", detail: "\(t.codecName) · \(mirror.decoderLabel) · 收包 \(age(progress.video)) · 解码 \(age(progress.decoded))",
                  tone: inactive ? .neutral : (decoded ? .success : .warning)),
            .init(id: 5, title: "5. Metal 画面呈现", detail: "最近呈现 \(age(progress.presented))",
                  tone: inactive ? .neutral : (flow == .flowing ? .success : .warning)),
            .init(id: 6, title: "6. 控制通道与前台校验", detail: control.0, tone: control.1)
        ]
    }

    private var adviceText: String {
        guard mirror.isCurrent else { return "当前会话已结束，请返回设备页查看连接状态。" }
        switch probe {
        case .changed: return "Android 用户发生变化，请重新确认设备和应用实例。"
        case .result(_, false, _): return "请在设备上启用并解锁分身空间，再检查连接。"
        case .result(_, _, false): return "未在目标屏幕匹配到此应用，请检查应用是否切到后台或其他屏幕。"
        default: break
        }
        if mirror.hasControlChannel && !mirror.displayLeaseValid {
            return "MuMu 前台校验暂未通过，输入已暂停。请确认目标应用是否仍在对应副屏。"
        }
        switch mirror.frameProgress.state(at: .now) {
        case .waiting: return "尚未收到视频数据。请检查连接，必要时仅重连当前窗口。"
        case .idle: return "近期没有新视频数据，静止画面也可能出现这种情况。操作设备后若仍无变化，请检查连接。"
        case .decoding: return "近期收到视频数据，尚未检测到对应解码输出。可尝试降低画质或更换编码。"
        case .presenting: return "近期有解码输出，尚未检测到画面呈现。请先确认窗口可见且未最小化。"
        case .flowing: break
        }
        if mirror.options.readOnlyMode { return "画面正在更新。只读模式已关闭输入，如需控制请修改设备设置。" }
        if !mirror.canControl { return "画面正在更新，控制通道或应用尚未就绪。" }
        return "近期已收到、解码并呈现视频帧。请结合上方检测结果确认目标屏幕与输入状态。"
    }

    private var canFallbackToVirtual: Bool {
        mirror.projection?.screen == .muMuNative && mirror.isCurrent
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MCBrandMark(size: 24)
                Text("单窗管线连接诊断")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(MCTheme.textPrimary)
                MCPillBadge("仅作用于此窗口", tone: .neutral)
                Spacer()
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
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(mirror.projection == nil ? MCTheme.controlWell : MCTheme.accentSoft)
                        Image(systemName: mirror.projection == nil ? "iphone" : "rectangle.on.rectangle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(mirror.projection == nil ? MCTheme.textPrimary : MCTheme.accent)
                    }
                    .frame(width: 38, height: 38)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(mirror.visibleAppTitle ?? "\(mirror.device.model ?? "Android") · 整机主屏")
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

                if mirror.isDesktop {
                    DesktopRuntimeView(network: mirror.desktopRoot.desktopNetwork, resources: session.desktopResources,
                                       root: mirror.desktopRoot, wifi: mirror.device.isWifi)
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
                                    .lineLimit(stage.id == 3 ? 2 : 1)
                                    .help(stage.detail)
                                    .truncationMode(.middle)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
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

                if confirmingVirtualFallback {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(MCTheme.warning)
                        Text("切换至 scrcpy 虚拟屏可能迁移当前应用任务，关闭虚拟屏窗口时将释放其中任务；请先保存数据。")
                            .font(.system(size: 12))
                            .foregroundStyle(MCTheme.warning)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                            .fill(MCTheme.warningSoft)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                            .strokeBorder(MCTheme.warning.opacity(0.35), lineWidth: 1)
                    )
                }
            }
            .padding(20)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            HStack(spacing: 10) {
                Button("显示窗口") {
                    mirror.focus()
                    dismiss()
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
                .disabled(!mirror.isStreaming)

                Spacer()

                if confirmingVirtualFallback {
                    Button("取消") { confirmingVirtualFallback = false }
                        .buttonStyle(MCButtonStyle(.secondary))
                    Button("确认切换虚拟屏") {
                        session.reconnectSingleSession(mirror, fallbackToVirtualDisplay: true)
                        dismiss()
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                    .disabled(!canFallbackToVirtual)
                } else {
                    if canFallbackToVirtual {
                        Button("回退至虚拟屏…") { confirmingVirtualFallback = true }
                            .buttonStyle(MCButtonStyle(.secondary))
                    }
                    Button("仅重连此窗口") {
                        if mirror.projection != nil {
                            let alert = NSAlert()
                            alert.messageText = mirror.isDesktop ? "重新创建远程桌面？" : "仅重连此应用窗口？"
                            alert.informativeText = "虚拟屏会重新创建，未保存的内容可能丢失。取消将保留已保存的设置。"
                            alert.addButton(withTitle: "取消")
                            alert.addButton(withTitle: "重新投屏")
                            guard alert.runModal() == .alertSecondButtonReturn, mirror.isCurrent else { return }
                        }
                        session.reconnectSingleSession(mirror, fallbackToVirtualDisplay: false)
                        dismiss()
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                    .disabled(!mirror.isCurrent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(MCTheme.cardSubtle)
        }
        .task(id: mirror.foregroundApp?.id) {
            probe = .checking
            await checkTarget()
        }
        .frame(width: 640)
        .background(MCTheme.windowBackground)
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
