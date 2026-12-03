import AppKit
import MetalCastCore

@MainActor
public final class ClipboardManager {
    public static let shared = ClipboardManager()

    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var lastSentText: String?
    private var isUpdatingFromDevice = false
    private var timer: Timer?
    private weak var connection: ScrcpyConnection?

    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    public init() {}

    public func startMonitoring(connection: ScrcpyConnection) {
        self.connection = connection
        self.lastChangeCount = NSPasteboard.general.changeCount
        self.lastSentText = nil

        timer?.invalidate()
        let scheduled = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkMacClipboard()
            }
        }
        scheduled.tolerance = 0.2
        timer = scheduled
    }

    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        connection = nil
        lastSentText = nil
    }

    private func checkMacClipboard() {
        guard !isUpdatingFromDevice else { return }
        let pboard = NSPasteboard.general
        let currentCount = pboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if let types = pboard.types,
           types.contains(Self.concealedType) || types.contains(Self.transientType) {
            return
        }

        guard let text = pboard.string(forType: .string), !text.isEmpty else { return }
        lastSentText = text
        print("📋 [Clipboard] 检测到 Mac 剪贴板复制: \(text.prefix(20))...")
        connection?.sendControlMessage(.setClipboard(text: text, paste: false))
    }

    public func handleDeviceClipboard(_ text: String) {
        guard connection != nil, !text.isEmpty else { return }
        if text == lastSentText || text == NSPasteboard.general.string(forType: .string) {
            return
        }
        print("📋 [Clipboard] 收到 Android 剪贴板更新: \(text.prefix(20))...")
        isUpdatingFromDevice = true
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastChangeCount = NSPasteboard.general.changeCount
        lastSentText = text
        isUpdatingFromDevice = false
    }
}
