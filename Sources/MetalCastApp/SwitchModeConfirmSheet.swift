import MetalCastCore
import SwiftUI

/// Exact implementation of `Switch.dc.html` (11 切换投屏模式):
/// Confirms stopping all active app windows on one device before switching to full-device mirroring.
struct SwitchModeConfirmSheet: View {
    let device: ADBDevice
    @ObservedObject var session = SessionManager.shared
    @Environment(\.dismiss) private var dismiss

    private var activeAppSessions: [MirrorSession] {
        session.sessions(for: device).filter { $0.projection != nil }
    }

    private var hasVirtualDisplaySession: Bool {
        activeAppSessions.contains { $0.projection?.screen != .muMuNative }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                MCBrandMark(size: 24)
                Text("同设备模式切换确认")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(MCTheme.textPrimary)
                MCPillBadge("整机与应用互斥", tone: .warning)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(MCTheme.cardSubtle)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            // Body
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("停止 \(device.model ?? device.serial) 的 \(activeAppSessions.count) 个应用窗口，并切换为整机投屏？")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(MCTheme.textPrimary)
                    Text("仅影响「\(device.mirrorTitle)（\(device.serial)）」。其他设备的投屏窗口与正在进行的文件传输继续运行。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MCTheme.textSecondary)
                }

                MCCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(activeAppSessions.enumerated()), id: \.element.id) { index, mirror in
                            if index > 0 {
                                Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                            }
                            let isMuMuNative = mirror.projection?.screen == .muMuNative
                            let app = mirror.projection?.app
                            HStack(spacing: 12) {
                                Text(String(app?.name.split(separator: ".").last?.prefix(1) ?? "应").uppercased())
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(MCTheme.accentButton, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mirror.appTitle ?? app?.title ?? "应用窗口")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(MCTheme.textPrimary)
                                    Text("用户 \(app?.space.user ?? 0) · \(isMuMuNative ? "关窗后仍在模拟器内保活" : "关窗将释放虚拟屏任务")")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(MCTheme.textSecondary)
                                }

                                Spacer(minLength: 8)

                                MCPillBadge(isMuMuNative ? "MuMu 独立屏" : "scrcpy 虚拟屏", tone: isMuMuNative ? .accent : .warning)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MCTheme.warning)
                    Text(hasVirtualDisplaySession
                         ? "提示：当前包含 scrcpy 虚拟屏窗口，停止将销毁虚拟屏并结束其中未保存的任务，请先保存内容。"
                         : "提示：若其中存在 scrcpy 虚拟屏窗口，停止将销毁虚拟屏并结束其中的未保存任务；MuMu 独立屏应用将继续在模拟器后台保活。")
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.warning)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MCTheme.warningSoft, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .strokeBorder(MCTheme.warning.opacity(0.32), lineWidth: 1)
                )
            }
            .padding(22)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            // Footer
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))
                Button("停止并切换整机投屏") {
                    session.switchDeviceToFullScreen(device)
                    dismiss()
                }
                .buttonStyle(MCButtonStyle(.destructive))
                .disabled(activeAppSessions.isEmpty)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 13)
            .background(MCTheme.cardSubtle)
        }
        .frame(width: 580)
        .background(MCTheme.windowBackground)
    }
}
