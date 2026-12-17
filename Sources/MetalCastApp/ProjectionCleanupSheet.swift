import SwiftUI

@MainActor
struct ProjectionCleanupSheet: View {
    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var plan = ProjectionCleanupPlan()
    @State private var selection = Set<ProjectionCleanupItem.ID>()
    @State private var busy = true
    @State private var message = ""
    @State private var confirming = false
    @State private var request = UUID()
    @State private var confirmed: [ProjectionCleanupItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text("清理投屏配置").font(.system(size: 17, weight: .bold))
                Text("只删除这台 Mac 上选中的投屏设置、窗口布局、分身别名和最近投屏记录。不会卸载应用、删除手机数据或改动全局默认值。")
                    .font(.system(size: 12)).foregroundStyle(MCTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(20)
            Divider()
            if busy {
                ProgressView(confirmed.isEmpty ? "正在核对设备和安装记录…" : "正在复核选中项…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !message.isEmpty {
                            Text(message).font(.system(size: 12)).foregroundStyle(MCTheme.textPrimary)
                        }
                        if !plan.skipped.isEmpty {
                            Text("部分设备或用户空间暂时无法核实，已跳过。\(plan.skipped.sorted().joined(separator: "、"))")
                                .font(.system(size: 12)).foregroundStyle(MCTheme.warning)
                        }
                        group("已卸载应用与已移除用户", items: plan.items.filter { !$0.isDevice })
                        group("未连接设备", items: plan.items.filter(\.isDevice))
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack {
                Button("重新扫描") { request = UUID() }.disabled(busy)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("清理所选（\(selection.count)）…") { confirming = true }
                    .buttonStyle(MCButtonStyle(.destructive))
                    .disabled(busy || selection.isEmpty)
            }
            .buttonStyle(MCButtonStyle(.secondary)).padding(16)
        }
        .frame(width: 570, height: 470)
        .foregroundStyle(MCTheme.textPrimary).background(MCTheme.windowBackground)
        .alert("清理选中的 \(selection.count) 项投屏配置？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                confirmed = plan.items.filter { selection.contains($0.id) }
                busy = true
                request = UUID()
            }
        } message: {
            Text(selection.contains(where: { $0.appID == nil })
                 ? "包含未连接设备。即使设备只是暂时离线，其全部本地投屏配置也将被清除。此操作无法撤销。"
                 : "确认后会再次检查应用安装状态，已重新安装或状态变化的项目将跳过。此操作无法撤销。")
        }
        .task(id: request) { await refresh() }
    }

    @ViewBuilder
    private func group(_ title: String, items: [ProjectionCleanupItem]) -> some View {
        if let first = items.first {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
                if !first.isDevice {
                    Button("全选应用") { selection.formUnion(items.map(\.id)) }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }
            }
            if first.isDevice {
                Text("未连接也可能只是暂时离线。请仅勾选确认不再使用的设备。")
                    .font(.system(size: 12)).foregroundStyle(MCTheme.warning)
            }
            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        if item.id != first.id { Divider() }
                        Toggle(isOn: Binding(get: { selection.contains(item.id) }, set: {
                            if $0 { selection.insert(item.id) } else { selection.remove(item.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.system(size: 13, weight: .medium))
                                Text(item.detail).font(.system(size: 11.5)).foregroundStyle(MCTheme.textSecondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.checkbox).padding(12)
                    }
                }
            }
        }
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
                message = "已清理 \(count) 项。"
                if count != confirmed.count { message += "另有 \(confirmed.count - count) 项状态变化，已保留。" }
                confirmed = []
            }
            plan = try await session.scanProjectionSettings()
            if plan.items.isEmpty { message += "未发现可清理的投屏配置。" }
        } catch {
            if !Task.isCancelled { message += "扫描未完成，\(error.localizedDescription)" }
        }
    }
}
