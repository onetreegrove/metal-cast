import AppKit
import ImageIO
import MetalCastCore

/// One shared job per device/package. SwiftUI's task lifetime supplies the
/// subscribers, so scrolling one duplicate row away does not cancel the other.
@MainActor
final class AppIconCache: ObservableObject {
    static let shared = AppIconCache()

    private struct Job {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: Set<UUID>
    }

    @Published private(set) var icons: [String: NSImage] = [:]
    private var jobs: [String: Job] = [:]
    private var retryAfter: [String: ContinuousClock.Instant] = [:]
    private let cacheDir: URL
    private let now: () -> ContinuousClock.Instant
    private let limiter = IconLoadLimiter()

    init(directory: URL? = nil, now: @escaping () -> ContinuousClock.Instant = { .now }) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDir = directory ?? base.appendingPathComponent("MetalCast/Icons", isDirectory: true)
        self.now = now
    }

    func icon(for packageName: String, versionCode: String? = nil) -> NSImage? {
        icons[cacheKey(package: packageName, versionCode: versionCode)]
    }

    func loadIfNeeded(packageName: String, versionCode: String? = nil, user: Int,
                      device: ADBDevice, adb: ADBManager) async {
        let key = cacheKey(package: packageName, versionCode: versionCode)
        let request = "\(device.id)/\(user)/\(key)"
        guard !Task.isCancelled, icons[key] == nil else { return }
        if let deadline = retryAfter[request], deadline > now() { return }
        let subscriber = UUID()
        let job: Job
        if var existing = jobs[request] {
            existing.subscribers.insert(subscriber)
            job = existing
        } else {
            let id = UUID()
            let url = cacheDir.appendingPathComponent("\(key).png")
            let task = Task { [weak self, limiter] in
                let image = await limiter.run(on: device.id) {
                    await Self.readIcon(url: url, package: packageName, user: user, device: device, adb: adb)
                }
                guard let self, self.jobs[request]?.id == id else { return }
                self.jobs[request] = nil
                guard !Task.isCancelled else { return }
                if let image {
                    self.retryAfter[request] = nil
                    self.icons[key] = NSImage(cgImage: image, size: NSSize(width: 64, height: 64))
                } else {
                    let timestamp = self.now()
                    if self.retryAfter.count > 256 { self.retryAfter = self.retryAfter.filter { $0.value > timestamp } }
                    self.retryAfter[request] = timestamp + .seconds(30)
                }
            }
            job = Job(id: id, task: task, subscribers: [subscriber])
        }
        jobs[request] = job
        await withTaskCancellationHandler {
            await job.task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.jobs[request]?.id == job.id else { return }
                self.jobs[request]?.subscribers.remove(subscriber)
                if self.jobs[request]?.subscribers.isEmpty == true {
                    self.jobs.removeValue(forKey: request)?.task.cancel()
                }
            }
        }
    }

    private nonisolated static func readIcon(url: URL, package: String, user: Int,
                                              device: ADBDevice, adb: ADBManager) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let data = try? Data(contentsOf: url), let image = thumbnail(data) { return image }
        guard !Task.isCancelled,
              let raw = await adb.extractAppIconData(package: package, user: user, on: device),
              !Task.isCancelled, let image = thumbnail(raw) else { return nil }
        if let png = WorkspaceImages.png(image) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: url, options: .atomic)
        }
        return image
    }

    private nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 64
        ] as CFDictionary)
    }

    private func cacheKey(package: String, versionCode: String?) -> String {
        let safePkg = package.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_", options: .regularExpression)
        if let versionCode, !versionCode.isEmpty {
            let safeVer = versionCode.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
            return "\(safePkg)_\(safeVer)"
        }
        return safePkg
    }
}

/// Admission is per transport. A cancelled waiter hands its slot to the next
/// request without starting an ADB subprocess.
actor IconLoadLimiter {
    private var active: [ADBDevice.ID: Int] = [:]
    private var waiting: [ADBDevice.ID: [CheckedContinuation<Void, Never>]] = [:]
    private let limit = 3

    func run<T: Sendable>(on device: ADBDevice.ID, work: @Sendable () async -> T?) async -> T? {
        if active[device, default: 0] >= limit {
            await withCheckedContinuation { waiting[device, default: []].append($0) }
        } else {
            active[device, default: 0] += 1
        }
        defer {
            if waiting[device]?.isEmpty == false {
                waiting[device]?.removeFirst().resume()
                if waiting[device]?.isEmpty == true { waiting[device] = nil }
            } else {
                active[device, default: 1] -= 1
                if active[device] == 0 { active[device] = nil }
            }
        }
        guard !Task.isCancelled else { return nil }
        return await work()
    }
}
