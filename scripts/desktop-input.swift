// Run the existing opt-in test in a real AppKit event loop. XCTest's
// headless process may lose occlusion notifications across Space changes.
import AppKit
@testable import MetalCastAppTests

@main @MainActor
struct DesktopInputBenchmark {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await AppProjectionSmokeTests().liveDesktopClicks()
                print("[Bench] complete")
                app.terminate(nil)
            } catch {
                print("Test failed: " + String(describing: error))
                exit(1)
            }
        }
        app.run()
    }
}
