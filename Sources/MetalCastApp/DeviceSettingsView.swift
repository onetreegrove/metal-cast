import MetalCastCore
import SwiftUI

@MainActor
final class ProjectionEditGuard: ObservableObject {
    var shouldLeave: (() -> Bool)?
    func leave() -> Bool { shouldLeave?() ?? true }

    static func resolve(save: () -> Bool, discard: () -> Void = {}) -> Bool {
        let alert = NSAlert()
        alert.messageText = "要保存投屏设置的更改吗？"
        alert.informativeText = "放弃后将丢失当前草稿。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "放弃更改")
        alert.addButton(withTitle: "继续编辑").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: discard(); return true
        default: return false
        }
    }
}

struct DeviceSettingsView: View {
    @ObservedObject var session: SessionManager
    let device: ADBDevice
    @Binding var showingScopeSheet: Bool
    let guardEdits: ProjectionEditGuard

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("投屏设置")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                Spacer()
                Button("设置生效范围") { showingScopeSheet = true }.buttonStyle(MCButtonStyle(.ghost, compact: true))
            }
            ProjectionTargetEditor(session: session, device: device, guardEdits: guardEdits)
                .id("\(device.id)-\(session.generation ?? 0)")
        }
        .padding(.horizontal, 21).padding(.vertical, 14)
    }
}

private struct TargetDraft: Equatable {
    var link: ProjectionLink
    var protected: Bool
}

@MainActor
struct ProjectionTargetEditor: View {
    @ObservedObject var session: SessionManager
    let device: ADBDevice
    var guardEdits: ProjectionEditGuard?
    @Environment(\.self) private var environment
    @State private var draft: TargetDraft
    @State private var original: TargetDraft
    @State private var history: [TargetDraft] = []
    @State private var picking = false
    @State private var error = ""
    @State private var generation: UInt64?

    init(session: SessionManager, device: ADBDevice, guardEdits: ProjectionEditGuard? = nil) {
        self.session = session
        self.device = device
        self.guardEdits = guardEdits
        let link = session.preferences.deviceLink(device.serial)
        let initial = TargetDraft(link: link, protected: session.preferences.protected(device.serial))
        _draft = State(initialValue: initial)
        _original = State(initialValue: initial)
        _generation = State(initialValue: session.generation)
    }

    private var library: ProjectionLibrary { session.preferences.library() }
    private var parent: ProjectionLink { session.preferences.deviceLink(device.serial) }
    private var dirty: Bool { draft != original }
    private var saved: TargetDraft {
        TargetDraft(link: parent, protected: session.preferences.protected(device.serial))
    }

    private var validTarget: Bool {
        session.generation == generation && session.canManageApps(on: device) && session.selectedDevice?.id == device.id
    }

    private var mirror: MirrorSession? {
        session.session(for: device)
    }

    private var isMuMu: Bool { session.preferences.muMuDevices[device.id] != nil }

    private var baseline: ProjectionValues {
        var link = draft.link
        link.custom = .init()
        return library.resolve(link, muMu: isMuMu)
    }

    private var effective: ProjectionValues { baseline.merging(draft.link.custom) }

    private func edit(_ change: (inout TargetDraft) -> Void) {
        var next = draft
        change(&next)
        guard next != draft else { return }
        history = Array(history.suffix(49)) + [draft]
        draft = next
        error = ""
    }

    var body: some View {
        let library = library
        let inheritedName = library.profile(nil)?.name ?? "基础值"
        let follow = "跟随全局 · " + inheritedName
        let automatic = isMuMu ? library.muMuDailyID.flatMap { library.profile($0) }.map { "自动 · " + $0.name } : nil
        let inherited = draft.link.followsGlobal == true ? follow : (automatic ?? follow)
        let name = draft.link.profileID.map { library.profile($0)?.name ?? "方案已删除，请重新选择" } ?? inherited
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Button { picking.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack")
                        Text(name).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }.buttonStyle(MCButtonStyle(.secondary, compact: true))
                    .popover(isPresented: $picking) {
                        ProjectionChooser(library: library, automatic: automatic, follow: follow, selected: draft.link) { id, global in
                            picking = false
                            choose(id, global: global)
                        }
                    }
                if draft.link.custom.count > 0 { MCPillBadge("单独 \(draft.link.custom.count) 项", tone: .accent).fixedSize() }
                Spacer(minLength: 0)
                Button("管理方案") { openLibrary() }.buttonStyle(MCButtonStyle(.ghost, compact: true))
                Menu {
                    Button("另存为新方案…", action: saveAs).disabled(effective.validationError != nil)
                    Button("与上级相同的项恢复跟随") {
                        let base = baseline
                        edit { $0.link.custom = $0.link.custom.differing(from: base); $0.link.legacy = false }
                    }.disabled(draft.link.custom.count == 0)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("另存为方案或恢复跟随")
            }
            if draft.link.legacy {
                Text("旧版独立值已保留，可通过更多菜单将相同项恢复跟随。").font(.caption).foregroundStyle(MCTheme.warning)
            }
            HStack {
                Toggle("设备只读保护", isOn: Binding(get: { draft.protected }, set: { enabled in edit { $0.protected = enabled } }))
                    .toggleStyle(.switch).controlSize(.small)
                Text("强制投屏为只读模式，不影响文件管理。")
                    .font(.caption).foregroundStyle(MCTheme.textSecondary)
            }.font(.callout)
            ProjectionFieldsView(base: baseline, patch: Binding(get: { draft.link.custom }, set: { value in
                edit { $0.link.custom = value }
            }), source: "方案", protected: draft.protected, encoders: session.videoEncoders[device.id],
                usesMuMuPacing: isMuMu)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(MCTheme.warning) }
            if !validTarget { Text("设备状态已变化，请刷新后重新打开设置。").font(.caption).foregroundStyle(MCTheme.warning) }
            Divider()
            footer
        }
        .background {
            if dirty, let guardEdits { ProjectionCloseGate(edits: guardEdits).frame(width: 0, height: 0) }
        }
        .task(id: device.id) { await session.identifyForSettings(device) }
        .onChange(of: dirty) { active in
            guardEdits?.shouldLeave = active ? {
                !dirty || ProjectionEditGuard.resolve(save: { save() }, discard: { cancel() })
            } : nil
        }
        .onChange(of: saved) { next in
            if !dirty { original = next; draft = next; history = [] }
        }
        .onDisappear { guardEdits?.shouldLeave = nil }
        .onExitCommand {
            _ = guardEdits?.leave()
        }
        .interactiveDismissDisabled(dirty)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { if let last = history.popLast() { draft = last } } label: { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z").disabled(history.isEmpty).help("撤销草稿更改")
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
            Button("恢复全部跟随") { edit { $0.link = .init() } }.disabled(draft.link.isEmpty)
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
            Spacer(minLength: 0)
            if let mirror {
                Button("保存并重连…") { launch(mirror) }
                    .disabled(!mirror.isStreaming || !validTarget || effective.validationError != nil)
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
            Button("放弃") { cancel() }
                .buttonStyle(MCButtonStyle(.secondary, compact: true)).disabled(!dirty)
            Button("保存更改") {
                _ = save()
            }.keyboardShortcut("s").disabled(!dirty || !validTarget || effective.validationError != nil)
                .buttonStyle(MCButtonStyle(.primary, compact: true))
        }
    }

    private func cancel() {
        draft = saved
        original = draft
        error = ""
        history = []
    }

    private func choose(_ id: UUID?, global: Bool) {
        guard id != draft.link.profileID || global != (draft.link.followsGlobal == true) else { return }
        var clear = false
        if draft.link.custom.count > 0 {
            let alert = NSAlert()
            alert.messageText = "切换方案时保留 \(draft.link.custom.count) 项单独设置吗？"
            alert.informativeText = "保留的项目继续使用自己的值，其他项目将跟随新选择。"
            alert.addButton(withTitle: "保留调整")
            alert.addButton(withTitle: "清除调整")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            let result = alert.runModal()
            guard result != .alertThirdButtonReturn else { return }
            clear = result == .alertSecondButtonReturn
        }
        edit {
            if clear { $0.link = .init() }
            $0.link.profileID = id
            $0.link.followsGlobal = global ? true : nil
        }
    }

    private func openLibrary() {
        let navigation = PreferencesNavigation.shared
        guard navigation.guardEdits.leave() else { return }
        navigation.selected = .globalDefaults
        navigation.request = UUID()
        if #available(macOS 14, *) { environment.openSettings() }
        else { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    }

    private func saveAs() {
        let old = session.projectionSnapshot()
        let alert = NSAlert()
        alert.messageText = "另存为投屏方案"
        alert.informativeText = "复制当前最终值，包含尚未保存的调整。原来的跟随关系保持不变。"
        let field = NSTextField(string: old.library.uniqueName((device.model ?? "我的") + "方案"))
        field.frame = NSRect(x: 0, y: 0, width: 270, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var next = old
        guard next.library.put(.init(name: field.stringValue, values: effective)) else {
            error = "请输入唯一的方案名称。"; return
        }
        if !session.commitProjection(next, from: old, confirm: {
            $0.changes.isEmpty || $0.confirm("首套方案将成为默认方案")
        }) { error = "未保存新方案，请检查配置后重试。" }
        else { session.statusMessage = "已另存方案「\(field.stringValue)」" }
    }

    @discardableResult
    private func save(reconnecting: MirrorSession? = nil) -> Bool {
        guard dirty else { return validTarget && saved == original }
        let old = session.projectionSnapshot()
        guard validTarget, saved == original, effective.validationError == nil,
              draft.link.profileID == nil || old.library.profile(draft.link.profileID) != nil else {
            error = "配置、方案或设备已变化，请放弃草稿后重试。"; return false
        }
        var next = old
        if draft.protected != original.protected { next.protection[device.serial] = draft.protected }
        next.links[device.serial] = draft.link
        let accepted = session.commitProjection(next, from: old, validate: {
            validTarget && saved == original && (reconnecting == nil || (mirror === reconnecting && reconnecting?.isCurrent == true))
        }) { impact in
            if let reconnecting, impact.stops[reconnecting.id] != nil {
                return impact.confirm("保存并重连「\(reconnecting.title)」？")
            }
            if !impact.stops.isEmpty || !impact.warnings.isEmpty {
                return impact.confirm("保存\(device.mirrorTitle)的设置？")
            }
            return true
        }
        guard accepted else { error = "设置尚未保存。"; return false }
        original = saved
        draft = original
        history = []
        error = ""
        session.statusMessage = "投屏设置已保存"
        return true
    }

    private func launch(_ current: MirrorSession) {
        guard save(reconnecting: current) else { return }
        if current.phase == .stopping {
            session.resumeFullAfterPermissionChange(current)
            return
        }
        let alert = NSAlert()
        alert.messageText = "重新投屏「\(current.title)」？"
        alert.informativeText = "将重连当前投屏窗口并应用新设置。取消仍保留已保存的配置。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "重新投屏")
        guard alert.runModal() == .alertSecondButtonReturn, current === mirror, current.isCurrent else { return }
        session.reconnectSingleSession(current)
    }
}

private struct ProjectionChooser: View {
    let library: ProjectionLibrary
    let automatic: String?
    let follow: String
    let selected: ProjectionLink
    let choose: (UUID?, Bool) -> Void
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("搜索名称、描述或参数", text: $query)
            if let automatic { option(automatic, nil, nil) }
            option(follow, nil, nil, global: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(library.profiles.filter { $0.matches(query) }) { item in
                        option(item.name, item.id, item.values.summary)
                    }
                }
            }.frame(maxHeight: 270)
        }.padding(12).frame(width: 335)
    }

    private func option(_ name: String, _ id: UUID?, _ summary: String?, global: Bool = false) -> some View {
        Button { choose(id, global) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).lineLimit(1)
                    if let summary { Text(summary).font(.caption).foregroundStyle(MCTheme.textSecondary) }
                }
                Spacer()
                if id == selected.profileID && (automatic == nil || global == (selected.followsGlobal == true)) {
                    Image(systemName: "checkmark").foregroundStyle(MCTheme.accent)
                }
            }.padding(5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct ProjectionCloseGate: NSViewRepresentable {
    let edits: ProjectionEditGuard

    final class Gate: NSView, NSWindowDelegate {
        weak var previous: NSWindowDelegate?
        weak var edits: ProjectionEditGuard?

        override func viewWillMove(toWindow next: NSWindow?) {
            detach()
            super.viewWillMove(toWindow: next)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.delegate !== self else { return }
            previous = window.delegate
            window.delegate = self
        }

        func detach() {
            if window?.delegate === self { window?.delegate = previous }
            previous = nil
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previous?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if previous?.responds(to: selector) == true { return previous }
            return super.forwardingTarget(for: selector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard edits?.leave() != false else { return false }
            return previous?.windowShouldClose?(sender) ?? true
        }
    }

    func makeNSView(context: Context) -> Gate { Gate() }
    func updateNSView(_ view: Gate, context: Context) { view.edits = edits }
    static func dismantleNSView(_ view: Gate, coordinator: ()) { view.detach() }
}
