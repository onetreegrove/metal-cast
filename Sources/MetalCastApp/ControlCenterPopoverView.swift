import MetalCastCore
import SwiftUI

struct ControlCenterPopoverView: View {
    @ObservedObject var mirror: MirrorSession
    let isReadOnly: Bool
    let isAudioEnabled: Bool
    let toolbarPosition: DockToolbarPosition
    let onToggleScreenPower: () -> Void
    let onToggleMute: () -> Void
    let onRotate: () -> Void
    let onNotifications: () -> Void
    let onSystemRecents: () -> Void
    let onPower: () -> Void
    let onToggleRecording: () -> Void
    let onVolumeUp: () -> Void
    let onVolumeDown: () -> Void
    let onTogglePosition: () -> Void
    let onHideToolbar: () -> Void
    let onSwitchProfile: (UUID?) -> Void
    let onClose: () -> Void

    var body: some View {
        let library = mirror.owner?.preferences.library() ?? ProjectionLibrary()
        let currentLink = mirror.owner?.preferences.deviceLink(mirror.device.serial) ?? ProjectionLink()

        VStack(alignment: .leading, spacing: 12) {
            // Live stream micro status header
            HStack(spacing: 6) {
                Circle()
                    .fill(mirror.isStreaming ? MCTheme.success : MCTheme.warning)
                    .frame(width: 7, height: 7)
                Text(mirror.device.model ?? mirror.device.serial)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(String(format: "%.0f fps · %.1f Mbps", mirror.liveTelemetry.fps, mirror.liveTelemetry.bitrateMbps))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MCTheme.textSecondary)
            }

            // 2x3 quick controls grid
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                tile(
                    title: mirror.isScreenOffState ? "点亮屏幕" : "物理息屏",
                    icon: mirror.isScreenOffState ? "sun.max.fill" : "moon.fill",
                    active: mirror.isScreenOffState,
                    enabled: !isReadOnly,
                    action: onToggleScreenPower
                )
                tile(
                    title: mirror.isAudioMuted ? "已静音" : "本地声音",
                    icon: mirror.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    active: !mirror.isAudioMuted && isAudioEnabled,
                    enabled: isAudioEnabled,
                    action: onToggleMute
                )
                tile(
                    title: "旋转 ⌘R",
                    icon: "rotate.right",
                    active: false,
                    enabled: !isReadOnly,
                    action: onRotate
                )
                tile(
                    title: "通知栏 ⌘N",
                    icon: "bell.badge",
                    active: false,
                    enabled: !isReadOnly,
                    action: onNotifications
                )
                tile(
                    title: "系统多任务",
                    icon: "square.on.square",
                    active: false,
                    enabled: !isReadOnly,
                    action: {
                        onClose()
                        onSystemRecents()
                    }
                )
                tile(
                    title: "电源 / 锁屏",
                    icon: "power",
                    active: false,
                    enabled: !isReadOnly,
                    action: onPower
                )
                tile(
                    title: mirror.isRecordingVideo ? "停止录屏" : "开始录屏",
                    icon: mirror.isRecordingVideo ? "stop.circle.fill" : "record.circle",
                    active: mirror.isRecordingVideo,
                    enabled: mirror.isStreaming || mirror.isRecordingVideo,
                    action: {
                        onClose()
                        onToggleRecording()
                    }
                )
                tile(
                    title: "快速启动 ⌘K",
                    icon: "magnifyingglass",
                    active: false,
                    enabled: true,
                    action: {
                        onClose()
                        NotificationCenter.default.post(name: .metalCastQuickSwitch, object: mirror.id)
                    }
                )
                if let session = mirror.owner {
                    let isLeader = session.groupControlEnabled && session.groupControlLeaderID == mirror.id
                    tile(
                        title: isLeader ? "群控主控中" : "群控同步",
                        icon: "person.2.wave.2",
                        active: isLeader,
                        enabled: mirror.canControl,
                        action: {
                            session.toggleGroupControl(leader: mirror)
                        }
                    )
                }
            }

            // Volume slider + hardware buttons
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("音量")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MCTheme.textSecondary)
                    Spacer()
                    Text("\(Int((mirror.playbackVolume * 100).rounded()))%")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MCTheme.textTertiary)
                }
                HStack(spacing: 6) {
                    Button(action: onVolumeDown) {
                        Image(systemName: "speaker.minus.fill")
                            .font(.system(size: 11))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    .disabled(isReadOnly)

                    Slider(
                        value: Binding(
                            get: { Double(mirror.playbackVolume) },
                            set: { mirror.playbackVolume = Float($0) }
                        ),
                        in: 0...1
                    )
                    .controlSize(.small)
                    .disabled(!isAudioEnabled)

                    Button(action: onVolumeUp) {
                        Image(systemName: "speaker.plus.fill")
                            .font(.system(size: 11))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    .disabled(isReadOnly)
                }
            }
            .padding(9)
            .background(MCTheme.controlWell.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            // Quick projection profile switch
            if !library.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("投屏方案（切换后自动重连）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MCTheme.textSecondary)
                    Menu {
                        Button {
                            onClose()
                            onSwitchProfile(nil)
                        } label: {
                            let name = library.profile(nil)?.name ?? "基础值"
                            Text("跟随全局 · \(name)")
                        }
                        Divider()
                        ForEach(library.profiles) { profile in
                            Button {
                                onClose()
                                onSwitchProfile(profile.id)
                            } label: {
                                Text("\(profile.name)（\(profile.values.summary)）")
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.stack")
                                .font(.system(size: 11))
                            Text(currentLink.profileID.flatMap { library.profile($0)?.name } ?? "跟随全局 · \(library.profile(nil)?.name ?? "基础值")")
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(MCTheme.textTertiary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(MCTheme.controlWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!mirror.isCurrent)
                }
            }

            Divider().overlay(MCTheme.borderSubtle)

            // Layout footer
            HStack(spacing: 6) {
                Button {
                    onClose()
                    onTogglePosition()
                } label: {
                    Label(toolbarPosition == .right ? "停靠底部" : "停靠右侧", systemImage: "dock.rectangle")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))

                Button {
                    onClose()
                    onHideToolbar()
                } label: {
                    Label("收起 ⌘T", systemImage: "chevron.right")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
        }
        .padding(12)
        .frame(width: 252)
        .background(MCTheme.sidebarBackground)
    }

    private func tile(
        title: String,
        icon: String,
        active: Bool,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(active ? MCTheme.accent : MCTheme.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? MCTheme.accentSoft : MCTheme.controlWell.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? MCTheme.accentBorder : MCTheme.borderSubtle, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}
