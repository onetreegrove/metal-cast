import AppKit
import MetalCastCore

@MainActor
public final class ClipboardManager {
    private(set) var ownerID: UUID?
    private let pasteboard: NSPasteboard
    private var sendText: ((String) -> Void)?

    // A message can be waiting on the main queue while A -> B -> A changes focus.
    // Invalidate even callbacks belonging to the same session from a previous lease.
    final class Lease: @unchecked Sendable {
        private let lock = NSLock()
        private var version: UInt64 = 0
        var current: UInt64 { lock.withLock { version } }
        func invalidate() { lock.withLock { version &+= 1 } }
    }
    nonisolated let lease = Lease()

    private var lastChangeCount = 0
    private var lastSentText: String?
    private var isUpdatingFromDevice = false
    private var timer: Timer?

    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func setOwner(_ id: UUID?, send: ((String) -> Void)? = nil) {
        guard id != ownerID else { return }
        ownerID = id
        lease.invalidate()
        timer?.invalidate()
        timer = nil
        sendText = send
        lastSentText = nil
        guard id != nil, send != nil else { return }

        // Start at the current contents, including when the same window regains focus.
        lastChangeCount = pasteboard.changeCount
        let scheduled = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkMacClipboard()
            }
        }
        scheduled.tolerance = 0.2
        timer = scheduled
    }

    func checkMacClipboard() {
        guard ownerID != nil, !isUpdatingFromDevice else { return }
        let pboard = pasteboard
        let currentCount = pboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if let types = pboard.types,
           types.contains(Self.concealedType) || types.contains(Self.transientType) {
            return
        }

        guard let text = pboard.string(forType: .string), !text.isEmpty else { return }
        lastSentText = text
        sendText?(text)
    }

    func handleDeviceClipboard(_ text: String, from id: UUID, version: UInt64) {
        guard ownerID == id, version == lease.current, !text.isEmpty else { return }
        if text == lastSentText || text == pasteboard.string(forType: .string) {
            return
        }
        isUpdatingFromDevice = true
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        lastChangeCount = pasteboard.changeCount
        lastSentText = text
        isUpdatingFromDevice = false
    }
}
