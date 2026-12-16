import AppKit
import MetalCastCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AutoClickPanelController: NSWindowController, NSWindowDelegate {
    let model: AutoClickModel
    init(model: AutoClickModel) {
        self.model = model
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 630),
            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "连点器"
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 400, height: 470)
        panel.contentViewController = NSHostingController(rootView: AutoClickPanelView(model: model))
        super.init(window: panel)
        panel.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    func present(nextTo mirror: NSWindow) {
        guard let panel = window else { return }
        panel.title = "连点器 · \(mirror.title)"
        panel.appearance = AppAppearanceManager.shared.mode.nsAppearance
        model.loadLibraryIfNeeded()
        if panel.parent !== mirror { mirror.addChildWindow(panel, ordered: .above) }
        align(to: mirror)
        panel.makeKeyAndOrderFront(nil)
    }
    func align(to mirror: NSWindow) {
        guard let panel = window, let screen = mirror.screen?.visibleFrame else { return }
        let right = mirror.frame.maxX + 6
        let left = mirror.frame.minX - panel.frame.width - 6
        let x = right + panel.frame.width <= screen.maxX ? right : left
        panel.setFrameTopLeftPoint(
            NSPoint(
                x: max(screen.minX, min(x, screen.maxX - panel.frame.width)),
                y: min(screen.maxY, max(screen.minY + panel.frame.height, mirror.frame.maxY))))
    }
    func windowWillClose(_ notification: Notification) {
        model.endPicking(commit: false)
        if let window { window.parent?.removeChildWindow(window) }
    }
}

private struct AutoClickPanelView: View {
    @ObservedObject var model: AutoClickModel
    @State private var search = ""
    @State private var selectedStep: Int?
    @State private var editingGroup: Int?
    @State private var editGap = 0
    @State private var editedTexts: [Int: String] = [:]
    @State private var editStep: StepEdit?
    @State private var showRunOptions = false

    private struct StepEdit: Identifiable {
        let id = UUID()
        var index: Int?
        let step: ClickStep
    }

    private var steps: [ClickStep] { model.draft.clickTask?.steps ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top Mode Tabs + Live Pill
            HStack(spacing: 8) {
                MCSegmentedControl(
                    options: AutoClickModel.Tab.allCases.map { .init($0.rawValue, value: $0) },
                    selection: $model.tab
                )
                if model.recording {
                    MCPillBadge("录制中", tone: .danger, showDot: true)
                } else if model.running {
                    MCPillBadge(model.paused ? "已暂停" : "运行中", tone: .warning, showDot: !model.paused)
                }
            }

            // Script Name & Save Row
            HStack(spacing: 8) {
                TextField("脚本名称", text: $model.draft.name)
                    .mcInputField(height: 32)
                    .disabled(model.busy)
                Button("保存") { model.save() }
                    .buttonStyle(MCButtonStyle(.secondary, compact: false))
                    .disabled(model.busy)
            }

            // Active Tab Body
            switch model.tab {
            case .steps: taskEditor
            case .record: recorder
            case .library: library
            }

            if model.tab != .library {
                MCCard(padding: 10) {
                    DisclosureGroup(isExpanded: $showRunOptions) {
                        RunOptionsView(options: $model.draft.run, isMacro: model.draft.kind == .macro)
                            .disabled(model.busy)
                            .padding(.top, 6)
                    } label: {
                        HStack {
                            Text("运行参数与定时策略")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                            Spacer()
                            Text("轮间隔 \(model.draft.run.roundGap) ms")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(MCTheme.textTertiary)
                        }
                    }
                }

                // Bottom Run Control Bar
                MCCard(padding: 10) {
                    HStack(spacing: 8) {
                        Button(action: { model.toggleRun() }) {
                            Label(model.running ? "停止" : "开始运行", systemImage: model.running ? "stop.fill" : "play.fill")
                        }
                        .buttonStyle(MCButtonStyle(model.running ? .destructive : .primary, compact: true))
                        .disabled(model.recording)

                        if model.running {
                            Button(model.paused ? "继续" : "暂停") {
                                if model.paused { model.resume() } else { model.pause() }
                            }
                            .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        }

                        Spacer(minLength: 4)

                        Toggle("波纹提示", isOn: $model.showRipple)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))
                            .foregroundColor(MCTheme.textSecondary)

                        Toggle("触控暂停", isOn: $model.pauseOnTouch)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))
                            .foregroundColor(MCTheme.textSecondary)
                    }
                }
            }

            // Status / Feedback Banner
            if model.fileBusy || !model.status.isEmpty || !model.message.isEmpty {
                HStack(spacing: 8) {
                    if model.fileBusy { ProgressView().controlSize(.small) }
                    if !model.status.isEmpty {
                        Text(model.status)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundColor(MCTheme.accent)
                            .monospacedDigit()
                    }
                    if !model.message.isEmpty {
                        Text(model.message)
                            .font(.system(size: 11.5))
                            .foregroundColor(MCTheme.textSecondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous)
                        .fill(MCTheme.cardSubtle)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous)
                        .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
                )
            }
        }
        .padding(14)
        .frame(minWidth: 390, minHeight: 450)
        .background(MCTheme.windowBackground)
        .foregroundColor(MCTheme.textPrimary)
        .disabled(model.fileBusy)
        .onChange(of: model.draft.id) { _ in
            selectedStep = nil
            editingGroup = nil
        }
        .sheet(item: $editStep) { edit in
            StepParameters(step: edit.step) { value in
                if !model.busy, !model.fileBusy {
                    if let index = edit.index {
                        if steps.indices.contains(index) { model.draft.clickTask?.steps[index] = value }
                    } else {
                        model.draft.clickTask?.steps.append(value)
                    }
                }
                editStep = nil
            }
        }
    }

    @ViewBuilder private var taskEditor: some View {
        if model.draft.kind != .clickTask {
            MCCard(padding: 20) {
                VStack(spacing: 10) {
                    Image(systemName: "hand.tap")
                        .font(.system(size: 24))
                        .foregroundColor(MCTheme.textTertiary)
                    Text("当前载入的是宏录制脚本")
                        .font(.system(size: 13, weight: .semibold))
                    Text("可新建连点任务，或在「宏录制」标签转换为步骤列表。")
                        .font(.system(size: 11.5))
                        .foregroundColor(MCTheme.textSecondary)
                    Button("新建连点任务") { model.newTask() }
                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                }
                .frame(maxWidth: .infinity)
            }
            Spacer()
        } else {
            HStack(spacing: 8) {
                Menu {
                    Button("点击（画面取点）") { model.startPicking(.gesture) }
                    Button("长按") { model.startPicking(.longPress) }
                    Button("滑动") { model.startPicking(.swipe) }
                    Button("同时多点") { model.startPicking(.multiple) }
                    Divider()
                    Button("等待") { editStep = .init(step: .wait(ms: 500)) }
                    Button("按键") { editStep = .init(step: .key(code: 4)) }
                    Button("文本") { editStep = .init(step: .text(value: "")) }
                } label: {
                    Label("添加步骤", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(MCTheme.accentButton, in: RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous))
                .foregroundColor(.white)
                .font(.system(size: 11.5, weight: .semibold))
                .fixedSize()

                Button(model.pick == .adjust ? "完成调整" : "调整点位") {
                    if model.pick == .adjust { model.endPicking(commit: false) } else { model.startPicking(.adjust) }
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: model.pick == .adjust))

                Spacer(minLength: 4)

                Text("步间隔")
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.textSecondary)
                TextField(
                    "100",
                    value: Binding(
                        get: { model.draft.clickTask?.stepGap ?? 100 },
                        set: { model.draft.clickTask?.stepGap = $0 }
                    ),
                    format: .number
                )
                .mcInputField(height: 28)
                .frame(width: 62)
                Text("ms")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(MCTheme.textTertiary)
            }
            .disabled(model.busy)

            if let pick = model.pick {
                HStack(spacing: 8) {
                    Image(systemName: "scope")
                        .foregroundColor(MCTheme.accent)
                    Text(pick == .adjust ? "在画面上拖动编号点位" : "在投屏画面上点击或拖动取点")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(MCTheme.accent)
                    Spacer()
                    if pick == .multiple {
                        Button("完成 \(model.pickedPoints.count) 点") { model.endPicking(commit: true) }
                            .buttonStyle(MCButtonStyle(.primary, compact: true))
                    }
                    Button("取消") { model.endPicking(commit: false) }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(MCTheme.accentSoft, in: RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous)
                        .strokeBorder(MCTheme.accentBorder, lineWidth: 1)
                )
            }

            let rows = steps
            MCCard(padding: 0) {
                if rows.isEmpty {
                    VStack(spacing: 6) {
                        Text("暂无步骤")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(MCTheme.textSecondary)
                        Text("点击「添加步骤」在投屏画面取点或插入等待/按键")
                            .font(.system(size: 11))
                            .foregroundColor(MCTheme.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows.indices, id: \.self) { i in
                                let isSelected = selectedStep == i
                                HStack(spacing: 8) {
                                    Text("\(i + 1)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(isSelected ? MCTheme.accent : MCTheme.textTertiary)
                                        .frame(width: 22, alignment: .center)
                                        .padding(.vertical, 2)
                                        .background(isSelected ? MCTheme.accentSoft : MCTheme.controlWell, in: RoundedRectangle(cornerRadius: 4))
                                    Text(rows[i].summary)
                                        .font(.system(size: 12.5))
                                        .foregroundColor(MCTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        editStep = .init(index: i, step: rows[i])
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 11.5))
                                    }
                                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isSelected ? MCTheme.accentSoft : Color.clear)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedStep = i }

                                if i < rows.count - 1 {
                                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .disabled(model.busy)

            HStack(spacing: 6) {
                Button("上移") { move(-1) }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Button("下移") { move(1) }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Spacer()
                Button("移除步骤") {
                    if let i = selectedStep, steps.indices.contains(i) {
                        model.draft.clickTask?.steps.remove(at: i)
                        selectedStep = nil
                    }
                }
                .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
            }
            .disabled(selectedStep == nil || model.busy)
        }
    }

    private func move(_ delta: Int) {
        guard let i = selectedStep, steps.indices.contains(i), steps.indices.contains(i + delta) else { return }
        model.draft.clickTask?.steps.swapAt(i, i + delta)
        selectedStep = i + delta
    }

    @ViewBuilder private var recorder: some View {
        HStack(spacing: 10) {
            Button(action: { model.toggleRecording() }) {
                Label(model.recording ? "结束录制" : "开始录制", systemImage: model.recording ? "stop.circle.fill" : "record.circle")
            }
            .buttonStyle(MCButtonStyle(model.recording ? .destructive : .primary, compact: true))
            .disabled(model.running)

            Toggle("录制键位映射", isOn: $model.recordGame)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .disabled(model.busy)
            Spacer()
        }

        Toggle(
            "录制文本输入（将以明文保存在脚本及导出的 JSON 中）",
            isOn: Binding(
                get: { model.recordText },
                set: { value in model.recordText = value && model.confirm("录制文本输入？", "输入和粘贴的文字将以明文保存在脚本及导出的 JSON 中。") }
            )
        )
        .toggleStyle(.checkbox)
        .font(.system(size: 11.5))
        .foregroundColor(MCTheme.textSecondary)
        .disabled(model.busy)

        if let macro = model.draft.macro {
            let ranges = model.timeline
            MCCard(padding: 0) {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(ranges.indices, id: \.self) { i in
                            let range = ranges[i]
                            let first = macro.events[range.lowerBound]
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text("\(first.t) ms")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(MCTheme.textTertiary)
                                        .monospacedDigit()
                                    Text(gestureTitle(macro, range))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundColor(MCTheme.textPrimary)
                                    Spacer()
                                    Button {
                                        editingGroup = i
                                        editGap = first.t - (range.lowerBound == 0 ? 0 : macro.events[range.lowerBound - 1].t)
                                        editedTexts = [:]
                                    } label: {
                                        Image(systemName: "pencil")
                                    }
                                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                                    Button {
                                        model.draft.macro?.events.removeSubrange(range)
                                        editingGroup = nil
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .foregroundColor(MCTheme.danger)
                                    }
                                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                                }

                                if editingGroup == i {
                                    HStack(spacing: 8) {
                                        Text("前置等待 ms")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(MCTheme.textSecondary)
                                        TextField("ms", value: $editGap, format: .number)
                                            .mcInputField(height: 28)
                                            .frame(width: 90)
                                        Spacer()
                                        Button("应用") {
                                            do {
                                                var m = macro
                                                try m.changeGap(before: range, to: editGap)
                                                for (index, value) in editedTexts { m.events[index].text = value }
                                                model.draft.macro = m
                                                editingGroup = nil
                                            } catch { model.message = error.localizedDescription }
                                        }
                                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                                    }
                                    ForEach(range.filter { macro.events[$0].kind == .text }, id: \.self) { index in
                                        TextField(
                                            "文本",
                                            text: Binding(
                                                get: { editedTexts[index] ?? macro.events[index].text ?? "" },
                                                set: { editedTexts[index] = $0 }
                                            )
                                        )
                                        .mcInputField(height: 28)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)

                            if i < ranges.count - 1 {
                                Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .disabled(model.busy)

            Button("转换为可编辑连点步骤") {
                do {
                    let task = try macro.asClickTask()
                    model.load(.init(name: model.draft.name + " · 步骤", task: task))
                } catch { model.message = error.localizedDescription }
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
            .disabled(model.busy)
        } else {
            Text("最近录制的宏脚本")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(MCTheme.textSecondary)
            MCCard(padding: 0) {
                let macros = model.library.filter { $0.kind == .macro }
                if macros.isEmpty {
                    Text("点击「开始录制」或在投屏窗口按 ⌘⇧R 录制触摸宏")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(20)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(macros) { doc in
                                Button {
                                    model.load(doc)
                                } label: {
                                    HStack {
                                        Label(doc.name, systemImage: "record.circle")
                                            .font(.system(size: 12.5))
                                            .foregroundColor(MCTheme.textPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(MCTheme.textTertiary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func gestureTitle(_ script: TouchScript, _ range: Range<Int>) -> String {
        let first = script.events[range.lowerBound]
        let last = script.events[range.upperBound - 1]
        switch first.kind {
        case .key: return "按键 \(first.keycode ?? 0)"
        case .scroll: return "滚动"
        case .text: return "文本 · \(script.events[range].reduce(0) { $0 + ($1.text?.count ?? 0) }) 字"
        default:
            let ms = last.t - first.t
            return "\(script.events[range].contains(where: { $0.kind == .move }) ? "滑动" : ms >= 500 ? "长按" : "点击") · \(ms) ms"
        }
    }

    private var library: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textTertiary)
                TextField("搜索脚本名称…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.border, lineWidth: 1)
            )

            MCCard(padding: 0) {
                let items = model.library.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { doc in
                            let isCurrent = doc.id == model.draft.id
                            Button {
                                model.load(doc)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: doc.kind == .macro ? "record.circle" : "hand.tap")
                                        .foregroundColor(isCurrent ? MCTheme.accent : MCTheme.textSecondary)
                                    Text(doc.name)
                                        .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                                        .foregroundColor(MCTheme.textPrimary)
                                    Spacer()
                                    MCPillBadge(doc.kind == .macro ? "宏" : "连点", tone: isCurrent ? .accent : .neutral)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(isCurrent ? MCTheme.accentSoft : Color.clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                        }
                        ForEach(model.loadErrors, id: \.self) { err in
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundColor(MCTheme.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 6) {
                Button("新建") { model.newTask() }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Button("复制") { model.save(copy: true) }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Button("删除") { model.remove() }
                    .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                Spacer()
                Button("导入") { model.chooseImport() }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Button("导出") { model.exportFile() }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
        }
        .disabled(model.busy)
        .dropDestination(for: URL.self) { urls, _ in
            if let url = urls.first {
                model.importFile(url)
                return true
            }
            return false
        }
    }
}

extension ClickStep {
    var positions: [NormPoint] {
        switch self {
        case .tap(let p, _), .longPress(let p, _): return [p]
        case .swipe(let a, let b, _, _): return [a, b]
        case .multiTap(let points, _): return points
        default: return []
        }
    }
    func replacing(point: Int, with p: NormPoint) -> ClickStep {
        switch self {
        case .tap(_, let ms): return .tap(pos: p, press: ms)
        case .longPress(_, let ms): return .longPress(pos: p, press: ms)
        case .swipe(let a, let b, let ms, let curve):
            return .swipe(from: point == 0 ? p : a, to: point == 1 ? p : b, duration: ms, curve: curve)
        case .multiTap(var points, let ms):
            points[point] = p
            return .multiTap(points: points, press: ms)
        default: return self
        }
    }
    var summary: String {
        switch self {
        case .tap(let p, let t): return String(format: "点击 (%.2f, %.2f) · %d ms", p.x, p.y, t)
        case .longPress(_, let t): return "长按 · \(t) ms"
        case .swipe(_, _, let t, _): return "滑动 · \(t) ms"
        case .wait(let t): return "等待 · \(t) ms"
        case .multiTap(let p, let t): return "同时 \(p.count) 点 · \(t) ms"
        case .key(let k): return "按键 · \(k)"
        case .text(let s, _): return "文本 · \(s.count) 字"
        }
    }
}

private struct StepParameters: View {
    let step: ClickStep, apply: (ClickStep) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ms: Int
    @State private var code: UInt32
    @State private var text: String
    @State private var curve: SwipeCurve
    @State private var mode: TextMode

    init(step: ClickStep, apply: @escaping (ClickStep) -> Void) {
        self.step = step
        self.apply = apply
        var time = 0
        var key: UInt32 = 4
        var value = ""
        var c = SwipeCurve.easeInOut
        var m = TextMode.auto
        switch step {
        case .tap(_, let t), .longPress(_, let t), .multiTap(_, let t), .wait(let t): time = t
        case .swipe(_, _, let t, let k):
            time = t
            c = k
        case .key(let k): key = k
        case .text(let s, let k):
            value = s
            m = k
        }
        _ms = State(initialValue: time)
        _code = State(initialValue: key)
        _text = State(initialValue: value)
        _curve = State(initialValue: c)
        _mode = State(initialValue: m)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑步骤参数")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(MCTheme.textPrimary)

            MCCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    switch step {
                    case .text:
                        Text("发送文本内容").font(.system(size: 12, weight: .medium)).foregroundColor(MCTheme.textSecondary)
                        TextField("输入文本", text: $text).mcInputField(height: 32)
                        Text("发送方式").font(.system(size: 12, weight: .medium)).foregroundColor(MCTheme.textSecondary)
                        MCSegmentedControl(
                            options: [.init("自动", value: TextMode.auto), .init("直接注入", value: TextMode.inject), .init("剪贴板粘贴", value: TextMode.paste)],
                            selection: $mode
                        )
                    case .key:
                        Text("Android 键码").font(.system(size: 12, weight: .medium)).foregroundColor(MCTheme.textSecondary)
                        TextField("Android 键码", value: $code, format: .number).mcInputField(height: 32)
                        Text("常用：返回 4 · 桌面 3 · 多任务 187")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(MCTheme.textTertiary)
                    default:
                        Text("持续 / 等待时长 (ms)").font(.system(size: 12, weight: .medium)).foregroundColor(MCTheme.textSecondary)
                        TextField("时长 ms", value: $ms, format: .number).mcInputField(height: 32)
                    }
                    if case .swipe = step {
                        Text("滑动曲线").font(.system(size: 12, weight: .medium)).foregroundColor(MCTheme.textSecondary)
                        MCSegmentedControl(
                            options: [.init("线性", value: SwipeCurve.linear), .init("平滑缓动", value: SwipeCurve.easeInOut)],
                            selection: $curve
                        )
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))
                Button("应用") { apply(updated) }
                    .buttonStyle(MCButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
        .background(MCTheme.windowBackground)
    }

    private var updated: ClickStep {
        switch step {
        case .tap(let p, _): return .tap(pos: p, press: ms)
        case .longPress(let p, _): return .longPress(pos: p, press: ms)
        case .multiTap(let p, _): return .multiTap(points: p, press: ms)
        case .swipe(let a, let b, _, _): return .swipe(from: a, to: b, duration: ms, curve: curve)
        case .wait: return .wait(ms: ms)
        case .key: return .key(code: code)
        case .text: return .text(value: text, mode: mode)
        }
    }
}

private struct RunOptionsView: View {
    @Binding var options: RunOptions
    let isMacro: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                MCSegmentedControl(
                    options: [
                        .init("无限", value: 0),
                        .init("轮数", value: 1),
                        .init("限时", value: 2),
                        .init("到时刻", value: 3)
                    ],
                    selection: Binding(
                        get: {
                            switch options.stop {
                            case .infinite: return 0
                            case .rounds: return 1
                            case .duration: return 2
                            case .until: return 3
                            }
                        },
                        set: { n in
                            switch n {
                            case 1: options.stop = .rounds(count: 20)
                            case 2: options.stop = .duration(seconds: 60)
                            case 3: options.stop = .until(time: RunOptions.defaultScheduledTime(after: 3600))
                            default: options.stop = .infinite
                            }
                        }
                    )
                )

                switch options.stop {
                case .rounds(let n):
                    paramField("循环轮数", value: Binding(get: { n }, set: { options.stop = .rounds(count: $0) }))
                case .duration(let n):
                    paramField("运行秒数", value: Binding(get: { n }, set: { options.stop = .duration(seconds: $0) }))
                case .until(let date):
                    HStack {
                        Text("停止时刻").font(.system(size: 11.5)).foregroundColor(MCTheme.textSecondary)
                        Spacer()
                        SecondPrecisionDatePicker(
                            date: Binding(
                                get: { date },
                                set: { options.stop = .until(time: RunOptions.wholeSecond($0)) }
                            )
                        )
                    }
                default: EmptyView()
                }

                paramField("轮间隔 (ms)", value: $options.roundGap)
                paramField("最长运行秒数 (0 不限)", value: $options.maxRuntime)
                paramField("时间抖动 (±ms)", value: $options.timeJitter)

                HStack {
                    Text(String(format: "位置抖动 %.1f%%", options.posJitter * 100))
                        .font(.system(size: 11.5))
                        .foregroundColor(MCTheme.textSecondary)
                        .frame(width: 110, alignment: .leading)
                    Slider(value: $options.posJitter, in: 0...0.05)
                        .controlSize(.small)
                }

                if isMacro {
                    HStack {
                        Text(String(format: "倍速 %.2f×", options.speed))
                            .font(.system(size: 11.5))
                            .foregroundColor(MCTheme.textSecondary)
                            .frame(width: 110, alignment: .leading)
                        Slider(value: $options.speed, in: 0.25...4, step: 0.25)
                            .controlSize(.small)
                    }
                    Toggle(
                        "压缩组间空闲",
                        isOn: Binding(
                            get: { options.compressIdle != nil },
                            set: { options.compressIdle = $0 ? 500 : nil }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    if options.compressIdle != nil {
                        paramField(
                            "空闲上限 (ms)",
                            value: Binding(get: { options.compressIdle ?? 0 }, set: { options.compressIdle = $0 })
                        )
                    }
                }

                Toggle(
                    "定时启动",
                    isOn: Binding(
                        get: { options.startAt != nil },
                        set: { options.startAt = $0 ? RunOptions.defaultScheduledTime(after: 60) : nil }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))

                if let start = options.startAt {
                    HStack {
                        Text("启动时刻").font(.system(size: 11.5)).foregroundColor(MCTheme.textSecondary)
                        Spacer()
                        SecondPrecisionDatePicker(
                            date: Binding(
                                get: { start },
                                set: { options.startAt = RunOptions.wholeSecond($0) }
                            )
                        )
                    }
                    paramField("提前触发 (ms)", value: $options.startAdvance)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(height: 170)
    }

    private func paramField(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundColor(MCTheme.textSecondary)
            Spacer()
            TextField("0", value: value, format: .number)
                .mcInputField(height: 26)
                .frame(width: 96)
        }
    }
}

private struct SecondPrecisionDatePicker: NSViewRepresentable {
    @Binding var date: Date
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        picker.dateValue = RunOptions.wholeSecond(date)
        picker.isEnabled = isEnabled
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setContentHuggingPriority(.required, for: .vertical)
        return picker
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSDatePicker, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func updateNSView(_ nsView: NSDatePicker, context: Context) {
        context.coordinator.date = $date
        nsView.isEnabled = isEnabled
        let rounded = RunOptions.wholeSecond(date)
        if abs(nsView.dateValue.timeIntervalSince(rounded)) >= 0.001 {
            nsView.dateValue = rounded
        }
    }

    final class Coordinator: NSObject {
        var date: Binding<Date>
        init(date: Binding<Date>) { self.date = date }
        @objc func changed(_ sender: NSDatePicker) {
            date.wrappedValue = RunOptions.wholeSecond(sender.dateValue)
        }
    }
}
