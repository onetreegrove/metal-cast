import AppKit
import MetalCastCore

struct ProjectionImpact {
    static let readOnlyNotice = "只读时暂停投屏控制和剪贴板同步，禁止安装或卸载应用、创建或删除分身。文件管理不受影响。"

    var changes: [String] = []
    var warnings: Set<String> = []
    var stops: [UUID: String] = [:]

    mutating func compare(_ before: ProjectionValues, _ after: ProjectionValues, label: String) {
        guard before != after else { return }
        let fields = ProjectionValues.fields.filter { $0.differs(before, after) }
        let changesByField = fields.map { "\($0.name)  \($0.describe(before)) → \($0.describe(after))" }
        changes.append(label + "\n" + changesByField.joined(separator: "，"))
        if after.sync == true && after.readOnly != true && (before.sync != true || before.readOnly == true) {
            warnings.insert("仅在投屏窗口获得焦点时双向同步剪贴板。失焦后暂停，重新聚焦时不会补发之前复制的内容。")
        }
        if after.audio == true && after.audioSource == .mic && (before.audio != true || before.audioSource != .mic) {
            warnings.insert("下次投屏将使用手机麦克风，可能采集周围声音。")
        }
    }

    @MainActor func confirm(_ title: String) -> Bool {
        let stopping = stops.isEmpty ? nil : "需要先停止以下窗口，未保存的内容可能丢失：\n" + stops.values.sorted().joined(separator: "、")
        let warningLines = (warnings.sorted() + [stopping].compactMap { $0 })
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let callout: MCAlertCallout? = warningLines.isEmpty
            ? nil
            : MCAlertCallout(tone: stops.isEmpty ? .warning : .danger, text: warningLines)
        return MCAlert.confirm(
            title: title,
            symbol: stops.isEmpty ? "slider.horizontal.3" : "exclamationmark.triangle.fill",
            tone: stops.isEmpty ? (warnings.isEmpty ? .accent : .warning) : .danger,
            detailLines: changes.sorted(),
            message: "画质和声音电源设置将在下次连接生效，窗口外观在下次开窗生效。输入偏好保存后更新。",
            callout: callout,
            confirmTitle: stops.isEmpty ? "确认更改" : "停止投屏并更改",
            destructive: !stops.isEmpty,
            style: (!stops.isEmpty || !warnings.isEmpty) ? .warning : .informational
        )
    }

    @MainActor static func list(_ lines: [String]) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: min(235, 64 * lines.count)))
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 0))
        text.isEditable = false
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.font = .systemFont(ofSize: 12)
        text.string = lines.joined(separator: "\n\n")
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.sizeToFit()
        return scroll
    }
}

extension SessionManager {
    func projectionSnapshot() -> ProjectionSnapshot {
        var state = preferences.snapshot()
        for device in devices where device.state == .device {
            let name = "\(device.model ?? "Android") · \(device.serial)"
            state.labels[device.serial] = name
        }
        return state
    }

    func impact(from old: ProjectionSnapshot, to next: ProjectionSnapshot) -> ProjectionImpact {
        var impact = ProjectionImpact()
        impact.compare(old.library.resolve(.init()), next.library.resolve(.init()), label: "投屏 · 默认")
        for (serial, label) in old.labels {
            impact.compare(old.effective(serial), next.effective(serial), label: label)
        }
        for (serial, enabled) in next.protection where enabled != old.protected(serial) {
            impact.warnings.insert(enabled
                ? "\(serial) 将开启设备只读保护。\(ProjectionImpact.readOnlyNotice)"
                : "\(serial) 将解除只读保护。")
        }
        for mirror in orderedSessions where mirror.isCurrent {
            let serial = mirror.device.serial
            let full = next.effective(serial).fullOptions(protected: next.protected(serial))
            let mustStop = mirror.options.readOnlyMode != full.readOnlyMode ||
                mirror.options.clipboardAllowed != full.clipboardAllowed
            if mustStop { impact.stops[mirror.id] = mirror.title }
        }
        return impact
    }

    /// Modal confirmation spins a nested event loop. Recheck the entire edit,
    /// the device generation and affected windows before committing anything.
    @discardableResult
    func commitProjection(_ next: ProjectionSnapshot, from old: ProjectionSnapshot,
                          validate: () -> Bool = { true }, confirm: (ProjectionImpact) -> Bool) -> Bool {
        let epoch = generation
        let impact = impact(from: old, to: next)
        guard validate(), confirm(impact), epoch == generation, validate(),
              projectionSnapshot() == old, self.impact(from: old, to: next).stops == impact.stops else { return false }
        do { try preferences.persist(next, from: old) }
        catch { statusMessage = error.localizedDescription; return false }
        for mirror in orderedSessions where impact.stops[mirror.id] != nil { mirror.stop() }
        refreshProjectionSettings()
        return true
    }
}
