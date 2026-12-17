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

    func results(_ library: ProjectionLibrary, mode: ProjectionMode, counts: [UUID: Int]) -> [ProjectionProfile] {
        library.list(mode).filter {
            $0.matches(query) && (usage == .all || (usage == .used) == ((counts[$0.id] ?? 0) > 0))
        }.sorted { a, b in
            if a.id == b.id { return false }
            if a.id == library.defaults[mode] { return true }
            if b.id == library.defaults[mode] { return false }
            guard let column else { return false }
            return column.order(a, b, counts) == (descending ? .orderedDescending : .orderedAscending)
        }
    }
}

@MainActor
struct ProjectionLibraryView: View {
    @ObservedObject var session: SessionManager
    @ObservedObject var navigation: PreferencesNavigation
    @State private var filter = ProfileFilter()
    @State private var original: ProjectionProfile?
    @State private var draft: ProjectionProfile?
    @State private var history: [ProjectionProfile] = []
    @State private var error = ""
    @State private var hovered: UUID?
    @FocusState private var searching: Bool

    private var mode: ProjectionMode { navigation.mode }
    private var dirty: Bool { draft != original }

    var body: some View {
        let state = session.projectionSnapshot()
        let counts = state.links.values.compactMap(\.profileID).reduce(into: [UUID: Int]()) { $0[$1, default: 0] += 1 }
        let matches = filter.results(state.library, mode: mode, counts: counts)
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
    }

    private func catalog(_ state: ProjectionSnapshot, items: [ProjectionProfile], counts: [UUID: Int]) -> some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 670
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("投屏方案").font(.system(size: 19, weight: .bold))
                    Spacer()
                    MCSegmentedControl(options: ProjectionMode.allCases.map { .init($0.title, value: $0) },
                                       selection: $navigation.mode)
                        .frame(width: compact ? 178 : 214)
                        .onChange(of: navigation.mode) { _ in filter = .init(); error = "" }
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
                                Text(state.library.list(mode).isEmpty ? "暂无方案，当前使用内置基础值" : "没有匹配的方案")
                                if !state.library.list(mode).isEmpty { Button("清除筛选") { filter = .init() } }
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
                    Text("\(items.count) / \(state.library.list(mode).count) 套").monospacedDigit()
                    Text("★ 为\(mode.title)默认方案").lineLimit(1)
                    Spacer()
                    Button("恢复初始方案…") { restore(state) }.buttonStyle(.plain).foregroundStyle(MCTheme.accent)
                }.font(.caption).foregroundStyle(MCTheme.textSecondary)
            }
        }
    }

    private func row(_ item: ProjectionProfile, state: ProjectionSnapshot, count: Int, compact: Bool) -> some View {
        let isDefault = state.library.defaults[mode] == item.id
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
                Text(mode.title).font(.callout).foregroundStyle(MCTheme.textSecondary)
                Spacer()
                if let original {
                    Button("直接引用 \(count) 处") { references(original, state) }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    Menu {
                        Button("设为默认") { star(original, state) }.disabled(state.library.defaults[mode] == item.id)
                        Button("复制方案…") { begin(original, from: state.library, copy: true) }
                        Button("删除方案…", role: .destructive) { delete(original, state) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(dirty)
                } else {
                    Menu("从方案填入") {
                        Button("内置基础值") { edit { $0.values = .base(mode) } }
                        ForEach(state.library.list(mode)) { profile in
                            Button(profile.name) { edit { $0.values = profile.values } }
                        }
                    }.fixedSize()
                }
            }
            HStack {
                if state.library.defaults[mode] == item.id { Image(systemName: "star.fill").foregroundStyle(MCTheme.accent) }
                TextField("方案名称", text: binding(\.name, item)).font(.system(size: 15, weight: .semibold))
                TextField("描述（可选）", text: binding(\.detail, item))
            }
            ProjectionFieldsView(mode: mode, base: .base(mode), patch: binding(\.values, item))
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
            let name = library.uniqueName(item.map { $0.name + " 副本" } ?? "新建方案", mode: mode)
            draft = .init(mode: mode, name: name, detail: item?.detail ?? "", values: item?.values ?? .base(mode))
        }
    }

    private func close() { draft = nil; original = nil; history = []; error = "" }
    private func back() {
        if !dirty || ProjectionEditGuard.resolve(save: { save() }) { close() }
    }

    private func save() -> Bool {
        let state = session.projectionSnapshot()
        guard let item = draft, state.library.profile(mode, item.id) == original else {
            error = "方案已变化，请重新打开。"; return false
        }
        var next = state
        guard next.library.put(item) else { error = item.values.validationError ?? "方案名不能为空，也不能与同模式下的方案重名。"; return false }
        let changed = session.commitProjection(next, from: state) { impact in
            if original?.values == item.values { return true }
            if !impact.changes.isEmpty || !impact.stops.isEmpty {
                return impact.confirm("保存「\(item.name)」并更新跟随者？")
            }
            return impactCheck(item, impact: impact)
        }
        guard changed else { error = "方案未保存。"; return false }
        original = next.library.profile(mode, item.id)
        draft = original
        error = ""
        history = []
        return true
    }

    private func impactCheck(_ item: ProjectionProfile, impact: ProjectionImpact) -> Bool {
        var result = impact
        result.compare(original?.values ?? .base(mode), item.values, label: item.name)
        return result.warnings.isEmpty || result.confirm("确认更改敏感设置？")
    }

    private func star(_ item: ProjectionProfile, _ state: ProjectionSnapshot) {
        var next = state
        next.library.defaults[mode] = item.id
        _ = session.commitProjection(next, from: state) { $0.confirm("将「\(item.name)」设为\(mode.title)默认方案？") }
    }

    private func restore(_ state: ProjectionSnapshot) {
        var next = state
        next.library.restore(mode)
        let count = next.library.profiles.count - state.library.profiles.count
        guard count > 0 else { error = "初始方案均已存在。"; return }
        if session.commitProjection(next, from: state, confirm: {
            $0.confirm("补回 \(count) 套初始方案？已有方案和引用将保留。")
        }) { error = ""; filter = .init() }
    }

    private func references(_ item: ProjectionProfile, _ state: ProjectionSnapshot) {
        let direct = state.references(item, direct: true)
        let indirect = state.references(item, direct: false)
        let alert = NSAlert()
        alert.messageText = "「\(item.name)」的引用"
        alert.informativeText = "直接选择 \(direct.count) 处，间接跟随 \(indirect.count) 处。仅统计本机已保存的配置和已读取的设备与应用。"
        let lines = direct.map { "直接选择  ·  " + $0 } + indirect.map { "间接跟随  ·  " + $0 }
        if !lines.isEmpty { alert.accessoryView = ProjectionImpact.list(lines) }
        alert.addButton(withTitle: "完成")
        alert.runModal()
    }

    private func delete(_ item: ProjectionProfile, _ state: ProjectionSnapshot) {
        let others = state.library.list(mode).filter { $0.id != item.id }
        let direct = state.references(item, direct: true).count
        let isDefault = state.library.defaults[mode] == item.id
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除「\(item.name)」？"
        alert.informativeText = others.isEmpty
            ? "这是最后一套方案。\(direct) 个直接引用将固定原来的最终值，其余跟随者回到基础值。"
            : "直接引用 \(direct) 处。换用替代方案时保留单独设置。间接跟随关系不变。"
        let menu = NSPopUpButton()
        menu.addItems(withTitles: others.map(\.name))
        let freeze = NSButton(checkboxWithTitle: "将直接引用者的全部最终值固定在本地", target: nil, action: nil)
        if !others.isEmpty && (isDefault || direct > 0) {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.addArrangedSubview(NSTextField(labelWithString: isDefault ? "新默认方案及替代方案" : "替代方案"))
            stack.addArrangedSubview(menu)
            if direct > 0 { stack.addArrangedSubview(freeze) }
            stack.frame.size = stack.fittingSize
            alert.accessoryView = stack
        }
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除方案")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let replacement = others.indices.contains(menu.indexOfSelectedItem) ? others[menu.indexOfSelectedItem].id : nil
        var next = state
        guard next.delete(item, replacement: replacement, freeze: freeze.state == .on) else { return }
        if session.commitProjection(next, from: state, confirm: { $0.changes.isEmpty || $0.confirm("确认删除并更新以下配置？") }) {
            close()
        }
    }
}
