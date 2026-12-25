import SwiftUI

@MainActor
struct AboutMetalCastView: View {
    @ObservedObject var updates: AppUpdateModel
    @State private var showHistory = false
    @State private var expanded = false

    private static let history: String? = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return GitHubReleases.plainNotes(text)
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identity
            MCCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    checkStatus
                    if let release = updates.available {
                        Divider()
                        releaseDetails(release)
                    }
                }
            }
            settings
            if let history = Self.history {
                DisclosureGroup("查看随附更新日志", isExpanded: $showHistory) {
                    Text(verbatim: history)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.top, 8)
                }
                .font(.system(size: 12))
                .foregroundStyle(MCTheme.textSecondary)
            }
        }
        .onChange(of: updates.available?.version) { _ in expanded = false }
    }

    private var identity: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 68, height: 68)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("MetalCast").font(.system(size: 21, weight: .bold))
                    MCPillBadge(updates.build.version.map { "v" + $0.rawValue } ?? "开发版",
                                tone: .accent, monospaced: true)
                }
                Text("构建 \(updates.build.revision)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(MCTheme.textSecondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                Link("GitHub 项目 ↗", destination: GitHubReleases.project)
                Link("发布历史 ↗", destination: GitHubReleases.history)
            }
            .font(.system(size: 12))
            .tint(MCTheme.accent)
        }
        .padding(.bottom, 4)
    }

    private var checkStatus: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    if updates.isChecking {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在检查更新…")
                        }
                    } else if let failure = updates.failure {
                        Text(failure).foregroundStyle(MCTheme.warning)
                    } else if let release = updates.available {
                        Label("发现新版本 v\(release.version.rawValue)", systemImage: "arrow.up.circle.fill")
                            .foregroundStyle(MCTheme.accent)
                    } else if updates.lastChecked != nil {
                        Label("当前通道暂无新版本", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(MCTheme.success)
                    } else {
                        Text("软件更新")
                    }
                }
                .font(.system(size: 14, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                Text(updates.lastChecked.map { "上次成功检查　" + $0.formatted(date: .numeric, time: .shortened) }
                     ?? "尚未成功检查更新")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textSecondary)
            }
            Spacer(minLength: 0)
            Button("检查更新") { updates.checkNow() }
                .buttonStyle(MCButtonStyle(updates.available == nil ? .primary : .secondary))
                .fixedSize().disabled(updates.isChecking)
        }
    }

    private func releaseDetails(_ release: AppRelease) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("v\(release.version.rawValue) 更新内容").fontWeight(.semibold)
                if release.version.isCandidate { MCPillBadge("预发布版", tone: .warning) }
                Spacer()
                if !release.notes.isEmpty {
                    Button(expanded ? "收起" : "展开全文") { expanded.toggle() }
                        .buttonStyle(.plain).foregroundStyle(MCTheme.accent)
                }
            }
            Text(verbatim: release.notes.isEmpty ? "此版本未提供更新说明。" : release.notes)
                .lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(MCTheme.textSecondary)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Button(updates.isSkipped ? "恢复提醒" : "跳过此版本") {
                    updates.setSkipped(!updates.isSkipped)
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
                if updates.isSkipped || updates.isDeferred {
                    Text(updates.isSkipped ? "已跳过此版本" : "下次检查时提醒")
                        .font(.caption).foregroundStyle(MCTheme.textSecondary)
                } else if updates.automatic {
                    Button("稍后提醒") { updates.remindLater() }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                }
                Spacer()
                Link("立即下载 ↗", destination: release.page)
                    .buttonStyle(MCButtonStyle(.primary))
                    .help("前往 GitHub 发布页，核对 SHA-256 后手动安装")
            }
            .disabled(updates.isChecking)
        }
        .font(.system(size: 12.5))
    }

    private var settings: some View {
        MCCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("自动检查更新")
                    Spacer()
                    Toggle("自动检查更新", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Divider()
                HStack {
                    Text("更新通道")
                    Spacer()
                    Picker("更新通道", selection: Binding(get: { updates.channel }, set: updates.setChannel)) {
                        ForEach(UpdateChannel.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 168)
                }
                Text("开启后每天向 GitHub 检查一次更新，发现新版本时在控制中心提醒。不会发送设备信息、自动下载或中断投屏。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 13))
        }
    }
}
