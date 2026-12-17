import MetalCastCore
import SwiftUI

/// The workspace stays on the Mac even when the phone has no running display.
struct DesktopHome: View {
    @ObservedObject var root: MirrorSession
    @ObservedObject var owner: SessionManager
    @State private var hovered: String?

    private var shortcuts: [AndroidApp] {
        guard let catalog = owner.cachedCatalog(for: root.device), catalog.user == root.desktopUser else { return [] }
        let personal = catalog.desktopApps()
        return owner.recentAppIDs(for: root.device).compactMap { id in personal.first { $0.id == id } }
    }

    private func openApps() { root.mirrorWindowController?.showDesktopApps() }

    var body: some View {
        ZStack {
            DesktopWallpaper()
            VStack(alignment: .trailing, spacing: 2) {
                TimelineView(.everyMinute) { timeline in
                    Text(timeline.date, style: .time)
                        .font(.system(size: 40, weight: .light, design: .rounded)).monospacedDigit()
                }
                Label(root.device.mirrorTitle, systemImage: "iphone")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1).truncationMode(.middle)
            }
            .shadow(color: .black.opacity(0.2), radius: 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(26)

            GeometryReader { area in
                let rows = min(5, max(1, Int((area.size.height - 18) / 88)))
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(78), spacing: 10), count: rows), spacing: 8) {
                    shortcut("launcher", name: "所有应用", help: "打开或切换应用 (⌘K)", action: openApps) {
                        Image(systemName: "square.grid.2x2.fill").font(.system(size: 22, weight: .medium))
                            .frame(width: 43, height: 43)
                            .background(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: RoundedRectangle(cornerRadius: 12))
                    }
                    ForEach(shortcuts.prefix(4)) { app in
                        shortcut(app.id, name: app.name, help: app.name, action: {
                            if !root.openDesktopApp(app) { openApps() }
                        }) {
                            DesktopIcon(app: app, device: root.device, adb: owner.appService, cache: owner.desktopIcons, size: 44)
                        }
                    }
                }
                .frame(height: CGFloat(rows * 88 - 10), alignment: .topLeading)
                .padding(14)
            }

            if let notice = root.desktopNotice {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(notice).lineLimit(3)
                    Button { root.desktopNotice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
                .font(.callout).padding(12)
                .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: 420, maxHeight: .infinity, alignment: .bottom).padding(16)
            }
        }
        .foregroundStyle(.white)
        .clipped()
        .contextMenu {
            Button("打开或切换应用…", action: openApps)
            Button("平铺可见窗口") { root.canvas?.tile() }
                .disabled(!root.desktopPanes.contains { !$0.isPaneMinimized })
        }
    }

    private func shortcut<Icon: View>(_ id: String, name: String, help: String,
                                      action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                icon().shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                Text(name).lineLimit(1).font(.system(size: 12, weight: .medium))
                    .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
            }
            .padding(6).frame(width: 90, height: 78)
            .background(.white.opacity(hovered == id ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .onHover { inside in hovered = inside ? id : nil }
    }
}

private struct DesktopWallpaper: View {
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let sky = Gradient(colors: [Color(red: 0.07, green: 0.18, blue: 0.34),
                                        Color(red: 0.16, green: 0.44, blue: 0.58),
                                        Color(red: 0.55, green: 0.76, blue: 0.76)])
            context.fill(Path(bounds), with: .linearGradient(sky, startPoint: .zero,
                         endPoint: CGPoint(x: size.width * 0.24, y: size.height * 0.79)))
            let colors = [Color(red: 0.14, green: 0.37, blue: 0.50), Color(red: 0.11, green: 0.29, blue: 0.43),
                          Color(red: 0.07, green: 0.22, blue: 0.35), Color(red: 0.04, green: 0.15, blue: 0.26)]
            for (i, color) in colors.enumerated() {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: size.height))
                for step in 0...240 {
                    let x = CGFloat(step) / 240, band = CGFloat(i)
                    let peak = sin(7 * x + band * 1.7) * 0.087 + sin(16 * x + band) * 0.046
                    let detail = sin(x * 39 + band * 2) * 0.009 + cos(x * 81 + band * 3) * 0.004
                    let y = 0.53 + 0.115 * band + peak + detail
                    ridge.addLine(to: CGPoint(x: x * size.width, y: y * size.height))
                }
                ridge.addLine(to: CGPoint(x: size.width, y: size.height))
                ridge.closeSubpath()
                context.fill(ridge, with: .color(color))
            }
        }
    }
}
