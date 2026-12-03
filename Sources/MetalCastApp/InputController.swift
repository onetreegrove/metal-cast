import AppKit
import MetalCastCore

public final class InputController: @unchecked Sendable {
    public var deviceSize: CGSize = CGSize(width: 720, height: 1600)
    public var invertScroll: Bool = false
    public private(set) weak var connection: ScrcpyConnection?

    public init(connection: ScrcpyConnection? = nil) {
        self.connection = connection
    }

    public func setConnection(_ connection: ScrcpyConnection) {
        self.connection = connection
    }

    public func sendControlMessage(_ message: ControlMessage) {
        connection?.sendControlMessage(message)
    }

    /// Converts view point (top-left origin if flipped) to Android coordinates
    public func mapPoint(_ point: CGPoint, in viewSize: CGSize, clamped: Bool = false) -> ControlMessage.Point? {
        guard deviceSize.width > 0 && deviceSize.height > 0,
              viewSize.width > 0 && viewSize.height > 0 else { return nil }

        let deviceRatio = deviceSize.width / deviceSize.height
        let viewRatio = viewSize.width / viewSize.height

        var videoWidth = viewSize.width
        var videoHeight = viewSize.height
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0

        if viewRatio > deviceRatio {
            // Pillarbox (black bars on left & right)
            videoWidth = viewSize.height * deviceRatio
            offsetX = (viewSize.width - videoWidth) / 2.0
        } else {
            // Letterbox (black bars on top & bottom)
            videoHeight = viewSize.width / deviceRatio
            offsetY = (viewSize.height - videoHeight) / 2.0
        }

        var relativeX = point.x - offsetX
        var relativeY = point.y - offsetY

        if clamped {
            relativeX = max(0, min(videoWidth, relativeX))
            relativeY = max(0, min(videoHeight, relativeY))
        } else {
            guard relativeX >= 0 && relativeX <= videoWidth &&
                  relativeY >= 0 && relativeY <= videoHeight else {
                return nil
            }
        }

        let androidX = Int32((relativeX / videoWidth) * deviceSize.width)
        let androidY = Int32((relativeY / videoHeight) * deviceSize.height)

        return ControlMessage.Point(x: androidX, y: androidY)
    }

    // POINTER_ID_GENERIC_FINGER = -2 in scrcpy
    private let genericFingerId: UInt64 = 0xFFFFFFFFFFFFFFFE
    private var isPrimaryTouchDown = false

    private var resolutionSize: ControlMessage.Size {
        let safeW = UInt16(clamping: max(0, Int(deviceSize.width)))
        let safeH = UInt16(clamping: max(0, Int(deviceSize.height)))
        return ControlMessage.Size(width: safeW, height: safeH)
    }

    public func handleMouseDown(at point: CGPoint, in viewSize: CGSize) {
        guard let androidPoint = mapPoint(point, in: viewSize, clamped: false) else { return }
        isPrimaryTouchDown = true
        connection?.sendControlMessage(.injectTouch(action: .down, pointerId: genericFingerId, position: androidPoint, resolution: resolutionSize))
    }

    public func handleMouseDragged(to point: CGPoint, in viewSize: CGSize) {
        guard isPrimaryTouchDown, let androidPoint = mapPoint(point, in: viewSize, clamped: true) else { return }
        connection?.sendControlMessage(.injectTouch(action: .move, pointerId: genericFingerId, position: androidPoint, resolution: resolutionSize))
    }

    public func handleMouseUp(at point: CGPoint, in viewSize: CGSize) {
        guard isPrimaryTouchDown else { return }
        isPrimaryTouchDown = false
        let androidPoint = mapPoint(point, in: viewSize, clamped: true) ?? ControlMessage.Point(x: 0, y: 0)
        connection?.sendControlMessage(.injectTouch(action: .up, pointerId: genericFingerId, position: androidPoint, resolution: resolutionSize))
    }

    public func handleScroll(
        at point: CGPoint,
        in viewSize: CGSize,
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool = true
    ) {
        guard let androidPoint = mapPoint(point, in: viewSize) else { return }

        // Scale discrete mouse wheel vs trackpad pixel deltas and match macOS vertical scroll direction
        let divisor = hasPreciseDeltas ? 40.0 : 3.0
        let effectiveDeltaY = invertScroll ? -deltaY : deltaY
        let hNorm = max(-1.0, min(1.0, Double(-deltaX) / divisor))
        let vNorm = max(-1.0, min(1.0, Double(effectiveDeltaY) / divisor))
        let hScrollI16 = Int16(clamping: Int(round(hNorm * 32767.0)))
        let vScrollI16 = Int16(clamping: Int(round(vNorm * 32767.0)))

        connection?.sendControlMessage(.injectScroll(position: androidPoint, resolution: resolutionSize, hScroll: hScrollI16, vScroll: vScrollI16))
    }

    public func sendBack() {
        // Android KEYCODE_BACK = 4
        sendKeycode(4)
    }

    public func sendHome() {
        // Android KEYCODE_HOME = 3
        sendKeycode(3)
    }

    public func sendAppSwitch() {
        // Android KEYCODE_APP_SWITCH = 187
        sendKeycode(187)
    }

    public func sendVolumeUp() {
        // Android KEYCODE_VOLUME_UP = 24
        sendKeycode(24)
    }

    public func sendVolumeDown() {
        // Android KEYCODE_VOLUME_DOWN = 25
        sendKeycode(25)
    }

    public func sendPower() {
        // Android KEYCODE_POWER = 26
        sendKeycode(26)
    }

    public func sendText(_ text: String) {
        connection?.sendControlMessage(.injectText(text: text))
    }

    public func sendUnicodeText(_ text: String) {
        connection?.sendControlMessage(.setClipboard(text: text, paste: true))
    }

    public func sendKeycode(_ keycode: UInt32, metaState: UInt32 = 0) {
        connection?.sendControlMessage(.injectKeycode(action: .down, keycode: keycode, metaState: metaState))
        connection?.sendControlMessage(.injectKeycode(action: .up, keycode: keycode, metaState: metaState))
    }

    public func setScreenPower(on: Bool) {
        connection?.sendControlMessage(.setScreenPower(on: on))
    }

    public func rotateDevice() {
        connection?.sendControlMessage(.rotateDevice)
    }

    public func expandNotificationPanel() {
        connection?.sendControlMessage(.expandNotificationPanel)
    }

    public func expandSettingsPanel() {
        connection?.sendControlMessage(.expandSettingsPanel)
    }

    public func collapsePanels() {
        connection?.sendControlMessage(.collapsePanels)
    }
}
