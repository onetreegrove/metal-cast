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
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 620),
            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "连点器"
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 390, height: 450)
        panel.contentViewController = NSHostingController(rootView: AutoClickPanelView(model: model))
        super.init(window: panel)
        panel.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    func present(nextTo mirror: NSWindow) {
        guard let panel = window else { return }
        panel.title = "连点器 · \(mirror.title)"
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
    private struct StepEdit: Identifiable {
        let id = UUID()
        var index: Int?
        let step: ClickStep
    }
    private var steps: [ClickStep] { model.draft.clickTask?.steps ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $model.tab) {
                ForEach(AutoClickModel.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                TextField("脚本名称", text: $model.draft.name).disabled(model.busy)
                Button("保存") { model.save() }.disabled(model.busy)
            }
            switch model.tab {
            case .steps: taskEditor
            case .record: recorder
            case .library: library
            }
            if model.tab != .library {
                DisclosureGroup("运行参数") {
                    RunOptionsView(options: $model.draft.run, isMacro: model.draft.kind == .macro).disabled(model.busy)
                }
                Divider()
                HStack {
                    Button(model.running ? "停止" : "▶ 开始") { model.toggleRun() }.buttonStyle(.borderedProminent)
                        .disabled(model.recording)
                    if model.running {
                        Button(model.paused ? "继续" : "暂停") { if model.paused { model.resume() } else { model.pause() } }
                    }
                    Spacer()
                    Toggle("点击提示", isOn: $model.showRipple)
                    Toggle("手动时暂停", isOn: $model.pauseOnTouch)
                }.controlSize(.small)
            }
            if model.fileBusy { ProgressView().controlSize(.small) }
            if !model.status.isEmpty { Text(model.status).font(.caption.monospacedDigit()) }
            if !model.message.isEmpty {
                Text(model.message).foregroundStyle(.secondary).font(.callout).textSelection(.enabled)
            }
        }.padding(14).frame(minWidth: 380, minHeight: 430)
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
            Button("新建连点任务") { model.newTask() }
            Spacer()
        } else {
            HStack {
                Menu("添加步骤") {
                    Button("点击（画面取点）") { model.startPicking(.gesture) }
                    Button("长按") { model.startPicking(.longPress) }
                    Button("滑动") { model.startPicking(.swipe) }
                    Button("同时多点") { model.startPicking(.multiple) }
                    Divider()
                    Button("等待") { editStep = .init(step: .wait(ms: 500)) }
                    Button("按键") { editStep = .init(step: .key(code: 4)) }
                    Button("文本") { editStep = .init(step: .text(value: "")) }
                }
                Button(model.pick == .adjust ? "完成调整" : "调整点位") {
                    if model.pick == .adjust { model.endPicking(commit: false) } else { model.startPicking(.adjust) }
                }
                Spacer()
                Text("步间隔 ms")
                TextField(
                    "100",
                    value: Binding(
                        get: { model.draft.clickTask?.stepGap ?? 100 }, set: { model.draft.clickTask?.stepGap = $0 }),
                    format: .number
                ).frame(width: 55)
            }.disabled(model.busy)
            if let pick = model.pick {
                HStack {
                    Text(pick == .adjust ? "在画面上拖动编号点" : "在投屏画面上点击或拖动取点")
                    Spacer()
                    if pick == .multiple {
                        Button("完成 \(model.pickedPoints.count) 点") { model.endPicking(commit: true) }
                    }
                    Button("取消") { model.endPicking(commit: false) }
                }.font(.caption)
            }
            let rows = steps
            List(selection: $selectedStep) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack {
                        Text("\(i+1)").foregroundStyle(.secondary)
                        Text(rows[i].summary)
                        Spacer()
                        Button {
                            editStep = .init(index: i, step: rows[i])
                        } label: {
                            Image(systemName: "pencil")
                        }
                    }.tag(i)
                }.onMove { model.draft.clickTask?.steps.move(fromOffsets: $0, toOffset: $1) }
            }.disabled(model.busy)
            HStack {
                Button("上移") { move(-1) }
                Button("下移") { move(1) }
                Button("移除步骤") {
                    if let i = selectedStep, steps.indices.contains(i) {
                        model.draft.clickTask?.steps.remove(at: i)
                        selectedStep = nil
                    }
                }
            }.disabled(selectedStep == nil || model.busy)
        }
    }
    private func move(_ delta: Int) {
        guard let i = selectedStep, steps.indices.contains(i), steps.indices.contains(i + delta) else { return }
        model.draft.clickTask?.steps.swapAt(i, i + delta)
        selectedStep = i + delta
    }

    @ViewBuilder private var recorder: some View {
        HStack {
            Button(model.recording ? "■ 结束录制" : "● 开始录制") { model.toggleRecording() }.disabled(model.running)
            Toggle("录制键位映射", isOn: $model.recordGame).disabled(model.busy)
        }
        Toggle(
            "录制文本输入（保存为明文）",
            isOn: Binding(
                get: { model.recordText },
                set: { value in model.recordText = value && model.confirm("录制文本输入？", "输入和粘贴的文字将以明文保存在脚本及导出的 JSON 中。") })
        ).disabled(model.busy)
        if let macro = model.draft.macro {
            let ranges = model.timeline
            List {
                ForEach(ranges.indices, id: \.self) { i in
                    let range = ranges[i]
                    let first = macro.events[range.lowerBound]
                    VStack(alignment: .leading) {
                        HStack {
                            Text("\(first.t) ms").monospacedDigit().foregroundStyle(.secondary)
                            Text(gestureTitle(macro, range))
                            Spacer()
                            Button {
                                editingGroup = i
                                editGap = first.t - (range.lowerBound == 0 ? 0 : macro.events[range.lowerBound - 1].t)
                                editedTexts = [:]
                            } label: {
                                Image(systemName: "pencil")
                            }
                            Button {
                                model.draft.macro?.events.removeSubrange(range)
                                editingGroup = nil
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                        }
                        if editingGroup == i {
                            HStack {
                                Text("前置等待 ms")
                                TextField("ms", value: $editGap, format: .number)
                            }
                            ForEach(range.filter { macro.events[$0].kind == .text }, id: \.self) { index in
                                TextField(
                                    "文本",
                                    text: Binding(
                                        get: { editedTexts[index] ?? macro.events[index].text ?? "" },
                                        set: { editedTexts[index] = $0 }))
                            }
                            Button("应用") {
                                do {
                                    var m = macro
                                    try m.changeGap(before: range, to: editGap)
                                    for (index, value) in editedTexts { m.events[index].text = value }
                                    model.draft.macro = m
                                    editingGroup = nil
                                } catch { model.message = error.localizedDescription }
                            }
                        }
                    }
                }
            }.disabled(model.busy)
            Button("转换为新连点任务") {
                do {
                    let task = try macro.asClickTask()
                    model.load(.init(name: model.draft.name + " · 步骤", task: task))
                } catch { model.message = error.localizedDescription }
            }.disabled(model.busy)
        } else {
            Text("最近录制").font(.headline)
            List(model.library.filter { $0.kind == .macro }) { doc in Button(doc.name) { model.load(doc) } }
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
            return
                "\(script.events[range].contains(where: { $0.kind == .move }) ? "滑动" : ms >= 500 ? "长按" : "点击") · \(ms) ms"
        }
    }
    private var library: some View {
        VStack {
            TextField("搜索脚本", text: $search)
            List {
                ForEach(model.library.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) {
                    doc in
                    Button {
                        model.load(doc)
                    } label: {
                        Label(doc.name, systemImage: doc.kind == .macro ? "record.circle" : "hand.tap")
                    }
                }
                ForEach(model.loadErrors, id: \.self) { Text($0).foregroundStyle(.red) }
            }
            HStack {
                Button("新建") { model.newTask() }
                Button("复制当前") { model.save(copy: true) }
                Button("删除当前") { model.remove() }
                Spacer()
                Button("导入") { model.chooseImport() }
                Button("导出") { model.exportFile() }
            }
        }.disabled(model.busy).dropDestination(for: URL.self) { urls, _ in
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
        Form {
            Text("编辑步骤").font(.headline)
            switch step {
            case .text:
                TextField("文本", text: $text)
                Picker("发送方式", selection: $mode) {
                    Text("自动").tag(TextMode.auto)
                    Text("直接注入").tag(TextMode.inject)
                    Text("剪贴板粘贴").tag(TextMode.paste)
                }
            case .key:
                TextField("Android 键码", value: $code, format: .number)
                Text("返回 4 · 桌面 3 · 多任务 187").font(.caption)
            default: TextField("时长 ms", value: $ms, format: .number)
            }
            if case .swipe = step {
                Picker("曲线", selection: $curve) {
                    Text("线性").tag(SwipeCurve.linear)
                    Text("平滑").tag(SwipeCurve.easeInOut)
                }
            }
            HStack {
                Button("取消") { dismiss() }
                Button("应用") { apply(updated) }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 340)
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
            Form {
                Picker(
                    "停止条件",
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
                        })
                ) {
                    Text("无限").tag(0)
                    Text("轮数").tag(1)
                    Text("限时").tag(2)
                    Text("到时刻").tag(3)
                }
                switch options.stop {
                case .rounds(let n):
                    TextField(
                        "轮数", value: Binding(get: { n }, set: { options.stop = .rounds(count: $0) }), format: .number)
                case .duration(let n):
                    TextField(
                        "运行秒数", value: Binding(get: { n }, set: { options.stop = .duration(seconds: $0) }),
                        format: .number)
                case .until(let date):
                    LabeledContent("停止时刻") {
                        SecondPrecisionDatePicker(
                            date: Binding(
                                get: { date },
                                set: { options.stop = .until(time: RunOptions.wholeSecond($0)) }))
                    }
                default: EmptyView()
                }
                TextField("轮间隔 ms", value: $options.roundGap, format: .number)
                TextField("最长运行秒数（0 不限）", value: $options.maxRuntime, format: .number)
                Slider(value: $options.posJitter, in: 0...0.05) {
                    Text(String(format: "位置半径 %.1f%%", options.posJitter * 100))
                }
                TextField("时间抖动 ±ms", value: $options.timeJitter, format: .number)
                if isMacro {
                    Slider(value: $options.speed, in: 0.25...4, step: 0.25) {
                        Text(String(format: "%.2f×", options.speed))
                    }
                    Toggle(
                        "压缩组间空闲",
                        isOn: Binding(
                            get: { options.compressIdle != nil }, set: { options.compressIdle = $0 ? 500 : nil }))
                    if options.compressIdle != nil {
                        TextField(
                            "空闲上限 ms",
                            value: Binding(get: { options.compressIdle ?? 0 }, set: { options.compressIdle = $0 }),
                            format: .number)
                    }
                }
                Toggle(
                    "定时启动",
                    isOn: Binding(
                        get: { options.startAt != nil },
                        set: { options.startAt = $0 ? RunOptions.defaultScheduledTime(after: 60) : nil }))
                if let start = options.startAt {
                    LabeledContent("启动时刻") {
                        SecondPrecisionDatePicker(
                            date: Binding(
                                get: { start },
                                set: { options.startAt = RunOptions.wholeSecond($0) }))
                    }
                    TextField("提前 ms", value: $options.startAdvance, format: .number)
                }
            }.padding(5)
        }.frame(height: 180)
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
