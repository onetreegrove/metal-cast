import SwiftUI
import UniformTypeIdentifiers

struct TaskSwitcherView: View {
    @ObservedObject var model: TaskSwitcherModel
    @ObservedObject private var iconCache = AppIconCache.shared
    var isPopover = false
    @FocusState private var searchFocused: Bool
    @State private var hoveredID: String?
    @State private var draggingPinID: String?

    var body: some View {
        let isSearching = !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let running = model.runningItems
        let stopped = model.stoppedItems
        let pinned = model.pinnedItems
        let results = model.searchResults
        let nav = isSearching ? results : running + (model.stoppedExpanded ? stopped : [])
        let selectedID = nav.indices.contains(model.selectedIndex) ? nav[model.selectedIndex].id : nil

        VStack(spacing: 0) {
            header(runningCount: running.count)
            Divider().overlay(MCTheme.borderSubtle)

            if model.isReadOnly {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.system(size: 10))
                    Text("只读模式 · 仅可查看任务")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(MCTheme.warning)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MCTheme.warningSoft)
            }

            if let message = model.statusMessage, !message.isEmpty {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.warning)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MCTheme.warningSoft)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if isSearching {
                        sectionHeader("搜索 / 快速启动", count: results.count)
                        if results.isEmpty {
                            emptyHint("未匹配到已安装应用")
                        } else {
                            LazyVStack(spacing: 4) {
                                ForEach(results) { item in
                                    taskCard(item, selected: item.id == selectedID, isSearchResult: true)
                                }
                            }
                        }
                    } else {
                        if !pinned.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                sectionHeader("置顶常用", count: pinned.count)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                                    ForEach(Array(pinned.enumerated()), id: \.element.id) { index, item in
                                        pinTile(item, index: index, total: pinned.count)
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            sectionHeader("运行中", count: running.count)
                            if running.isEmpty {
                                emptyHint("当前没有后台运行的应用")
                            } else {
                                LazyVStack(spacing: 4) {
                                    ForEach(running) { item in
                                        taskCard(item, selected: item.id == selectedID, isSearchResult: false)
                                    }
                                }
                            }
                        }

                        if !stopped.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        model.stoppedExpanded.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: model.stoppedExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9.5, weight: .semibold))
                                        Text("最近已停止")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Spacer()
                                        Text("\(stopped.count)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                    }
                                    .foregroundStyle(MCTheme.textTertiary)
                                    .padding(.horizontal, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if model.stoppedExpanded {
                                    LazyVStack(spacing: 4) {
                                        ForEach(stopped) { item in
                                            taskCard(item, selected: item.id == selectedID, isSearchResult: false)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 9)
            }

            Divider().overlay(MCTheme.borderSubtle)
            footer
        }
        .frame(width: isPopover ? 276 : nil)
        .frame(height: isPopover ? 420 : nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MCTheme.sidebarBackground)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: model.searchFocusRequest) { _ in
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private func header(runningCount: Int) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("多任务")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                Text("\(runningCount) 运行")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(MCTheme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(MCTheme.accentSoft, in: Capsule())
                Spacer()
                Button {
                    Task { await model.refreshNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MCTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .opacity(model.isRefreshing ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .disabled(model.isRefreshing)
                .help("刷新任务列表")

                Button {
                    model.onRequestClosePanel?()
                } label: {
                    Image(systemName: isPopover ? "xmark" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MCTheme.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("收起多任务 (Esc)")
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.textTertiary)
                TextField("搜索应用、包名或分身…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .onSubmit {
                        model.activateSelected()
                    }
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(MCTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 29)
            .background(MCTheme.controlWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
            )
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
            Spacer()
            Text("\(count)")
                .font(.system(size: 10.5, design: .monospaced))
        }
        .foregroundStyle(MCTheme.textTertiary)
        .padding(.horizontal, 4)
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(MCTheme.textTertiary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }

    private func pinTile(_ item: TaskDisplayItem, index: Int, total: Int) -> some View {
        Button {
            model.switchOrLaunch(item)
        } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .bottomTrailing) {
                    if let icon = iconCache.icon(for: item.packageName, versionCode: item.versionCode) {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: item.color))
                            .frame(width: 28, height: 28)
                            .overlay(
                                Text(item.initial)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                    }
                    if item.isRunning {
                        Circle()
                            .fill(MCTheme.success)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(MCTheme.sidebarBackground, lineWidth: 1.5))
                            .offset(x: 2, y: 2)
                    }
                }
                .task(id: "\(item.id)-\(item.versionCode ?? "")-\(model.isVisible)") {
                    guard model.isVisible, model.canQuery else { return }
                    await iconCache.loadIfNeeded(packageName: item.packageName, versionCode: item.versionCode, user: item.userId, device: model.device, adb: model.iconService)
                }
                Text(item.name)
                    .font(.system(size: 10))
                    .foregroundStyle(MCTheme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(item.isForeground ? MCTheme.accentSoft : MCTheme.controlWell.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(item.isForeground ? MCTheme.accentBorder : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(model.isReadOnly)
        .opacity(draggingPinID == item.id ? 0.45 : 1)
        .onDrag {
            draggingPinID = item.id
            return NSItemProvider(object: item.id as NSString)
        }
        .onDrop(of: [.plainText], delegate: PinDropDelegate(targetID: item.id, draggingID: $draggingPinID, model: model))
        .help("\(item.name)\(item.badge.map { " · \($0)" } ?? "") · \(item.isRunning ? "点击切换" : "点击冷启动")\(index < 9 ? " · ⌘\(index + 1)" : "")")
        .contextMenu {
            if index > 0 {
                Button("向左移动") { model.movePin(item.id, by: -1) }
            }
            if index + 1 < total {
                Button("向右移动") { model.movePin(item.id, by: 1) }
            }
            if !item.isProtectedSystem && item.isRunning {
                Divider()
                Button("强制关闭") { model.stop(item, soft: false) }
                    .disabled(model.isReadOnly)
            }
            Divider()
            Button("在应用管理中查看") { model.onRevealInAppManager?(item) }
            Button("手机应用详情") { model.openAppDetails(item) }
                .disabled(model.isReadOnly)
            Button("取消置顶") { model.togglePin(item.id) }
            Button("复制包名") { model.copyPackageName(item) }
        }
    }

    private func taskCard(_ item: TaskDisplayItem, selected: Bool, isSearchResult: Bool) -> some View {
        let isHover = hoveredID == item.id
        let isBusy = model.busyAppID == item.id
        let thumb = model.thumbnails[item.id]

        return HStack(spacing: 8) {
            if let thumb, !isSearchResult {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    )
            } else if let icon = iconCache.icon(for: item.packageName, versionCode: item.versionCode) {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: item.color))
                    .frame(width: 34, height: 34)
                    .overlay(
                        Text(item.initial)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                        .lineLimit(1)
                    if let badge = item.badge {
                        Text(badge)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MCTheme.accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(MCTheme.accentSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(item.isForeground ? MCTheme.success : (item.isRunning ? MCTheme.textTertiary : Color.clear))
                        .frame(width: 6, height: 6)
                        .overlay(
                            Circle()
                                .strokeBorder(item.isRunning ? Color.clear : MCTheme.textTertiary.opacity(0.6), lineWidth: 1)
                        )
                    Text(subtitleText(for: item, isSearchResult: isSearchResult))
                        .font(.system(size: 10.5))
                        .foregroundStyle(MCTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)

            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                HStack(spacing: 2) {
                    Button {
                        model.togglePin(item.id)
                    } label: {
                        Image(systemName: item.isPinned ? "star.fill" : "star")
                            .font(.system(size: 10.5))
                            .foregroundStyle(item.isPinned ? MCTheme.warning : MCTheme.textTertiary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help(item.isPinned ? "取消置顶" : "置顶到常用")

                    if item.isRunning && !item.isProtectedSystem {
                        Button {
                            model.stop(item, soft: false)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(isHover ? MCTheme.warning : MCTheme.textSecondary)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isReadOnly)
                        .help("强制关闭 (force-stop)")
                    }
                }
                .opacity(isHover || item.isPinned || selected ? 1 : 0.65)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(item.isForeground ? MCTheme.accentSoft : (selected || isHover ? MCTheme.hoverFill : MCTheme.controlWell.opacity(0.35)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(item.isForeground ? MCTheme.accentBorder : (selected ? MCTheme.borderStrong : Color.clear), lineWidth: 1)
        )
        .opacity(item.isRunning || isSearchResult ? 1 : 0.65)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
        }
        .onTapGesture {
            model.switchOrLaunch(item)
        }
        .task(id: "\(item.id)-\(item.versionCode ?? "")-\(model.isVisible)") {
            guard model.isVisible, model.canQuery else { return }
            await iconCache.loadIfNeeded(packageName: item.packageName, versionCode: item.versionCode, user: item.userId, device: model.device, adb: model.iconService)
        }
        .help("\(item.name) · \(item.packageName) · user \(item.userId)")
        .contextMenu {
            Button(item.isRunning ? "切换至前台" : "启动应用") {
                model.switchOrLaunch(item)
            }
            .disabled(model.isReadOnly)

            if !item.isProtectedSystem {
                Button("强杀并重启") { model.restart(item) }
                    .disabled(model.isReadOnly)
                if item.isRunning {
                    Divider()
                    Button("温和停止 (stop-app)") { model.stop(item, soft: true) }
                        .disabled(model.isReadOnly)
                    Button("强制关闭 (force-stop)") { model.stop(item, soft: false) }
                        .disabled(model.isReadOnly)
                }
            }
            Divider()
            Button("在应用管理中查看") { model.onRevealInAppManager?(item) }
            Button("手机应用详情") { model.openAppDetails(item) }
                .disabled(model.isReadOnly)
            Button(item.isPinned ? "取消置顶" : "置顶到常用") { model.togglePin(item.id) }
            Button("复制包名") { model.copyPackageName(item) }
        }
    }

    private var footer: some View {
        let cleanCount = model.cleanableTasks.count
        return HStack(spacing: 6) {
            Button {
                model.cleanBackground()
            } label: {
                Text(model.isCleaning ? "清理中…" : (cleanCount > 0 ? "一键清理 (\(cleanCount))" : "一键清理后台"))
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
            .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
            .disabled(model.isReadOnly || model.isCleaning || cleanCount == 0)
            .help("强制关闭非置顶、非前台的后台应用")

            Button {
                model.onSendSystemRecents?()
            } label: {
                Text("系统多任务")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.vertical, 5)
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
            .disabled(model.isReadOnly)
            .help("调起手机原生多任务界面")
        }
        .padding(8)
    }

    private func subtitleText(for item: TaskDisplayItem, isSearchResult: Bool) -> String {
        if item.isForeground { return "前台运行 · user \(item.userId)" }
        if item.isRunning {
            if let ago = item.relativeActiveText { return "后台 · \(ago)" }
            return "后台存活 · user \(item.userId)"
        }
        if isSearchResult { return "点击启动 · \(item.packageName)" }
        if let ago = item.relativeActiveText { return "已停止 · \(ago)" }
        return "已停止 · 点击重开"
    }
}

private struct PinDropDelegate: DropDelegate {
    let targetID: String
    @Binding var draggingID: String?
    let model: TaskSwitcherModel

    func dropEntered(info: DropInfo) {
        guard let source = draggingID, source != targetID else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            model.reorderPin(from: source, to: targetID)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
