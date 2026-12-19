import SwiftUI

@MainActor
struct ProjectionCleanupSheet: View {
    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var plan = ProjectionCleanupPlan()
    @State private var selection = Set<String>()
    @State private var busy = true
    @State private var message = ""
    @State private var confirming = false
    @State private var request = UUID()
    @State private var confirmed: [ProjectionCleanupItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text("清理投屏配置").font(.system(size: 17, weight: .bold))
                Text("只删除这台 Mac 上选中的整机投屏设置、窗口布局和分身别名。不会卸载应用、删除手机数据或改动全局默认值。")
                    .font(.system(size: 12)).foregroundStyle(MCTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(20)
            Divider()
            if busy {
                ProgressView(confirmed.isEmpty ? "正在核对设备连接记录…" : "正在复核选中项…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !message.isEmpty {
                            Text(message).font(.system(size: 12)).foregroundStyle(MCTheme.textPrimary)
                        }
                        if let first = plan.items.first {
                            HStack {
                                Text("未连接设备").font(.system(size: 13, weight: .semibold))
                                Spacer()
                            }
                            Text("未连接也可能只是暂时离线。请仅勾选确认不再使用的设备。")
                                .font(.system(size: 12)).foregroundStyle(MCTheme.warning)
                            MCCard(padding: 0) {
                                VStack(spacing: 0) {
                                    ForEach(plan.items) { item in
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
        .alert("清理选中的 \(selection.count) 台设备配置？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                confirmed = plan.items.filter { selection.contains($0.id) }
                busy = true
                request = UUID()
            }
        } message: {
            Text("即使设备只是暂时离线，其全部本地投屏配置也将被清除。此操作无法撤销。")
        }
        .task(id: request) { await refresh() }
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
