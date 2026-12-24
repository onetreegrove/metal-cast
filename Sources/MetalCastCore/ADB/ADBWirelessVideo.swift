import Foundation

extension ADBDevice {
    /// Only TCP endpoints and paired wireless debugging services. A dot in a USB
    /// serial is not sufficient, and local emulator ports keep their existing path.
    public var isRemoteVideoTransport: Bool {
        let address = serial.lowercased()
        if address.contains("._adb-tls-connect._tcp") { return true }
        guard let separator = address.lastIndex(of: ":"),
              let port = UInt16(address[address.index(after: separator)...]), port > 0 else { return false }
        let host = address[..<separator]
        return !host.isEmpty && !host.hasPrefix("127.") && host != "localhost" && host != "[::1]" && host != "::1"
    }
}

extension ADBManager {
    public func supportsWirelessVideo(_ device: ADBDevice) async throws -> Bool {
        guard device.isRemoteVideoTransport else { return false }
        let sdk = try await appCommand(device, ["shell", "getprop", "ro.build.version.sdk"], timeout: 3)
        return (Int(sdk) ?? 0) >= 29
    }
}

/// Kept in memory for a single user-enabled wireless session. An IP address
/// alone does not identify an Android device or its foreground user.
public struct WirelessIdentity: Equatable, Sendable {
    private let serial: String
    private let user: Int
    public init?(serial: String, user: Int) {
        guard serial.count >= 4, !["unknown", "null", "0123456789abcdef"].contains(serial.lowercased()),
              !serial.allSatisfy({ $0 == "0" }), !serial.contains(where: \.isWhitespace), user >= 0 else { return nil }
        self.serial = serial
        self.user = user
    }
}

extension ADBManager {
    public func wirelessIdentity(_ device: ADBDevice) async throws -> WirelessIdentity? {
        let serial = try await appCommand(device, ["shell", "getprop", "ro.serialno"], timeout: 3)
        let active = try await appCommand(device, ["shell", "am", "get-current-user"], timeout: 4)
        guard let user = Int(active) else { return nil }
        return WirelessIdentity(serial: serial, user: user)
    }

    /// Retry only an explicitly opted-in literal endpoint. Never pair, clear
    /// offline transports or disconnect an endpoint owned by another client.
    public func retryEndpoint(_ address: String) async throws {
        guard let endpoint = WirelessEndpoint(address: address),
              Self.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port) == address,
              !endpoint.ip.hasPrefix("-") else { return }
        try Task.checkCancellation()
        _ = try await runCommand(args: ["connect", address], timeout: 5, timeoutMessage: "无线重连超时")
    }
}
