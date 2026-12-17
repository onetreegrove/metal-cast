import MetalCastCore
import SwiftUI

enum SettingsConfigMode: Int, CaseIterable, Hashable {
    case fullDevice = 0
    case appMirror = 1
}

struct DeviceSettingsView: View {
    @ObservedObject var session: SessionManager
    let device: ADBDevice
    @Binding var settingsMode: SettingsConfigMode
    @Binding var showingScopeSheet: Bool
    let openApps: () -> Void
    @State private var detectedMuMu = false

    private func confirmStop(_ mirrors: [MirrorSession]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "更改权限需要停止 \(device.mirrorTitle) 的 \(mirrors.count) 个窗口"
        let names = mirrors.map(\.title).joined(separator: "\n")
        alert.informativeText = "\(names)\n连点和录制会结束，虚拟屏内的任务可能丢失。请先保存内容。"
        alert.addButton(withTitle: "停止投屏并更改")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private var full: Binding<MirrorLaunchOptions> {
        Binding(get: { session.options }, set: { session.updateFullOptions($0, for: device, confirm: confirmStop) })
    }

    private var app: Binding<AppMirrorOptions> {
        Binding(get: { session.appOptions }, set: { session.updateAppOptions($0, for: device) })
    }

    private var isMuMu: Bool {
        session.cachedCatalog(for: device).map { $0.profile == .muMu } ?? detectedMuMu
    }

    var body: some View {
        let isAppConfig = settingsMode == .appMirror
        let activePreset = isAppConfig ? session.appOptions.qualityPreset : session.options.qualityPreset
        let hasCustom = isAppConfig ? session.hasCustomAppOptionsForSelectedDevice : session.hasCustomFullOptionsForSelectedDevice

        let dimensionHint: String = {
            if !isAppConfig {
                switch session.options.selectedResolution {
                case 720: return "最长边限制 720 px"
                case 1080: return "最长边限制 1080 px"
                default: return "保持手机主屏原始分辨率"
                }
            } else if isMuMu && session.appOptions.preferMuMuNativeDisplay {
                switch session.appOptions.selectedResolution {
                case 720: return "独立屏长边上限 1280 px"
                case 1080: return "独立屏长边上限 1920 px"
                default: return "保留 MuMu 独立屏原生比例"
                }
            } else {
                switch session.appOptions.selectedResolution {
                case 720: return "虚拟屏 720 × 1280 · 300 dpi"
                case 1080: return "虚拟屏 1080 × 1920 · 420 dpi"
                default: return "沿用设备原生尺寸与密度"
                }
            }
        }()

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    MCSegmentedControl(
                        options: [
                            .init("整机投屏配置", value: SettingsConfigMode.fullDevice),
                            .init("应用投屏配置", value: SettingsConfigMode.appMirror)
                        ],
                        selection: $settingsMode
                    )
                    .frame(width: 248)

                    MCPillBadge(
                        isAppConfig ? "仅本设备 · 应用默认" : "仅本设备 · 整机投屏",
                        tone: .accent
                    )

                    Spacer(minLength: 8)

                    if hasCustom {
                        Button("恢复全局默认") {
                            if isAppConfig {
                                session.updateAppOptions(nil, for: device)
                            } else {
                                session.updateFullOptions(nil, for: device, confirm: confirmStop)
                            }
                        }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    }

                    DefaultQualityLink()
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                }

                // Quality Preset Bar
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("画质方案")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Text("下次连接生效 · 不改动只读或剪贴板权限")
                            .font(.system(size: 11.5))
                            .foregroundColor(MCTheme.accent)
                    }
                    Spacer(minLength: 8)
                    MCSegmentedControl(
                        options: MirrorQualityPreset.allCases.map { .init($0.title, value: $0) },
                        selection: Binding(
                            get: { activePreset },
                            set: { preset in
                                guard preset != .custom else { return }
                                if isAppConfig {
                                    var next = session.appOptions
                                    next.applyPreset(preset)
                                    app.wrappedValue = next
                                } else {
                                    var next = session.options
                                    next.applyPreset(preset)
                                    full.wrappedValue = next
                                }
                            }
                        )
                    )
                    .frame(width: 344)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(MCTheme.accentSoft, in: RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                        .strokeBorder(MCTheme.accentBorder, lineWidth: 1)
                )

                // 2-Column Settings Grid
                HStack(alignment: .top, spacing: 14) {
                    MCCard(padding: 15) {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                Text("画面与视频编码")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(MCTheme.textPrimary)
                                Spacer()
                                MCPillBadge("下次投屏生效", tone: .neutral)
                            }

                            if isAppConfig && isMuMu {
                                labeledSegment("默认屏幕来源") {
                                    MCSegmentedControl(
                                        options: [
                                            .init("优先 MuMu 独立屏", value: true),
                                            .init("scrcpy 虚拟屏", value: false)
                                        ],
                                        selection: app.preferMuMuNativeDisplay
                                    )
                                }
                                Text("两种屏幕都支持跳转。点工具栏「切换应用」可选择其他屏幕上的任务，或切回原应用。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MCTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("画面尺寸")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(MCTheme.textSecondary)
                                    Spacer()
                                    Text(dimensionHint)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(MCTheme.textTertiary)
                                }
                                MCSegmentedControl(
                                    options: [
                                        .init("原生原画", value: UInt16(0)),
                                        .init("1080P 档", value: UInt16(1080)),
                                        .init("720P 档", value: UInt16(720))
                                    ],
                                    selection: isAppConfig ? app.selectedResolution : full.selectedResolution
                                )
                            }

                            labeledSegment("最大帧率（静止画面自动降频省电）") {
                                MCSegmentedControl(
                                    options: [
                                        .init("自适应", value: UInt16(0)),
                                        .init("30 fps", value: UInt16(30)),
                                        .init("60 fps", value: UInt16(60)),
                                        .init("120 fps", value: UInt16(120))
                                    ],
                                    selection: isAppConfig ? app.selectedFps : full.selectedFps
                                )
                            }

                            labeledSegment("目标码率") {
                                MCSegmentedControl(
                                    options: [
                                        .init("8 Mbps", value: UInt32(8_000_000)),
                                        .init("16 Mbps", value: UInt32(16_000_000)),
                                        .init("32 Mbps", value: UInt32(32_000_000))
                                    ],
                                    selection: isAppConfig ? app.selectedBitrate : full.selectedBitrate
                                )
                            }

                            videoEncoding(isAppConfig ? app.selectedCodec : full.selectedCodec)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    MCCard(padding: 15) {
                        if isAppConfig {
                            appIsolationBoundariesCard
                        } else {
                            fullDeviceAdvancedControlsCard
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                HStack {
                    let source = hasCustom ? "本设备已单独设置。" : "当前沿用默认投屏画质。"
                    Text(isAppConfig ? source + "可在「应用管理 → …」为应用和分身单独设置。" : source)
                        .font(.system(size: 11.5))
                        .foregroundColor(MCTheme.textTertiary)
                    Spacer()
                    Button("设置生效范围") {
                        showingScopeSheet = true
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
        .task(id: isAppConfig) {
            guard isAppConfig, session.canManageApps(on: device), session.cachedCatalog(for: device) == nil else { return }
            let result = try? await session.appService.hasMuMuCloner(device)
            if !Task.isCancelled { detectedMuMu = result == true }
        }
    }

    private func videoEncoding(_ requested: Binding<String>) -> some View {
        let available = session.videoEncoders[device.id]
        return labeledSegment("Android 视频编码（Mac 使用 VideoToolbox 解码）") {
            if let available, !available.h264 || !available.h265 {
                if let codec = available.resolved(requested.wrappedValue) {
                    HStack {
                        MCPillBadge(VideoEncoders.name(codec), tone: .accent)
                        Text("此设备的所有画质预设都使用该编码。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MCTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(VideoEncoders.noCompatibleCodec)
                        .font(.system(size: 12)).foregroundStyle(MCTheme.warning)
                }
            } else {
                MCSegmentedControl(
                    options: [
                        .init("H.264（高兼容）", value: "h264"),
                        .init("H.265（省带宽）", value: "h265")
                    ],
                    selection: requested
                )
                if requested.wrappedValue == "h265" {
                    Text("首帧前若 H.265 编码失败，将用 H.264 重试一次。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MCTheme.textSecondary)
                }
            }
        }
    }

    private var appIsolationBoundariesCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("关闭应用投屏窗口时")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(MCTheme.textPrimary)
            MCSegmentedControl(
                options: AppWindowClosePolicy.allCases.map { .init($0.title, value: $0) },
                selection: app.closePolicy
            )
            Text("应用单独设置的关闭方式优先。关闭应用会强制停止该用户下的应用，其他屏幕上的同一应用也会退出，未保存内容可能丢失。")
                .font(.system(size: 11.5))
                .foregroundStyle(session.appOptions.closePolicy == .stopApp ? MCTheme.warning : MCTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            flatSwitchRow(
                title: "允许中文输入与 ⌘V 粘贴",
                description: "保存后立即生效，可为应用或分身单独设置。手动输入或粘贴会覆盖手机剪贴板。",
                isOn: app.allowClipboardPaste
            )
            .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control))

            HStack {
                Text("应用窗口安全与输入边界")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                Spacer()
                MCPillBadge(isMuMu ? "按窗口管理" : "自动隔离", tone: .accent)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("• 应用投屏不转发音频、不自动同步剪贴板、不接管物理屏电源与整机键鼠映射。")
                Text("• 窗口几何与停靠栏布局按「设备 + Android 用户 ID + 包名」分别记忆。")
                Text("• 断线、重连、切换整机投屏或退出 MetalCast 时，不会强制停止应用。")
            }
            .font(.system(size: 12))
            .foregroundColor(MCTheme.textSecondary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
            )

            Spacer(minLength: 8)

            Button {
                openApps()
            } label: {
                HStack {
                    Text("前往「应用管理」设置单个应用")
                    Spacer()
                    Image(systemName: "arrow.right")
                }
            }
            .buttonStyle(MCButtonStyle(.secondary))
        }
    }

    private var fullDeviceAdvancedControlsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("音频、电源与安全权限")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                Spacer()
                MCPillBadge("整机专属", tone: .warning)
            }

            flatInsetGroup {
                flatSwitchRow(
                    title: "低延迟音频转发",
                    description: "将手机媒体与游戏音频通过 Mac 播放",
                    isOn: full.isAudioEnabled
                )
                flatDivider
                flatSwitchRow(
                    title: "手机端保留发声 (Android 13+)",
                    description: "转发系统媒体音频时同时保留手机扬声器外放",
                    isOn: full.audioDuplicate
                )
                .disabled(!session.options.isAudioEnabled || session.options.audioSource == .mic)
                .opacity((!session.options.isAudioEnabled || session.options.audioSource == .mic) ? 0.45 : 1.0)
                flatDivider
                flatSwitchRow(
                    title: "启动后自动物理息屏（省电降温）",
                    description: "保持唤醒，电脑端继续流畅渲染与触控",
                    isOn: full.screenOffOnStart
                )
                .disabled(session.options.readOnlyMode)
                .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                flatDivider
                flatSwitchRow(
                    title: "保持手机常亮 / 关窗自动息屏",
                    description: "投屏期间阻止设备自动休眠锁屏",
                    isOn: full.stayAwake
                )
                .disabled(session.options.readOnlyMode)
                .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                flatDivider
                flatSwitchRow(
                    title: "关闭投屏时自动锁屏息屏",
                    description: "结束整机投屏或关窗时熄灭手机屏幕",
                    isOn: full.powerOffOnClose
                )
                .disabled(session.options.readOnlyMode)
                .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                flatDivider
                flatSwitchRow(
                    title: "默认置顶整机窗口",
                    description: "新开的整机窗口默认置顶，也可在窗口工具栏临时调整",
                    isOn: full.alwaysOnTop
                )
                flatDivider
                flatSwitchRow(
                    title: "显示触摸位置",
                    description: "下次整机投屏时在手机上显示触摸点",
                    isOn: full.showTouches
                )
                .disabled(session.options.readOnlyMode)
                flatDivider
                flatSwitchRow(
                    title: "只读投屏保护模式（变更需停窗确认）",
                    description: "禁用触控、剪贴板、键位与拖放，文件管理仍可用",
                    isOn: full.readOnlyMode
                )
                flatDivider
                flatSwitchRow(
                    title: "双向剪贴板自动同步（变更需停窗确认）",
                    description: "多窗时仅当前焦点窗口拥有同步租约",
                    isOn: full.clipboardSyncEnabled
                )
                .disabled(session.options.readOnlyMode)
                .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                flatDivider
                flatSwitchRow(
                    title: "反转垂直滚轮方向（立即生效）",
                    description: "切换投屏窗口内的垂直滚轮方向",
                    isOn: full.invertScroll
                )
                .disabled(session.options.readOnlyMode)
                .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
            }

            HStack(spacing: 10) {
                labeledSegment("音频来源") {
                    MCSegmentedControl(
                        options: MirrorAudioSource.allCases.map { .init($0.title, value: $0) },
                        selection: full.audioSource
                    )
                }
                .disabled(!session.options.isAudioEnabled)
                .opacity(session.options.isAudioEnabled ? 1.0 : 0.45)

                labeledSegment("右键手势（立即生效）") {
                    MCSegmentedControl(
                        options: MirrorRightClickAction.allCases.map { .init($0.title, value: $0) },
                        selection: full.rightClickAction
                    )
                }
                .disabled(session.options.readOnlyMode)
                .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
            }

            labeledSegment("采集方向锁定") {
                MCSegmentedControl(
                    options: MirrorCaptureOrientation.allCases.map { .init($0.title, value: $0) },
                    selection: full.captureOrientation
                )
            }
        }
    }

    private func labeledSegment<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(MCTheme.textSecondary)
            content()
        }
    }

    private func flatSwitchRow(title: String, description: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(MCTheme.textPrimary)
                Text(description)
                    .font(.system(size: 10.5))
                    .foregroundColor(MCTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
    }

}

private struct DefaultQualityLink: View {
    @EnvironmentObject private var preferences: PreferencesNavigation
    @Environment(\.self) private var environment

    var body: some View {
        Button("默认投屏画质") {
            preferences.selected = .globalDefaults
            if #available(macOS 14, *) {
                environment.openSettings()
            } else {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
    }
}
