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
