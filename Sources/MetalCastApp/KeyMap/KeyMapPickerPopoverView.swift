import SwiftUI

public enum KeyMapFilterTab: String, CaseIterable, Identifiable {
    case all
    case pinned
    case builtin
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .pinned: return "星标"
        case .builtin: return "内置"
        case .custom: return "自定义"
        }
    }
}

public struct KeyMapSourceBadge: View {
    public let source: KeyMapPresetSource

    public init(source: KeyMapPresetSource) {
        self.source = source
    }

    public var body: some View {
        Text(source.badgeTitle)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundColor(source == .custom ? MCTheme.accent : MCTheme.textSecondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(source == .custom ? MCTheme.accentSoft : MCTheme.controlWell)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(source == .custom ? Color.clear : MCTheme.borderSubtle, lineWidth: 1)
            )
            .fixedSize()
    }
}

public struct KeyMapSelectorTriggerButton: View {
    public let preset: KeyMapPreset?
    public let totalCount: Int
    public let isMappingEnabled: Bool
    public let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    public init(
        preset: KeyMapPreset?,
        totalCount: Int,
        isMappingEnabled: Bool,
        action: @escaping () -> Void
    ) {
        self.preset = preset
        self.totalCount = totalCount
        self.isMappingEnabled = isMappingEnabled
        self.action = action
    }

    private var isActiveStyle: Bool {
        isMappingEnabled && isEnabled
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Text(preset?.shortTitle ?? "暂无映射方案")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isActiveStyle ? MCTheme.textPrimary : MCTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let preset {
                        KeyMapSourceBadge(source: preset.source)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Text(isMappingEnabled ? "共 \(totalCount) 套" : "已暂停 · \(totalCount) 套")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(MCTheme.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(MCTheme.textSecondary)
                }
                .fixedSize()
            }
            .opacity(isActiveStyle ? 1.0 : 0.58)
            .padding(.horizontal, 10)
            .frame(minWidth: 210, maxWidth: 340)
            .frame(height: 30)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .fill(MCTheme.cardSubtle)
                    if isHovered && isEnabled {
                        RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                            .fill(MCTheme.hoverFill)
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(
                        (isHovered && isEnabled) ? MCTheme.borderStrong : MCTheme.border,
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(preset.map { "\($0.displayName) (\($0.fileName))" } ?? "选择键鼠映射方案")
    }
}

public struct KeyMapPickerPopoverView: View {
    @ObservedObject var keyMap: KeyMapManager
    let selectedID: String?
    let select: (String) -> Void
    let onOpenDirectory: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedTab: KeyMapFilterTab
    @FocusState private var isSearchFocused: Bool

    public init(
        keyMap: KeyMapManager,
        selectedID: String?,
        select: @escaping (String) -> Void,
        initialFilter: KeyMapFilterTab = .all,
        onOpenDirectory: @escaping () -> Void
    ) {
        self.keyMap = keyMap
        self.selectedID = selectedID
        self.select = select
        self._selectedTab = State(initialValue: initialFilter)
        self.onOpenDirectory = onOpenDirectory
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPresets: [KeyMapPreset] {
        let query = trimmedQuery.lowercased()
        return keyMap.availablePresets.filter { preset in
            switch selectedTab {
            case .all:
                break
            case .pinned:
                if !keyMap.isPinned(preset.id) { return false }
            case .builtin:
                if preset.source != .builtin { return false }
            case .custom:
                if preset.source != .custom { return false }
            }

            guard !query.isEmpty else { return true }
            return preset.shortTitle.lowercased().contains(query)
                || preset.displayName.lowercased().contains(query)
                || preset.fileName.lowercased().contains(query)
                || preset.summary.lowercased().contains(query)
        }
    }

    private func count(for tab: KeyMapFilterTab) -> Int {
        switch tab {
        case .all:
            return keyMap.availablePresets.count
        case .pinned:
            return keyMap.availablePresets.filter { keyMap.isPinned($0.id) }.count
        case .builtin:
            return keyMap.availablePresets.filter { $0.source == .builtin }.count
        case .custom:
            return keyMap.availablePresets.filter { $0.source == .custom }.count
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundColor(MCTheme.textTertiary)

                    TextField("搜索游戏名、文件名或键位…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textPrimary)
                        .focused($isSearchFocused)

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                            isSearchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundColor(MCTheme.textTertiary)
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

                HStack(spacing: 4) {
                    ForEach(KeyMapFilterTab.allCases) { tab in
                        let active = selectedTab == tab
                        Button {
                            selectedTab = tab
                        } label: {
                            Text("\(tab.title) (\(count(for: tab)))")
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .foregroundColor(active ? MCTheme.accent : MCTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? MCTheme.accentSoft : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(active ? MCTheme.accentBorder : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 11)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle()
                .fill(MCTheme.borderSubtle)
                .frame(height: 1)

            if filteredPresets.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18))
                        .foregroundColor(MCTheme.textTertiary)
                    Text("未找到匹配的映射方案")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(MCTheme.textSecondary)
                    Text("试试清除筛选，或打开目录添加自定义 JSON 配置")
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if selectedTab == .all && trimmedQuery.isEmpty {
                            let pinnedItems = filteredPresets.filter { keyMap.isPinned($0.id) }
                            let otherItems = filteredPresets.filter { !keyMap.isPinned($0.id) }

                            if !pinnedItems.isEmpty {
                                sectionHeader("常用置顶 (\(pinnedItems.count))")
                                ForEach(pinnedItems) { preset in
                                    presetRow(preset)
                                }
                            }

                            if !otherItems.isEmpty {
                                sectionHeader("全部方案 (\(otherItems.count))")
                                ForEach(otherItems) { preset in
                                    presetRow(preset)
                                }
                            }
                        } else {
                            ForEach(filteredPresets) { preset in
                                presetRow(preset)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 260)
            }

            Rectangle()
                .fill(MCTheme.borderSubtle)
                .frame(height: 1)

            HStack(spacing: 8) {
                Button {
                    keyMap.refreshPresets()
                } label: {
                    Label("刷新目录", systemImage: "arrow.clockwise")
                        .lineLimit(1)
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))

                Spacer()

                Button {
                    dismiss()
                    onOpenDirectory()
                } label: {
                    Label("打开 JSON 目录", systemImage: "folder")
                        .lineLimit(1)
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(MCTheme.cardSubtle)
        }
        .frame(width: 412)
        .background(MCTheme.cardSurface)
        .onAppear {
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(MCTheme.textTertiary)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    private func presetRow(_ preset: KeyMapPreset) -> some View {
        KeyMapPopoverPresetRow(
            preset: preset,
            isSelected: selectedID == preset.id,
            isPinned: keyMap.isPinned(preset.id),
            onTogglePin: {
                keyMap.togglePin(preset.id)
            },
            onSelect: {
                select(preset.id)
                dismiss()
            }
        )
    }
}

private struct KeyMapPopoverPresetRow: View {
    let preset: KeyMapPreset
    let isSelected: Bool
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "star.fill" : "star")
                    .font(.system(size: 11.5))
                    .foregroundColor(isPinned ? MCTheme.warning : MCTheme.textTertiary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPinned ? "取消置顶" : "置顶为常用")

            Button(action: onSelect) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.shortTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                                .lineLimit(1)

                            Text(preset.fileName)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(MCTheme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Text(preset.summary)
                            .font(.system(size: 10.5))
                            .foregroundColor(MCTheme.textTertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 6) {
                        Text("\(preset.keysCount) 键")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundColor(MCTheme.textTertiary)

                        KeyMapSourceBadge(source: preset.source)

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(MCTheme.accent)
                        }
                    }
                    .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
