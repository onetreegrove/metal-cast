import Foundation
import Metal
import MetalKit
import CoreVideo

/// One outstanding invalidation per view, even when a background frame is
/// delayed. A final, isolated frame must still be drawn after the delay.
struct MetalFramePacer {
    var mode: MetalRenderer.FrameRate = .unlimited {
        didSet {
            pending = nil
            interactive = nil
            lastArrival = nil
            fastIntervals = 0
        }
    }
    private(set) var pending: UInt64?
    private var sequence: UInt64 = 0
    private var lastDraw: UInt64?
    private var lastArrival: UInt64?
    private var fastIntervals = 0
    private var interactive: (after: UInt64, until: UInt64, interval: UInt64, next: UInt64?)?

    mutating func expectResponse(after frame: UInt64, now: UInt64, fps: Int = 60) {
        guard mode == .desktop else { return }
        // More pointer events must not push the first eligible frame forward.
        let interval = 1_000_000_000 / UInt64(max(1, fps))
        if let current = interactive, now < current.until {
            interactive = (current.after, now + 650_000_000, interval, current.next)
        } else {
            interactive = (frame, now + 650_000_000, interval, nil)
        }
    }

    mutating func takeImmediateDraw(frame: UInt64, now: UInt64) -> Bool {
        guard let request = interactive, now < request.until, request.after != frame else { return false }
        interactive?.after = frame
        return true
    }

    mutating func request(now: UInt64) -> (ticket: UInt64, deadline: UInt64)? {
        var deadline = now
        if mode == .desktop {
            // Coalesce idle UI updates at 30 Hz. A sustained animation or
            // video keeps the normal AppKit cadence even without user input.
            fastIntervals = lastArrival.map { now - $0 < 32_000_000 } == true ? min(3, fastIntervals + 1) : 0
            lastArrival = now
            if let burst = interactive, now < burst.until {
                if let next = burst.next {
                    deadline = max(now, next)
                } else {
                    pending = nil // supersede a queued idle redraw only on new video
                }
                // Pace against the requested deadline. Adding the interval to
                // actual draw time accumulates main-queue jitter on every frame.
                if pending == nil { interactive?.next = deadline + burst.interval }
            } else if fastIntervals < 3 {
                if let lastDraw { deadline = max(now, lastDraw + 1_000_000_000 / 30) }
            }
        } else if mode == .background, let lastDraw {
            deadline = max(now, lastDraw + 1_000_000_000 / 24)
        }
        guard mode != .suspended, pending == nil else { return nil }
        sequence &+= 1
        pending = sequence
        return (sequence, deadline)
    }

    mutating func beginDraw(now: UInt64) -> Bool {
        pending = nil
        guard mode != .suspended else { return false }
        lastDraw = now
        return true
    }
}

// Some external displays stall with a two-drawable queue. Use measured
// submit-to-present time only; network jitter must not disable this path.
struct MetalPresentationPolicy {
    private var late = 0
    private var retryAfter: Double = 0

    func eligible(_ now: Double) -> Bool { now >= retryAfter }

    mutating func record(submitted: Double, presented: Double) {
        guard presented >= submitted, eligible(submitted) else { return }
        late = presented - submitted >= 0.040 ? late + 1 : 0
        if late >= 3 {
            retryAfter = presented + 15
            late = 0
        }
    }
}

public final class MetalRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let cacheLock = NSLock()
    private var textureCache: CVMetalTextureCache?
    private weak var metalView: MTKView?
    private var policy = MetalPresentationPolicy()
    private var fastLayer = false
    @MainActor private var syncRestore: Task<Void, Never>?
    @MainActor private var restoreAfter = ContinuousClock.now
    #if DEBUG
    private let useLowLatencyLayer = ProcessInfo.processInfo.environment["METALCAST_SYNC_LAYER"] != "1"
    #endif

    // Change the drawable queue only on the main thread, outside draw(in:).
    // Keep the normal compositor policy for background and idle animation.
    @MainActor private func interactivePresent(_ view: MTKView) {
        #if DEBUG
        guard useLowLatencyLayer else { return }
        #endif
        guard let layer = view.layer as? CAMetalLayer, !layer.presentsWithTransaction else { return }
        guard lock.withLock({ policy.eligible(CACurrentMediaTime()) }) else {
            restoreAfter = .now
            return
        }
        restoreAfter = .now + .milliseconds(650)
        guard syncRestore == nil, layer.displaySyncEnabled else { return }
        let original = layer.maximumDrawableCount
        layer.maximumDrawableCount = 2
        layer.displaySyncEnabled = false
        lock.withLock { fastLayer = true }
        syncRestore = Task { @MainActor [weak self, weak layer] in
            while let deadline = self?.restoreAfter, deadline > .now {
                try? await Task.sleep(until: deadline, clock: .continuous)
            }
            layer?.maximumDrawableCount = original
            layer?.displaySyncEnabled = true
            self?.finishInteractivePresent()
        }
    }

    @MainActor private func finishInteractivePresent() {
        lock.withLock { fastLayer = false }
        syncRestore = nil
    }

    // Atomic latest frame slot for zero-latency drop-frame rendering
    private let lock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var latestPresentationCallback: (@Sendable (Int64) -> Void)?
    private var frameID: UInt64 = 0
    public enum FrameRate: Sendable { case unlimited, desktop, background, suspended }
    private var pacer = MetalFramePacer()
    private var drawFrameCount = 0
    private var lastPresented: ContinuousClock.Instant?
    #if DEBUG
    private var presentedSample: (id: UInt64, time: Double)?
    var lastTestPresentation: (id: UInt64, time: Double)? { lock.withLock { presentedSample } }
    #endif

    public var lastPresentation: ContinuousClock.Instant? {
        lock.lock()
        defer { lock.unlock() }
        return lastPresented
    }

    private static let embeddedShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct RasterizerData {
        float4 position [[position]];
        float2 texCoords;
    };

    vertex RasterizerData vertexShader(uint vertexID [[vertex_id]]) {
        float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };

        float2 texCoords[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };

        RasterizerData out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.texCoords = texCoords[vertexID];
        return out;
    }

    fragment float4 fragmentShader(
        RasterizerData in [[stage_in]],
        texture2d<float, access::sample> yTexture [[texture(0)]],
        texture2d<float, access::sample> uvTexture [[texture(1)]]
    ) {
        constexpr sampler textureSampler (mag_filter::linear, min_filter::linear);
        float y = (yTexture.sample(textureSampler, in.texCoords).r - (16.0 / 255.0)) * (255.0 / 219.0);
        float2 uv = (uvTexture.sample(textureSampler, in.texCoords).rg - float2(0.5, 0.5)) * (255.0 / 224.0);

        float3 rgb;
        rgb.r = y + 1.5748 * uv.y;
        rgb.g = y - 0.1873 * uv.x - 0.4681 * uv.y;
        rgb.b = y + 1.8556 * uv.x;
        return float4(saturate(rgb), 1.0);
    }
    """

    // All default views use the same immutable pipeline. Frame buffers, queues
    // and texture caches still belong to the individual stream.
    private static let standardPipeline = makePipeline(format: .bgra8Unorm)
    private static let warmup = Task.detached(priority: .userInitiated) {
        _ = standardPipeline
    }

    @discardableResult
    public static func prewarm() -> Task<Void, Never> { warmup }

    private static func makePipeline(format: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard let defaultDevice = MTLCreateSystemDefaultDevice() else { return nil }

        // SwiftPM's generated Bundle.module traps if its build tree is absent.
        // A distributed .app instead installs the bundle under Contents/Resources.
        var loadedLib = defaultDevice.makeDefaultLibrary()
        if loadedLib == nil,
           let url = Bundle.main.url(forResource: "MetalCast_MetalCastMedia", withExtension: "bundle"),
           let resources = Bundle(url: url) {
            loadedLib = try? defaultDevice.makeDefaultLibrary(bundle: resources)
            if loadedLib == nil, let shader = resources.url(forResource: "Shaders", withExtension: "metal"),
               let source = try? String(contentsOf: shader, encoding: .utf8) {
                loadedLib = try? defaultDevice.makeLibrary(source: source, options: nil)
            }
        }
        if loadedLib?.makeFunction(name: "vertexShader") == nil || loadedLib?.makeFunction(name: "fragmentShader") == nil {
            loadedLib = try? defaultDevice.makeLibrary(source: MetalRenderer.embeddedShaderSource, options: nil)
        }

        guard let library = loadedLib,
              let vertexFunction = library.makeFunction(name: "vertexShader"),
              let fragmentFunction = library.makeFunction(name: "fragmentShader") else {
            print("❌ [MetalRenderer] 无法加载或编译 Metal 着色器")
            return nil
        }

        do {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = format

            return try defaultDevice.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("[MetalRenderer] Pipeline creation failed: \(error)")
            return nil
        }
    }

    public init?(metalView: MTKView) {
        let format = metalView.colorPixelFormat
        let shared = format == .bgra8Unorm ? Self.standardPipeline : nil
        guard let pipeline = shared ?? Self.makePipeline(format: format),
              let queue = pipeline.device.makeCommandQueue() else { return nil }
        device = pipeline.device
        commandQueue = queue
        pipelineState = pipeline
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        textureCache = cache

        super.init()
        self.metalView = metalView
        metalView.device = device
        metalView.delegate = self
        metalView.isPaused = true
        metalView.enableSetNeedsDisplay = true
        metalView.framebufferOnly = true
    }

    /// Enqueues the latest decoded frame; overwrites older unrendered frames instantly
    public func enqueueFrame(_ pixelBuffer: CVPixelBuffer) {
        enqueueFrame(pixelBuffer, onPresented: nil)
    }

    public func enqueueFrame(_ pixelBuffer: CVPixelBuffer, onPresented: (@Sendable (Int64) -> Void)?) {
        lock.lock()
        latestPixelBuffer = pixelBuffer
        latestPresentationCallback = onPresented
        frameID &+= 1
        scheduleDrawLocked()
        lock.unlock()
    }

    public func setFrameRate(_ rate: FrameRate) {
        lock.withLock {
            guard pacer.mode != rate else { return }
            pacer.mode = rate
            if latestPixelBuffer != nil { scheduleDrawLocked() }
        }
    }

    /// Extend a burst on fresh video only. No timer or synchronous drawing on input.
    public func expectInputResponse(fps: Int = 60) {
        lock.withLock { pacer.expectResponse(after: frameID, now: DispatchTime.now().uptimeNanoseconds, fps: fps) }
    }

    private func scheduleDrawLocked() {
        let now = DispatchTime.now().uptimeNanoseconds
        guard let request = pacer.request(now: now) else { return }
        let draw: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, let view = self.metalView else { return }
            let immediate = self.lock.withLock { () -> Bool? in
                guard self.pacer.pending == request.ticket else { return nil }
                return self.pacer.takeImmediateDraw(frame: self.frameID, now: DispatchTime.now().uptimeNanoseconds)
            }
            guard let immediate else { return }
            if immediate, !view.inLiveResize, view.window?.occlusionState.contains(.visible) == true,
               !view.isHiddenOrHasHiddenAncestor {
                self.interactivePresent(view)
                view.draw()
            } else {
                view.needsDisplay = true
            }
        }
        if request.deadline > now {
            DispatchQueue.main.asyncAfter(deadline: .init(uptimeNanoseconds: request.deadline), execute: draw)
        } else {
            DispatchQueue.main.async(execute: draw)
        }
    }

    /// Access the latest uncompressed raw frame for lossless high-resolution screenshot
    public func latestFrame() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return latestPixelBuffer
    }

    public func previewSource() -> (buffer: CVPixelBuffer, id: UInt64)? {
        lock.withLock { latestPixelBuffer.map { ($0, frameID) } }
    }

    /// Releases the frame and flushes textures during suspension or teardown.
    public func clear() {
        lock.lock()
        latestPixelBuffer = nil
        latestPresentationCallback = nil
        pacer.mode = .suspended
        lock.unlock()

        cacheLock.lock()
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        cacheLock.unlock()
    }

    public func draw(in view: MTKView) {
        lock.lock()
        let pixelBuffer = pacer.beginDraw(now: DispatchTime.now().uptimeNanoseconds) ? latestPixelBuffer : nil
        let onPresented = latestPresentationCallback
        let started = fastLayer ? CACurrentMediaTime() : nil
        #if DEBUG
        let id = frameID
        #endif
        lock.unlock()

        guard let pixelBuffer,
              let drawable = view.currentDrawable,
              let renderPassDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let uvWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        var yTextureRef: CVMetalTexture?
        var uvTextureRef: CVMetalTexture?

        cacheLock.lock()
        if let textureCache = textureCache {
            // Map Plane 0 (Y)
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                textureCache,
                pixelBuffer,
                nil,
                .r8Unorm,
                width,
                height,
                0,
                &yTextureRef
            )

            // Map Plane 1 (UV)
            if uvWidth > 0 && uvHeight > 0 {
                CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    textureCache,
                    pixelBuffer,
                    nil,
                    .rg8Unorm,
                    uvWidth,
                    uvHeight,
                    1,
                    &uvTextureRef
                )
            }

            drawFrameCount += 1
            if drawFrameCount % 120 == 0 {
                CVMetalTextureCacheFlush(textureCache, 0)
            }
        }
        cacheLock.unlock()

        guard let yTex = yTextureRef.flatMap(CVMetalTextureGetTexture),
              let uvTex = uvTextureRef.flatMap(CVMetalTextureGetTexture) else {
            encoder.endEncoding()
            return
        }

        let drawableSize = view.drawableSize
        if width > 0 && height > 0 && drawableSize.width > 0 && drawableSize.height > 0 {
            let deviceRatio = Double(width) / Double(height)
            let viewRatio = Double(drawableSize.width) / Double(drawableSize.height)
            var vpWidth = Double(drawableSize.width)
            var vpHeight = Double(drawableSize.height)
            var originX = 0.0
            var originY = 0.0

            if viewRatio > deviceRatio {
                vpWidth = Double(drawableSize.height) * deviceRatio
                originX = (Double(drawableSize.width) - vpWidth) / 2.0
            } else {
                vpHeight = Double(drawableSize.width) / deviceRatio
                originY = (Double(drawableSize.height) - vpHeight) / 2.0
            }

            encoder.setViewport(MTLViewport(
                originX: originX,
                originY: originY,
                width: vpWidth,
                height: vpHeight,
                znear: 0.0,
                zfar: 1.0
            ))
        }

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(yTex, index: 0)
        encoder.setFragmentTexture(uvTex, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        commandBuffer.addCompletedHandler { cb in
            if let error = cb.error {
                print("❌ [MetalRenderer] GPU CommandBuffer 渲染错误: \(error)")
            }
        }

        // A decoded frame and even a committed command buffer need not reach the screen.
        drawable.addPresentedHandler { [weak self] frame in
            guard let self, frame.presentedTime > 0 else { return }
            onPresented?(Int64(frame.presentedTime * 1_000_000))
            self.lock.lock()
            if let started { self.policy.record(submitted: started, presented: frame.presentedTime) }
            self.lastPresented = .now
            #if DEBUG
            self.presentedSample = (id, frame.presentedTime)
            #endif
            self.lock.unlock()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.needsDisplay = true
    }
}
