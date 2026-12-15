import AppKit
import MetalCastCore
import SwiftUI
import UserNotifications

@MainActor
final class AutoClickModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case steps = "连点"
        case record = "录制"
        case library = "脚本库"
    }
    enum Pick: Equatable { case gesture, longPress, swipe, multiple, adjust }
    @Published var tab = Tab.steps
    @Published var draft = AutoScriptDocument(name: "新连点任务") {
        didSet { if draft.macro != oldValue.macro { timeline = draft.macro?.timelineRanges ?? [] } }
    }
    private(set) var timeline: [Range<Int>] = []
    @Published var library: [AutoScriptDocument] = []
    @Published var loadErrors: [String] = []
    @Published private(set) var fileBusy = false
    @Published var message = ""
    @Published var status = ""
    @Published var running = false
    @Published var recording = false
    @Published var paused = false
    @Published var pick: Pick?
    @Published var pickedPoints: [NormPoint] = []
    @Published var recordText = false
    @Published var recordGame = false
    @Published var showRipple = true
    @Published var pauseOnTouch = false
    let input: InputController
    private let runner: ScriptRunner, store: ScriptStore, device: String
    private static let fileQueue = DispatchQueue(label: "metalcast.autoclick.library", qos: .utility)
    private enum LibraryShortcut { case run, record }
    private var libraryLoaded = false, pendingShortcut: LibraryShortcut?
    // Read only on fileQueue. A closing window cannot wait for a main queue callback.
    private final class SaveAttempt: @unchecked Sendable {
        let document: AutoScriptDocument
        var error: Error?
        init(_ document: AutoScriptDocument) { self.document = document }
    }
    private var pendingSave: SaveAttempt?
    private var timer: Timer?, observers: [NSObjectProtocol] = []
    private var original: AutoScriptDocument?, runOrientation: ScriptOrientation?, startedRecord = Date(), lastDowns = 0
    private(set) var closed = false
    var showPanel: (() -> Void)?, changed: (() -> Void)?, ripple: ((NormPoint) -> Void)?
    var busy: Bool { running || recording }
    var orientation: ScriptOrientation { input.deviceSize.width > input.deviceSize.height ? .landscape : .portrait }
    init(input: InputController, device: String, store: ScriptStore = ScriptStore()) {
        self.input = input
        self.device = device
        self.store = store
        runner = ScriptRunner(sink: input)
        original = draft
        input.onManualPress = { [weak self] in if self?.pauseOnTouch == true { self?.pause() } }
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop("Mac 即将睡眠", promptName: false) }
            })
        observers.append(
            NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) {
                [weak self] _ in self?.runner.clockChanged()
            })
    }
    func teardown() {
        guard !closed else { return }
        closed = true
        stop("会话已结束", promptName: false)
        // Let an accepted write (including autosave on quit) reach disk before ending the session.
        if fileBusy && libraryLoaded { Self.fileQueue.sync {} }
        if let attempt = pendingSave, let failed = attempt.error, attempt.document.id == draft.id {
            offerRecovery(draft, error: failed)
        }
        timer?.invalidate()
        timer = nil
        input.onManualPress = nil
        for token in observers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers = []
    }
    private func accessStore<T: Sendable>(
        _ work: @escaping @Sendable (ScriptStore) throws -> T,
        onError: ((Error) -> Void)? = nil, success: @escaping (T) -> Void
    ) {
        fileBusy = true
        let store = self.store
        Self.fileQueue.async {
            let result = Result { try work(store) }
            DispatchQueue.main.async {
                self.fileBusy = false
                guard !self.closed else { return }
                switch result {
                case .success(let value): success(value)
                case .failure(let error):
                    self.message = error.localizedDescription
                    onError?(error)
                }
            }
        }
    }
    func loadLibraryIfNeeded() {
        guard !libraryLoaded, !fileBusy, !closed else { return }
        accessStore({ try $0.load() }, onError: { error in
            self.libraryLoaded = true
            self.pendingShortcut = nil
            self.loadErrors = [error.localizedDescription]
            self.showPanel?()
        }) { result in
            self.libraryLoaded = true
            (self.library, self.loadErrors) = result
            self.sortLibraryByUse()
            if self.draft == self.original, let first = self.library.first { self.select(first) }
            let shortcut = self.pendingShortcut
            self.pendingShortcut = nil
            switch shortcut {
            case .run: self.toggleRun()
            case .record: self.toggleRecording()
            case nil: break
            }
        }
    }
    private func readyForShortcut(_ shortcut: LibraryShortcut) -> Bool {
        guard !libraryLoaded else { return !fileBusy }
        pendingShortcut = pendingShortcut == shortcut ? nil : shortcut
        loadLibraryIfNeeded()
        return false
    }
    private func updateLibrary(_ doc: AutoScriptDocument) {
        library.removeAll { $0.id == doc.id }
        library.append(doc)
        sortLibraryByUse()
    }
    private static let useKey = "MetalCast.AutoClick.LastUsed"
    private func sortLibraryByUse() {
        let uses = UserDefaults.standard.dictionary(forKey: Self.useKey) as? [String: Date] ?? [:]
        library.sort { (uses[$0.id.uuidString] ?? $0.updatedAt) > (uses[$1.id.uuidString] ?? $1.updatedAt) }
    }
    private func rememberRun() {
        guard library.contains(where: { $0.id == draft.id }) else { return }
        let ids = Set(library.map { $0.id.uuidString })
        let stored = UserDefaults.standard.dictionary(forKey: Self.useKey) as? [String: Date] ?? [:]
        var uses = stored.filter { ids.contains($0.key) }
        uses[draft.id.uuidString] = Date()
        UserDefaults.standard.set(uses, forKey: Self.useKey)
        sortLibraryByUse()
    }
    func confirm(_ title: String, _ info: String, accept: String = "继续") -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: accept)
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn && !closed
    }
    private func mayReplace() -> Bool { draft == original || confirm("放弃当前未保存的修改？", draft.name, accept: "放弃修改") }
    private func select(_ doc: AutoScriptDocument) {
        pendingSave = nil
        pick = nil
        pickedPoints = []
        draft = doc
        original = doc
        message = ""
        tab = doc.kind == .macro ? .record : .steps
        changed?()
    }
    func load(_ doc: AutoScriptDocument) {
        guard !busy, !fileBusy, mayReplace() else { return }
        select(doc)
        if doc.clickTask?.steps.isEmpty == false && !library.contains(where: { $0.id == doc.id }) { original = nil }
    }
    func newTask() { load(AutoScriptDocument(name: "新连点任务")) }
    func save(copy: Bool = false) {
        guard !busy, !fileBusy else { return }
        endPicking(commit: false)
        var doc = draft
        if copy {
            doc.id = UUID()
            doc.createdAt = Date()
            doc.name += " 副本"
        }
        doc.updatedAt = Date()
        saveDocument(doc, message: "已保存")
    }
    private func saveDocument(_ doc: AutoScriptDocument, message: String) {
        let attempt = SaveAttempt(doc)
        pendingSave = attempt
        let previous = library.first { $0.id == doc.id }
        accessStore({ store in
            do {
                if let previous { try store.verifyUnchanged(previous) }
                try store.save(doc)
            } catch {
                attempt.error = error
                throw error
            }
        }) {
            self.pendingSave = nil
            self.select(doc)
            self.updateLibrary(doc)
            self.message = message
        }
    }
    private func offerRecovery(_ doc: AutoScriptDocument, error: Error) {
        var reason = error.localizedDescription
        while true {
            let alert = NSAlert()
            alert.messageText = "脚本未能保存"
            alert.informativeText = reason + "。可另存 JSON，录制的文本将以明文写入。"
            alert.addButton(withTitle: "另存为…")
            alert.addButton(withTitle: "放弃")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = doc.name + ".json"
            guard panel.runModal() == .OK, let url = panel.url else { continue }
            do {
                try store.save(doc, to: url)
                return
            } catch { reason = error.localizedDescription }
        }
    }

    func remove() {
        guard !busy, !fileBusy, let previous = library.first(where: { $0.id == draft.id }), confirm("删除脚本？", draft.name, accept: "删除") else {
            return
        }
        endPicking(commit: false)
        let id = draft.id
        accessStore({ store in
            try store.verifyUnchanged(previous)
            try store.remove(id)
        }) {
            self.library.removeAll { $0.id == id }
            self.select(self.library.first ?? AutoScriptDocument(name: "新连点任务"))
        }
    }
    func importFile(_ url: URL) {
        guard !busy, !fileBusy, !closed, mayReplace() else { return }
        endPicking(commit: false)
        let names = Set(library.map(\.name))
        accessStore({ store in
            var doc = try store.read(url)
            doc.id = UUID()
            doc.updatedAt = Date()
            let base = doc.name
            var suffix = 2
            while names.contains(doc.name) {
                doc.name = "\(base) (\(suffix))"
                suffix += 1
            }
            try store.save(doc)
            return doc
        }) { doc in
            self.updateLibrary(doc)
            self.select(doc)
            self.message = "已导入"
        }
    }
    func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { importFile(url) }
    }
    func exportFile() {
        do {
            let script = try draft.script(orientation: orientation)
            if script.events.contains(where: { $0.kind == .text }),
                !confirm("导出包含明文文本", "脚本中的文字将原样写入 JSON 文件。", accept: "继续导出")
            {
                return
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = draft.name + ".json"
            if panel.runModal() == .OK, let url = panel.url {
                let doc = draft
                accessStore({ try $0.save(doc, to: url) }) { self.message = "已导出" }
            }
        } catch { message = error.localizedDescription }
    }
    func startPicking(_ mode: Pick) {
        guard !busy, draft.clickTask != nil else { return }
        pickedPoints = []
        pick = mode
        changed?()
    }
    func endPicking(commit: Bool) {
        if commit && pick == .multiple && !pickedPoints.isEmpty {
            draft.clickTask?.steps.append(.multiTap(points: pickedPoints))
        }
        pick = nil
        pickedPoints = []
        changed?()
    }
    func addGesture(_ a: NormPoint, _ b: NormPoint, milliseconds: Int, dragged: Bool) {
        guard let pick else { return }
        if pick == .multiple {
            pickedPoints.append(a)
            if pickedPoints.count == 5 { endPicking(commit: true) }
            changed?()
            return
        }
        if pick == .swipe || dragged {
            draft.clickTask?.steps.append(.swipe(from: a, to: b, duration: max(8, milliseconds)))
        } else if pick == .longPress || milliseconds >= 500 {
            draft.clickTask?.steps.append(.longPress(pos: a, press: max(500, milliseconds)))
        } else {
            draft.clickTask?.steps.append(.tap(pos: a))
        }
        endPicking(commit: true)
    }
    func toggleRun() {
        guard !closed, !recording else { return }
        if running {
            stop()
            return
        }
        guard readyForShortcut(.run) else { return }
        do {
            let script = try draft.script(orientation: orientation)
            guard script.orientation == orientation else { throw ScriptError("请将设备旋转至脚本录制时的方向") }
            var warnings: [String] = []
            if draft.run.maxRuntime == 0 { warnings.append("本次没有最长运行时限。") }
            if script.minimumActionInterval(options: draft.run) < 30 { warnings.append("操作间隔可能小于 30 毫秒。") }
            if script.events.contains(where: { $0.textMode == .paste }) { warnings.append("粘贴会覆盖手机剪贴板，结束后不会恢复。") }
            if !warnings.isEmpty && !confirm("开始“\(draft.name)”？", warnings.joined(separator: "\n"), accept: "开始") {
                return
            }
            guard !closed, orientation == script.orientation else { throw ScriptError("会话或方向已变化，请重新开始") }
            endPicking(commit: false)
            lastDowns = 0
            runOrientation = script.orientation
            message = ""
            try runner.start(script, options: draft.run)
            rememberRun()
            startTimer()
            refresh()
        } catch {
            message = error.localizedDescription
            showPanel?()
        }
    }
    func pause() {
        runner.pause()
        refresh()
    }
    func resume() {
        guard orientation == runOrientation else {
            message = "请先恢复脚本方向"
            return
        }
        do {
            try runner.resume()
            refresh()
        } catch { message = error.localizedDescription }
    }
    func directionWillChange(to resolution: ControlMessage.Size) {
        pendingShortcut = nil
        if recording { stop("方向变化，录制已结束", promptName: false) }
        if running {
            runner.pause(releasingAt: resolution)
            refresh()
            if paused { message = "方向变化，已暂停" }
        }
    }
    func stop(_ reason: String = "已停止", promptName: Bool = true) {
        pendingShortcut = nil
        if recording {
            finishRecording(promptName: promptName, stopReason: promptName ? nil : reason)
            return
        }
        runner.stop(reason)
        refresh()
    }
    func toggleRecording() {
        if recording {
            stop()
            return
        }
        guard !running, !closed else { return }
        guard readyForShortcut(.record) else { return }
        guard input.connection?.playbackControl.ready == true else {
            message = "设备控制连接未就绪"
            showPanel?()
            return
        }
        guard mayReplace() else { return }
        endPicking(commit: false)
        input.recorder = MacroRecorder(orientation: orientation, game: recordGame, text: recordText)
        startedRecord = Date()
        recording = true
        tab = .record
        startTimer()
        refresh()
    }
    private func finishRecording(promptName: Bool, stopReason: String? = nil) {
        let recorder = input.recorder
        input.recorder = nil
        recording = false
        recordText = false
        recordGame = false
        timer?.invalidate()
        timer = nil
        status = ""
        changed?()
        do {
            guard let recorder else { return }
            let macro = try recorder.finish(at: Int(ScriptRunner.monotonicMS()))
            var doc = AutoScriptDocument(
                name: "录制 " + Date().formatted(date: .abbreviated, time: .standard), macro: macro)
            doc.deviceHint = .init(
                model: device, width: Int(input.deviceSize.width), height: Int(input.deviceSize.height))
            select(doc)
            original = nil
            let warning = recorder.failure?.localizedDescription
            if let warning { message = "\(warning)；此前有效输入已保留为草稿" }
            if promptName && !closed {
                let alert = NSAlert()
                alert.messageText = "保存录制"
                if let warning { alert.informativeText = "\(warning)。可保存此前的有效输入。" }
                let name = NSTextField(string: doc.name)
                name.frame.size = NSSize(width: 280, height: 24)
                alert.accessoryView = name
                alert.addButton(withTitle: "保存")
                alert.addButton(withTitle: "保留为草稿")
                alert.window.initialFirstResponder = name
                if alert.runModal() != .alertFirstButtonReturn {
                    original = nil
                    return
                }
                draft.name = name.stringValue
            }
            let saved = warning.map { "\($0)；已保存此前的有效输入" } ?? "已保存录制"
            saveDocument(draft, message: [stopReason, saved].compactMap { $0 }.joined(separator: " · "))
        } catch { message = [stopReason, error.localizedDescription].compactMap { $0 }.joined(separator: " · ") }
        if promptName && !closed { showPanel?() }
    }
    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func refresh() {
        if recording {
            if input.recorder?.failure != nil {
                finishRecording(promptName: true)
                return
            }
            status = "● REC  \(Int(Date().timeIntervalSince(startedRecord)))s · \(input.recorder?.count ?? 0) 个事件"
            changed?()
            return
        }
        let p = runner.snapshot
        let wasRunning = running
        running = p.active
        paused = p.state == .paused
        switch p.state {
        case .idle: status = ""
        case .waiting:
            let seconds = max(
                0, (draft.run.startAt ?? Date()).timeIntervalSinceNow - Double(draft.run.startAdvance) / 1000)
            let target = draft.run.startAt?.formatted(date: .omitted, time: .standard) ?? ""
            status = "\(target) 启动 · 提前 \(draft.run.startAdvance)ms · 倒计时 \(String(format: "%.1f", seconds))s"
        case .running:
            let rounds: String
            if case .rounds(let total) = draft.run.stop {
                rounds = "\(p.round)/\(total)"
            } else {
                rounds = "\(p.round)"
            }
            let rate = String(format: "%.1f/s · %+.1fms", Double(p.downs) / max(0.001, p.elapsed), p.deviationMS)
            status = "\(draft.name) · 第 \(rounds) 轮 · \(Int(p.elapsed))s · 本机已发 \(p.downs) · \(rate) · 跳过 \(p.skipped)"
            if showRipple, p.downs != lastDowns, let point = p.lastPoint { ripple?(point) }
            lastDowns = p.downs
        case .paused: status = p.pausedBeforeStart ? "定时已暂停 · 错过原定时刻后继续将立即启动" : "已暂停 · 第 \(p.round) 轮"
        case .finished(let why):
            message = why
            status = ""
            timer?.invalidate()
            timer = nil
            if wasRunning, why == "已到运行时限", Bundle.main.bundleURL.pathExtension == "app" {
                Task {
                    let center = UNUserNotificationCenter.current()
                    guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
                    let content = UNMutableNotificationContent()
                    content.title = "MetalCast 连点器"
                    content.body = why
                    try? await center.add(.init(identifier: UUID().uuidString, content: content, trigger: nil))
                }
            }
        }
        changed?()
    }
}
