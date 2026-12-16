import SwiftUI

/// Only this bar re-samples the per-window counters. Session membership and clipboard
/// ownership still invalidate it immediately through SessionManager.
struct AggregateTelemetryBar: View {
    @ObservedObject var session: SessionManager

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            aggregatedTelemetryBar
        }
    }

    private var aggregatedTelemetryBar: some View {
        let streaming = session.sessions.values.filter(\.isStreaming)
        let totalBitrate = streaming.reduce(0.0) { $0 + $1.liveTelemetry.bitrateMbps }
        let latencies = streaming.map { $0.liveTelemetry.decodeLatencyMs }.filter { $0 > 0.05 }
        let latencyText: String = {
            guard let minLat = latencies.min(), let maxLat = latencies.max() else { return "解码就绪" }
            if abs(maxLat - minLat) < 0.15 {
                return String(format: "解码 %.1f ms", minLat)
            }
            return String(format: "解码 %.1f–%.1f ms", minLat, maxLat)
        }()

        return MCCard(padding: 12) {
            HStack(spacing: 10) {
                MCPillBadge(
                    "\(streaming.count) 个投屏窗口",
                    tone: streaming.isEmpty ? .neutral : .success,
                    showDot: !streaming.isEmpty
                )
                MCPillBadge("Metal NV12 0-Copy", tone: .neutral, monospaced: true)

                if !streaming.isEmpty {
                    Text(String(format: "合计 %.1f Mbps · %@", totalBitrate, latencyText))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(MCTheme.textSecondary)
                        .monospacedDigit()
                } else {
                    Text("Apple VideoToolbox 硬件零拷贝管线就绪")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textSecondary)
                }

                Spacer(minLength: 8)

                if let owner = session.clipboardOwnerSession {
                    MCPillBadge("剪贴板焦点：\(owner.device.model ?? owner.device.serial)", tone: .accent)
                } else {
                    MCPillBadge("无自动剪贴板焦点", tone: .neutral)
                }
            }
        }
    }
}
