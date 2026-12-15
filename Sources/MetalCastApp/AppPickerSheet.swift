import MetalCastCore
import SwiftUI

struct AppPickerSheet: View {
    @ObservedObject var session: SessionManager
    let device: ADBDevice

    @Environment(\.dismiss) private var dismiss
    @State private var apps: [AndroidApp] = []
    @State private var query = ""
    @State private var includeSystem = false
    @State private var allowPaste = false
    @State private var loading = true
    @State private var failure: String?
    @State private var refreshCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("应用投屏").font(.title2.bold())
                    Text(device.mirrorTitle).font(.callout).foregroundStyle(MCTheme.textSecondary)
                }
                Spacer()
                Button { refreshCount += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .help("重新读取设备上的应用")
                .disabled(loading)
                Button("取消") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(MCTheme.textTertiary)
                    TextField("搜索应用名称或包名", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(MCTheme.textSecondary)
                    }
                }
                .padding(9)
                .background(MCTheme.controlWell, in: RoundedRectangle(cornerRadius: MCRadius.control))
                Toggle("显示系统应用", isOn: $includeSystem)
                    .toggleStyle(.checkbox)
            }
            results
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.control))
                .overlay(RoundedRectangle(cornerRadius: MCRadius.control).strokeBorder(MCTheme.border))

            VStack(alignment: .leading, spacing: 7) {
                Toggle("本次允许中文输入和 ⌘V 粘贴（会覆盖手机剪贴板）", isOn: $allowPaste)
                    .toggleStyle(.checkbox)
                Text("应用将在独立虚拟屏打开，已运行的窗口可能移到这里。应用跳转时可能显示其他界面。关闭窗口将移除虚拟屏及其任务，请先保存内容。")
                    .font(.caption).foregroundStyle(MCTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 540, height: 520)
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.windowBackground)
        .task(id: refreshCount) { await load() }
        .onChange(of: session.canChooseApp(on: device)) { available in
            if !available { dismiss() }
        }
    }

    @ViewBuilder
    private var results: some View {
        if loading {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在读取可启动的应用…").foregroundStyle(MCTheme.textSecondary)
            }
        } else if let failure {
            VStack(spacing: 10) {
                Text(failure).foregroundStyle(MCTheme.warning)
                Button("重试") { refreshCount += 1 }.buttonStyle(MCButtonStyle(.secondary))
            }.padding()
        } else {
            let filtered = Self.matches(apps, query: query, includeSystem: includeSystem)
            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Text(apps.isEmpty ? "设备未返回可启动的应用" : "没有匹配的应用")
                        .foregroundStyle(MCTheme.textSecondary)
                    if !includeSystem && apps.contains(where: \.isSystem) {
                        Button("包含系统应用") { includeSystem = true }.buttonStyle(MCButtonStyle(.secondary))
                    }
                }
            } else {
                let recent = session.recentAppIDs(for: device).compactMap { id in filtered.first { $0.id == id } }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if query.isEmpty && !recent.isEmpty {
                            group("最近投屏", apps: recent)
                            let others = filtered.filter { !recent.contains($0) }
                            if !others.isEmpty { group("其他应用", apps: others) }
                        } else {
                            group(query.isEmpty ? "全部应用" : "搜索结果", apps: filtered)
                        }
                    }.padding(8)
                }.id(query + String(includeSystem))
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, apps: [AndroidApp]) -> some View {
        Text("\(title) · \(apps.count)")
            .font(.caption.weight(.semibold)).foregroundStyle(MCTheme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 5)
        ForEach(apps) { app in
            AppPickerRow(app: app) {
                guard session.canChooseApp(on: device) else { return }
                session.startOrFocus(device: device, projection: AppProjection(app: app, allowClipboardPaste: allowPaste))
                dismiss()
            }
        }
    }

    static func matches(_ apps: [AndroidApp], query: String, includeSystem: Bool) -> [AndroidApp] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter {
            (includeSystem || !$0.isSystem) &&
                (term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) ||
                    $0.packageName.localizedCaseInsensitiveContains(term))
        }
    }

    private func load() async {
        guard session.canChooseApp(on: device) else { dismiss(); return }
        loading = true
        failure = nil
        do {
            let list = try await session.availableApps(on: device, refresh: refreshCount > 0)
            guard !Task.isCancelled else { return }
            apps = list
            if apps.allSatisfy(\.isSystem) { includeSystem = true }
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
        loading = false
    }
}

private struct AppPickerRow: View {
    let app: AndroidApp
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Text(String(app.name.prefix(1)).uppercased())
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MCTheme.accent)
                    .frame(width: 34, height: 34)
                    .background(MCTheme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(app.name).font(.body.weight(.medium))
                        if app.isSystem { MCPillBadge("系统", tone: .neutral) }
                    }
                    Text(app.packageName).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MCTheme.textSecondary).truncationMode(.middle)
                }
                Spacer()
                Label("投屏", systemImage: "rectangle.on.rectangle")
                    .font(.callout.weight(.medium)).foregroundStyle(MCTheme.accent)
                    .fixedSize()
            }
            .lineLimit(1)
            .padding(8)
            .background(hovering ? MCTheme.hoverFill : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("投屏 \(app.name) · \(app.packageName)")
    }
}
