import MetalCastCore
import SwiftUI

@MainActor
final class DesktopIcons: ObservableObject {
    private struct Key: Hashable {
        let device: ADBDevice.ID
        let user: Int
        let package: String
        let version: String?
        init(_ device: ADBDevice, _ app: AndroidApp) {
            self.device = device.id
            user = app.space.user
            package = app.packageName
            version = app.versionCode
        }
    }
    private var images: [Key: NSImage] = [:]
    private var pending: [Key: (ADBDevice, AndroidApp)] = [:]
    private var loading = Set<Key>()
    private var worker: Task<Void, Never>?

    func image(_ app: AndroidApp, on device: ADBDevice) -> NSImage? {
        images[Key(device, app)]
    }

    func request(_ app: AndroidApp, on device: ADBDevice, adb: ADBManager) {
        let key = Key(device, app)
        guard images[key] == nil, !loading.contains(key), app.space == .personal(key.user),
              let server = MirrorSession.resolveServerPath() else { return }
        let path = URL(fileURLWithPath: server).deletingLastPathComponent().appendingPathComponent("desktop-icons.jar").path
        pending[key] = (device, app)
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            try? await Task.sleep(for: .milliseconds(75))
            while let (first, entry) = pending.first {
                let batch = pending.keys.filter { $0.device == first.device && $0.user == first.user }.prefix(32)
                let apps = batch.compactMap { pending.removeValue(forKey: $0)?.1 }
                loading.formUnion(batch)
                let data = try? await adb.desktopIcons(apps, on: entry.0, helper: path)
                loading.subtract(batch)
                guard let data, !data.isEmpty else { continue }
                if images.count >= 512 { images.removeAll(keepingCapacity: true) }
                objectWillChange.send()
                for item in batch {
                    if let png = data[item.package] { images[item] = NSImage(data: png) }
                }
            }
        }
    }
}

struct DesktopIcon: View {
    let app: AndroidApp
    let device: ADBDevice
    let adb: ADBManager
    @ObservedObject var cache: DesktopIcons
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let image = cache.image(app, on: device) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: size * 0.26)
                    .fill(Color.accentColor.gradient)
                    .overlay(Text(String(app.name.prefix(1))).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: app.id) { cache.request(app, on: device, adb: adb) }
    }
}
