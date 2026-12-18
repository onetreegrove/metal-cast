import SwiftUI

struct DesktopLatencyLabel: View {
    @ObservedObject var network: DesktopNetwork

    var body: some View {
        if network.state == .measuring || network.state == .fixed {
            Text(network.link.summary)
                .monospacedDigit().font(.caption).fixedSize()
                .foregroundStyle(network.link.percent < 100 ? Color.orange : Color.primary)
        }
    }
}

struct DesktopRuntimeView: View {
    @ObservedObject var network: DesktopNetwork
    @ObservedObject var resources: DesktopResources
    let wifi: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if wifi {
                HStack {
                    Label("网络往返", systemImage: "waveform.path.ecg")
                    Spacer()
                    Text(network.summary)
                }
                if network.state == .measuring || network.state == .fixed {
                    Text("抖动 \(Int(network.link.jitter.rounded())) ms · 探测超时 \(network.link.timeouts) 次")
                        .foregroundStyle(.secondary)
                    if network.link.limitFrames {
                        Text("弱网限帧 · 最高请求 20 FPS").foregroundStyle(.orange)
                    }
                    let rate = network.target.map { String(format: "%.2f", Double($0) / 1e6) } ?? "—"
                    Text("当前流目标 \(rate) · 接收 \(String(format: "%.2f", network.receivedMbps)) Mbps")
                        .foregroundStyle(.secondary)
                }
            }
            if let usage = resources.usage {
                Label("进程资源", systemImage: "memorychip")
                Text("\(usage.residentMiB) MiB · \(usage.descriptors) 个描述符 · \(usage.threads) 个线程")
                    .foregroundStyle(.secondary)
            }
            if let warning = resources.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
