import Foundation
import Metal
import MetalKit
import simd
import DocumentModel
import InkEngineMath

public struct CanvasViewportTransform: Equatable {
    public var offset: CGPoint = .zero   // Top-left content point in view coordinates
    public var zoom: CGFloat = 1.0       // 0.10 ... 10.0 (10% ... 1000%)

    public init(offset: CGPoint = .zero, zoom: CGFloat = 1.0) {
        self.offset = offset
        self.zoom = zoom
    }

    public func viewToCanvas(_ pt: CGPoint) -> Vec2 {
        Vec2(Double((pt.x - offset.x) / zoom), Double((pt.y - offset.y) / zoom))
    }

    public func canvasToView(_ pt: Vec2) -> CGPoint {
        CGPoint(x: CGFloat(pt.x) * zoom + offset.x, y: CGFloat(pt.y) * zoom + offset.y)
    }

    public func visibleCanvasRect(viewSize: CGSize) -> RectD {
        let tl = viewToCanvas(.zero)
        let br = viewToCanvas(CGPoint(x: viewSize.width, y: viewSize.height))
        return RectD(x: tl.x, y: tl.y, width: max(1, br.x - tl.x), height: max(1, br.y - tl.y))
    }
}

private struct StrokeUniformsGPU {
    var viewProjMatrix: simd_float4x4
    var color: simd_float4
    var zoomScale: Float
    var toolKind: Float
    var timePhase: Float
    var grainStrength: Float
}

private struct CachedRibbonMesh {
    let buffer: MTLBuffer
    let vertexCount: Int
    let zoomBucket: Int
}

/// Custom 120Hz ProMotion Metal vector renderer with behind-ink highlight compositing and transient predicted overlay.
public final class MetalInkRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let inkPipeline: MTLRenderPipelineState
    private let highlighterOffscreenPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState

    private var highlighterTexture: MTLTexture?
    private var meshCache: [UUID: CachedRibbonMesh] = [:]

    // Thread-safe snapshot updated from main thread
    public var viewport = CanvasViewportTransform()
    public var isDarkPaper = false
    public var contentMatchesTheme = true
    public var isHighlighterBehindText = true
    public var clearBackgroundColor: ColorRGBA = .clear

    public var committedStrokesProvider: ((RectD) -> [InkStroke])?
    public var activeStrokeSnapshot: (
        tool: InkToolKind,
        dash: InkDashPattern,
        color: ColorRGBA,
        baseWidth: Double,
        committed: [CubicInkSegment],
        predicted: [CubicInkSegment]
    )?
    public var searchHighlightRect: RectD?

    public init?(mtkView: MTKView) {
        guard let dev = mtkView.device ?? MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              let library = dev.makeDefaultLibrary(),
              let inkVert = library.makeFunction(name: "inkVertexShader"),
              let inkFrag = library.makeFunction(name: "inkFragmentShader"),
              let quadVert = library.makeFunction(name: "fullscreenQuadVertex"),
              let compFrag = library.makeFunction(name: "compositeLayerFragment") else {
            AppLogManager.shared.log(.error, category: "METAL", "Failed initializing Metal device, command queue, or default shader library.")
            return nil
        }

        self.device = dev
        self.commandQueue = queue
        mtkView.colorPixelFormat = .bgra8Unorm
        AppLogManager.shared.log(.info, category: "METAL", "Metal renderer ready on GPU: \(dev.name)")

        // 1. Standard premultiplied alpha pipeline for crisp ink / pencil / predicted overlay
        let inkDesc = MTLRenderPipelineDescriptor()
        inkDesc.vertexFunction = inkVert
        inkDesc.fragmentFunction = inkFrag
        inkDesc.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
        inkDesc.colorAttachments[0].isBlendingEnabled = true
        inkDesc.colorAttachments[0].rgbBlendOperation = .add
        inkDesc.colorAttachments[0].alphaBlendOperation = .add
        inkDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        inkDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        inkDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        inkDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        // 2. Offscreen highlighter pipeline using MAX blend so overlapping passes never muddy
        let hiDesc = MTLRenderPipelineDescriptor()
        hiDesc.vertexFunction = inkVert
        hiDesc.fragmentFunction = inkFrag
        hiDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        hiDesc.colorAttachments[0].isBlendingEnabled = true
        hiDesc.colorAttachments[0].rgbBlendOperation = .max
        hiDesc.colorAttachments[0].alphaBlendOperation = .max
        hiDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        hiDesc.colorAttachments[0].destinationRGBBlendFactor = .one
        hiDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        hiDesc.colorAttachments[0].destinationAlphaBlendFactor = .one

        // 3. Full-screen composite pipeline for flattening highlighter layer at uniform translucency
        let compDesc = MTLRenderPipelineDescriptor()
        compDesc.vertexFunction = quadVert
        compDesc.fragmentFunction = compFrag
        compDesc.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
        compDesc.colorAttachments[0].isBlendingEnabled = true
        compDesc.colorAttachments[0].rgbBlendOperation = .add
        compDesc.colorAttachments[0].alphaBlendOperation = .add
        compDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        compDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        compDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        compDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        do {
            self.inkPipeline = try dev.makeRenderPipelineState(descriptor: inkDesc)
            self.highlighterOffscreenPipeline = try dev.makeRenderPipelineState(descriptor: hiDesc)
            self.compositePipeline = try dev.makeRenderPipelineState(descriptor: compDesc)
        } catch {
            AppLogManager.shared.log(.error, category: "METAL", "Failed compiling Metal render pipelines: \(error.localizedDescription)")
            return nil
        }

        super.init()
        mtkView.device = dev
        mtkView.delegate = self
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.isOpaque = false
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.preferredFramesPerSecond = 120
    }

    public func invalidateCache(for strokeID: UUID? = nil) {
        if let strokeID {
            meshCache.removeValue(forKey: strokeID)
        } else {
            meshCache.removeAll()
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        ensureHighlighterTexture(size: size)
    }

    public func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor,
              let cmdBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 1, drawableSize.height > 1 else { return }
        ensureHighlighterTexture(size: drawableSize)

        let viewSize = view.bounds.size
        let visibleRect = viewport.visibleCanvasRect(viewSize: viewSize)
        let visibleStrokes = committedStrokesProvider?(visibleRect) ?? []
        let proj = makeProjectionMatrix(viewSize: viewSize)

        let highlighterStrokes = visibleStrokes.filter { $0.tool == .highlighter }
        let foregroundStrokes = visibleStrokes.filter { $0.tool != .highlighter }

        let activeIsHighlight = (activeStrokeSnapshot?.tool == .highlighter)

        // PASS 1: Render highlighters into dedicated offscreen scratch texture so overlapping highlighter passes never darken
        if let hiTex = highlighterTexture, (!highlighterStrokes.isEmpty || activeIsHighlight) {
            let hiPass = MTLRenderPassDescriptor()
            hiPass.colorAttachments[0].texture = hiTex
            hiPass.colorAttachments[0].loadAction = .clear
            hiPass.colorAttachments[0].storeAction = .store
            hiPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

            if let hiEncoder = cmdBuffer.makeRenderCommandEncoder(descriptor: hiPass) {
                hiEncoder.setRenderPipelineState(highlighterOffscreenPipeline)
                for stroke in highlighterStrokes {
                    encodeCommittedStroke(stroke, encoder: hiEncoder, proj: proj, alphaOverride: 1.0)
                }
                if let active = activeStrokeSnapshot, active.tool == .highlighter {
                    encodeSegmentGroup(
                        segments: active.committed + active.predicted,
                        tool: .highlighter,
                        dash: active.dash,
                        color: active.color,
                        baseWidth: active.baseWidth,
                        encoder: hiEncoder,
                        proj: proj,
                        alphaOverride: 1.0
                    )
                }
                hiEncoder.endEncoding()
            }
        }

        // PASS 2: Main Canvas Pass (Background transparent -> Highlighter behind ink -> Foreground Ink -> Active + Predicted Overlay)
        renderPass.colorAttachments[0].loadAction = .clear
        renderPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPass) else { return }

        if isHighlighterBehindText,
           let hiTex = highlighterTexture,
           (!highlighterStrokes.isEmpty || activeIsHighlight) {
            compositeHighlighterTexture(hiTex, encoder: encoder, opacity: 0.42)
        }

        encoder.setRenderPipelineState(inkPipeline)
        for stroke in foregroundStrokes {
            encodeCommittedStroke(stroke, encoder: encoder, proj: proj, alphaOverride: nil)
        }

        if let active = activeStrokeSnapshot, active.tool != .highlighter {
            if !active.committed.isEmpty {
                encodeSegmentGroup(
                    segments: active.committed,
                    tool: active.tool,
                    dash: active.dash,
                    color: active.color,
                    baseWidth: active.baseWidth,
                    encoder: encoder,
                    proj: proj,
                    alphaOverride: nil
                )
            }
            if !active.predicted.isEmpty {
                // Transient Apple Pencil predictedTouches overlay replaced next frame
                encodeSegmentGroup(
                    segments: active.predicted,
                    tool: active.tool,
                    dash: active.dash,
                    color: active.color,
                    baseWidth: active.baseWidth,
                    encoder: encoder,
                    proj: proj,
                    alphaOverride: nil
                )
            }
        }

        if !isHighlighterBehindText,
           let hiTex = highlighterTexture,
           (!highlighterStrokes.isEmpty || activeIsHighlight) {
            compositeHighlighterTexture(hiTex, encoder: encoder, opacity: 0.42)
        }

        encoder.endEncoding()
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
    }

    private func compositeHighlighterTexture(_ texture: MTLTexture, encoder: MTLRenderCommandEncoder, opacity: Float) {
        encoder.setRenderPipelineState(compositePipeline)
        encoder.setFragmentTexture(texture, index: 0)
        var op = opacity
        encoder.setFragmentBytes(&op, length: MemoryLayout<Float>.size, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func encodeCommittedStroke(
        _ stroke: InkStroke,
        encoder: MTLRenderCommandEncoder,
        proj: simd_float4x4,
        alphaOverride: Float?
    ) {
        let bucket = zoomBucket(for: viewport.zoom)
        let mesh: CachedRibbonMesh
        if let cached = meshCache[stroke.id], cached.zoomBucket == bucket {
            mesh = cached
        } else {
            let verts = StrokeTessellator.tessellateRibbon(
                segments: stroke.segments,
                zoomScale: Double(viewport.zoom),
                dashPattern: stroke.dashPattern,
                baseWidth: stroke.baseWidth
            )
            guard verts.count >= 3 else { return }
            let byteSize = verts.count * MemoryLayout<InkVertexData>.stride
            guard let buf = device.makeBuffer(bytes: verts, length: byteSize, options: .storageModeShared) else { return }
            mesh = CachedRibbonMesh(buffer: buf, vertexCount: verts.count, zoomBucket: bucket)
            meshCache[stroke.id] = mesh
        }

        var uniforms = makeUniforms(tool: stroke.tool, color: stroke.color, proj: proj, alphaOverride: alphaOverride)
        encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: mesh.vertexCount)
    }

    private func encodeSegmentGroup(
        segments: [CubicInkSegment],
        tool: InkToolKind,
        dash: InkDashPattern,
        color: ColorRGBA,
        baseWidth: Double,
        encoder: MTLRenderCommandEncoder,
        proj: simd_float4x4,
        alphaOverride: Float?
    ) {
        let verts = StrokeTessellator.tessellateRibbon(
            segments: segments,
            zoomScale: Double(viewport.zoom),
            dashPattern: dash,
            baseWidth: baseWidth
        )
        guard verts.count >= 3 else { return }
        let byteSize = verts.count * MemoryLayout<InkVertexData>.stride
        guard let buf = device.makeBuffer(bytes: verts, length: byteSize, options: .storageModeShared) else { return }

        var uniforms = makeUniforms(tool: tool, color: color, proj: proj, alphaOverride: alphaOverride)
        encoder.setVertexBuffer(buf, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: verts.count)
    }

    private func makeUniforms(
        tool: InkToolKind,
        color: ColorRGBA,
        proj: simd_float4x4,
        alphaOverride: Float?
    ) -> StrokeUniformsGPU {
        let displayColor = (isDarkPaper && contentMatchesTheme && tool != .highlighter)
            ? color.invertedForDarkPaper()
            : color
        let finalA = alphaOverride ?? Float(displayColor.a)
        let kindVal: Float
        switch tool {
        case .pen: kindVal = 0
        case .fountain: kindVal = 1
        case .pencil: kindVal = 2
        case .calligraphy: kindVal = 3
        case .highlighter: kindVal = 4
        }
        return StrokeUniformsGPU(
            viewProjMatrix: proj,
            color: simd_float4(Float(displayColor.r), Float(displayColor.g), Float(displayColor.b), finalA),
            zoomScale: Float(viewport.zoom),
            toolKind: kindVal,
            timePhase: 0,
            grainStrength: 1.0
        )
    }

    private func zoomBucket(for zoom: CGFloat) -> Int {
        if zoom < 0.75 { return 0 }
        if zoom < 2.0 { return 1 }
        if zoom < 4.5 { return 2 }
        return 3
    }

    private func makeProjectionMatrix(viewSize: CGSize) -> simd_float4x4 {
        let w = max(Float(viewSize.width), 1.0)
        let h = max(Float(viewSize.height), 1.0)
        let s = Float(viewport.zoom)
        let ox = Float(viewport.offset.x)
        let oy = Float(viewport.offset.y)

        // Maps canvas (x, y) -> view (x*s + ox, y*s + oy) -> Metal NDC ([-1,1], [1,-1])
        let sx = (2.0 * s) / w
        let sy = (-2.0 * s) / h
        let tx = (2.0 * ox) / w - 1.0
        let ty = 1.0 - (2.0 * oy) / h

        return simd_float4x4(columns: (
            simd_float4(sx, 0, 0, 0),
            simd_float4(0, sy, 0, 0),
            simd_float4(0, 0, 1, 0),
            simd_float4(tx, ty, 0, 1)
        ))
    }

    private func ensureHighlighterTexture(size: CGSize) {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        if let existing = highlighterTexture, existing.width == w, existing.height == h {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        highlighterTexture = device.makeTexture(descriptor: desc)
    }
}
