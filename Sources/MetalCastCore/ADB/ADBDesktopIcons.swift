import Foundation

extension ADBManager {
    /// One short-lived helper per batch, addressed only to the selected transport and personal user.
    public func desktopIcons(_ apps: [AndroidApp], on device: ADBDevice, helper: String) async throws -> [String: Data] {
        guard (1...32).contains(apps.count), let user = apps.first?.space.user,
              apps.allSatisfy({ $0.space == .personal(user) && $0.canLaunch }) else { return [:] }
        try await verifyAppUser(device, expected: user)
        let id = UUID()
        let path = Self.mirrorServerPath(id: id)
        let output: String
        do {
            try await pushServer(serial: device.serial, transportId: device.transportId, localPath: helper,
                                 remotePath: path, timeout: 8)
            try Task.checkCancellation()
            output = try await appCommand(device, ["shell", "CLASSPATH=\(path)", "app_process", "/",
                "com.justonetree.metalcast.DesktopIcons", String(user)] + apps.map(\.packageName), timeout: 12)
        } catch {
            await Task.detached { try? await self.removeMirrorServer(from: device, id: id) }.value
            throw error
        }
        await Task.detached { try? await self.removeMirrorServer(from: device, id: id) }.value
        try await verifyAppUser(device, expected: user)
        let allowed = Set(apps.map(\.packageName))
        var images = [String: Data]()
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, allowed.contains(String(parts[0])), parts[1].utf8.count <= 65536,
                  let png = Data(base64Encoded: String(parts[1])), png.count > 24,
                  png.starts(with: [137,80,78,71,13,10,26,10]),
                  png[16..<24].elementsEqual([0,0,0,96,0,0,0,96]) else { continue }
            images[String(parts[0])] = png
        }
        return images
    }
}
