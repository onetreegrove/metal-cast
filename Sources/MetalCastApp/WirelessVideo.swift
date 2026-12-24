import MetalCastCore

extension MirrorLaunchOptions {
    /// Upper bounds only. The wireless server probes upward from 3 Mbps / 30 fps.
    var wirelessBudget: Self {
        var value = self
        value.selectedFps = selectedFps == 0 ? 60 : min(selectedFps, 60)
        value.selectedBitrate = min(selectedBitrate, 8_000_000)
        return value
    }
}

extension ScrcpyConnection.Feedback {
    var serverResource: String {
        switch self {
        case .none: "scrcpy-server"
        case .muMu: "mumu-server.jar"
        case .wireless: "wireless-server.jar"
        }
    }
}
