import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum WorkspaceImages {
    static let queue = DispatchQueue(label: "MetalCast.workspace.images", qos: .userInitiated)
    private static let context = CIContext()

    static func image(_ frame: CVPixelBuffer, maxDimension: CGFloat? = nil) -> CGImage? {
        var image = CIImage(cvPixelBuffer: frame)
        if let limit = maxDimension {
            let scale = min(1, limit / max(image.extent.width, image.extent.height))
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return context.createCGImage(image, from: image.extent)
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
