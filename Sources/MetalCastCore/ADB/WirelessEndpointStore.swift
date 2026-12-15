import Foundation

/// Persisted snapshot of the last used wireless connection and pairing endpoints.
public struct WirelessEndpointSnapshot: Equatable, Sendable {
    public static let defaultConnectPort = "5555"

    public var connectIP: String
    public var connectPort: String
    public var pairIP: String
    public var pairPort: String

    public init(
        connectIP: String = "",
        connectPort: String = Self.defaultConnectPort,
        pairIP: String = "",
        pairPort: String = ""
    ) {
        self.connectIP = connectIP
        self.connectPort = connectPort
        self.pairIP = pairIP
        self.pairPort = pairPort
    }

    public var initialConnectIP: String {
        connectIP.isEmpty ? pairIP : connectIP
    }

    public var initialConnectPort: String {
        connectPort.isEmpty ? Self.defaultConnectPort : connectPort
    }

    public var initialPairIP: String {
        pairIP.isEmpty ? connectIP : pairIP
    }

    public var initialPairPort: String {
        pairPort
    }
}

/// Persists and validates the last used wireless ADB connect and pair endpoints in `UserDefaults`.
public final class WirelessEndpointStore {
    public enum Key {
        public static let connectIP = "MetalCast.Pref.lastWirelessConnectIP"
        public static let connectPort = "MetalCast.Pref.lastWirelessConnectPort"
        public static let pairIP = "MetalCast.Pref.lastWirelessPairIP"
        public static let pairPort = "MetalCast.Pref.lastWirelessPairPort"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func normalizedHost(_ raw: String) -> String? {
        WirelessEndpoint.normalizedHost(raw)
    }

    public static func normalizedPort(_ raw: String) -> Int? {
        WirelessEndpoint.normalizedPort(raw)
    }

    public func load() -> WirelessEndpointSnapshot {
        let connectIP = defaults.string(forKey: Key.connectIP)
            .flatMap(Self.normalizedHost) ?? ""
        let connectPort = defaults.string(forKey: Key.connectPort)
            .flatMap(Self.normalizedPort)
            .map(String.init) ?? WirelessEndpointSnapshot.defaultConnectPort
        let pairIP = defaults.string(forKey: Key.pairIP)
            .flatMap(Self.normalizedHost) ?? ""
        let pairPort = defaults.string(forKey: Key.pairPort)
            .flatMap(Self.normalizedPort)
            .map(String.init) ?? ""

        return WirelessEndpointSnapshot(
            connectIP: connectIP,
            connectPort: connectPort,
            pairIP: pairIP,
            pairPort: pairPort
        )
    }

    @discardableResult
    public func saveConnectEndpoint(ip: String, port: Int) -> WirelessEndpointSnapshot? {
        saveEndpoint(ip: ip, port: port, ipKey: Key.connectIP, portKey: Key.connectPort)
    }

    @discardableResult
    public func savePairEndpoint(ip: String, port: Int) -> WirelessEndpointSnapshot? {
        saveEndpoint(ip: ip, port: port, ipKey: Key.pairIP, portKey: Key.pairPort)
    }

    private func saveEndpoint(
        ip: String,
        port: Int,
        ipKey: String,
        portKey: String
    ) -> WirelessEndpointSnapshot? {
        guard let endpoint = WirelessEndpoint(ip: ip, port: port) else { return nil }
        defaults.set(endpoint.ip, forKey: ipKey)
        defaults.set(String(endpoint.port), forKey: portKey)
        return load()
    }
}
