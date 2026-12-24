import Foundation
import MetalCastCore

extension ADBDevice {
    /// Never infer a port for USB serials or mDNS service names.
    var offlineEndpoint: WirelessEndpoint? {
        guard state == .offline, let endpoint = WirelessEndpoint(address: serial),
              ADBManager.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port) == serial else { return nil }
        return endpoint
    }
}

struct ConnectionCleanupResult {
    var removed = 0
    var skipped = 0
    var failed = 0
    var interruption: String?

    var message: String {
        var parts = ["已移除 \(removed) 个离线连接"]
        if skipped > 0 { parts.append("跳过 \(skipped) 个") }
        if failed > 0 { parts.append("失败 \(failed) 个") }
        if let interruption { parts.append(interruption) }
        return parts.joined(separator: "，")
    }
}

extension SessionManager {
    /// Protect both sides of known USB/Wi-Fi associations, including sibling addresses.
    func protectedSerials(_ connected: [ADBDevice], excludingOffline target: String? = nil) -> Set<String> {
        var serials = Set((devices + connected).filter { $0.serial != target || $0.state != .offline }.map(\.serial))
        serials.formUnion(sessions.values.map { $0.device.serial })
        serials.formUnion(wirelessKeepAlive.pendingSerials)
        if target == nil {
            // A disconnected window may still write its layout on close.
            serials.formUnion(workspaces.openControllers.map { $0.state.device.serial })
        }
        for (address, usb) in wirelessAliases where serials.contains(address) {
            serials.insert(usb)
        }
        for (address, usb) in wirelessAliases where serials.contains(usb) {
            serials.insert(address)
        }
        return serials
    }

    func canRemoveConnection(_ device: ADBDevice, checking fresh: [ADBDevice]? = nil) -> Bool {
        guard device.offlineEndpoint != nil else { return false }
        func matches(_ list: [ADBDevice]) -> Bool {
            let same = list.filter { $0.serial == device.serial }
            return same.count == 1 && same[0].id == device.id && same[0].state == .offline
        }
        return matches(devices) && (fresh.map(matches) ?? true)
            && !protectedSerials(fresh ?? [], excludingOffline: device.serial).contains(device.serial)
    }

    @discardableResult
    func removeOfflineConnections(_ selected: [ADBDevice], generation expected: UInt64?) async -> ConnectionCleanupResult {
        var result = ConnectionCleanupResult()
        guard canStartCleanup, generation == expected, !selected.isEmpty else {
            result.skipped = selected.count
            return result
        }
        cleanupOperation = .connections
        connectionCleanupMessage = nil
        defer {
            cleanupOperation = nil
            connectionCleanupMessage = result.message
        }

        var seen = Set<String>()
        do {
            // Each complete list verifies the previous disconnect and gates the next.
            var fresh = try await appService.getDevices(requireCompleteList: true)
            for device in selected {
                try Task.checkCancellation()
                guard generation == expected else { throw ADBError.commandFailed("设备连接已变化，请刷新后重试") }
                guard let endpoint = device.offlineEndpoint, seen.insert(device.serial).inserted,
                      canRemoveConnection(device, checking: fresh) else {
                    result.skipped += 1
                    continue
                }
                var succeeded = true
                do {
                    try await appService.disconnectWifi(ip: endpoint.ip, port: endpoint.port)
                } catch {
                    try Task.checkCancellation()
                    succeeded = false
                }
                fresh = try await appService.getDevices(requireCompleteList: true)
                guard generation == expected else { throw ADBError.commandFailed("设备连接已变化，请刷新后重试") }
                if succeeded && !fresh.contains(where: { $0.serial == device.serial }) {
                    result.removed += 1
                } else {
                    result.failed += 1
                }
            }
            try await refreshAfterTransportChange(fresh, generation: expected)
        } catch {
            result.interruption = "清理或复核中断，请刷新设备列表。\(error.localizedDescription)"
        }
        return result
    }
}
