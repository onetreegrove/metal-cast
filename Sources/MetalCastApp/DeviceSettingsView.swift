import MetalCastCore
import SwiftUI

@MainActor
final class ProjectionEditGuard: ObservableObject {
    var shouldLeave: (() -> Bool)?
    func leave() -> Bool { shouldLeave?() ?? true }

    static func resolve(save: () -> Bool, discard: () -> Void = {}) -> Bool {
        let spec = MCAlertSpec(
            title: "要保存投屏设置的更改吗？",
            symbol: "square.and.arrow.down.fill",
            tone: .warning,
            message: "放弃后将丢失当前未保存的草稿。",
            actions: [
                MCAlertAction(id: 2, title: "放弃更改", role: .destructiveOutline, placement: .leading),
                MCAlertAction(id: 0, title: "继续编辑", role: .cancel, isCancel: true),
                MCAlertAction(id: 1, title: "保存", role: .primary, isDefault: true)
            ]
        )
        switch MCAlert.run(spec) {
        case 1: return save()
        case 2: discard(); return true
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

    private var effective: ProjectionValues { library.resolve(draft.link, muMu: isMuMu) }
    private var bindingIssue: String? { library.bindingIssue(draft.link, muMu: isMuMu) }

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
        let name = draft.link.unreadable ? "请重新选择投屏方案" : draft.link.profileID.map { library.profile($0)?.name ?? "方案已删除，请重新选择" } ?? inherited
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
                        ProjectionChooser(
                            library: library,
                            automatic: automatic,
                            follow: follow,
                            selected: draft.link,
                            choose: { id, global in
                                picking = false
                                choose(id, global: global)
                            },
                            onManageLibrary: {
                                picking = false
                                DispatchQueue.main.async { openLibrary() }
                            }
                        )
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
            if let bindingIssue {
                Text(bindingIssue).font(.caption).foregroundStyle(MCTheme.warning)
            }
            if draft.link.legacy {
                Text("旧版独立值已保留，可通过更多菜单将相同项恢复跟随。").font(.caption).foregroundStyle(MCTheme.warning)
            }
            HStack {
                Toggle("设备只读保护", isOn: Binding(get: { draft.protected }, set: { enabled in edit { $0.protected = enabled } }))
                    .toggleStyle(.switch).controlSize(.small).fixedSize()
                Text(ProjectionImpact.readOnlyNotice)
                    .font(.caption).foregroundStyle(MCTheme.textSecondary)
            }.font(.callout)
            ProjectionFieldsView(base: baseline, patch: Binding(get: { draft.link.custom }, set: { value in
                edit { $0.link.custom = value }
            }), source: "方案", protected: draft.protected || bindingIssue != nil, encoders: session.videoEncoders[device.id],
                usesMuMuPacing: isMuMu, wireless: device.isRemoteVideoTransport)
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
                    .disabled(!mirror.isStreaming || !validTarget || bindingIssue != nil || effective.validationError != nil)
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
            Button("放弃") { cancel() }
                .buttonStyle(MCButtonStyle(.secondary, compact: true)).disabled(!dirty)
            Button("保存更改") {
                _ = save()
            }.keyboardShortcut("s").disabled(!dirty || !validTarget || bindingIssue != nil || effective.validationError != nil)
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
        guard draft.link.unreadable || id != draft.link.profileID || global != (draft.link.followsGlobal == true) else { return }
        var clear = false
        if draft.link.custom.count > 0 {
            let spec = MCAlertSpec(
                title: "切换方案时保留 \(draft.link.custom.count) 项单独设置吗？",
                symbol: "slider.horizontal.3",
                tone: .warning,
                message: "保留的项目继续使用自己的值，其他项目将跟随新选择。",
                actions: [
                    MCAlertAction(id: 2, title: "清除调整", role: .destructiveOutline, placement: .leading),
                    MCAlertAction(id: 0, title: "取消", role: .cancel, isCancel: true),
                    MCAlertAction(id: 1, title: "保留调整", role: .primary, isDefault: true)
                ]
            )
            let result = MCAlert.run(spec)
            guard result != 0 else { return }
            clear = result == 2
        }
        edit {
            if clear || $0.link.unreadable { $0.link = .init() }
            $0.link.profileID = id
            $0.link.followsGlobal = global ? true : nil
        }
    }

    private func openLibrary() {
        let navigation = PreferencesNavigation.shared
        guard navigation.guardEdits.leave() else { return }
        navigation.selected = .globalDefaults
        navigation.request = UUID()
        PreferencesWindow.show()
    }

    private func saveAs() {
        let old = session.projectionSnapshot()
        let defaultName = old.library.uniqueName((device.model ?? "我的") + "方案")
        guard let enteredName = MCAlert.prompt(
            title: "另存为投屏方案",
            symbol: "square.stack.3d.up.fill",
            tone: .accent,
            message: "复制当前最终值，包含尚未保存的调整。原来的跟随关系保持不变。",
            input: MCAlertInput(label: "方案名称", initialValue: defaultName, placeholder: "输入新方案名称"),
            confirmTitle: "创建"
        ) else { return }
        var next = old
        guard next.library.put(.init(name: enteredName, values: effective)) else {
            error = "请输入唯一的方案名称。"; return
        }
        if !session.commitProjection(next, from: old, confirm: {
            $0.changes.isEmpty || $0.confirm("首套方案将成为默认方案")
        }) { error = "未保存新方案，请检查配置后重试。" }
        else { session.statusMessage = "已另存方案「\(enteredName)」" }
    }

    @discardableResult
    private func save(reconnecting: MirrorSession? = nil) -> Bool {
        guard dirty else { return validTarget && saved == original }
        let old = session.projectionSnapshot()
        guard validTarget, saved == original, bindingIssue == nil, effective.validationError == nil,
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
        guard MCAlert.confirm(
            title: "重新投屏「\(current.title)」？",
            message: "将重连当前投屏窗口并应用新设置。取消仍保留已保存的配置。",
            confirmTitle: "重新投屏"
        ), current === mirror, current.isCurrent else { return }
        session.reconnectSingleSession(current)
    }
}

private struct ProjectionChooser: View {
    let library: ProjectionLibrary
    let automatic: String?
    let follow: String
    let selected: ProjectionLink
    let choose: (UUID?, Bool) -> Void
    let onManageLibrary: () -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredProfiles: [ProjectionProfile] {
        library.profiles.filter { $0.matches(trimmedQuery) }
    }

    private func matchesQuery(_ text: String?) -> Bool {
        guard !trimmedQuery.isEmpty else { return true }
        guard let text else { return false }
        return text.localizedCaseInsensitiveContains(trimmedQuery)
    }

    private var showAutomatic: Bool {
        guard let automatic else { return false }
        return matchesQuery(automatic) || matchesQuery("自动")
    }

    private var showFollow: Bool {
        matchesQuery(follow) || matchesQuery(library.profile(nil)?.values.summary) || matchesQuery("默认")
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MCTheme.textTertiary)
                    TextField("搜索方案名称、描述或参数…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textPrimary)
                        .focused($searchFocused)
                    if !query.isEmpty {
                        Button {
                            query = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(MCTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("清除搜索")
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 29)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MCTheme.controlWell)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MCTheme.border, lineWidth: 1)
                )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)

            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if showAutomatic || showFollow {
                        sectionHeader("继承规则")
                        if showAutomatic, let automatic {
                            option(automatic, nil, nil, badge: "自动")
                        }
                        if showFollow {
                            option(follow, nil, library.profile(nil)?.values.summary, badge: "默认", global: true)
                        }
                    }

                    if !filteredProfiles.isEmpty || (!showAutomatic && !showFollow) {
                        sectionHeader("可用方案 (\(filteredProfiles.count))")
                    }
                    if filteredProfiles.isEmpty && !showAutomatic && !showFollow {
                        VStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16))
                                .foregroundStyle(MCTheme.textTertiary)
                            Text("未找到匹配的投屏方案")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MCTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(filteredProfiles) { item in
                            option(
                                item.name,
                                item.id,
                                item.values.summary,
                                badge: library.defaultProfileID == item.id ? "星标" : nil
                            )
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 280)

            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)

            HStack {
                Text("选择后可继续微调单项覆盖")
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.textTertiary)
                Spacer()
                Button("管理方案…", action: onManageLibrary)
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(MCTheme.cardSubtle)
        }
        .frame(width: 360)
        .background(MCTheme.cardSurface)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(MCTheme.textTertiary)
            .padding(.horizontal, 8)
            .padding(.top, 5)
            .padding(.bottom, 2)
    }

    private func option(_ name: String, _ id: UUID?, _ summary: String?, badge: String? = nil, global: Bool = false) -> some View {
        let isSelected = !selected.unreadable && id == selected.profileID && (automatic == nil || global == (selected.followsGlobal == true))
        return ProjectionChooserRow(
            name: name,
            summary: summary,
            badge: badge,
            isSelected: isSelected
        ) {
            choose(id, global)
        }
    }
}

private struct ProjectionChooserRow: View {
    let name: String
    let summary: String?
    let badge: String?
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                        .lineLimit(1)
                    if let summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(MCTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let badge {
                    MCPillBadge(badge, tone: isSelected ? .accent : .neutral)
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(MCTheme.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(isSelected ? MCTheme.accentSoft : (isHovered ? MCTheme.hoverFill : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(isSelected ? MCTheme.accentBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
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
