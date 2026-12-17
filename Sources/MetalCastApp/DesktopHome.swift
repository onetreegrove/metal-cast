import MetalCastCore
import SwiftUI

/// The wallpaper extends under the menu bar and Dock, independently of the video views.
struct DesktopWallpaper: View {
    @ObservedObject var workspace: DesktopWorkspace

    var body: some View {
        let style = workspace.backdrop
        Canvas { context, size in
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: size.width * x, y: size.height * y) }
            func color(_ value: Int) -> Color {
                Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
            }
            let sky: [Int], light: [Int], blue: [Int], deep: [Int]
            switch style {
            case .coast:
                sky = [0x274cc2, 0x61adff, 0xe5beff]
                light = [0xffe4ae, 0xff9a79, 0xe45287, 0x76319f]
                blue = [0x96f1ff, 0x2faade, 0x1264bf, 0x2037a0]
                deep = [0x376aea, 0x193aab, 0x10114e]
            case .dusk:
                sky = [0x5134aa, 0xf284ab, 0xffdfa8]
                light = [0xffebb1, 0xffab50, 0xfc5062, 0x981480]
                blue = [0xffbccd, 0xea58a8, 0x9c38ad, 0x562594]
                deep = [0xa74fc8, 0x592892, 0x210e49]
            case .night:
                sky = [0x101a41, 0x364180, 0x3caebc]
                light = [0x9cecca, 0x17bfbb, 0x1271a7, 0x24347c]
                blue = [0x76d5ff, 0x355cd5, 0x383096, 0x170c62]
                deep = [0x4039a8, 0x191858, 0x070a24]
            }
            func band(_ y: CGFloat, _ c1: CGPoint, _ c2: CGPoint, _ mid: CGPoint,
                      _ c3: CGPoint, _ c4: CGPoint, _ end: CGFloat,
                      _ colors: [Int], _ from: CGPoint, _ to: CGPoint) {
                var path = Path()
                path.move(to: point(0, y))
                path.addCurve(to: mid, control1: c1, control2: c2)
                path.addCurve(to: point(1, end), control1: c3, control2: c4)
                path.addLine(to: point(1, 1))
                path.addLine(to: point(0, 1))
                path.closeSubpath()
                context.fill(path, with: .linearGradient(Gradient(colors: colors.map(color)), startPoint: from, endPoint: to))
            }
            let bounds = Path(CGRect(origin: .zero, size: size))
            context.fill(bounds, with: .linearGradient(Gradient(colors: sky.map(color)), startPoint: point(0.28, -0.1), endPoint: point(0.5, 0.62)))
            context.fill(bounds, with: .radialGradient(Gradient(colors: [color(light[0]).opacity(0.82), .clear]),
                                                      center: point(0.69, 0.43), startRadius: 0, endRadius: size.width * 0.45))
            band(0.12, point(0.21, 0.14), point(0.34, 0.62), point(0.63, 0.48),
                 point(0.78, 0.41), point(0.84, 0.18), 0.28, light, point(0.45, 0.33), point(0.32, 0.78))
            band(0.2, point(0.32, 0.23), point(0.31, 0.87), point(0.72, 0.57),
                 point(0.84, 0.48), point(0.9, 0.44), 0.47, [light[2], light[3], blue[3]], point(0.05, 0.26), point(0.66, 0.65))
            band(0.87, point(0.27, 0.54), point(0.5, 0.81), point(0.73, 0.47),
                 point(0.83, 0.32), point(0.89, 0.13), 0.08, blue, point(0.61, 0.49), point(0.8, 0.92))
            band(0.73, point(0.23, 0.37), point(0.4, 0.91), point(0.7, 0.65),
                 point(0.85, 0.52), point(0.93, 0.33), 0.34, [blue[0], blue[1], blue[2], deep[1]], point(0.35, 0.54), point(0.48, 0.97))
            band(0.47, point(0.2, 0.99), point(0.44, 0.65), point(0.69, 0.78),
                 point(0.84, 0.86), point(0.92, 0.73), 0.59, deep, point(0.29, 0.64), point(0.37, 1.09))
            band(0.76, point(0.23, 1.1), point(0.42, 0.72), point(0.68, 0.86),
                 point(0.86, 0.96), point(0.9, 0.95), 0.8, [deep[0], deep[1], deep[2]], point(0.7, 0.74), point(0.63, 1.03))
        }
    }
}

enum DesktopTool: String, CaseIterable {
    case launch = "启动台", files = "文件管理", apps = "应用管理", overview = "窗口总览", desktop = "显示桌面"

    var symbol: String {
        switch self {
        case .launch: return "square.grid.3x3.fill"
        case .files: return "folder.fill"
        case .apps: return "shippingbox.fill"
        case .overview: return "rectangle.3.group.fill"
        case .desktop: return "macwindow.on.rectangle"
        }
    }
    var tint: [Color] {
        switch self {
        case .launch: return [.indigo, .purple]
        case .files: return [.cyan, .blue]
        case .apps: return [.orange, Color(red: 0.95, green: 0.31, blue: 0.12)]
        case .overview: return [.mint, Color(red: 0.01, green: 0.52, blue: 0.49)]
        case .desktop: return [.blue, .indigo]
        }
    }
    @MainActor func perform(in workspace: DesktopWorkspace) {
        switch self {
        case .launch: workspace.toggle(.launcher)
        case .files: workspace.manageFiles()
        case .apps: workspace.manageApps()
        case .overview: workspace.toggle(.overview)
        case .desktop: workspace.dismiss(); workspace.root.canvas?.toggleDesktop()
        }
    }
}

struct DesktopToolIcon: View {
    let tool: DesktopTool
    var size: CGFloat = 44

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: tool.tint, startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.1)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
            if tool == .launch {
                let palette: [Color] = [.red, .orange, .yellow, .green, .cyan, .blue, .indigo, .purple, .pink]
                Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                    ForEach(0..<3) { row in
                        GridRow {
                            ForEach(0..<3) { col in
                                RoundedRectangle(cornerRadius: 2).fill(palette[row * 3 + col].gradient)
                                    .frame(width: size * 0.19, height: size * 0.19)
                            }
                        }
                    }
                }
                .frame(width: size, height: size)
                .background(.white.gradient, in: shape)
            } else {
                Image(systemName: tool.symbol).font(.system(size: size * 0.52, weight: .medium))
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.16), radius: 1, y: 1)
            }
        }
        .frame(width: size, height: size)
    }
}

struct DesktopHome: View {
    @ObservedObject var workspace: DesktopWorkspace
    @State private var hovered: String?

    private var recent: [AndroidApp] {
        let apps = workspace.apps
        return workspace.owner.recentAppIDs(for: workspace.root.device).compactMap { id in apps.first { $0.id == id } }
    }

    var body: some View {
        let root = workspace.root
        ZStack {
            Color.clear.contentShape(Rectangle())
                .contextMenu {
                    Button("打开启动台") { workspace.toggle(.launcher) }
                    Button("平铺可见窗口") { root.canvas?.tile() }.disabled(root.activePane == nil)
                    Divider()
                    Toggle("显示桌面图标", isOn: $workspace.showIcons)
                    Picker("更换墙纸", selection: $workspace.backdrop) {
                        ForEach(DesktopBackdrop.allCases, id: \.self) { Text($0.rawValue) }
                    }
                }
            if workspace.showIcons {
                GeometryReader { area in
                    let rows = max(1, Int((area.size.height - 22) / 88))
                    VStack(spacing: 8) {
                        ForEach([DesktopTool.files, .launch, .apps], id: \.self) { tool in
                            shortcut(tool.rawValue, name: tool.rawValue, action: { tool.perform(in: workspace) }) {
                                DesktopToolIcon(tool: tool)
                            }
                        }
                        ForEach(recent.prefix(max(0, rows - 3))) { app in
                            shortcut(app.id, name: app.name, action: { workspace.open(app) }) {
                                DesktopIcon(app: app, device: root.device, adb: workspace.owner.appService,
                                            cache: workspace.owner.desktopIcons, size: 46)
                            }
                            .draggable(workspace.drag(app))
                            .contextMenu { DesktopAppMenu(workspace: workspace, app: app) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 14).padding(.trailing, 10)
                }
            }
            if let notice = root.desktopNotice {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(notice).lineLimit(3)
                    Button { root.desktopNotice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
                .font(.callout).padding(12)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 420, maxHeight: .infinity, alignment: .bottom).padding(16)
            }
        }
        .foregroundStyle(.white).clipped()
    }

    private func shortcut<Icon: View>(_ id: String, name: String,
                                      action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                icon().shadow(color: .black.opacity(0.23), radius: 4, y: 2)
                Text(name).lineLimit(1).font(.system(size: 12, weight: .medium))
                    .shadow(color: .black.opacity(0.75), radius: 2, y: 1)
            }
            .padding(6).frame(width: 88, height: 80)
            .background(.white.opacity(hovered == id ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(name)
        .onHover { inside in hovered = inside ? id : nil }
    }
}
