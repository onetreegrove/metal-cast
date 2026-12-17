import MetalCastCore
import SwiftUI

enum SettingsConfigMode: Int, CaseIterable, Hashable {
    case fullDevice, appMirror
    var mode: ProjectionMode { self == .fullDevice ? .full : .app }
}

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
    @Binding var settingsMode: SettingsConfigMode
    @Binding var showingScopeSheet: Bool
    let guardEdits: ProjectionEditGuard
    @State private var detectedMuMu: Bool?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                MCSegmentedControl(options: SettingsConfigMode.allCases.map { .init($0.mode.title, value: $0) },
                    selection: Binding(get: { settingsMode }, set: {
                        if $0 != settingsMode && guardEdits.leave() { settingsMode = $0 }
                    })).frame(width: 217)
                Spacer()
                Button("设置生效范围") { showingScopeSheet = true }.buttonStyle(MCButtonStyle(.ghost, compact: true))
            }
            ProjectionTargetEditor(session: session, device: device, mode: settingsMode.mode,
                detectedMuMu: detectedMuMu, guardEdits: guardEdits)
                .id("\(device.id)-\(settingsMode.rawValue)-\(session.generation ?? 0)")
        }
        .padding(.horizontal, 21).padding(.vertical, 14)
        .task(id: settingsMode == .appMirror ? device.id : nil) {
            detectedMuMu = nil
            guard settingsMode == .appMirror, session.canManageApps(on: device), session.cachedCatalog(for: device) == nil else { return }
            let found = try? await session.appService.hasMuMuCloner(device)
            if !Task.isCancelled { detectedMuMu = found }
        }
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
    let mode: ProjectionMode
    var app: AndroidApp?
    var model: AppManagerModel?
    var detectedMuMu: Bool?
    var guardEdits: ProjectionEditGuard?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment
    @State private var draft: TargetDraft
    @State private var original: TargetDraft
    @State private var history: [TargetDraft] = []
    @State private var picking = false
    @State private var error = ""
    @State private var generation: UInt64?
    @State private var installation: MuMuInstallation?
    @State private var profileSerial: UInt64?

    init(session: SessionManager, device: ADBDevice, mode: ProjectionMode,
         app: AndroidApp? = nil, model: AppManagerModel? = nil, detectedMuMu: Bool? = nil,
         guardEdits: ProjectionEditGuard? = nil) {
        self.session = session
        self.device = device
        self.mode = mode
        self.app = app
        self.model = model
        self.detectedMuMu = detectedMuMu
        self.guardEdits = guardEdits
        let link = app.map { session.overrides(for: $0, on: device).binding } ?? session.preferences.deviceLink(device.serial, mode)
        let initial = TargetDraft(link: link, protected: session.preferences.protected(device.serial))
        _draft = State(initialValue: initial)
        _original = State(initialValue: initial)
        _generation = State(initialValue: session.generation)
        if let app {
            _installation = State(initialValue: model?.catalog?.muMuInstallations[app.id])
            _profileSerial = State(initialValue: model?.catalog?.profileSerials[app.space.user])
        }
    }

    private var target: ProjectionTarget { .init(serial: device.serial, mode: mode, appID: app?.id) }
    private var library: ProjectionLibrary { session.preferences.library() }
    private var parent: ProjectionLink { session.preferences.deviceLink(device.serial, mode) }
    private var followsDevice: Bool { app != nil && draft.link.profileID == nil }
    private var dirty: Bool { draft != original }
    private var saved: TargetDraft {
        let link = app.map { session.overrides(for: $0, on: device).binding } ?? parent
        return TargetDraft(link: link, protected: session.preferences.protected(device.serial))
    }

    private var validTarget: Bool {
        guard session.generation == generation, session.canManageApps(on: device) else { return false }
        guard let app else { return session.selectedDevice?.id == device.id }
        guard let model, model.canChange, let catalog = model.catalog,
              catalog.user == app.space.parent, !catalog.isUnavailable(app), app.canLaunch,
              installation == catalog.muMuInstallations[app.id], profileSerial == catalog.profileSerials[app.space.user],
              let current = catalog.apps.first(where: { $0.id == app.id && $0.space == app.space }) else { return false }
        return current.canLaunch && app.versionCode == current.versionCode
    }

    private var mirror: MirrorSession? {
        if app == nil && mode == .app { return nil }
        return session.session(for: device, app: app)
    }

    private var baseline: ProjectionValues {
        if followsDevice { return library.resolve(.app, parent) }
        return library.resolve(mode, ProjectionLink(profileID: draft.link.profileID))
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
        let deviceLink = parent
        let library = library
        let inheritedName = library.profile(mode, app == nil ? nil : deviceLink.profileID)?.name ?? "基础值"
        let follow = (app == nil ? "跟随全局" : "跟随设备") + " · " + inheritedName
        let name = draft.link.profileID.map { library.profile(mode, $0)?.name ?? "方案已删除，请重新选择" } ?? follow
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
                        ProjectionChooser(library: library, mode: mode, follow: follow, selected: draft.link.profileID) { id in
                            picking = false
                            choose(id)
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
            if app == nil {
                HStack {
                    Toggle("设备只读保护", isOn: Binding(get: { draft.protected }, set: { enabled in edit { $0.protected = enabled } }))
                        .toggleStyle(.switch).controlSize(.small)
                    Text("同时限制整机控制和应用投屏，不影响文件管理。")
                        .font(.caption).foregroundStyle(MCTheme.textSecondary)
                }.font(.callout)
            } else if draft.protected {
                Text("设备只读保护已开启，暂时无法启动应用投屏。").foregroundStyle(MCTheme.warning).font(.caption)
            }
            ProjectionFieldsView(mode: mode, base: baseline, patch: Binding(get: { draft.link.custom }, set: { value in
                edit { $0.link.custom = value }
            }), source: "方案", devicePatch: followsDevice ? deviceLink.custom : nil,
                protected: draft.protected, isMuMu: session.cachedCatalog(for: device).map { $0.profile == .muMu } ?? detectedMuMu,
                encoders: session.videoEncoders[device.id])
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(MCTheme.warning) }
            if !validTarget { Text("设备或应用状态已变化，请刷新后重新打开设置。").font(.caption).foregroundStyle(MCTheme.warning) }
            Divider()
            footer
        }
        .background {
            if dirty, let guardEdits { ProjectionCloseGate(edits: guardEdits).frame(width: 0, height: 0) }
        }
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
            if let guardEdits { _ = guardEdits.leave() }
            else { cancel() }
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
                    .disabled(!mirror.isStreaming || !validTarget || draft.protected && app != nil || effective.validationError != nil)
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
            } else if app != nil {
                Button("保存并投屏") { launch(nil) }
                    .disabled(!validTarget || draft.protected || effective.validationError != nil)
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
            Button(app == nil ? "放弃" : "取消") { cancel() }
                .buttonStyle(MCButtonStyle(.secondary, compact: true)).disabled(!dirty && app == nil)
            Button(app == nil ? "保存更改" : "保存") {
                if save(), app != nil { dismiss() }
            }.keyboardShortcut("s").disabled(!dirty || !validTarget || effective.validationError != nil)
                .buttonStyle(MCButtonStyle(.primary, compact: true))
        }
    }

    private func cancel() {
        if app != nil {
            if !dirty || ProjectionEditGuard.resolve(save: { save() }) { dismiss() }
        } else {
            draft = saved
            original = draft
            error = ""
            history = []
        }
    }

    private func choose(_ id: UUID?) {
        guard id != draft.link.profileID else { return }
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
        }
    }

    private func openLibrary() {
        let navigation = PreferencesNavigation.shared
        guard navigation.guardEdits.leave() else { return }
        navigation.selected = .globalDefaults
        navigation.mode = mode
        navigation.request = UUID()
        if #available(macOS 14, *) { environment.openSettings() }
        else { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    }

    private func saveAs() {
        let old = session.projectionSnapshot()
        let alert = NSAlert()
        alert.messageText = "另存为\(mode.title)方案"
        alert.informativeText = "复制当前最终值，包含尚未保存的调整。原来的跟随关系保持不变。"
        let field = NSTextField(string: old.library.uniqueName((app?.name ?? device.model ?? "我的") + "方案", mode: mode))
        field.frame = NSRect(x: 0, y: 0, width: 270, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var next = old
        guard next.library.put(.init(mode: mode, name: field.stringValue, values: effective)) else {
            error = "请输入同一模式内唯一的方案名称。"; return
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
              draft.link.profileID == nil || old.library.profile(mode, draft.link.profileID) != nil else {
            error = "配置、方案或设备已变化，请放弃草稿后重试。"; return false
        }
        var next = old
        if app == nil && draft.protected != original.protected { next.protection[device.serial] = draft.protected }
        next.links[target] = draft.link
        if let app {
            next.records[target] = SavedAppSettings(space: app.space, profileSerial: profileSerial, name: app.name, overrides: .init())
        }
        let accepted = session.commitProjection(next, from: old, validate: {
            validTarget && saved == original && (reconnecting == nil || (mirror === reconnecting && reconnecting?.isCurrent == true))
        }) { impact in
            if let reconnecting, impact.stops[reconnecting.id] != nil {
                return impact.confirm("保存并重连「\(reconnecting.title)」？")
            }
            if !impact.stops.isEmpty || !impact.warnings.isEmpty {
                return impact.confirm("保存\(app?.title ?? device.mirrorTitle)的设置？")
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

    private func launch(_ current: MirrorSession?) {
        guard save(reconnecting: current) else { return }
        if let current {
            if current.projection == nil, current.phase == .stopping {
                session.resumeFullAfterPermissionChange(current)
                return
            }
            let alert = NSAlert()
            alert.messageText = "重新投屏「\(current.title)」？"
            alert.informativeText = "只重连这个窗口，虚拟屏任务可能重新加载，未保存的内容可能丢失。取消仍保留设置。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "重新投屏")
            guard alert.runModal() == .alertSecondButtonReturn, current === mirror, current.isCurrent else { return }
            session.reconnectSingleSession(current)
        } else if let app {
            guard model?.launch(app) == true else { error = "设置已保存，投屏未启动。"; return }
        }
        if app != nil { dismiss() }
    }
}

private struct ProjectionChooser: View {
    let library: ProjectionLibrary
    let mode: ProjectionMode
    let follow: String
    let selected: UUID?
    let choose: (UUID?) -> Void
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("搜索名称、描述或参数", text: $query)
            option(follow, nil, nil)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(library.list(mode).filter { $0.matches(query) }) { item in
                        option(item.name, item.id, item.values.summary)
                    }
                }
            }.frame(maxHeight: 270)
        }.padding(12).frame(width: 335)
    }

    private func option(_ name: String, _ id: UUID?, _ summary: String?) -> some View {
        Button { choose(id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).lineLimit(1)
                    if let summary { Text(summary).font(.caption).foregroundStyle(MCTheme.textSecondary) }
                }
                Spacer()
                if id == selected { Image(systemName: "checkmark").foregroundStyle(MCTheme.accent) }
            }.padding(5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// SwiftUI's Settings and Window scenes on macOS 13 don't expose a close
/// veto. Interpose only while a draft exists, forwarding the scene's other
/// delegate methods and restoring its delegate when the editor goes away.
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
