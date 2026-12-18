import AppKit
import MetalCastCore

extension AppProjection {
    func permits(_ message: ControlMessage) -> Bool {
        switch message {
        case .injectMouse:
            return desktop != nil
        case .injectTouch, .injectScroll, .injectText:
            return true
        case .injectKeycode(_, let key, _):
            // Back, arrows, tab, return and delete. No device-wide Android shortcuts.
            return [4, 19, 20, 21, 22, 61, 66, 67].contains(key)
        case .setClipboard(_, let paste):
            return allowClipboardPaste && paste
        default:
            return false
        }
    }
}

public final class InputController: ScriptSink, @unchecked Sendable {
    private let geometryLock = NSLock()
    private var size = CGSize(width: 720, height: 1600)
    public var deviceSize: CGSize {
        get { geometryLock.withLock { size } }
        set { geometryLock.withLock { size = newValue } }
    }
    var recorder: MacroRecorder?
    var onManualPress: (() -> Void)?
    public var invertScroll: Bool = false
    var projection: AppProjection?
    public private(set) weak var connection: ScrcpyConnection?

    public init(connection: ScrcpyConnection? = nil) {
        self.connection = connection
    }

    public func setConnection(_ connection: ScrcpyConnection) {
        self.connection = connection
    }

    public func sendControlMessage(_ message: ControlMessage) {
        send(message, source: .user)
    }

    func send(_ message: ControlMessage, source: InputSource, queued: Int64? = nil) {
        _ = send([message], source: source, before: .infinity, queued: queued)
    }

    private func send(_ messages: [ControlMessage], source: InputSource, before deadline: Double, queued: Int64? = nil) -> BatchResult {
        guard let connection, connection.inputAllowed else { return .unavailable }
        if let projection, source != .user || !messages.allSatisfy(projection.permits) { return .unavailable }
        if case .autoClick(let run) = source {
            return connection.playbackControl.submit(messages, run: run, before: deadline)
        }
        for message in messages {
            if case .injectTouch(.down, _, _, _) = message, source == .user { onManualPress?() }
            recorder?.capture(message, source: source, at: Int(ScriptRunner.monotonicMS()))
            connection.sendInput(message, queued: queued)
        }
        return .sent
    }

    public func open() throws -> UUID {
        guard let connection else { throw ScriptError("设备未连接") }; return try connection.playbackControl.open()
    }
    public func submit(_ events: [TouchEvent], run: UUID, before: Double) -> BatchResult {
        let size = resolutionSize
        let messages = events.flatMap { $0.messages(width: size.width, height: size.height) }
        return send(messages, source: .autoClick(run), before: before)
    }
    public func close(_ run: UUID, resolution: ControlMessage.Size?) {
        connection?.playbackControl.close(run, resolution: resolution ?? resolutionSize)
    }

    public func videoRect(in viewSize: CGSize) -> CGRect {
        let size = deviceSize
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(viewSize.width / size.width, viewSize.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (viewSize.width-w)/2, y: (viewSize.height-h)/2, width: w, height: h)
    }

    /// Converts view point (top-left origin if flipped) to Android coordinates
    public func mapPoint(_ point: CGPoint, in viewSize: CGSize, clamped: Bool = false) -> ControlMessage.Point? {
        guard deviceSize.width > 0 && deviceSize.height > 0,
              viewSize.width > 0 && viewSize.height > 0 else { return nil }

        let rect = videoRect(in: viewSize), videoWidth = rect.width, videoHeight = rect.height
        var relativeX = point.x - rect.minX
        var relativeY = point.y - rect.minY

        if clamped {
            relativeX = max(0, min(videoWidth, relativeX))
            relativeY = max(0, min(videoHeight, relativeY))
        } else {
            guard relativeX >= 0 && relativeX <= videoWidth &&
                  relativeY >= 0 && relativeY <= videoHeight else {
                return nil
            }
        }

        let androidX = Int32(min(deviceSize.width-1, (relativeX / videoWidth) * deviceSize.width))
        let androidY = Int32(min(deviceSize.height-1, (relativeY / videoHeight) * deviceSize.height))

        return ControlMessage.Point(x: androidX, y: androidY)
    }

    // POINTER_ID_GENERIC_FINGER = -2 in scrcpy
    private let genericFingerId: UInt64 = 0xFFFFFFFFFFFFFFFE
    private var lastTouch: ControlMessage.Point?

    private var secondaryPoint: ControlMessage.Point?

    func desktopMouse(_ action: ControlMessage.MouseAction, at point: CGPoint, in viewSize: CGSize, queued: Int64? = nil) {
        guard projection?.desktop != nil, lastTouch == nil else { return }
        if action == .hover {
            guard secondaryPoint == nil else { return }
        } else if (action == .secondaryDown) != (secondaryPoint == nil) { return }
        guard let position = mapPoint(point, in: viewSize, clamped: secondaryPoint != nil) ?? secondaryPoint else { return }
        if action != .hover { secondaryPoint = action == .secondaryUp ? nil : position }
        send(.injectMouse(action: action, position: position, resolution: resolutionSize), source: .user, queued: queued)
    }

    func releaseManualTouch(queued: Int64? = nil) {
        if let position = secondaryPoint {
            secondaryPoint = nil
            send(.injectMouse(action: .secondaryUp, position: position, resolution: resolutionSize), source: .user)
        }
        guard let point = lastTouch else { return }
        lastTouch = nil
        send(.injectTouch(action: .up, pointerId: genericFingerId, position: point, resolution: resolutionSize), source: .user, queued: queued)
    }

    private var resolutionSize: ControlMessage.Size {
        let snapshot = deviceSize
        let safeW = UInt16(clamping: max(1, Int(snapshot.width)))
        let safeH = UInt16(clamping: max(1, Int(snapshot.height)))
        return ControlMessage.Size(width: safeW, height: safeH)
    }

    @discardableResult
    public func handleMouseDown(at point: CGPoint, in viewSize: CGSize, queued: Int64? = nil) -> Bool {
        guard secondaryPoint == nil, let androidPoint = mapPoint(point, in: viewSize) else { return false }
        let down = ControlMessage.injectTouch(action: .down, pointerId: genericFingerId, position: androidPoint, resolution: resolutionSize)
        guard case .sent = send([down], source: .user, before: .infinity, queued: queued) else { return false }
        lastTouch = androidPoint
        return true
    }

    public func handleMouseDragged(to point: CGPoint, in viewSize: CGSize, queued: Int64? = nil) {
        guard lastTouch != nil, let androidPoint = mapPoint(point, in: viewSize, clamped: true) else { return }
        lastTouch = androidPoint
        send(.injectTouch(action: .move, pointerId: genericFingerId, position: androidPoint, resolution: resolutionSize), source: .user, queued: queued)
    }

    public func handleMouseUp(at point: CGPoint, in viewSize: CGSize, queued: Int64? = nil) {
        guard lastTouch != nil else { return }
        lastTouch = mapPoint(point, in: viewSize, clamped: true) ?? lastTouch
        releaseManualTouch(queued: queued)
    }

    public func handleScroll(
        at point: CGPoint,
        in viewSize: CGSize,
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool = true, queued: Int64? = nil
    ) {
        guard let androidPoint = mapPoint(point, in: viewSize) else { return }

        // Scale discrete mouse wheel vs trackpad pixel deltas and match macOS vertical scroll direction
        let divisor = hasPreciseDeltas ? 40.0 : 3.0
        let effectiveDeltaY = invertScroll ? -deltaY : deltaY
        let hNorm = max(-1.0, min(1.0, Double(-deltaX) / divisor))
        let vNorm = max(-1.0, min(1.0, Double(effectiveDeltaY) / divisor))
        let hScrollI16 = Int16(clamping: Int(round(hNorm * 32767.0)))
        let vScrollI16 = Int16(clamping: Int(round(vNorm * 32767.0)))

        send(.injectScroll(position: androidPoint, resolution: resolutionSize, hScroll: hScrollI16, vScroll: vScrollI16), source: .user, queued: queued)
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
        send(.injectText(text: text), source: .user)
    }

    public func sendUnicodeText(_ text: String) {
        send(.setClipboard(text: text, paste: true), source: .user)
    }

    public func sendKeycode(_ keycode: UInt32, metaState: UInt32 = 0) {
        sendKeycode(keycode, metaState: metaState, source: .user)
    }

    func sendKeycode(_ keycode: UInt32, metaState: UInt32 = 0, source: InputSource) {
        send(.injectKeycode(action: .down, keycode: keycode, metaState: metaState), source: source)
        send(.injectKeycode(action: .up, keycode: keycode, metaState: metaState), source: source)
    }

    public func setScreenPower(on: Bool) {
        send(.setScreenPower(on: on), source: .user)
    }

    public func rotateDevice() {
        send(.rotateDevice, source: .user)
    }

    public func expandNotificationPanel() {
        send(.expandNotificationPanel, source: .user)
    }

    public func expandSettingsPanel() {
        send(.expandSettingsPanel, source: .user)
    }

    public func collapsePanels() {
        send(.collapsePanels, source: .user)
    }
}
