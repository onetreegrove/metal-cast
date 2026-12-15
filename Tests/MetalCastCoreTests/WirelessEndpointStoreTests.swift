import Foundation
import Testing
@testable import MetalCastCore

@Suite("WirelessEndpointStore")
struct WirelessEndpointStoreTests {
    private func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.metalcast.tests.wireless-endpoint.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (suiteName, defaults)
    }

    @Test("Default load returns empty hosts, 5555 connect port, and empty pair port")
    func defaultLoadValues() {
        let (suiteName, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WirelessEndpointStore(defaults: defaults)
        let snapshot = store.load()

        #expect(snapshot.connectIP == "")
        #expect(snapshot.connectPort == "5555")
        #expect(snapshot.pairIP == "")
        #expect(snapshot.pairPort == "")
        #expect(snapshot.initialConnectIP == "")
        #expect(snapshot.initialConnectPort == "5555")
        #expect(snapshot.initialPairIP == "")
        #expect(snapshot.initialPairPort == "")
    }

    @Test("Saving connect endpoint trims whitespace, unbrackets IPv6, and provides pair IP fallback")
    func saveConnectEndpointAndFallback() {
        let (suiteName, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WirelessEndpointStore(defaults: defaults)
        let saved = store.saveConnectEndpoint(ip: " 192.168.1.50 ", port: 41235)
        #expect(saved?.connectIP == "192.168.1.50")
        #expect(saved?.connectPort == "41235")

        let reloaded = WirelessEndpointStore(defaults: defaults).load()
        #expect(reloaded.connectIP == "192.168.1.50")
        #expect(reloaded.connectPort == "41235")
        #expect(reloaded.pairIP == "")
        #expect(reloaded.pairPort == "")
        #expect(reloaded.initialConnectIP == "192.168.1.50")
        #expect(reloaded.initialConnectPort == "41235")
        #expect(reloaded.initialPairIP == "192.168.1.50")
        #expect(reloaded.initialPairPort == "")

        let ipv6Saved = store.saveConnectEndpoint(ip: " [fe80::1] ", port: 5555)
        #expect(ipv6Saved?.connectIP == "fe80::1")
        #expect(ipv6Saved?.connectPort == "5555")
    }

    @Test("Saving pair endpoint is independent and falls back connect IP while keeping 5555 port")
    func savePairEndpointAndFallback() {
        let (suiteName, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WirelessEndpointStore(defaults: defaults)
        let pairSaved = store.savePairEndpoint(ip: "10.0.0.12", port: 37123)
        #expect(pairSaved?.pairIP == "10.0.0.12")
        #expect(pairSaved?.pairPort == "37123")

        let pairOnlySnapshot = WirelessEndpointStore(defaults: defaults).load()
        #expect(pairOnlySnapshot.connectIP == "")
        #expect(pairOnlySnapshot.connectPort == "5555")
        #expect(pairOnlySnapshot.pairIP == "10.0.0.12")
        #expect(pairOnlySnapshot.pairPort == "37123")
        #expect(pairOnlySnapshot.initialConnectIP == "10.0.0.12")
        #expect(pairOnlySnapshot.initialConnectPort == "5555")
        #expect(pairOnlySnapshot.initialPairIP == "10.0.0.12")
        #expect(pairOnlySnapshot.initialPairPort == "37123")

        store.saveConnectEndpoint(ip: "10.0.0.25", port: 44556)
        let bothSaved = WirelessEndpointStore(defaults: defaults).load()
        #expect(bothSaved.connectIP == "10.0.0.25")
        #expect(bothSaved.connectPort == "44556")
        #expect(bothSaved.pairIP == "10.0.0.12")
        #expect(bothSaved.pairPort == "37123")
        #expect(bothSaved.initialConnectIP == "10.0.0.25")
        #expect(bothSaved.initialConnectPort == "44556")
        #expect(bothSaved.initialPairIP == "10.0.0.12")
        #expect(bothSaved.initialPairPort == "37123")
    }

    @Test("Invalid inputs return nil and preserve previously saved endpoints")
    func invalidInputsDoNotOverwrite() {
        let (suiteName, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WirelessEndpointStore(defaults: defaults)
        #expect(store.saveConnectEndpoint(ip: "192.168.1.88", port: 5555) != nil)
        #expect(store.savePairEndpoint(ip: "192.168.1.89", port: 39999) != nil)

        #expect(store.saveConnectEndpoint(ip: "", port: 5555) == nil)
        #expect(store.saveConnectEndpoint(ip: "   ", port: 5555) == nil)
        #expect(store.saveConnectEndpoint(ip: "192.168.", port: 5555) == nil)
        #expect(store.saveConnectEndpoint(ip: "192.168.1.90", port: 0) == nil)
        #expect(store.saveConnectEndpoint(ip: "192.168.1.90", port: -1) == nil)
        #expect(store.saveConnectEndpoint(ip: "192.168.1.90", port: 65536) == nil)

        #expect(store.savePairEndpoint(ip: "", port: 37123) == nil)
        #expect(store.savePairEndpoint(ip: "192.168.", port: 37123) == nil)
        #expect(store.savePairEndpoint(ip: "192.168.1.91", port: 0) == nil)
        #expect(store.savePairEndpoint(ip: "192.168.1.91", port: -1) == nil)
        #expect(store.savePairEndpoint(ip: "192.168.1.91", port: 65536) == nil)

        let snapshot = store.load()
        #expect(snapshot.connectIP == "192.168.1.88")
        #expect(snapshot.connectPort == "5555")
        #expect(snapshot.pairIP == "192.168.1.89")
        #expect(snapshot.pairPort == "39999")
    }

    @Test("Corrupted UserDefaults values fall back safely on load")
    func corruptedValuesFallbackSafely() {
        let (suiteName, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("192.168.", forKey: WirelessEndpointStore.Key.connectIP)
        defaults.set("abc", forKey: WirelessEndpointStore.Key.connectPort)
        defaults.set("   ", forKey: WirelessEndpointStore.Key.pairIP)
        defaults.set("99999", forKey: WirelessEndpointStore.Key.pairPort)

        let snapshot = WirelessEndpointStore(defaults: defaults).load()
        #expect(snapshot.connectIP == "")
        #expect(snapshot.connectPort == "5555")
        #expect(snapshot.pairIP == "")
        #expect(snapshot.pairPort == "")
    }

    @Test("Replacing a longer or equally long host updates the visible port and honors subsequent edits")
    func editingPastedEndpoint() throws {
        let pasted = "10.0.0.2:43210"
        for oldHost in ["2001:db8:1234:5678::1234", String(repeating: "a", count: pasted.count)] {
            var input = WirelessEndpointInput(host: oldHost, port: "5555")
            input.host = pasted
            #expect(input.port == "43210")
            #expect(input.endpoint?.port == 43210)
            input.port = "49000" // The edit can arrive before the host field's focus change.
            input.finishEditingHost()
            let submitted = try #require(input.endpoint)
            #expect(input.host == "10.0.0.2")
            #expect(input.port == "49000")
            #expect(ADBManager.formatEndpointTarget(ip: submitted.ip, port: submitted.port) == "10.0.0.2:49000")
        }

        var typed = WirelessEndpointInput(host: "", port: "5555")
        for c in "[fe80::1%en0]:42345" { typed.host.append(c) }
        typed.finishEditingHost()
        #expect(typed.host == "fe80::1%en0")
        #expect(typed.port == "42345")
        #expect(typed.endpoint?.ip == "fe80::1%en0")
    }

    @Test("Malformed explicit ports never fall back to the separate port or overwrite history")
    func malformedEmbeddedPort() throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WirelessEndpointStore(defaults: defaults)
        store.saveConnectEndpoint(ip: "192.168.1.10", port: 42111)
        store.savePairEndpoint(ip: "[fe80::1]", port: 32111)
        let original = store.load()
        for invalid in ["10.0.0.8:99999", "device.local:", "device.local:abc", "[fe80::1]:0",
                        "[fe80::1]bad:42", "[fe80::1", "[fe80::1]:12:34", "999.1.2.3"] {
            var input = WirelessEndpointInput(host: invalid, port: "5555")
            input.finishEditingHost()
            #expect(input.endpoint == nil)
            #expect(input.host == invalid)
            #expect(store.saveConnectEndpoint(ip: invalid, port: 5555) == nil)
            #expect(store.savePairEndpoint(ip: invalid, port: 5555) == nil)
        }
        #expect(store.load() == original)
        let valid = try #require(WirelessEndpointInput(host: "phone.local:65535", port: "").endpoint)
        let saved = try #require(store.saveConnectEndpoint(ip: valid.ip, port: valid.port))
        #expect(saved.connectIP == valid.ip)
        #expect(saved.connectPort == String(valid.port))
    }

    @Test("An online mDNS serial resolves to the matching advertised TLS connect endpoint")
    func onlineServiceHistory() {
        let guid = "adb-1234"
        let serial = "\(guid)._adb-tls-connect._tcp"
        let services = [
            DiscoveredWirelessDevice(id: "pair", name: guid, serviceType: "_adb-tls-pairing._tcp", address: "10.0.0.2:22222"),
            DiscoveredWirelessDevice(id: "other", name: guid + "5", serviceType: "_adb-tls-connect._tcp", address: "10.0.0.2:33333"),
            DiscoveredWirelessDevice(id: "no-port", name: guid, serviceType: "_adb-tls-connect._tcp", address: "10.0.0.2"),
            DiscoveredWirelessDevice(id: "correct", name: guid, serviceType: "_adb-tls-connect._tcp.", address: "[fe80::2%en0]:42345")
        ]
        let expected = WirelessEndpoint(ip: "fe80::2%en0", port: 42345)
        #expect(DiscoveredWirelessDevice.endpointForOnlineDevice(serial: serial + ".local.", pairedGuid: nil, services: services) == expected)
        #expect(DiscoveredWirelessDevice.endpointForOnlineDevice(serial: "transport-alias", pairedGuid: guid, services: services) == expected)
        #expect(DiscoveredWirelessDevice.endpointForOnlineDevice(serial: serial, pairedGuid: guid, services: Array(services.dropLast())) == nil)
        #expect(DiscoveredWirelessDevice.endpointForOnlineDevice(serial: "10.0.0.2:40000", pairedGuid: guid, services: services) == WirelessEndpoint(ip: "10.0.0.2", port: 40000))
    }
}
