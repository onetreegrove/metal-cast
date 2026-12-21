import AppKit
import CoreVideo
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Workspace performance and resource lifecycle")
struct WorkspacePerformanceTests {
    let device = ADBDevice(serial: "test", state: .device, transportId: "1")

    private func entries(count: Int) -> [ADBRemoteEntry] {
        (0..<count).map { index in
            let name = "IMG_\((index * 3727) % 5000).jpg"
            return ADBRemoteEntry(rawNameBytes: Data(name.utf8), displayName: name, isLosslessUTF8: true,
                                  kind: .regular, size: 5000, isSizeReliable: true, mtime: nil)
        }
    }

    @Test func largeDirectoryBurst() async {
        let model = FileManagerViewModel(device: device)
        let data = entries(count: 5000)
        model.rawEntries = Array(data.prefix(200))
        model.rawEntries = []
        var listing = FileManagerViewModel.ListingBuffer()
        var counts: [Int] = []
        let start = ContinuousClock.now
        for i in stride(from: 0, through: data.count, by: 200) {
            let batch = Array(data[i..<min(data.count, i + 200)])
            if let result = listing.append(batch, final: i == data.count, silent: false, now: start) {
                counts.append(result.count)
                model.rawEntries = result
            }
        }
        let submitted = ContinuousClock.now
        await model.waitForSorting()
        let end = ContinuousClock.now
        print("[DirectoryBenchmark] publications=\(counts) synchronous=\(submitted - start) total=\(end - start)")
        #expect(counts == [200, 5000])
        #expect(model.visibleEntries.count == 5000)
        #expect(model.visibleEntries.first?.displayName == "IMG_0.jpg")
        #expect(model.visibleEntries.last?.displayName == "IMG_4999.jpg")
    }

    @Test func sortChangesAndLateResults() async {
        let model = FileManagerViewModel(device: device)
        let data = entries(count: 1000)
        model.rawEntries = data
        model.sortAscending = false
        model.filterQuery = "IMG_1"
        await model.waitForSorting()
        #expect(model.visibleEntries.allSatisfy { $0.displayName.hasPrefix("IMG_1") })
        #expect(model.visibleEntries.count > 1)
        #expect(model.sortedEntries.last?.displayName == "IMG_0.jpg")
        model.filterQuery = ""
        model.rawEntries = data
        await Task.yield()
        model.rawEntries = [data[0]]
        await model.waitForSorting()
        #expect(model.visibleEntries == [data[0]])
        var buffer = FileManagerViewModel.ListingBuffer()
        #expect(buffer.append(data, final: false, silent: true) == nil)
        #expect(buffer.append([], final: true, silent: true) == data)
        #expect(buffer.append([], final: true, silent: true) == nil)
    }

    @Test func reconnectsReleaseIdlePanelsButKeepTransfers() throws {
        let panels = FilePanelCoordinator()
        for index in 1...100 {
            let d = ADBDevice(serial: "test", state: .device, transportId: String(index))
            weak var panel: FileManagerViewModel?
            panel = panels.model(for: d)
            #expect(panel != nil)
            panels.discardDisconnectedDevices([])
            #expect(panel == nil)
        }
        let session = ADBFileSessionID(endpoint: try ADBServerEndpoint(port: 1), serverGeneration: 1,
                                       transportId: "1", serial: "test")
        let active = panels.model(for: device)
        active.tasks = [ADBFileTaskSnapshot(id: UUID(), sessionId: session, kind: .upload, displayName: "file",
                                             totalBytes: 1, isSizeReliable: true, bytesTransferred: 0,
                                             bytesPerSecond: 0, state: .transferring, detail: "")]
        panels.releaseModel(for: device)
        #expect(panels.existingModel(for: device) === active)
        active.tasks = []
        #expect(panels.existingModel(for: device) == nil)
    }

    @Test func previewIsBoundedButScreenshotKeepsResolution() async throws {
        var frame: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA, nil, &frame)
        try #require(result == kCVReturnSuccess)
        let buffer = try #require(frame)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 255, CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let coordinator = DeviceWorkspaceCoordinator()
        let state = DeviceWorkspaceState(device: device, initialSnapshot: nil)
        coordinator.storePreview(buffer, for: device.serial, state: state)
        for _ in 0..<300 where state.lastFrameSnapshot == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(state.lastFrameSnapshot?.size == CGSize(width: 640, height: 360))
        let full = try #require(WorkspaceImages.image(buffer))
        let png = try #require(WorkspaceImages.png(full))
        #expect(NSBitmapImageRep(data: png)?.pixelsWide == 1920)
    }

    @Test func iconRequestsBoundConcurrencyAndRetry() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("mock-adb")
        let script = """
        #!/bin/sh
        cd "\(dir.path)" || exit 1
        echo start >> calls
        /bin/sleep 0.03
        echo end >> calls
        exit 1
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: stub.path, environmentProvider: { [:] }))
        let cache = AppIconCache(directory: dir)
        let tasks = (0..<12).map { index in
            Task { await cache.loadIfNeeded(packageName: "com.test.app\(index)", user: 0, device: device, adb: adb) }
        }
        for task in tasks { await task.value }
        let log = dir.appendingPathComponent("calls")
        var count = 0, peak = 0
        let lines = try String(contentsOf: log).split(separator: "\n")
        for line in lines {
            count += line == "start" ? 1 : -1
            peak = max(peak, count)
        }
        #expect(lines.count == 24 && count == 0)
        #expect(peak <= 3 && peak > 0)
        var timestamp = ContinuousClock.now
        let retries = AppIconCache(directory: dir, now: { timestamp })
        for _ in 0..<2 {
            await retries.loadIfNeeded(packageName: "com.test.retry", user: 0, device: device, adb: adb)
        }
        #expect(try String(contentsOf: log).split(separator: "\n").count == 26)
        timestamp += .seconds(31)
        await retries.loadIfNeeded(packageName: "com.test.retry", user: 0, device: device, adb: adb)
        #expect(try String(contentsOf: log).split(separator: "\n").count == 28)
    }
}

extension WorkspacePerformanceTests {
    @Test func cancelledIconRequestsDoNotStartQueuedCommands() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("mock-adb")
        let log = dir.appendingPathComponent("calls")
        let script = """
        #!/bin/sh
        echo start >> "\(log.path)"
        exec /bin/sleep 8
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let adb = ADBManager(runner: ADBProcessRunner(customAdbPath: stub.path, environmentProvider: { [:] }))
        let cache = AppIconCache(directory: dir)
        func count() -> Int { (try? String(contentsOf: log).split(separator: "\n").count) ?? 0 }
        let workers = (0..<9).map { index in
            Task { await cache.loadIfNeeded(packageName: "com.test.cancel\(index)", user: 0, device: device, adb: adb) }
        }
        for _ in 0..<200 where count() < 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(count() == 3)
        let start = ContinuousClock.now
        for worker in workers { worker.cancel() }
        for worker in workers { await worker.value }
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(count() == 3)
    }
}
