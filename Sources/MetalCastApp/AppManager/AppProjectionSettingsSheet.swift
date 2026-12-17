import MetalCastCore
import SwiftUI

struct AppProjectionSettingsSheet: View {
    let app: AndroidApp
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("应用投屏设置 · \(app.title)").font(.system(size: 17, weight: .bold))
            Text("\(model.device.mirrorTitle) · 用户 \(app.space.user) · \(app.packageName)")
                .font(.caption).foregroundStyle(MCTheme.textSecondary)
            if model.catalog == nil {
                Spacer()
                if model.loading { ProgressView("正在核对应用身份…") }
                else { Text("无法核实应用，请刷新应用列表后重试。") }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                ProjectionTargetEditor(session: session, device: model.device, mode: .app, app: app, model: model)
            }
        }
        .padding(18).frame(width: 560, height: 610)
        .foregroundStyle(MCTheme.textPrimary).background(MCTheme.windowBackground)
    }
}
