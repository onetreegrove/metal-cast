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

    private func isolated(_ test: (MirrorPreferenceStore) async throws -> Void) async throws {
        let name = "MetalCast.ProfileTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await test(MirrorPreferenceStore(defaults: defaults))
    }

    @Test("Device overrides preserve explicit zero, false and equal values across profile edits")
    func resolution() async throws {
        try await isolated { store in
            let initial = store.library()
            var daily = try #require(initial.profile(nil))
            store.saveLink(.init(custom: .init(fps: 30, top: true, invert: false)), serial: a.serial)
            let fixed = ProjectionLink(profileID: daily.id, custom: .init(edge: 0, fps: daily.values.fps, invert: false))
            store.saveLink(fixed, serial: b.serial)
            let optsA = store.load(for: a)
            #expect(optsA.selectedFps == 30 && optsA.alwaysOnTop && !optsA.invertScroll)
            let optsB = store.load(for: b)
            #expect(optsB.selectedFps == 60 && optsB.selectedResolution == 0 && !optsB.alwaysOnTop)

            let old = store.snapshot()
            var next = old
            daily.name = "新名字"
            daily.values.fps = 90
            daily.values.invert = true
            daily.values.bitrate = 3_500_000
            #expect(next.library.put(daily) == true)
            try store.persist(next, from: old)

            let reopened = MirrorPreferenceStore(defaults: store.defaults)
            let resultB = reopened.load(for: b)
            #expect(resultB.selectedFps == 60 && !resultB.invertScroll && resultB.selectedBitrate == 3_500_000)
            #expect(reopened.load(for: a).selectedFps == 30)
            #expect(reopened.library().profile(fixed.profileID)?.name == "新名字")

            store.saveLink(.init(), serial: a.serial)
            #expect(store.load(for: a).selectedFps == 90)
            #expect(store.load(for: b).selectedFps == 60)
        }
    }

    @Test("Deleting a default replaces or freezes only direct links", arguments: [true, false])
    func deletion(freeze: Bool) async throws {
        try await isolated { store in
            let library = store.library()
            let oldDefault = try #require(library.profile(nil))
            let other = try #require(library.profiles.first { $0.name == "低带宽" })
            store.saveLink(.init(profileID: oldDefault.id, custom: .init(fps: 10)), serial: a.serial)
            let old = store.snapshot()
            #expect(old.references(oldDefault, direct: true).count == 1)
            var next = old
            #expect(next.delete(oldDefault, replacement: other.id, freeze: freeze) == true)
            try store.persist(next, from: old)
            #expect(store.load(for: a).selectedFps == 10)
            #expect(store.deviceLink(a.serial).profileID == (freeze ? nil : other.id))
            #expect(store.load(for: b).selectedFps == 30)
            #expect(store.library().defaultProfileID == other.id)
        }
    }

    @Test("The last profile may be removed permanently. Restoring copies is explicit and idempotent")
    func emptyLibrary() async throws {
        try await isolated { store in
            let old = store.snapshot()
            var state = old
            for item in old.library.profiles {
                let replacement = state.library.profiles.first { $0.id != item.id }
                #expect(state.delete(item, replacement: replacement?.id, freeze: true) == true)
            }
            try store.persist(state, from: old)
            var library = store.library()
            #expect(library.profiles.isEmpty && library.defaultProfileID == nil)
            #expect(store.load(for: nil) == MirrorLaunchOptions())
            let item = ProjectionProfile(name: "日常使用", values: .init(fps: 23))
            #expect(library.put(item) == true)
            #expect(library.put(.init(name: " 日常使用 ", values: .init())) == false)
            #expect(library.profile(nil)?.id == item.id)
            library.restore()
            let restored = library
            library.restore()
            #expect(library == restored)
            #expect(library.profiles.count == ProjectionLibrary.initial().count + 1)
            #expect(library.profile(nil)?.values.fps == 23)
        }
    }

    @Test("Old snapshots keep explicit privacy choices and legacy device protection")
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
            let migrated = store.library()
            #expect(store.defaults.dictionary(forKey: MirrorPreferenceStore.backupKey)?[store.key(nil)] as? Data == old)
            #expect(!store.protected(a.serial) && store.protected(b.serial))
            #expect(store.load(for: a).selectedResolution == 720)
            #expect(store.load(for: b).selectedResolution == 1080)
            #expect(store.deviceLink(a.serial).legacy)
            #expect(store.deviceLink(a.serial).custom.fps == 45)
            #expect(migrated == store.library())
        }
    }

    @Test("Profile changes update live input, preserve launch parameters and recheck affected windows after confirmation")
    func running() async throws {
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a, b], generation: 1)
            session.startOrFocus(device: a)
            session.startOrFocus(device: b)
            let active = try #require(session.session(for: a))
            let peer = try #require(session.session(for: b))

            let old = session.projectionSnapshot()
            var state = old
            var plan = try #require(state.library.profile(nil))
            plan.values.invert = true
            plan.values.fps = 22
            #expect(state.library.put(plan) == true)
            #expect(session.commitProjection(state, from: old) { $0.stops.isEmpty })
            #expect(active.options.selectedFps == 60)

            let base = session.projectionSnapshot()
            var readonly = base
            var full = try #require(readonly.library.profile(nil))
            full.values.readOnly = true
            #expect(readonly.library.put(full) == true)
            #expect(!session.commitProjection(readonly, from: base) { _ in false })
            #expect(active.isCurrent && peer.isCurrent && !store.load(for: b).readOnlyMode)
            #expect(session.commitProjection(readonly, from: base) { Set($0.stops.keys) == [active.id, peer.id] })
            #expect(!active.isCurrent && !peer.isCurrent)

            let current = session.projectionSnapshot()
            var protected = current
            protected.protection[a.serial] = true
            let refused = session.commitProjection(protected, from: current) { _ in
                store.saveLink(.init(custom: .init(fps: 19)), serial: a.serial)
                return true
            }
            #expect(!refused && !store.protected(a.serial))
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Catalog search, sorting and direct reference filters scale beyond a handful of profiles")
    func catalog() throws {
        var library = ProjectionLibrary()
        library.restore()
        for i in 1...40 { #expect(library.put(.init(name: "自建 \(i)", values: .init(fps: UInt16(i)))) == true) }
        var filter = ProfileFilter()
        filter.query = "30 fps"
        #expect(filter.results(library, counts: [:]).contains { $0.name == "自建 30" })
        filter.query = "H.265"
        #expect(filter.results(library, counts: [:]).map(\.name) == ["高清游戏"])
        filter.query = ""
        filter.sort(.fps)
        let rows = filter.results(library, counts: [:])
        #expect(rows.first?.id == library.defaultProfileID && rows[1].values.fps == 1)
        filter.sort(.fps)
        #expect(filter.results(library, counts: [:])[1].values.fps == 120)
        filter.sort(.fps)
        #expect(filter.column == nil)
        filter.usage = .used
        #expect(filter.results(library, counts: [rows[2].id: 2]) == [rows[2]])
    }

    @Test("All full-device profile fields round-trip and validate boundaries")
    func fields() throws {
        let layout = WindowDefaults(size: .width(360), position: .center, dock: .bottom, toolbar: .hidden)
        let full = MirrorLaunchOptions(selectedResolution: 1440, selectedFps: 90, selectedCodec: "auto",
            screenOffOnStart: true, audioVolume: 0.75, audioSource: .mic, powerOffOnClose: true,
            showTouches: true, captureOrientation: .landscape270, keyMapEnabled: false, layout: layout)
        #expect(ProjectionValues.full(full).fullOptions() == full)
        #expect(ProjectionValues(edge: 333).validationError != nil)
        #expect(ProjectionValues(fps: 300).validationError != nil)
        #expect(ProjectionValues(edge: 0, fps: 0).validationError == nil)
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
                ("device", AnyView(DeviceSettingsView(session: session, device: a,
                    showingScopeSheet: .constant(false), guardEdits: ProjectionEditGuard())), NSSize(width: 680, height: 500)),
                ("fields", AnyView(ProjectionFieldsView(base: .base, patch: .constant(.init()), source: "方案")),
                 NSSize(width: 505, height: 400))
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
            #expect(session.options.readOnlyMode)
            var edit = state
            edit.library.restore()
            #expect(!session.commitProjection(edit, from: state) { _ in true })
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.libraryKey) == data)
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Migrating v2 library to v3 preserves the original v2 payload")
    func preservesLegacyV2Library() async throws {
        try await isolated { store in
            let fullID = UUID()
            let appID = UUID()
            // Real dev v2 payloads encoded `[ProjectionMode: UUID]` as an alternating array.
            let v2 = """
            {"profiles":[{"id":"\(fullID.uuidString)","mode":"full","name":"全屏方案","detail":"","values":{"edge":0,"fps":60,"bitrate":16000000,"codec":"h264"}},{"id":"\(appID.uuidString)","mode":"app","name":"应用方案","detail":"","values":{"edge":720,"fps":30,"bitrate":8000000,"codec":"h264"}}],"defaults":["app","\(appID.uuidString)","full","\(fullID.uuidString)"],"legacyProtection":false}
            """
            let raw = Data(v2.utf8)
            store.defaults.set(raw, forKey: MirrorPreferenceStore.legacyLibraryKey)
            var loaded = store.library()
            #expect(loaded.profiles.map(\.id) == [fullID])
            #expect(loaded.defaultProfileID == fullID)
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.legacyLibraryKey) == raw)
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.libraryKey) != nil)
            loaded.put(.init(name: "新增整机方案", values: .base))
            let session = SessionManager(defaults: store.defaults) { _ in }
            let old = session.projectionSnapshot()
            var next = old
            next.library = loaded
            #expect(session.commitProjection(next, from: old) { _ in true })
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.legacyLibraryKey) == raw)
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
