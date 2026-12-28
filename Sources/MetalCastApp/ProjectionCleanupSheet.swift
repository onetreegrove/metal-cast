import SwiftUI

@MainActor
struct ProjectionCleanupSheet: View {
    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var plan = ProjectionCleanupPlan()
    @State private var selection = Set<String>()
    @State private var days = 0
    @State private var busy = true
    @State private var message = ""
    @State private var request = UUID()
    @State private var confirmed: [ProjectionCleanupItem] = []

    var body: some View {
        MCSheetContainer(
            title: "清理历史设备配置",
            subtitle: "只删除这台 Mac 上勾选的设备历史和配置。保留手机数据、配对信息、公共投屏方案和全局设置。",
            width: 590,
            height: 520,
            bodyPadding: 20,
            close: { dismiss() },
            closeDisabled: !confirmed.isEmpty,
            content: {
                if busy {
                    ProgressView(confirmed.isEmpty ? "正在核对设备连接记录…" : "正在复核选中项…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    deviceList(plan.filtered(days: days))
                }
            },
            footerLeading: {
                Button("重新扫描") { request = UUID() }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .disabled(busy)
            },
            footerTrailing: {
                Button("完成") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .disabled(!confirmed.isEmpty)
                Button("清理所选（\(selection.count)）…") {
                    guard MCAlert.confirm(
                        title: "清理选中的 \(selection.count) 条设备记录？",
                        symbol: "trash.fill",
                        tone: .danger,
                        callout: MCAlertCallout(
                            tone: .danger,
                            text: "将永久删除列表中勾选的本机记录，包括其中的只读设置。下次连接时将重新使用默认配置。此操作无法撤销。"
                        ),
                        confirmTitle: "确认清理",
                        destructive: true
                    ) else { return }
                    confirmed = plan.items.filter { selection.contains($0.id) }
                    busy = true
                    request = UUID()
                }
                    .buttonStyle(MCButtonStyle(.destructive))
                    .disabled(busy || selection.isEmpty || !session.canStartCleanup)
            }
        )
        .interactiveDismissDisabled(!confirmed.isEmpty)
        .task(id: request) { await refresh() }
    }

    private func deviceList(_ items: [ProjectionCleanupItem]) -> some View {
        let ids = Set(items.map(\.id))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("筛选", selection: $days) {
                    Text("全部未连接设备").tag(0)
                    ForEach([7, 30, 90], id: \.self) { value in
                        Text("超过 \(value) 天未在线").tag(value)
                    }
                }
                .fixedSize()
                .onChange(of: days) { _ in selection.removeAll() }
                Spacer()
                Button(!ids.isEmpty && selection == ids ? "取消全选" : "全选（\(ids.count)）") {
                    selection = selection == ids ? [] : ids
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))
                .disabled(ids.isEmpty)
            }
            if !message.isEmpty {
                Text(message).font(.system(size: 12)).foregroundStyle(MCTheme.textPrimary)
            }
            Text("暂时离线的设备也可能出现在这里。按天数筛选时会排除最后在线时间未知的记录。")
                .font(.system(size: 12)).foregroundStyle(MCTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
            if items.isEmpty {
                Text(plan.items.isEmpty ? "未发现可清理的设备记录" : "没有符合筛选条件的设备")
                    .font(.system(size: 13)).foregroundStyle(MCTheme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    MCCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(items) { item in
                                if item.id != items.first?.id {
                                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                                }
                                deviceRow(item)
                            }
                        }
                    }
                }
            }
        }
    }

    private func deviceRow(_ item: ProjectionCleanupItem) -> some View {
        Toggle(isOn: Binding(get: { selection.contains(item.id) }, set: {
            if $0 { selection.insert(item.id) } else { selection.remove(item.id) }
        })) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.title).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(item.title)
                    Spacer()
                    Group {
                        if let date = item.lastOnline {
                            Text("最后在线 \(date.formatted(date: .numeric, time: .shortened))")
                        } else {
                            Text("最后在线时间未知")
                        }
                    }.font(.system(size: 11.5)).foregroundStyle(MCTheme.textSecondary).fixedSize()
                }
                if item.title != item.id {
                    Text(item.id).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                }
                Text(item.detail).font(.system(size: 11.5)).foregroundStyle(MCTheme.textSecondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.checkbox).padding(12)
    }

    private func refresh() async {
        busy = true
        selection.removeAll()
        message = ""
        plan = .init()
        defer {
            confirmed = []
            busy = false
        }
        do {
            if !confirmed.isEmpty {
                let count = try await session.cleanProjectionSettings(confirmed)
                message = "已清理 \(count) 条记录。"
                if count != confirmed.count { message += "另有 \(confirmed.count - count) 条状态变化，已保留。" }
                confirmed = []
            }
            plan = try await session.scanProjectionSettings()
        } catch {
            if !Task.isCancelled { message += "检查未完成，\(error.localizedDescription)" }
        }
    }
}
