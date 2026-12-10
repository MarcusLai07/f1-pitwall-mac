import Metal
import MetalKit
import simd

/// What one frame draws: the camera and the cars and labels. The static scene is uploaded
/// separately (`setScene`), once per circuit.
struct MapFrame {
    var mvp: float4x4
    var viewport: SIMD2<Float> // px
    var scale: Float // px per point
    var cars: [CarInstance] = []
    var labels: [LabelInstance] = []
}

private struct Uniforms {
    var mvp: float4x4
    var view: SIMD4<Float>
    var atlas: SIMD4<Float>
    var misc: SIMD4<Float>
}

/// Draws the map with Metal. Static geometry (road, edges, zones, grid, wall) lives in buffers
/// built once per circuit; a frame only copies the cars and labels (a few KB) into a small ring
/// of buffers. Not thread-safe: used from the main thread.
final class MapRenderer {
    static let sampleCount = 4
    static let colorFormat: MTLPixelFormat = .bgra8Unorm
    static let depthFormat: MTLPixelFormat = .depth32Float
    static let maxCars = 40
    static let maxLabels = 120
    private static let inFlight = 3

    let device: MTLDevice
    let queue: MTLCommandQueue
    let atlas = LabelAtlas()

    private let flatPSO: MTLRenderPipelineState
    private let linePSO: MTLRenderPipelineState
    private let dotPSO: MTLRenderPipelineState
    private let labelPSO: MTLRenderPipelineState
    private let depthWrite: MTLDepthStencilState
    private let depthTest: MTLDepthStencilState
    private let depthNone: MTLDepthStencilState
    private let sampler: MTLSamplerState

    private var flatBuffer: MTLBuffer?
    private var lineBuffer: MTLBuffer?
    private var pitBuffer: MTLBuffer?
    private var scene = TrackScene()
    private var lineCount = 0
    private var pitCount = 0

    private var carBuffers: [MTLBuffer] = []
    private var labelBuffers: [MTLBuffer] = []
    private var ring = 0
    private let semaphore = DispatchSemaphore(value: MapRenderer.inFlight)

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: MapShaders.source, options: nil)
        } catch {
            NSLog("Pit Wall map: shaders didn't compile: \(error)")
            return nil
        }
        func pipeline(_ vs: String, _ fs: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vs)
            d.fragmentFunction = library.makeFunction(name: fs)
            d.rasterSampleCount = Self.sampleCount
            d.depthAttachmentPixelFormat = Self.depthFormat
            let c = d.colorAttachments[0]!
            c.pixelFormat = Self.colorFormat
            c.isBlendingEnabled = true
            // Premultiplied alpha
            c.sourceRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let flat = pipeline("flat_vs", "flat_fs"),
              let line = pipeline("line_vs", "line_fs"),
              let dot = pipeline("dot_vs", "dot_fs"),
              let label = pipeline("label_vs", "label_fs") else { return nil }
        flatPSO = flat
        linePSO = line
        dotPSO = dot
        labelPSO = label

        func depth(write: Bool, compare: MTLCompareFunction) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.isDepthWriteEnabled = write
            d.depthCompareFunction = compare
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let w = depth(write: true, compare: .lessEqual),
              let t = depth(write: false, compare: .lessEqual),
              let none = depth(write: false, compare: .always) else { return nil }
        depthWrite = w
        depthTest = t
        depthNone = none

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let smp = device.makeSamplerState(descriptor: sd) else { return nil }
        sampler = smp

        for _ in 0..<Self.inFlight {
            guard let c = device.makeBuffer(length: MemoryLayout<CarInstance>.stride * Self.maxCars, options: .storageModeShared),
                  let l = device.makeBuffer(length: MemoryLayout<LabelInstance>.stride * Self.maxLabels, options: .storageModeShared) else { return nil }
            carBuffers.append(c)
            labelBuffers.append(l)
        }
    }

    // MARK: Scene

    func setScene(_ s: TrackScene) {
        scene = s
        flatBuffer = s.flat.isEmpty ? nil : s.flat.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        lineBuffer = s.lines.isEmpty ? nil : s.lines.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        lineCount = s.lines.count
        setPitLane([])
    }

    func clearScene() {
        setScene(TrackScene())
    }

    var hasScene: Bool { flatBuffer != nil }

    func setPitLane(_ segs: [LineSegment]) {
        pitBuffer = segs.isEmpty ? nil : segs.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        pitCount = segs.count
    }

    // MARK: Drawing

    /// Draws into an MTKView's current drawable (call from MTKViewDelegate.draw(in:))
    func draw(in view: MTKView, frame: MapFrame) {
        guard let pass = view.currentRenderPassDescriptor else { return }
        semaphore.wait()
        guard let cb = queue.makeCommandBuffer() else {
            semaphore.signal()
            return
        }
        let sem = semaphore
        cb.addCompletedHandler { _ in sem.signal() }
        encode(cb, pass: pass, frame: frame)
        if let drawable = view.currentDrawable { cb.present(drawable) }
        cb.commit()
    }

    private func encode(_ cb: MTLCommandBuffer, pass: MTLRenderPassDescriptor, frame: MapFrame) {
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { enc.endEncoding() }

        ring = (ring + 1) % Self.inFlight
        let atlasSize = atlas.size
        var u = Uniforms(
            mvp: frame.mvp,
            view: SIMD4(frame.viewport.x, frame.viewport.y, frame.scale, Float(LabelAtlas.fontPx)),
            atlas: SIMD4(atlasSize.x, atlasSize.y, Float(LabelAtlas.cellWidth), Float(LabelAtlas.cellHeight)),
            misc: SIMD4(Float(LabelAtlas.columns), 0, 0, 0)
        )
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentSamplerState(sampler, index: 0)
        if let tex = atlas.texture { enc.setFragmentTexture(tex, index: 0) }

        // Grid
        if let lineBuffer, scene.gridCount > 0 {
            enc.setRenderPipelineState(linePSO)
            enc.setDepthStencilState(depthNone)
            enc.setVertexBuffer(lineBuffer, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.gridCount)
        }
        if let flatBuffer {
            enc.setRenderPipelineState(flatPSO)
            enc.setVertexBuffer(flatBuffer, offset: 0, index: 0)
            // Wall (translucent, behind everything)
            enc.setDepthStencilState(depthNone)
            if !scene.wall.isEmpty {
                enc.drawPrimitives(type: .triangle, vertexStart: scene.wall.lowerBound, vertexCount: scene.wall.count)
            }
            // Road
            enc.setDepthStencilState(depthWrite)
            if !scene.asphalt.isEmpty {
                enc.drawPrimitives(type: .triangle, vertexStart: scene.asphalt.lowerBound, vertexCount: scene.asphalt.count)
            }
        }
        // Edges and overtake zones
        if let lineBuffer, lineCount > scene.gridCount {
            enc.setRenderPipelineState(linePSO)
            enc.setDepthStencilState(depthWrite)
            enc.setVertexBuffer(lineBuffer, offset: MemoryLayout<LineSegment>.stride * scene.gridCount, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lineCount - scene.gridCount)
        }
        if let pitBuffer, pitCount > 0 {
            enc.setRenderPipelineState(linePSO)
            enc.setDepthStencilState(depthTest)
            enc.setVertexBuffer(pitBuffer, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: pitCount)
        }
        // Start/finish line
        if let flatBuffer, !scene.marker.isEmpty {
            enc.setRenderPipelineState(flatPSO)
            enc.setDepthStencilState(depthTest)
            enc.setVertexBuffer(flatBuffer, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: scene.marker.lowerBound, vertexCount: scene.marker.count)
        }

        // Overlays: no depth, painted in order
        enc.setDepthStencilState(depthNone)
        guard atlas.texture != nil else { return }
        let labels = frame.labels.prefix(Self.maxLabels)
        let cars = frame.cars.prefix(Self.maxCars)
        // Corner chips are the labels before the first car tag; draw them under the cars
        let labelBuf = labelBuffers[ring]
        _ = labels.withContiguousStorageIfAvailable { src in
            if let base = src.baseAddress, src.count > 0 {
                labelBuf.contents().copyMemory(from: base, byteCount: src.count * MemoryLayout<LabelInstance>.stride)
            }
        }
        let carBuf = carBuffers[ring]
        _ = cars.withContiguousStorageIfAvailable { src in
            if let base = src.baseAddress, src.count > 0 {
                carBuf.contents().copyMemory(from: base, byteCount: src.count * MemoryLayout<CarInstance>.stride)
            }
        }
        let chips = labels.prefix { $0.pos.w > 0.5 }.count
        if chips > 0 {
            enc.setRenderPipelineState(labelPSO)
            enc.setVertexBuffer(labelBuf, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: chips)
        }
        if !cars.isEmpty {
            enc.setRenderPipelineState(dotPSO)
            enc.setVertexBuffer(carBuf, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: cars.count)
        }
        if labels.count > chips {
            enc.setRenderPipelineState(labelPSO)
            enc.setVertexBuffer(labelBuf, offset: MemoryLayout<LabelInstance>.stride * chips, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: labels.count - chips)
        }
    }

    // MARK: Snapshots (for checking the map without the app)

    /// Renders one frame offscreen and returns it as an image
    func snapshot(width: Int, height: Int, frame: MapFrame, background: SIMD4<Double> = SIMD4(0.06, 0.06, 0.08, 1)) -> CGImage? {
        func tex(_ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, storage: MTLStorageMode) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = storage
            return device.makeTexture(descriptor: d)
        }
        guard let msaa = tex(Self.colorFormat, samples: Self.sampleCount, usage: .renderTarget, storage: .private),
              let resolve = tex(Self.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead], storage: .shared),
              let depth = tex(Self.depthFormat, samples: Self.sampleCount, usage: .renderTarget, storage: .private),
              let cb = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaa
        pass.colorAttachments[0].resolveTexture = resolve
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: background.x, green: background.y, blue: background.z, alpha: background.w)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        encode(cb, pass: pass, frame: frame)
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        resolve.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
