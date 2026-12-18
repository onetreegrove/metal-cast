import SwiftUI
import MetalCastCore

struct DesktopLatencyLabel: View {
    @ObservedObject var network: DesktopNetwork

    var body: some View {
        if network.state == .measuring || network.state == .fixed {
            Text(network.link.summary)
                .monospacedDigit().font(.caption).fixedSize()
                .foregroundStyle(network.effectivePercent < 100 ? Color.orange : Color.primary)
        }
    }
}

struct DesktopRuntimeView: View {
    @ObservedObject var network: DesktopNetwork
    @ObservedObject var resources: DesktopResources
    @ObservedObject var root: MirrorSession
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
                    } else if network.relieving && network.state == .measuring {
                        Text("传输积压 · 临时减少视频流量").foregroundStyle(.orange)
                    }
                    let rate = network.target.map { String(format: "%.2f", Double($0) / 1e6) } ?? "—"
                    Text("当前流目标 \(rate) · 接收 \(String(format: "%.2f", network.receivedMbps)) Mbps")
                        .foregroundStyle(.secondary)
                }
            }
            if let active = root.activePane {
                DesktopInputStats(pane: active)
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

/// Read a bounded snapshot only while the panel is displayed. The pane's
/// existing one-second telemetry tick refreshes it without per-frame UI work.
private struct DesktopInputStats: View {
    @ObservedObject var pane: MirrorSession

    var body: some View {
        if let report = pane.connection?.desktopTiming?.report(), report.supported {
            let shown = report.visible.sorted { $0.total < $1.total }
            HStack {
                Label("输入到首帧", systemImage: "cursorarrow.motionlines")
                Spacer()
                Text(String(format: "%.1f FPS 解码", pane.liveTelemetry.fps))
            }
            if let direct = report.direct {
                Text(direct ? "触控 · 加密直连" : "触控 · ADB 回退")
                    .foregroundStyle(.secondary)
            }
            if let slow = shown.last {
                let p95 = shown[(shown.count * 95 - 1) / 100]
                let median = (shown[(shown.count - 1) / 2].total + shown[shown.count / 2].total) / 2
                Text("近 30 秒 · \(shown.count) 次 · 中位 \(ms(median)) · P95 \(ms(p95.total)) ms")
                if let rtt = report.rtt {
                    Text("最近输入往返 \(ms(rtt)) ms · 本次连接合并 \(report.merged) 次移动")
                        .foregroundStyle(.secondary)
                }
                Text("最慢\(slow.kind.rawValue) \(ms(slow.total)) ms · \(slow.longestStage)耗时最长")
                    .foregroundStyle(slow.total >= 150 ? Color.orange : Color.primary)
                Text("排队 \(ms(slow.queue)) · 上行≈\(ms(slow.uplink)) · 注入 \(ms(slow.inject)) · 等帧 \(ms(slow.capture))\n编码 \(ms(slow.encode)) · 下行≈\(ms(slow.downlink)) · 解码 \(ms(slow.decode)) · 呈现 \(ms(slow.present ?? 0)) ms")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .help("按 Android 注入后的首个有效画面时间戳匹配。上行和下行由控制回执估算，应用实际响应可能更晚。")
            } else if let rtt = report.rtt {
                Text("输入往返 \(ms(rtt)) ms · 等待可匹配的呈现帧").foregroundStyle(.secondary)
            } else {
                Text("点击、拖动或滚动后显示最近 30 秒的采样").foregroundStyle(.secondary)
            }
            if report.timeouts + report.rejected > 0 {
                Text("回执超时 \(report.timeouts) 次 · 注入失败 \(report.rejected) 次").foregroundStyle(.orange)
            }
        }
    }

    private func ms(_ value: Double) -> String { String(format: "%.1f", value) }
}
