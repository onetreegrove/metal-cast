import AppKit
import MetalCastCore

struct ProjectionImpact {
    var changes: [String] = []
    var warnings: Set<String> = []
    var stops: [UUID: String] = [:]

    mutating func compare(_ before: ProjectionValues, _ after: ProjectionValues, label: String) {
        guard before != after else { return }
        let fields = ProjectionValues.fields.filter { $0.differs(before, after) }
        let changesByField = fields.map { "\($0.name)  \($0.describe(before)) → \($0.describe(after))" }
        changes.append(label + "\n" + changesByField.joined(separator: "，"))
        if after.paste == true && before.paste != true { warnings.insert("手动粘贴与中文输入可能覆盖手机剪贴板。") }
        if after.close == .stopApp && before.close != .stopApp { warnings.insert("下次手动关窗将强制停止应用，未保存的内容可能丢失。") }
        if after.sync == true && after.readOnly != true && (before.sync != true || before.readOnly == true) {
            warnings.insert("有焦点的整机窗口将双向同步剪贴板。")
        }
        if after.audio == true && after.audioSource == .mic && (before.audio != true || before.audioSource != .mic) {
            warnings.insert("下次投屏将使用手机麦克风，可能采集周围声音。")
        }
    }

    @MainActor func confirm(_ title: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        let stopping = stops.isEmpty ? "" : "需要先停止以下窗口，未保存的内容可能丢失。\n" + stops.values.sorted().joined(separator: "\n")
        alert.informativeText = (warnings.sorted() + [stopping, "画质和显示环境在下次连接生效，窗口外观在下次开窗生效。输入与关闭策略保存后更新。"])
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !changes.isEmpty {
            alert.accessoryView = Self.list(changes.sorted())
        }
        if !stops.isEmpty || !warnings.isEmpty { alert.alertStyle = .warning }
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: stops.isEmpty ? "确认更改" : "停止投屏并更改")
        return alert.runModal() == .alertSecondButtonReturn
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
            for mode in ProjectionMode.allCases {
                state.labels[.init(serial: device.serial, mode: mode)] = name + " · " + mode.title
            }
            let known = (cachedCatalog(for: device)?.apps ?? []) + sessions(for: device).compactMap { $0.projection?.app }
            for app in known {
                let target = ProjectionTarget(serial: device.serial, mode: .app, appID: app.id)
                state.labels[target] = "\(app.title) · \(name) · 用户 \(app.space.user) · \(app.packageName)"
            }
        }
        return state
    }

    func impact(from old: ProjectionSnapshot, to next: ProjectionSnapshot) -> ProjectionImpact {
        var impact = ProjectionImpact()
        for mode in ProjectionMode.allCases {
            impact.compare(old.library.resolve(mode, .init()), next.library.resolve(mode, .init()), label: mode.title + " · 默认")
        }
        for (target, label) in old.labels {
            impact.compare(old.effective(target), next.effective(target), label: label)
        }
        for (serial, enabled) in next.protection where enabled != old.protected(serial) {
            impact.warnings.insert(enabled ? "\(serial) 将禁止控制和应用投屏。" : "\(serial) 将解除只读保护。")
        }
        for mirror in orderedSessions where mirror.isCurrent {
            let serial = mirror.device.serial
            let full = next.effective(.init(serial: serial, mode: .full)).fullOptions(protected: next.protected(serial))
            let mustStop = mirror.projection != nil ? next.protected(serial) :
                (mirror.options.readOnlyMode != full.readOnlyMode || mirror.options.clipboardAllowed != full.clipboardAllowed)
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
