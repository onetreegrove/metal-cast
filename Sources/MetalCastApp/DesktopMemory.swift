import AppKit
import Accelerate

enum DesktopMemoryPressure {
    case normal, warning, critical

    func delay(for visibility: DesktopVisibility) -> Duration? {
        switch visibility {
        case .foreground, .background: return nil
        case .minimized: return self == .normal ? .seconds(2) : .zero
        case .occluded:
            switch self {
            case .normal: return .seconds(45)
            case .warning: return .seconds(5)
            case .critical: return .zero
            }
        }
    }

    init(_ event: DispatchSource.MemoryPressureEvent) {
        if event.contains(.critical) { self = .critical }
        else if event.contains(.warning) { self = .warning }
        else { self = .normal }
    }
}

/// One small, independent bitmap per pane. Neither the overview nor the
/// suspended window should keep an IOSurface or a full-resolution CIImage.
@MainActor
final class DesktopSnapshot: ObservableObject {
    @Published private(set) var image: CGImage?
    private var frameID: UInt64?
    private var generation: UInt64 = 0
    private var pending: Task<CGImage?, Never>?
    private static let queue = DispatchQueue(label: "MetalCast.desktop.snapshots", qos: .utility)

    func preview(of buffer: CVPixelBuffer, frame: UInt64) async -> CGImage? {
        if frameID == frame, let image { return image }
        return await generate(buffer, frame: frame).value
    }

    func generate(_ buffer: CVPixelBuffer, frame: UInt64) -> Task<CGImage?, Never> {
        if let pending { return pending }
        let ticket = generation
        let task = Task { [weak self] () -> CGImage? in
            guard !Task.isCancelled else { return nil }
            let source = SnapshotSource(buffer: buffer)
            let result: CGImage? = await withCheckedContinuation { continuation in
                Self.queue.async {
                    continuation.resume(returning: autoreleasepool { source.downsample() })
                }
            }
            guard let self, ticket == generation, !Task.isCancelled else { return nil }
            pending = nil
            if let result {
                image = result
                frameID = frame
            }
            return image
        }
        pending = task
        return task
    }

    func purge() {
        generation &+= 1
        pending?.cancel()
        pending = nil
        frameID = nil
        if image != nil { image = nil }
    }
}

/// The retained VT output is immutable. Pixel access is read-locked and confined
/// to the snapshot queue. Scale NV12 before conversion to avoid a full-size RGB
/// intermediate and use the same limited-range BT.709 matrix as the Metal shader.
private struct SnapshotSource: @unchecked Sendable {
    let buffer: CVPixelBuffer

    func downsample() -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(buffer) == 2,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        func plane(_ i: Int) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(buffer, i),
                          height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(buffer, i)),
                          width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(buffer, i)),
                          rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, i))
        }
        var luma = plane(0), chroma = plane(1)
        guard luma.data != nil, chroma.data != nil else { return nil }
        let scale = min(1, 320 / Double(max(luma.width, luma.height)))
        func even(_ value: vImagePixelCount) -> Int { max(2, Int((Double(value) * scale / 2).rounded()) * 2) }
        let width = even(luma.width), height = even(luma.height)
        guard var y = try? vImage_Buffer(width: width, height: height, bitsPerPixel: 8) else { return nil }
        defer { y.free() }
        guard var uv = try? vImage_Buffer(width: width / 2, height: height / 2, bitsPerPixel: 16) else { return nil }
        defer { uv.free() }
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240,
                                           YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        var conversion = vImage_YpCbCrToARGB()
        let flags = vImage_Flags(kvImageDoNotTile)
        guard vImageScale_Planar8(&luma, &y, nil, flags) == kvImageNoError,
              vImageScale_CbCr8(&chroma, &uv, nil, flags) == kvImageNoError,
              vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_709_2, &range, &conversion,
                                                           kvImage420Yp8_CbCr8, kvImageARGB8888, flags) == kvImageNoError
        else { return nil }
        let rowBytes = width * 4
        var pixels = Data(count: rowBytes * height)
        let status = pixels.withUnsafeMutableBytes { bytes in
            var dest = vImage_Buffer(data: bytes.baseAddress, height: y.height, width: y.width, rowBytes: rowBytes)
            return vImageConvert_420Yp8_CbCr8ToARGB8888(&y, &uv, &dest, &conversion, [1, 2, 3, 0], 255, flags)
        }
        guard status == kvImageNoError, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
