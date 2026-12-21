import Foundation
import MetalKit
import MetalCastCore
import MetalCastMedia
import MetalCastDiagnostics

@main
struct MetalCastCLI {
    static func main() async {
        guard let serial = VideoDiagnostics.target(arguments: Array(CommandLine.arguments.dropFirst())) else {
            print("Usage: metalcast-cli --serial <device-serial>")
            exit(EXIT_FAILURE)
        }
        let rendererReady = await MainActor.run {
            let testView = MTKView(frame: CGRect(x: 0, y: 0, width: 720, height: 1600))
            return MetalRenderer(metalView: testView) != nil
        }
        if rendererReady {
            print("🎨 [MetalRenderer] 初始化成功！")
        } else {
            print("❌ [MetalRenderer] 初始化失败")
            exit(EXIT_FAILURE)
        }

        let server = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/scrcpy-server")
        let code = await VideoDiagnostics.run(runner: .shared, server: server, serial: serial)
        exit(code)
    }
}
