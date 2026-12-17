import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Reusable projection profiles and per-field inheritance")
struct ProjectionProfileTests {
    let a = ADBDevice(serial: "A", state: .device, transportId: "8")
    let b = ADBDevice(serial: "B", state: .device, transportId: "9")
    let app = AndroidApp(packageName: "org.example.game", name: "Game", isSystem: false)!
    let clone = AndroidApp(packageName: "org.example.game", name: "Game", isSystem: false, space: .muMu(user: 10))!

    private func isolated(_ test: (MirrorPreferenceStore) async throws -> Void) async throws {
        let name = "MetalCast.ProfileTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await test(MirrorPreferenceStore(defaults: defaults))
    }

    @Test("Choosing the same profile bypasses device overrides. Explicit zero, false and equal values survive edits")
    func resolution() async throws {
        try await isolated { store in
            let initial = store.library()
            var daily = try #require(initial.profile(.app, nil))
            let full = store.load(for: a)
            store.saveLink(.init(custom: .init(fps: 30, top: true, paste: false, close: .ask)), serial: a.serial, mode: .app)
            let fixed = ProjectionLink(profileID: daily.id, custom: .init(edge: 0, fps: daily.values.fps, invert: false))
            store.saveOverrides(.init(link: fixed), for: clone, on: a, profileSerial: 100)
            let inherited = store.resolveAppOptions(for: a, app: app)
            #expect(inherited.selectedFps == 30 && !inherited.allowClipboardPaste && inherited.closePolicy == .ask)
            let separate = store.resolveAppOptions(for: a, app: clone)
            #expect(separate.selectedFps == 60 && separate.allowClipboardPaste && separate.closePolicy == .mirrorOnly)
            #expect(separate.top != true && separate.displaySettings.longEdge == 0)
            let old = store.snapshot()
            var next = old
            daily.name = "新名字"
            daily.values.fps = 90
            daily.values.invert = true
            daily.values.bitrate = 3_500_000
            #expect(next.library.put(daily) == true)
            try store.persist(next, from: old)
            let reopened = MirrorPreferenceStore(defaults: store.defaults)
            let result = reopened.resolveAppOptions(for: a, app: clone)
            #expect(result.selectedFps == 60 && result.invert != true && result.selectedBitrate == 3_500_000)
            #expect(reopened.resolveAppOptions(for: a, app: app).selectedFps == 30)
            #expect(reopened.resolveAppOptions(for: b, app: clone).selectedFps == 90)
            #expect(reopened.load(for: a) == full)
            #expect(reopened.savedSettings(for: clone, on: a)?.profileSerial == 100)
            #expect(reopened.library().profile(.app, fixed.profileID)?.name == "新名字")
            store.saveLink(.init(), serial: a.serial, mode: .app)
            #expect(store.resolveAppOptions(for: a, app: app).selectedFps == 90)
            #expect(store.resolveAppOptions(for: a, app: clone).selectedFps == 60)
        }
    }

    @Test("Deleting a default replaces or freezes only direct links, including offline apps", arguments: [true, false])
    func deletion(freeze: Bool) async throws {
        try await isolated { store in
            let library = store.library()
            let oldDefault = try #require(library.profile(.app, nil))
            let other = try #require(library.list(.app).first { $0.name == "游戏挂机" })
            store.saveLink(.init(profileID: oldDefault.id, custom: .init(fps: 10)), serial: a.serial, mode: .app)
            store.saveOverrides(.init(link: .init(profileID: oldDefault.id, custom: .init(paste: false))),
                                for: clone, on: a, profileSerial: 78)
            store.saveOverrides(.init(fps: 0), for: app, on: a)
            let old = store.snapshot()
            #expect(old.references(oldDefault, direct: true).count == 2)
            #expect(old.references(oldDefault, direct: false).count == 1)
            var next = old
            #expect(next.delete(oldDefault, replacement: library.defaults[.full], freeze: freeze) == false)
            #expect(next.delete(oldDefault, replacement: other.id, freeze: freeze) == true)
            try store.persist(next, from: old)
            let saved = try #require(store.savedSettings(for: clone, on: a))
            #expect(saved.profileSerial == 78 && saved.overrides.binding.custom.paste == false)
            #expect(saved.overrides.binding.profileID == (freeze ? nil : other.id))
            #expect(store.resolveAppOptions(for: a, app: clone).selectedFps == (freeze ? 60 : 15))
            #expect(store.resolveAppOptions(for: a, app: app).selectedFps == 0)
            #expect(store.loadAppOptions(for: a).selectedFps == 10)
            #expect(store.loadAppOptions(for: b).selectedFps == 15)
            #expect(store.library().defaults[.full] == library.defaults[.full])
        }
    }

    @Test("The last profile may be removed permanently. Restoring copies is explicit and idempotent")
    func emptyLibrary() async throws {
        try await isolated { store in
            let old = store.snapshot()
            var state = old
            for item in old.library.list(.app) {
                let replacement = state.library.list(.app).first { $0.id != item.id }
                #expect(state.delete(item, replacement: replacement?.id, freeze: true) == true)
            }
            try store.persist(state, from: old)
            var library = store.library()
            #expect(library.list(.app).isEmpty && library.defaults[.app] == nil)
            #expect(store.loadAppOptions(for: nil) == AppMirrorOptions())
            let item = ProjectionProfile(mode: .app, name: "日常使用", values: .init(fps: 23))
            #expect(library.put(item) == true)
            #expect(library.put(.init(mode: .app, name: " 日常使用 ", values: .init())) == false)
            #expect(library.profile(.app, nil)?.id == item.id)
            library.restore(.app)
            let restored = library
            library.restore(.app)
            #expect(library == restored)
            #expect(library.list(.app).count == ProjectionLibrary.initial(.app).count + 1)
            #expect(library.profile(.app, nil)?.values.fps == 23)
        }
    }

    @Test("Old snapshots keep explicit privacy choices and short-edge meaning, including legacy device protection")
    func migration() async throws {
        try await isolated { store in
            var full = MirrorLaunchOptions(selectedResolution: 1080, selectedFps: 45, readOnlyMode: true,
                                           rightClickAction: .ignore, invertScroll: true)
            let encoder = JSONEncoder()
            let old = try encoder.encode(full)
            store.defaults.set(old, forKey: store.key(nil))
            full.readOnlyMode = false
            full.selectedResolution = 720
            full.rightClickAction = .home
            store.defaults.set(try encoder.encode(full), forKey: store.key(a))
            let appSettings = AppMirrorOptions(selectedResolution: 1080, savedClipboardPaste: false)
            store.defaults.set(try encoder.encode(appSettings), forKey: store.appKey(a))
            store.saveOverrides(.init(resolution: 0, fps: 0, allowClipboardPaste: false), for: clone, on: a)
            let migrated = store.library()
            #expect(store.defaults.dictionary(forKey: MirrorPreferenceStore.backupKey)?[store.key(nil)] as? Data == old)
            #expect(!store.protected(a.serial) && store.protected(b.serial))
            #expect(store.load(for: a).selectedResolution == 720)
            #expect(store.load(for: b).selectedResolution == 1080)
            #expect(store.deviceLink(a.serial, .full).legacy)
            #expect(store.deviceLink(a.serial, .full).custom.fps == 45)
            let app = store.loadAppOptions(for: a)
            #expect(app.displaySettings.longEdge == 1920 && app.displaySettings.size == .hd && app.displaySettings.dpi == 420)
            #expect(!app.allowClipboardPaste && app.invert == true && app.right != .home)
            #expect(store.loadAppOptions(for: b).allowClipboardPaste && store.loadAppOptions(for: b).right == .ignore)
            let copy = store.resolveAppOptions(for: a, app: clone)
            #expect(copy.displaySettings.longEdge == 0 && copy.displaySettings.size == .physical && copy.selectedFps == 0)
            #expect(migrated == store.library())
        }
    }

    @Test("Profile changes update live input, preserve launch parameters and recheck affected windows after confirmation")
    func running() async throws {
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a, b], generation: 1)
            session.startOrFocus(device: a, projection: AppProjection(app: app))
            session.startOrFocus(device: b)
            let active = try #require(session.session(for: a, app: app))
            let peer = try #require(session.session(for: b))
            let old = session.projectionSnapshot()
            var state = old
            var plan = try #require(state.library.profile(.app, nil))
            plan.values.paste = false
            plan.values.fps = 22
            plan.values.top = true
            plan.values.close = .ask
            #expect(state.library.put(plan) == true)
            #expect(session.commitProjection(state, from: old) { $0.stops.isEmpty })
            #expect(active.projection?.allowClipboardPaste == false && active.options.selectedFps == 60)
            #expect(!active.isAlwaysOnTopActive && session.appOptions(for: a, app: app).closePolicy == .ask)
            let base = session.projectionSnapshot()
            var readonly = base
            var full = try #require(readonly.library.profile(.full, nil))
            full.values.readOnly = true
            #expect(readonly.library.put(full) == true)
            #expect(!session.commitProjection(readonly, from: base) { _ in false })
            #expect(active.isCurrent && peer.isCurrent && !store.load(for: b).readOnlyMode)
            #expect(session.commitProjection(readonly, from: base) { Set($0.stops.keys) == [peer.id] })
            #expect(active.isCurrent && session.canRequestApp(on: a) && !peer.isCurrent)
            let current = session.projectionSnapshot()
            var protected = current
            protected.protection[a.serial] = true
            let refused = session.commitProjection(protected, from: current) { _ in
                store.saveLink(.init(custom: .init(fps: 19)), serial: a.serial, mode: .app)
                return true
            }
            #expect(!refused && active.isCurrent && !store.protected(a.serial))
            let fresh = session.projectionSnapshot()
            protected = fresh
            protected.protection[a.serial] = true
            #expect(session.commitProjection(protected, from: fresh) { Set($0.stops.keys) == [active.id] })
            #expect(!active.isCurrent && !session.canRequestApp(on: a))
            store.resetOptions(for: a)
            #expect(store.protected(a.serial))
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Catalog search, sorting and direct reference filters scale beyond a handful of profiles")
    func catalog() throws {
        var library = ProjectionLibrary()
        library.restore(.app)
        for i in 1...40 { #expect(library.put(.init(mode: .app, name: "自建 \(i)", values: .init(fps: UInt16(i)))) == true) }
        var filter = ProfileFilter()
        filter.query = "30 fps"
        #expect(filter.results(library, mode: .app, counts: [:]).contains { $0.name == "自建 30" })
        filter.query = "H.265"
        #expect(filter.results(library, mode: .app, counts: [:]).map(\.name) == ["游戏高清"])
        filter.query = ""
        filter.sort(.fps)
        let rows = filter.results(library, mode: .app, counts: [:])
        #expect(rows.first?.id == library.defaults[.app] && rows[1].values.fps == 1)
        filter.sort(.fps)
        #expect(filter.results(library, mode: .app, counts: [:])[1].values.fps == 120)
        filter.sort(.fps)
        #expect(filter.column == nil)
        filter.usage = .used
        #expect(filter.results(library, mode: .app, counts: [rows[2].id: 2]) == [rows[2]])
    }

    @Test("All profile fields round-trip, and virtual layout is independent of encoded size")
    func fields() throws {
        var values = ProjectionValues.base(.app)
        values.size = .hd
        values.direction = .landscape
        values.dpi = 440
        values.edge = 960
        values.right = .ignore
        values.invert = true
        values.paste = false
        values.close = .stopApp
        values.source = .virtual
        values.window = .width(360)
        values.dock = .bottom
        values.position = .center
        values.toolbar = .hidden
        values.top = true
        #expect(values == ProjectionValues.app(values.appOptions))
        let options = MirrorLaunchOptions(readOnlyMode: true).applyingAppOptions(values.appOptions).forAppDisplay()
        #expect(options.appDisplay?.oriented == DisplaySize(width: 1920, height: 1080))
        #expect(options.encodingLimit == 960 && options.layout?.size == .width(360) && options.alwaysOnTop)
        #expect(!options.readOnlyMode && !options.isAudioEnabled && !options.clipboardAllowed)
        #expect(ProjectionValues(size: .init(width: 333, height: 400)).validationError != nil)
        #expect(ProjectionValues(dpi: 900).validationError != nil)
        #expect(ProjectionValues(edge: 0, fps: 0).validationError == nil)
        let full = MirrorLaunchOptions(selectedResolution: 1440, selectedFps: 90, selectedCodec: "auto",
            screenOffOnStart: true, audioVolume: 0.75, audioSource: .mic, powerOffOnClose: true,
            showTouches: true, captureOrientation: .landscape270, keyMapEnabled: false, layout: values.layout)
        #expect(ProjectionValues.full(full).fullOptions() == full)
        #expect(Set(ProjectionValues.fields.map(\.path)).count == ProjectionValues.fields.count)
    }
}

extension ProjectionProfileTests {
    @Test("Catalog and device editor fit compact and wide windows without saving anything",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func layout() async throws {
        _ = NSApplication.shared
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a], generation: 1)
            let appearance = AppAppearanceManager(defaults: store.defaults)
            let navigation = PreferencesNavigation(.globalDefaults)
            let root = PreferencesView(navigation: navigation, session: session, appearance: appearance)
            let state = store.snapshot()
            for (label, content, size) in [
                ("library", AnyView(root), NSSize(width: 974, height: 626)),
                ("compact", AnyView(root), NSSize(width: 680, height: 380)),
                ("device", AnyView(DeviceSettingsView(session: session, device: a, settingsMode: .constant(.fullDevice),
                    showingScopeSheet: .constant(false), guardEdits: ProjectionEditGuard())), NSSize(width: 680, height: 500)),
                ("application", AnyView(ProjectionFieldsView(mode: .app, base: .base(.app),
                    patch: .constant(.init()), source: "方案")), NSSize(width: 505, height: 400))
            ] {
                let rect = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let controller = NSHostingController(rootView: content.foregroundStyle(MCTheme.textPrimary).background(MCTheme.windowBackground))
                window.contentViewController = controller
                window.setContentSize(size)
                await Task.yield()
                controller.view.layoutSubtreeIfNeeded()
                #expect(controller.sizeThatFits(in: size) == size, "\(label)")
            }
            #expect(store.snapshot() == state)
            await session.stopAllAndAwaitCleanup()
        }
    }
}

extension ProjectionProfileTests {
    @Test("A damaged library never grants control or overwrites its original data")
    func brokenLibrary() async throws {
        try await isolated { store in
            let data = Data("incomplete".utf8)
            store.defaults.set(data, forKey: MirrorPreferenceStore.libraryKey)
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a], generation: 1)
            let state = session.projectionSnapshot()
            #expect(!session.canRequestApp(on: a) && session.options.readOnlyMode)
            var edit = state
            edit.library.restore(.app)
            #expect(!session.commitProjection(edit, from: state) { _ in true })
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.libraryKey) == data)
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Saving one sparse app link and resetting it preserves device bindings and other instances")
    func saveInstance() async throws {
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a], generation: 1)
            let initial = session.projectionSnapshot()
            let profile = try #require(initial.library.list(.app).first { $0.name == "游戏挂机" })
            let target = ProjectionTarget(serial: a.serial, mode: .app, appID: clone.id)
            var edit = initial
            edit.links[target.device] = .init(custom: .init(fps: 35, paste: true))
            edit.links[target] = .init(profileID: profile.id, custom: .init(fps: 0, invert: true))
            edit.records[target] = .init(space: clone.space, profileSerial: 101, name: clone.name, overrides: .init())
            #expect(session.commitProjection(edit, from: initial) { _ in true })
            let record = try #require(store.savedSettings(for: clone, on: a))
            #expect(record.overrides.binding.custom.count == 2 && record.profileSerial == 101)
            session.startOrFocus(device: a, projection: AppProjection(app: clone, screen: .muMuVirtual))
            let mirror = try #require(session.session(for: a, app: clone))
            #expect(mirror.options.encodingLimit == 960 && mirror.options.selectedFps == 0)
            #expect(mirror.options.invertScroll && mirror.projection?.allowClipboardPaste == false)
            let saved = session.projectionSnapshot()
            var cleared = saved
            cleared.links[target] = .init()
            #expect(session.commitProjection(cleared, from: saved) { !$0.warnings.isEmpty })
            #expect(store.savedSettings(for: clone, on: a) == nil)
            #expect(store.resolveAppOptions(for: a, app: clone).selectedFps == 35)
            #expect(mirror.projection?.allowClipboardPaste == true && mirror.options.encodingLimit == 960)
            #expect(store.resolveAppOptions(for: a, app: app).selectedFps == 35)
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Close gate vetoes the window close only while an editor has a pending draft",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func closeGate() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let original = window.delegate
        let gate = ProjectionCloseGate.Gate()
        let edits = ProjectionEditGuard()
        edits.shouldLeave = { false }
        gate.edits = edits
        window.contentView?.addSubview(gate)
        #expect(window.delegate?.windowShouldClose?(window) == false)
        edits.shouldLeave = nil
        #expect(window.delegate?.windowShouldClose?(window) == true)
        gate.removeFromSuperview()
        #expect(window.delegate === original)
    }
}
