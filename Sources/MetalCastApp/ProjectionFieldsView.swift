import MetalCastCore
import SwiftUI

/// Used by the profile library and per-device full-screen settings.
/// The editor writes just the touched key, even when choosing the inherited value.
struct ProjectionFieldsView: View {
    let base: ProjectionValues
    @Binding var patch: ProjectionValues
    var source: String?
    var protected = false
    var encoders: VideoEncoders?
    var usesMuMuPacing = false
    var wireless = false
    @State private var group = 0
    @ObservedObject private var keys = KeyMapManager.shared

    private var values: ProjectionValues { base.merging(patch) }
    private var readOnly: Bool { protected || values.readOnly == true }
    private let groups = ["画质", "显示与窗口", "输入与行为", "声音与电源"]

    var body: some View {
        VStack(spacing: 12) {
            MCSegmentedControl(options: groups.indices.map { .init(groups[$0], value: $0) }, selection: $group)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch group {
                    case 1: display
                    case 2: input
                    case 3: audio
                    default: quality
                    }
                    if let error = values.validationError {
                        Text(error).font(.caption).foregroundStyle(MCTheme.warning)
                    }
                }
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.id(group)
        }
    }

    private func value<T>(_ key: WritableKeyPath<ProjectionValues, T?>, _ fallback: T) -> Binding<T> {
        Binding(get: { patch[keyPath: key] ?? base[keyPath: key] ?? fallback },
                set: { patch[keyPath: key] = $0 })
    }

    private func row<T, Content: View>(_ title: String, _ path: WritableKeyPath<ProjectionValues, T?>,
                                     disabled: Bool = false, @ViewBuilder control: () -> Content) -> some View {
        let local = patch[keyPath: path] != nil
        let origin = source ?? ""
        return HStack(spacing: 7) {
            Text(title).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            control().disabled(disabled).controlSize(.small)
            if source != nil {
                Button {
                    patch[keyPath: path] = local ? nil : base[keyPath: path]
                } label: {
                    HStack(spacing: 3) {
                        Text(local ? "单独" : origin).lineLimit(1)
                        Image(systemName: local ? "arrow.uturn.backward" : "pin")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(local ? MCTheme.accent : MCTheme.textTertiary)
                    .frame(width: 53, height: 23).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!local && disabled)
                .help(local ? "恢复跟随 · \(origin)" : "固定当前值，后续不跟随\(origin)变化")
                .accessibilityLabel(title + (local ? "恢复跟随" : "固定当前值"))
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 39)
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<ProjectionValues, Bool?>, disabled: Bool = false) -> some View {
        row(title, path, disabled: disabled) { Toggle(title, isOn: value(path, false)).labelsHidden().toggleStyle(.switch) }
    }

    private func choices<T: Hashable>(_ title: String, _ path: WritableKeyPath<ProjectionValues, T?>,
                                        _ items: [T], disabled: Bool = false, name: @escaping (T) -> String) -> some View {
        row(title, path, disabled: disabled) {
            Picker(title, selection: value(path, items[0])) {
                ForEach(items, id: \.self) { item in Text(name(item)).tag(item) }
            }.labelsHidden().frame(width: 155)
        }
    }

    private func number<T: BinaryInteger>(_ title: String, _ path: WritableKeyPath<ProjectionValues, T?>, _ unit: String,
                                          _ suggestions: [T], disabled: Bool = false) -> some View {
        row(title, path, disabled: disabled) {
            let binding = value(path, suggestions[0])
            TextField(title, text: Binding(get: { String(binding.wrappedValue) }, set: {
                if let n = Int($0.isEmpty ? "0" : $0), let parsed = T(exactly: n) { binding.wrappedValue = parsed }
            }))
            .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 78)
            Text(unit).frame(width: 32, alignment: .leading).foregroundStyle(MCTheme.textSecondary)
            Menu {
                ForEach(suggestions, id: \.self) { item in
                    Button(item == 0 ? "不限" : String(item) + " " + unit) { binding.wrappedValue = item }
                }
            } label: { Image(systemName: "chevron.down") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func note(_ text: String, warning: Bool = false) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(warning ? MCTheme.warning : MCTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        MCCard(padding: 0) { VStack(spacing: 0) { content() } }
    }

    @ViewBuilder private var quality: some View {
        card {
            number("编码长边上限", \.edge, "px", [0, 720, 960, 1080, 1280, 1920, 2560, 3840])
            Divider()
            number("最大帧率", \.fps, "fps", [0, 15, 24, 30, 60, 90, 120, 144])
            Divider()
            row("目标码率", \.bitrate) {
                TextField("码率", value: Binding(get: { Double(values.bitrate ?? 0) / 1_000_000 },
                    set: { patch.bitrate = UInt32((max(0, min(201, $0)) * 1_000_000).rounded()) }),
                          format: .number.precision(.fractionLength(0...3)))
                    .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 78)
                Text("Mbps").foregroundStyle(MCTheme.textSecondary)
            }
            Divider()
            choices("视频编码", \.codec, ["auto", "h264", "h265"], name: VideoEncoders.name)
        }
        if usesMuMuPacing {
            let limits = ProjectionValues.full(values.fullOptions().muMuBudget)
            note("按当前设置，下次 MuMu 投屏上限为 \(limits.fpsTitle) · \(limits.rateTitle)。负载过高时会自动降低，不会改写方案。")
        } else if wireless {
            let limits = ProjectionValues.full(values.fullOptions().wirelessBudget)
            note("Android 10 及以上的无线投屏会根据帧回执调整画质，上限为 \(limits.fpsTitle) · \(limits.rateTitle)。下次投屏生效，兼容模式除外。")
        } else {
            note("长边或帧率填 0 表示不限。编码参数在下次投屏时生效，设备临时回退不会改写方案。")
        }
        if let encoders, let hint = encoders.notice(for: values.codec ?? "auto") { note(hint, warning: true) }
    }

    @ViewBuilder private var display: some View {
        card { choices("采集方向", \.orientation, MirrorCaptureOrientation.allCases, name: { $0.title }) }
        card {
            toggle("默认置顶", \.top)
            Divider()
            choices("初始窗口模式", \.windowMode, InitialWindowMode.allCases, name: { $0.rawValue })
            Divider()
            row("初始窗口大小", \.window) {
                let selection = value(\.window, .remembered)
                if case let .width(w) = selection.wrappedValue {
                    TextField("宽度", value: Binding(get: { w }, set: { selection.wrappedValue = .width($0) }),
                              format: .number.grouping(.never)).frame(width: 58)
                    Text("pt")
                }
                Menu(windowLabel) {
                    Button("记忆上次") { selection.wrappedValue = .remembered }
                    Button("自适应") { selection.wrappedValue = .adaptive }
                    ForEach([360, 480, 640], id: \.self) { n in Button("\(n) pt") { selection.wrappedValue = .width(n) } }
                    Button("指定宽度…") { selection.wrappedValue = .width(420) }
                }.fixedSize()
            }
            Divider()
            choices("初始位置", \.position, InitialPosition.allCases, name: { $0.rawValue })
            Divider()
            choices("工具栏位置", \.dock, InitialDock.allCases, name: { $0.rawValue })
            Divider()
            choices("工具栏显示", \.toolbar, InitialToolbar.allCases, name: { $0.rawValue })
        }
        note("下次开窗生效。「记忆上次」按设备保留上次使用的模式。沉浸模式会在投屏画面就绪后自动进入，按 ⌘⇧F 可退出。")
    }

    private var windowLabel: String {
        switch values.window {
        case .width: return "指定宽度"
        case .adaptive: return "自适应"
        default: return "记忆上次"
        }
    }

    @ViewBuilder private var input: some View {
        card {
            toggle("只读模式", \.readOnly)
            Divider()
            toggle("双向剪贴板同步", \.sync, disabled: readOnly)
            Divider()
            toggle("键鼠映射", \.keyMap, disabled: readOnly)
            Divider()
            row("默认键位", \.preset, disabled: readOnly || values.keyMap != true) {
                Picker("默认键位", selection: value(\.preset, "")) {
                    if let current = values.preset, !keys.availablePresets.contains(where: { $0.id == current }) {
                        Text("键位不可用").tag(current)
                    }
                    ForEach(keys.availablePresets, id: \.id) { item in Text(item.displayName).tag(item.id) }
                }.labelsHidden().frame(width: 155)
            }
            Divider()
            choices("右键行为", \.right, MirrorRightClickAction.allCases,
                    disabled: readOnly, name: { $0 == .ignore ? "忽略" : $0.title })
            Divider()
            toggle("反转滚轮", \.invert, disabled: readOnly)
        }
        note(ProjectionImpact.readOnlyNotice + "更改控制通道需确认停止受影响的投屏。")
    }

    @ViewBuilder private var audio: some View {
        card {
            toggle("音频转发", \.audio)
            Divider()
            choices("音频来源", \.audioSource, MirrorAudioSource.allCases, disabled: values.audio != true, name: { $0.title })
            Divider()
            toggle("手机端保留发声", \.duplicate, disabled: values.audio != true || values.audioSource == .mic)
            Divider()
            row("默认播放音量", \.volume, disabled: values.audio != true) {
                Slider(value: value(\.volume, 1), in: 0...1, step: 0.01).frame(width: 110)
                Text("\(Int(((values.volume ?? 1) * 100).rounded()))%").monospacedDigit().frame(width: 40)
            }
        }
        if values.audioSource == .mic { note("麦克风会采集手机周围的声音。", warning: true) }
        card {
            toggle("启动时物理息屏", \.screenOff, disabled: readOnly)
            Divider()
            toggle("保持唤醒", \.awake, disabled: readOnly)
            Divider()
            toggle("关窗时息屏", \.powerOff, disabled: readOnly)
            Divider()
            toggle("显示触摸位置", \.touches, disabled: readOnly)
        }
        note("下次投屏生效。手机端保留发声需要设备支持。关窗息屏不保证锁屏。")
    }
}
