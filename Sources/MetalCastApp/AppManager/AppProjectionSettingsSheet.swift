import AppKit
import MetalCastCore
import SwiftUI

@MainActor
struct AppProjectionSettingsSheet: View {
    let app: AndroidApp
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AppMirrorOverrides
    @State private var original: AppMirrorOverrides
    @State private var error = ""
    @State private var generation: UInt64?
    @State private var installation: MuMuInstallation?
    @State private var profileSerial: UInt64?

    init(app: AndroidApp, model: AppManagerModel, session: SessionManager) {
        self.app = app
        self.model = model
        self.session = session
        _generation = State(initialValue: session.generation)
        _installation = State(initialValue: model.catalog?.muMuInstallations[app.id])
        _profileSerial = State(initialValue: model.catalog?.profileSerials[app.space.user])
        let saved = session.overrides(for: app, on: model.device)
        _draft = State(initialValue: saved)
        _original = State(initialValue: saved)
    }

    private var device: ADBDevice { model.device }
    private var base: AppMirrorOptions { session.appOptions(for: device) }
    private var effective: AppMirrorOptions { draft.applying(to: base) }
    private var isMuMu: Bool { model.catalog?.profile == .muMu }
    private var mirror: MirrorSession? { session.session(for: device, app: app) }
    private var encoders: VideoEncoders? { session.videoEncoders[device.id] }
    private var unavailable: Bool {
        !model.canChange || model.catalog?.isUnavailable(app) != false || generation != session.generation
    }
    private var preview: String {
        var value = effective
        if let encoders {
            guard let resolved = encoders.resolved(value.selectedCodec) else { return "无可用的视频编码器" }
            value.selectedCodec = resolved
        }
        return value.shortSummary
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("应用投屏设置").font(.system(size: 17, weight: .bold))
                    Text("\(app.title) · \(device.mirrorTitle)" + (isMuMu && app.space.badge != nil ? "" : " · 用户 \(app.space.user)"))
                        .font(.system(size: 12)).foregroundStyle(MCTheme.textSecondary)
                        .lineLimit(1).truncationMode(.middle).help(app.packageName)
                }
                Spacer()
                MCPillBadge(draft.isEmpty ? "跟随设备" : "独立配置", tone: draft.isEmpty ? .neutral : .accent)
            }
            .padding(20)
            .background(MCTheme.cardSubtle)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("只保存为此应用设置的项目。其余项目会跟随设备设置，原应用与分身各自独立。")
                        .font(.system(size: 12)).foregroundStyle(MCTheme.textSecondary)
                    videoSettings
                    MCCard(padding: 12) {
                        VStack(spacing: 8) {
                            if isMuMu {
                                option("屏幕来源", $draft.nativeDisplay, base.preferMuMuNativeDisplay, [true, false]) {
                                    $0 ? "MuMu 独立屏" : "scrcpy 虚拟屏"
                                }
                                Divider()
                            }
                            option("中文输入与 ⌘V 粘贴", $draft.allowClipboardPaste,
                                   base.allowClipboardPaste, [true, false]) { $0 ? "开启" : "关闭" }
                            if effective.allowClipboardPaste {
                                Text("手动输入或粘贴会覆盖手机剪贴板，不会自动同步。")
                                    .font(.system(size: 11.5)).foregroundStyle(MCTheme.warning)
                            }
                            Divider()
                            option("关闭投屏窗口时", $draft.closePolicy, base.closePolicy,
                                   AppWindowClosePolicy.allCases) { $0.title }
                            if effective.closePolicy == .stopApp {
                                Text("关闭窗口将强制停止该用户下的应用，其他屏幕上的同一应用也会退出。")
                                    .font(.system(size: 11.5)).foregroundStyle(MCTheme.warning)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("下次投屏  \(preview)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        if let notice = encoders?.notice(for: effective.selectedCodec) {
                            Text(notice).foregroundStyle(MCTheme.warning)
                        }
                        if isMuMu && effective.preferMuMuNativeDisplay {
                            Text("独立屏仅限制编码尺寸，游戏的渲染分辨率由模拟器决定。")
                        }
                        Text("输入和关闭设置保存后立即生效。画质和屏幕来源在下次投屏或重连时生效。")
                        if !error.isEmpty { Text(error).foregroundStyle(MCTheme.danger) }
                    }
                    .font(.system(size: 11.5)).foregroundStyle(MCTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            Divider()
            HStack(spacing: 10) {
                Button("恢复设备默认") { draft = .init() }
                    .buttonStyle(MCButtonStyle(.ghost)).disabled(draft.isEmpty)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(MCButtonStyle(.secondary))
                Button("保存") { save(launch: false) }
                    .buttonStyle(MCButtonStyle(.secondary)).disabled(unavailable)
                Button(mirror == nil ? "保存并投屏" : "保存并重新投屏…") { save(launch: true) }
                    .buttonStyle(MCButtonStyle(.primary))
                    .disabled(unavailable || !session.canRequestApp(on: device) || mirror?.isStreaming == false)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(MCTheme.cardSubtle)
        }
        .frame(width: 560, height: 610)
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.windowBackground)
        .task {
            if session.cachedCatalog(for: device) == nil { model.refresh() }
            await session.detectVideoEncoders(for: device)
        }
    }

    private var videoSettings: some View {
        MCCard(padding: 12) {
            VStack(spacing: 8) {
                HStack {
                    Text("画质预设").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    ForEach(MirrorQualityPreset.allCases.filter { $0 != .custom }) { preset in
                        Button(preset.title) { draft.applyPreset(preset) }
                            .buttonStyle(MCButtonStyle(effective.qualityPreset == preset ? .primary : .secondary,
                                                       compact: true))
                            .help(preset.summary(for: encoders))
                    }
                }
                Divider()
                option("画面尺寸", $draft.resolution, base.selectedResolution, [720, 1080, 0]) {
                    $0 == 0 ? "原生" : "\($0)P"
                }
                option("最大帧率", $draft.fps, base.selectedFps, [30, 60, 120, 0]) {
                    $0 == 0 ? "自适应" : "\($0) fps"
                }
                option("目标码率", $draft.bitrate, base.selectedBitrate, [8_000_000, 16_000_000, 32_000_000]) {
                    "\($0 / 1_000_000) Mbps"
                }
                option("视频编码", $draft.codec, base.selectedCodec, ["h264", "h265"], disabled: { codec in
                    guard let encoders else { return false }
                    return encoders.resolved(codec) != codec
                }, label: VideoEncoders.name)
            }
        }
    }

    private func option<Value: Hashable>(_ title: String, _ selection: Binding<Value?>, _ inherited: Value,
                                         _ choices: [Value], disabled: @escaping (Value) -> Bool = { _ in false },
                                         label: @escaping (Value) -> String) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5, weight: .medium))
            Spacer()
            Picker(title, selection: selection) {
                Text("跟随设备 · \(label(inherited))").tag(Value?.none)
                Divider()
                ForEach(choices, id: \.self) { value in
                    Text(label(value)).tag(Optional(value)).disabled(disabled(value))
                }
            }
            .labelsHidden().frame(width: 222, alignment: .trailing)
        }
    }

    private func save(launch: Bool) {
        let current = mirror
        if launch, current != nil {
            let alert = NSAlert()
            alert.messageText = "重新投屏「\(app.title)」？"
            alert.informativeText = "只重连此窗口。虚拟屏任务可能重新加载，未保存的内容可能丢失。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "保存并重新投屏")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        guard !unavailable, (!launch || (mirror === current && current?.isStreaming != false)),
              original == session.overrides(for: app, on: device),
              installation == model.catalog?.muMuInstallations[app.id],
              profileSerial == model.catalog?.profileSerials[app.space.user],
              session.saveOverrides(draft, for: app, on: device, expectedGeneration: generation) else {
            error = "应用、设置或连接已变化，请刷新应用列表后重新打开设置。"
            return
        }
        original = draft
        if launch {
            if let current {
                session.reconnectSingleSession(current)
            } else {
                guard model.launch(app) else {
                    error = "设置已保存，投屏未启动。"
                    return
                }
            }
        }
        dismiss()
    }
}
