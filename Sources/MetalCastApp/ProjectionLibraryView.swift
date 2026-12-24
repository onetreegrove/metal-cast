import MetalCastCore
import SwiftUI

enum ProfileColumn: String, CaseIterable {
    case name = "方案名称", edge = "编码长边", fps = "最大帧率", rate = "目标码率", codec = "视频编码", references = "直接引用"

    func order(_ lhs: ProjectionProfile, _ rhs: ProjectionProfile, _ counts: [UUID: Int]) -> ComparisonResult {
        func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            if a == b { return .orderedSame }
            return a < b ? .orderedAscending : .orderedDescending
        }
        switch self {
        case .name: return lhs.name.localizedStandardCompare(rhs.name)
        case .edge: return compare(lhs.values.edge ?? 0, rhs.values.edge ?? 0)
        case .fps: return compare(lhs.values.fps ?? 0, rhs.values.fps ?? 0)
        case .rate: return compare(lhs.values.bitrate ?? 0, rhs.values.bitrate ?? 0)
        case .codec: return compare(lhs.values.codec ?? "", rhs.values.codec ?? "")
        case .references: return compare(counts[lhs.id] ?? 0, counts[rhs.id] ?? 0)
        }
    }
}

struct ProfileFilter {
    enum Usage: String, CaseIterable { case all = "全部引用", used = "有直接引用", unused = "无直接引用" }
    var query = ""
    var usage = Usage.all
    var column: ProfileColumn?
    var descending = false

    mutating func sort(_ key: ProfileColumn) {
        if column != key { column = key; descending = false }
        else if !descending { descending = true }
        else { column = nil; descending = false }
    }

    func results(_ library: ProjectionLibrary, counts: [UUID: Int]) -> [ProjectionProfile] {
        library.profiles.filter {
            $0.matches(query) && (usage == .all || (usage == .used) == ((counts[$0.id] ?? 0) > 0))
        }.sorted { a, b in
            if a.id == b.id { return false }
            if a.id == library.defaultProfileID { return true }
            if b.id == library.defaultProfileID { return false }
            guard let column else { return false }
            return column.order(a, b, counts) == (descending ? .orderedDescending : .orderedAscending)
        }
    }
}

@MainActor
struct ProjectionLibraryView: View {
    @ObservedObject var session: SessionManager
    @ObservedObject var navigation: PreferencesNavigation
    private enum ActiveModal: Identifiable {
        case references(ProfileReferencesState)
        case delete(DeleteProfileState)

        var id: String {
            switch self {
            case .references(let state): return "refs-\(state.id.uuidString)"
            case .delete(let state): return "del-\(state.profile.id.uuidString)"
            }
        }
    }

    private struct ProfileReferencesState: Identifiable {
        let id = UUID()
        let name: String
        let direct: [String]
        let indirect: [String]
    }

    private struct DeleteProfileState: Identifiable {
        let profile: ProjectionProfile
        let snapshot: ProjectionSnapshot
        let others: [ProjectionProfile]
        let directCount: Int
        let isDefault: Bool
        var id: UUID { profile.id }
    }

    private struct PendingDeleteCommit {
        let profile: ProjectionProfile
        let snapshot: ProjectionSnapshot
        let replacement: UUID?
        let freeze: Bool
    }

    @State private var filter = ProfileFilter()
    @State private var original: ProjectionProfile?
    @State private var draft: ProjectionProfile?
    @State private var history: [ProjectionProfile] = []
    @State private var error = ""
    @State private var hovered: UUID?
    @State private var activeModal: ActiveModal?
    @State private var pendingDelete: PendingDeleteCommit?
    @FocusState private var searching: Bool

    private var dirty: Bool { draft != original }

    var body: some View {
        let state = session.projectionSnapshot()
        let counts = state.links.values.compactMap(\.profileID).reduce(into: [UUID: Int]()) { $0[$1, default: 0] += 1 }
        let matches = filter.results(state.library, counts: counts)
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                // Keep the list mounted to preserve the exact scroll position.
                catalog(state, items: matches, counts: counts)
                    .opacity(draft == nil ? 1 : 0).disabled(draft != nil)
                    .accessibilityHidden(draft != nil)
                if let item = draft {
                    editor(item, state: state, count: counts[item.id] ?? 0).id(item.id)
                }
            }
            if state.library.unreadable == true {
                Text("无法读取投屏方案库。已保留原始数据，并暂停控制和配置写入。").foregroundStyle(MCTheme.warning)
            } else if !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(MCTheme.warning)
            }
        }
        .padding(18)
        .disabled(state.library.unreadable == true)
        .background {
            if dirty { ProjectionCloseGate(edits: navigation.guardEdits).frame(width: 0, height: 0) }
        }
        .onChange(of: dirty) { active in
            navigation.guardEdits.shouldLeave = active ? {
                !dirty || ProjectionEditGuard.resolve(save: { save() }, discard: { close() })
            } : nil
        }
        .onDisappear { navigation.guardEdits.shouldLeave = nil }
        .onExitCommand {
            if draft != nil { back() }
            else { filter.query = ""; searching = false }
        }
        .sheet(item: $activeModal, onDismiss: {
            if let pending = pendingDelete {
                pendingDelete = nil
                commitDelete(pending.profile, from: pending.snapshot, replacement: pending.replacement, freeze: pending.freeze)
            }
        }) { modal in
            switch modal {
            case .references(let state):
                ProfileReferencesSheet(
                    name: state.name,
                    direct: state.direct,
                    indirect: state.indirect
                ) {
                    activeModal = nil
                }
            case .delete(let state):
                DeleteProjectionProfileSheet(
                    profileName: state.profile.name,
                    others: state.others,
                    directCount: state.directCount,
                    isDefault: state.isDefault,
                    onCancel: { activeModal = nil },
                    onConfirm: { replacement, freeze in
                        pendingDelete = PendingDeleteCommit(
                            profile: state.profile,
                            snapshot: state.snapshot,
                            replacement: replacement,
                            freeze: freeze
                        )
                        activeModal = nil
                    }
                )
            }
        }
    }

    private func catalog(_ state: ProjectionSnapshot, items: [ProjectionProfile], counts: [UUID: Int]) -> some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 670
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("投屏方案").font(.system(size: 19, weight: .bold))
                    Spacer()
                    Button { begin(nil, from: state.library) } label: { Label("新建", systemImage: "plus") }
                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                }
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(MCTheme.textTertiary)
                        TextField("搜索方案、描述或参数", text: $filter.query)
                            .textFieldStyle(.plain).focused($searching)
                            .onSubmit { if let first = items.first { begin(first, from: state.library) } }
                        if !filter.query.isEmpty {
                            Button { filter.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9).frame(height: 29)
                    .background(MCTheme.controlWell, in: RoundedRectangle(cornerRadius: 6))
                    .background(Button("查找") { searching = true }.keyboardShortcut("f").hidden())
                    Picker("直接引用", selection: $filter.usage) {
                        ForEach(ProfileFilter.Usage.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
                    }.labelsHidden().frame(width: 115)
                    if compact {
                        Menu {
                            ForEach(ProfileColumn.allCases, id: \.self) { key in
                                Button(key.rawValue + indicator(key)) { filter.sort(key) }
                            }
                        } label: { Image(systemName: "arrow.up.arrow.down") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }
                }
                MCCard(padding: 0) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            ForEach(compact ? [.name, .references] : ProfileColumn.allCases, id: \.self) { key in
                                Button(key.rawValue + indicator(key)) { filter.sort(key) }
                                    .buttonStyle(.plain).lineLimit(1)
                                    .frame(maxWidth: key == .name ? .infinity : nil, alignment: .leading)
                                    .frame(width: key == .name ? nil : 87)
                            }
                            Color.clear.frame(width: 28, height: 1)
                        }
                        .padding(.horizontal, 10).frame(height: 33).font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MCTheme.textSecondary).background(MCTheme.cardSubtle)
                        Divider()
                        if items.isEmpty {
                            VStack(spacing: 8) {
                                Text(state.library.profiles.isEmpty ? "暂无方案，当前使用内置基础值" : "没有匹配的方案")
                                if !state.library.profiles.isEmpty { Button("清除筛选") { filter = .init() } }
                            }.foregroundStyle(MCTheme.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(items) { item in
                                        row(item, state: state, count: counts[item.id] ?? 0, compact: compact)
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                }
                HStack {
                    Text("\(items.count) / \(state.library.profiles.count) 套").monospacedDigit()
                    Text("★ 为投屏默认方案").lineLimit(1)
                    Spacer()
                    Button("恢复初始方案…") { restore(state) }.buttonStyle(.plain).foregroundStyle(MCTheme.accent)
                }.font(.caption).foregroundStyle(MCTheme.textSecondary)
            }
        }
    }

    private func row(_ item: ProjectionProfile, state: ProjectionSnapshot, count: Int, compact: Bool) -> some View {
        let isDefault = state.library.defaultProfileID == item.id
        return HStack(spacing: 0) {
            Button { begin(item, from: state.library) } label: {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            if isDefault { Image(systemName: "star.fill").foregroundStyle(MCTheme.accent).help("全局默认") }
                        }
                        if compact || !item.detail.isEmpty {
                            Text(compact ? item.values.summary : item.detail).font(.caption)
                                .foregroundStyle(MCTheme.textSecondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !compact {
                        Text(item.values.edgeTitle).frame(width: 87)
                        Text(item.values.fpsTitle).frame(width: 87)
                        Text(item.values.rateTitle).frame(width: 87)
                        Text(VideoEncoders.name(item.values.codec ?? "auto")).frame(width: 87)
                    }
                }
                .monospacedDigit().lineLimit(1).frame(height: 52).contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.name + " · " + item.detail)
            Button("\(count) 处") { references(item, state) }
                .buttonStyle(.plain).foregroundStyle(MCTheme.accent).frame(width: 87)
            Menu {
                Button("编辑方案…") { begin(item, from: state.library) }
                Button("设为默认") { star(item, state) }.disabled(isDefault)
                Button("查看引用…") { references(item, state) }
                Button("复制方案…") { begin(item, from: state.library, copy: true) }
                Divider()
                Button("删除方案…", role: .destructive) { delete(item, state) }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 28)
        }
        .padding(.horizontal, 10).font(.system(size: 12))
        .background(hovered == item.id ? MCTheme.hoverFill : Color.clear)
        .onHover { inside in hovered = inside ? item.id : nil }
    }

    private func editor(_ item: ProjectionProfile, state: ProjectionSnapshot, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Button { back() } label: { Label("方案列表", systemImage: "chevron.left") }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                Text("投屏").font(.callout).foregroundStyle(MCTheme.textSecondary)
                Spacer()
                if let original {
                    Button("直接引用 \(count) 处") { references(original, state) }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    Menu {
                        Button("设为默认") { star(original, state) }.disabled(state.library.defaultProfileID == item.id)
                        Button("复制方案…") { begin(original, from: state.library, copy: true) }
                        Button("删除方案…", role: .destructive) { delete(original, state) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(dirty)
                } else {
                    Menu("从方案填入") {
                        Button("内置基础值") { edit { $0.values = .base } }
                        ForEach(state.library.profiles) { profile in
                            Button(profile.name) { edit { $0.values = profile.values } }
                        }
                    }.fixedSize()
                }
            }
            HStack {
                if state.library.defaultProfileID == item.id { Image(systemName: "star.fill").foregroundStyle(MCTheme.accent) }
                TextField("方案名称", text: binding(\.name, item)).font(.system(size: 15, weight: .semibold))
                TextField("描述（可选）", text: binding(\.detail, item))
            }
            ProjectionFieldsView(base: .base, patch: binding(\.values, item))
            Divider()
            HStack {
                Button { if let last = history.popLast() { draft = last } } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true)).keyboardShortcut("z").disabled(history.isEmpty)
                Text(dirty ? "有未保存的更改" : "已保存").font(.caption).foregroundStyle(MCTheme.textSecondary)
                Spacer()
                Button("放弃更改") { if let original { draft = original; history = []; error = "" } else { close() } }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true)).disabled(!dirty)
                Button(original == nil ? "创建方案" : "保存更改") { _ = save() }.keyboardShortcut("s")
                    .buttonStyle(MCButtonStyle(.primary, compact: true)).disabled(!dirty || item.values.validationError != nil)
            }
        }
    }

    private func indicator(_ key: ProfileColumn) -> String { filter.column == key ? (filter.descending ? " ↓" : " ↑") : "" }

    private func binding<T>(_ path: WritableKeyPath<ProjectionProfile, T>, _ item: ProjectionProfile) -> Binding<T> {
        Binding(get: { (draft ?? item)[keyPath: path] }, set: { value in edit { $0[keyPath: path] = value } })
    }

    private func edit(_ update: (inout ProjectionProfile) -> Void) {
        guard var next = draft else { return }
        let previous = next
        update(&next)
        if previous != next { history = Array(history.suffix(49)) + [previous]; draft = next; error = "" }
    }

    private func begin(_ item: ProjectionProfile?, from library: ProjectionLibrary, copy: Bool = false) {
        searching = false
        error = ""
        history = []
        original = copy ? nil : item
        if let item, !copy { draft = item }
        else {
            let name = library.uniqueName(item.map { $0.name + " 副本" } ?? "新建方案")
            draft = .init(name: name, detail: item?.detail ?? "", values: item?.values ?? .base)
        }
    }

    private func close() { draft = nil; original = nil; history = []; error = "" }
    private func back() {
        if !dirty || ProjectionEditGuard.resolve(save: { save() }) { close() }
    }

    private func save() -> Bool {
        let state = session.projectionSnapshot()
        guard let item = draft, state.library.profile(item.id) == original else {
            error = "方案已变化，请重新打开。"; return false
        }
        var next = state
        guard next.library.put(item) else { error = item.values.validationError ?? "方案名不能为空，也不能与现有方案重名。"; return false }
        let changed = session.commitProjection(next, from: state) { impact in
            if original?.values == item.values { return true }
            if !impact.changes.isEmpty || !impact.stops.isEmpty {
                return impact.confirm("保存「\(item.name)」并更新跟随者？")
            }
            return impactCheck(item, impact: impact)
        }
        guard changed else { error = "方案未保存。"; return false }
        original = next.library.profile(item.id)
        draft = original
        error = ""
        history = []
        return true
    }

    private func impactCheck(_ item: ProjectionProfile, impact: ProjectionImpact) -> Bool {
        var result = impact
        result.compare(original?.values ?? .base, item.values, label: item.name)
        return result.warnings.isEmpty || result.confirm("确认更改敏感设置？")
    }

    private func star(_ item: ProjectionProfile, _ state: ProjectionSnapshot) {
        var next = state
        next.library.defaultProfileID = item.id
        _ = session.commitProjection(next, from: state) { $0.confirm("将「\(item.name)」设为默认方案？") }
    }

    private func restore(_ state: ProjectionSnapshot) {
        var next = state
        next.library.restore()
        let count = next.library.profiles.count - state.library.profiles.count
        guard count > 0 else { error = "初始方案均已存在。"; return }
        if session.commitProjection(next, from: state, confirm: {
            $0.confirm("补回 \(count) 套初始方案？已有方案和引用将保留。")
        }) { error = ""; filter = .init() }
    }

    private func references(_ item: ProjectionProfile, _ state: ProjectionSnapshot) {
        let direct = state.references(item, direct: true)
        let indirect = state.references(item, direct: false)
        activeModal = .references(.init(name: item.name, direct: direct, indirect: indirect))
    }

    private func delete(_ item: ProjectionProfile, _ state: ProjectionSnapshot) {
        let others = state.library.profiles.filter { $0.id != item.id }
        let direct = state.references(item, direct: true).count
        let isDefault = state.library.defaultProfileID == item.id
        activeModal = .delete(.init(
            profile: item,
            snapshot: state,
            others: others,
            directCount: direct,
            isDefault: isDefault
        ))
    }

    private func commitDelete(_ item: ProjectionProfile, from state: ProjectionSnapshot, replacement: UUID?, freeze: Bool) {
        guard session.projectionSnapshot() == state else {
            error = "配置或设备状态已变化，请刷新后重试。"
            return
        }
        var next = state
        guard next.delete(item, replacement: replacement, freeze: freeze) else {
            error = "方案状态已变化，请刷新后重试。"
            return
        }
        var userCancelled = false
        let committed = session.commitProjection(next, from: state, confirm: { impact in
            if impact.changes.isEmpty { return true }
            let accepted = impact.confirm("确认删除并更新以下配置？")
            if !accepted { userCancelled = true }
            return accepted
        })
        if committed {
            close()
        } else if !userCancelled {
            error = "配置或设备状态已变化，删除未执行。"
        }
    }
}

private struct ProfileReferencesSheet: View {
    let name: String
    let direct: [String]
    let indirect: [String]
    let onClose: () -> Void

    var body: some View {
        let entries = direct.map { ("直接选择", $0, MCPillTone.accent) } + indirect.map { ("间接跟随", $0, MCPillTone.neutral) }
        MCSheetContainer(
            title: "「\(name)」的引用",
            subtitle: "直接选择 \(direct.count) 处，间接跟随 \(indirect.count) 处。仅统计本机已保存的设备配置。",
            width: 480,
            bodyPadding: 18,
            close: onClose,
            content: {
                if entries.isEmpty {
                    MCCard(padding: 20) {
                        Text("当前没有设备配置引用这套投屏方案。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MCTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    ScrollView {
                        MCCard(padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(entries.enumerated()), id: \.offset) { idx, entry in
                                    if idx > 0 {
                                        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                                    }
                                    HStack(spacing: 10) {
                                        MCPillBadge(entry.0, tone: entry.2)
                                        Text(entry.1)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(MCTheme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                }
            },
            footerTrailing: {
                Button("完成", action: onClose)
                    .buttonStyle(MCButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        )
    }
}

private struct DeleteProjectionProfileSheet: View {
    let profileName: String
    let others: [ProjectionProfile]
    let directCount: Int
    let isDefault: Bool
    let onCancel: () -> Void
    let onConfirm: (UUID?, Bool) -> Void

    @State private var selectedReplacementID: UUID?
    @State private var freezeDirectValues = false

    init(
        profileName: String,
        others: [ProjectionProfile],
        directCount: Int,
        isDefault: Bool,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (UUID?, Bool) -> Void
    ) {
        self.profileName = profileName
        self.others = others
        self.directCount = directCount
        self.isDefault = isDefault
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _selectedReplacementID = State(initialValue: others.first?.id)
    }

    private var subtitle: String {
        if others.isEmpty {
            return "这是最后一套方案。\(directCount) 个直接引用将固定原来的最终值，其余跟随者回到基础值。"
        }
        return "将删除「\(profileName)」（直接引用 \(directCount) 处，换用替代方案时保留单独设置）。"
    }

    var body: some View {
        MCSheetContainer(
            title: "删除投屏方案",
            subtitle: subtitle,
            width: 470,
            bodyPadding: 18,
            close: onCancel,
            content: {
                VStack(alignment: .leading, spacing: 14) {
                    if !others.isEmpty && (isDefault || directCount > 0) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(isDefault ? "新默认方案及替代方案" : "替代方案")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(MCTheme.textPrimary)
                            Picker("", selection: $selectedReplacementID) {
                                ForEach(others) { option in
                                    Text(option.name).tag(Optional(option.id))
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if directCount > 0 {
                            Toggle("将直接引用者的全部最终值固定在本地（不再跟随替代方案）", isOn: $freezeDirectValues)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12))
                        }
                    }

                    Text("此操作无法撤销，删除后不可恢复原方案预设。")
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.danger)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MCTheme.dangerSoft, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                }
            },
            footerLeading: {
                Text("间接跟随关系保持不变")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textTertiary)
            },
            footerTrailing: {
                Button("取消", action: onCancel)
                    .buttonStyle(MCButtonStyle(.secondary))
                Button("删除方案") {
                    onConfirm(selectedReplacementID, freezeDirectValues)
                }
                .buttonStyle(MCButtonStyle(.destructive))
            }
        )
    }
}
