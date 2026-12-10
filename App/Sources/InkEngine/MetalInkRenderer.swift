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
    var dashMode: Float
    var dashWidth: Float
    var screenScale: Float
    var pad1: Float
}

private struct CachedRibbonMesh {
    let buffer: MTLBuffer
    let vertexCount: Int
    let zoomBucket: Int
    let geometryHash: Int
}

/// Custom 120Hz ProMotion Metal vector renderer with behind-ink highlight compositing and transient predicted overlay.
public final class MetalInkRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let inkPipeline: MTLRenderPipelineState
    private let highlighterOffscreenPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState

    private var highlighterTexture: MTLTexture?
    private var pencilTexture: MTLTexture?
    private var meshCache: [UUID: CachedRibbonMesh] = [:]
    private var currentScreenScale: Float = 2.0

    // Thread-safe snapshot updated from main thread
    public var viewport = CanvasViewportTransform()
    public var isDarkPaper = false
    public var contentMatchesTheme = true
    public var isHighlighterBehindText = true
    public var clearBackgroundColor: ColorRGBA = .clear
    public var selectedStrokeIDs: Set<UUID> = []
    public var selectedStrokeTranslation: Vec2 = .zero
    public var audioPlaybackHighlightTime: Double? = nil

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
              let queue = dev.makeCommandQueue() else {
            AppLogManager.shared.log(.error, category: "METAL", "Failed initializing Metal device or command queue.")
            return nil
        }

        let library: MTLLibrary
        if let defaultLib = dev.makeDefaultLibrary() {
            library = defaultLib
        } else {
            do {
                library = try dev.makeLibrary(source: Self.embeddedInkShaderSource, options: nil)
            } catch {
                AppLogManager.shared.log(.error, category: "METAL", "Failed compiling runtime Metal shader library: \(error.localizedDescription)")
                return nil
            }
        }

        guard let inkVert = library.makeFunction(name: "inkVertexShader"),
              let inkFrag = library.makeFunction(name: "inkFragmentShader"),
              let quadVert = library.makeFunction(name: "fullscreenQuadVertex"),
              let compFrag = library.makeFunction(name: "compositeLayerFragment") else {
            AppLogManager.shared.log(.error, category: "METAL", "Failed locating shader functions in MTLLibrary.")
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
        ensurePencilTexture(size: size)
    }

    public func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor,
              let cmdBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width >= 2, drawableSize.height >= 2,
              view.bounds.width >= 2, view.bounds.height >= 2 else { return }
        ensureHighlighterTexture(size: drawableSize)

        let viewSize = view.bounds.size
        let resolvedScale = Float(max(Double(view.contentScaleFactor), Double(drawableSize.width) / max(Double(viewSize.width), 1.0), 1.0))
        if abs(resolvedScale - currentScreenScale) > 0.05 {
            meshCache.removeAll()
        }
        currentScreenScale = resolvedScale
        let visibleRect = viewport.visibleCanvasRect(viewSize: viewSize)
        var queryRect = visibleRect
        if !selectedStrokeIDs.isEmpty && (abs(selectedStrokeTranslation.x) > 0.5 || abs(selectedStrokeTranslation.y) > 0.5) {
            let shifted = RectD(
                x: visibleRect.x - selectedStrokeTranslation.x,
                y: visibleRect.y - selectedStrokeTranslation.y,
                width: visibleRect.width,
                height: visibleRect.height
            )
            queryRect = visibleRect.union(shifted)
        }
        let visibleStrokes = committedStrokesProvider?(queryRect) ?? []
        let proj = makeProjectionMatrix(viewSize: viewSize)
        let projSelected = makeProjectionMatrix(viewSize: viewSize, canvasTranslation: selectedStrokeTranslation)

        let highlighterStrokes = visibleStrokes.filter { $0.tool == .highlighter }
        let foregroundStrokes = visibleStrokes.filter { $0.tool != .highlighter }

        let activeIsHighlight = (activeStrokeSnapshot?.tool == .highlighter)
        let hasPencilWork = foregroundStrokes.contains { $0.tool == .pencil } || activeStrokeSnapshot?.tool == .pencil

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
                    let mat = selectedStrokeIDs.contains(stroke.id) ? projSelected : proj
                    let mult = playbackAlphaMultiplier(for: stroke)
                    encodeCommittedStroke(stroke, encoder: hiEncoder, proj: mat, alphaOverride: 1.0, alphaMultiplier: mult)
                }
                if let active = activeStrokeSnapshot, active.tool == .highlighter {
                    encodeActiveStroke(active, encoder: hiEncoder, proj: proj, alphaOverride: 1.0)
                }
                hiEncoder.endEncoding()
            }
        }

        if hasPencilWork {
            ensurePencilTexture(size: drawableSize)
            if let penTex = pencilTexture {
                drawWithPencilScratch(
                    cmdBuffer: cmdBuffer,
                    drawableTexture: drawable.texture,
                    pencilTexture: penTex,
                    proj: proj,
                    projSelected: projSelected,
                    highlighterStrokesExist: !highlighterStrokes.isEmpty || activeIsHighlight,
                    foregroundStrokes: foregroundStrokes
                )
                cmdBuffer.present(drawable)
                cmdBuffer.commit()
                return
            }
        }

        // PASS 2: Fast Single Main Canvas Pass when no pencil strokes require MAX scratch compositing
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
            let mat = selectedStrokeIDs.contains(stroke.id) ? projSelected : proj
            let mult = playbackAlphaMultiplier(for: stroke)
            encodeCommittedStroke(stroke, encoder: encoder, proj: mat, alphaOverride: nil, alphaMultiplier: mult)
        }

        if let active = activeStrokeSnapshot, active.tool != .highlighter {
            encodeActiveStroke(active, encoder: encoder, proj: proj, alphaOverride: nil)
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

    /// Renders `.pencil` strokes via offscreen MAX-blend batches so sharp zig-zag reversals inside one stroke
    /// never double-darken corners, while preserving exact stroke layer ordering and cross-stroke graphite shading buildup.
    private func drawWithPencilScratch(
        cmdBuffer: MTLCommandBuffer,
        drawableTexture: MTLTexture,
        pencilTexture: MTLTexture,
        proj: simd_float4x4,
        projSelected: simd_float4x4,
        highlighterStrokesExist: Bool,
        foregroundStrokes: [InkStroke]
    ) {
        var hasInitializedDrawable = false
        var mainEncoder: MTLRenderCommandEncoder?

        func ensureMainEncoder() -> MTLRenderCommandEncoder? {
            if let existing = mainEncoder { return existing }
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = drawableTexture
            rp.colorAttachments[0].loadAction = hasInitializedDrawable ? .load : .clear
            rp.colorAttachments[0].storeAction = .store
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            hasInitializedDrawable = true
            let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: rp)
            mainEncoder = enc
            return enc
        }

        func closeMainEncoder() {
            mainEncoder?.endEncoding()
            mainEncoder = nil
        }

        func flushPencilBatch(_ batch: [InkStroke]) {
            guard !batch.isEmpty else { return }
            closeMainEncoder()
            let pPass = MTLRenderPassDescriptor()
            pPass.colorAttachments[0].texture = pencilTexture
            pPass.colorAttachments[0].loadAction = .clear
            pPass.colorAttachments[0].storeAction = .store
            pPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            if let penEnc = cmdBuffer.makeRenderCommandEncoder(descriptor: pPass) {
                penEnc.setRenderPipelineState(highlighterOffscreenPipeline)
                for stroke in batch {
                    let mat = selectedStrokeIDs.contains(stroke.id) ? projSelected : proj
                    let mult = playbackAlphaMultiplier(for: stroke)
                    encodeCommittedStroke(stroke, encoder: penEnc, proj: mat, alphaOverride: nil, alphaMultiplier: mult)
                }
                penEnc.endEncoding()
            }
            if let enc = ensureMainEncoder() {
                compositeHighlighterTexture(pencilTexture, encoder: enc, opacity: 1.0)
                enc.setRenderPipelineState(inkPipeline)
            }
        }

        if let enc = ensureMainEncoder() {
            if isHighlighterBehindText, let hiTex = highlighterTexture, highlighterStrokesExist {
                compositeHighlighterTexture(hiTex, encoder: enc, opacity: 0.42)
            }
            enc.setRenderPipelineState(inkPipeline)
        }

        var pencilBatch: [InkStroke] = []
        var pencilRects: [RectD] = []
        var flushCount = 0

        for stroke in foregroundStrokes {
            if stroke.tool == .pencil {
                let pad = stroke.baseWidth * 4.5 + 8.0
                let shift = selectedStrokeIDs.contains(stroke.id) ? selectedStrokeTranslation : .zero
                let sRect = RectD(
                    x: stroke.bounds.x + shift.x - pad,
                    y: stroke.bounds.y + shift.y - pad,
                    width: stroke.bounds.width + pad * 2.0,
                    height: stroke.bounds.height + pad * 2.0
                )
                if pencilRects.contains(where: { $0.intersects(sRect) }) && flushCount < 14 {
                    flushPencilBatch(pencilBatch)
                    pencilBatch.removeAll(keepingCapacity: true)
                    pencilRects.removeAll(keepingCapacity: true)
                    flushCount += 1
                }
                pencilBatch.append(stroke)
                pencilRects.append(sRect)
            } else {
                if !pencilBatch.isEmpty {
                    flushPencilBatch(pencilBatch)
                    pencilBatch.removeAll(keepingCapacity: true)
                    pencilRects.removeAll(keepingCapacity: true)
                }
                if let enc = ensureMainEncoder() {
                    let mat = selectedStrokeIDs.contains(stroke.id) ? projSelected : proj
                    let mult = playbackAlphaMultiplier(for: stroke)
                    encodeCommittedStroke(stroke, encoder: enc, proj: mat, alphaOverride: nil, alphaMultiplier: mult)
                }
            }
        }
        if !pencilBatch.isEmpty {
            flushPencilBatch(pencilBatch)
        }

        if let active = activeStrokeSnapshot, active.tool != .highlighter {
            if active.tool == .pencil {
                if !active.committed.isEmpty || !active.predicted.isEmpty {
                    closeMainEncoder()
                    let aPass = MTLRenderPassDescriptor()
                    aPass.colorAttachments[0].texture = pencilTexture
                    aPass.colorAttachments[0].loadAction = .clear
                    aPass.colorAttachments[0].storeAction = .store
                    aPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                    if let penEnc = cmdBuffer.makeRenderCommandEncoder(descriptor: aPass) {
                        penEnc.setRenderPipelineState(highlighterOffscreenPipeline)
                        encodeActiveStroke(active, encoder: penEnc, proj: proj, alphaOverride: nil)
                        penEnc.endEncoding()
                    }
                    if let enc = ensureMainEncoder() {
                        compositeHighlighterTexture(pencilTexture, encoder: enc, opacity: 1.0)
                        enc.setRenderPipelineState(inkPipeline)
                    }
                }
            } else if let enc = ensureMainEncoder() {
                encodeActiveStroke(active, encoder: enc, proj: proj, alphaOverride: nil)
            }
        }

        if !isHighlighterBehindText, let hiTex = highlighterTexture, highlighterStrokesExist, let enc = ensureMainEncoder() {
            compositeHighlighterTexture(hiTex, encoder: enc, opacity: 0.42)
        }

        closeMainEncoder()
    }

    private func compositeHighlighterTexture(_ texture: MTLTexture, encoder: MTLRenderCommandEncoder, opacity: Float) {
        encoder.setRenderPipelineState(compositePipeline)
        encoder.setFragmentTexture(texture, index: 0)
        var op = opacity
        encoder.setFragmentBytes(&op, length: MemoryLayout<Float>.size, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func playbackAlphaMultiplier(for stroke: InkStroke) -> Float {
        guard let playTime = audioPlaybackHighlightTime,
              let strokeTime = stroke.audioOffsetSeconds else {
            return 1.0
        }
        return strokeTime <= playTime + 0.15 ? 1.0 : 0.24
    }

    private func geometrySignature(for stroke: InkStroke) -> Int {
        var hasher = Hasher()
        hasher.combine(stroke.segments.count)
        hasher.combine(Int((stroke.bounds.minX * 16.0).rounded()))
        hasher.combine(Int((stroke.bounds.minY * 16.0).rounded()))
        hasher.combine(Int((stroke.bounds.maxX * 16.0).rounded()))
        hasher.combine(Int((stroke.bounds.maxY * 16.0).rounded()))
        hasher.combine(stroke.dashPattern.rawValue)
        hasher.combine(Int((stroke.baseWidth * 16.0).rounded()))
        if let first = stroke.segments.first {
            hasher.combine(Int((first.p0.x * 16.0).rounded()))
            hasher.combine(Int((first.p0.y * 16.0).rounded()))
        }
        return hasher.finalize()
    }

    private func encodeCommittedStroke(
        _ stroke: InkStroke,
        encoder: MTLRenderCommandEncoder,
        proj: simd_float4x4,
        alphaOverride: Float?,
        alphaMultiplier: Float = 1.0
    ) {
        let bucket = zoomBucket(for: viewport.zoom)
        let sig = geometrySignature(for: stroke)
        let mesh: CachedRibbonMesh
        if let cached = meshCache[stroke.id], cached.zoomBucket == bucket, cached.geometryHash == sig {
            mesh = cached
        } else {
            let verts = StrokeTessellator.tessellateRibbon(
                segments: stroke.segments,
                zoomScale: Double(viewport.zoom),
                screenScale: Double(currentScreenScale),
                dashPattern: stroke.dashPattern,
                baseWidth: stroke.baseWidth
            )
            guard verts.count >= 3 else { return }
            let byteSize = verts.count * MemoryLayout<InkVertexData>.stride
            guard let buf = device.makeBuffer(bytes: verts, length: byteSize, options: .storageModeShared) else { return }
            if meshCache.count > 12000 {
                let toDrop = meshCache.keys.prefix(4000)
                for k in toDrop { meshCache.removeValue(forKey: k) }
            }
            mesh = CachedRibbonMesh(buffer: buf, vertexCount: verts.count, zoomBucket: bucket, geometryHash: sig)
            meshCache[stroke.id] = mesh
        }

        var uniforms = makeUniforms(
            tool: stroke.tool,
            dash: stroke.dashPattern,
            baseWidth: stroke.baseWidth,
            color: stroke.color,
            proj: proj,
            alphaOverride: alphaOverride,
            alphaMultiplier: alphaMultiplier
        )
        encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: mesh.vertexCount)
    }

    private func encodeActiveStroke(
        _ active: (
            tool: InkToolKind,
            dash: InkDashPattern,
            color: ColorRGBA,
            baseWidth: Double,
            committed: [CubicInkSegment],
            predicted: [CubicInkSegment]
        ),
        encoder: MTLRenderCommandEncoder,
        proj: simd_float4x4,
        alphaOverride: Float?
    ) {
        let hasPred = !active.predicted.isEmpty
        if !active.committed.isEmpty {
            encodeSegmentGroup(
                segments: active.committed,
                tool: active.tool,
                dash: active.dash,
                color: active.color,
                baseWidth: active.baseWidth,
                encoder: encoder,
                proj: proj,
                alphaOverride: alphaOverride,
                includeStartCap: true,
                includeEndCap: !hasPred,
                alphaMultiplier: 1.0
            )
        }
        if hasPred {
            encodeSegmentGroup(
                segments: active.predicted,
                tool: active.tool,
                dash: active.dash,
                color: active.color,
                baseWidth: active.baseWidth,
                encoder: encoder,
                proj: proj,
                alphaOverride: alphaOverride,
                includeStartCap: false,
                includeEndCap: true,
                alphaMultiplier: 0.45
            )
        }
    }

    private func encodeSegmentGroup(
        segments: [CubicInkSegment],
        tool: InkToolKind,
        dash: InkDashPattern,
        color: ColorRGBA,
        baseWidth: Double,
        encoder: MTLRenderCommandEncoder,
        proj: simd_float4x4,
        alphaOverride: Float?,
        includeStartCap: Bool = true,
        includeEndCap: Bool = true,
        alphaMultiplier: Float = 1.0
    ) {
        let verts = StrokeTessellator.tessellateRibbon(
            segments: segments,
            zoomScale: Double(viewport.zoom),
            screenScale: Double(currentScreenScale),
            dashPattern: dash,
            baseWidth: baseWidth,
            includeStartCap: includeStartCap,
            includeEndCap: includeEndCap
        )
        guard verts.count >= 3 else { return }
        let byteSize = verts.count * MemoryLayout<InkVertexData>.stride
        guard let buf = device.makeBuffer(bytes: verts, length: byteSize, options: .storageModeShared) else { return }

        var uniforms = makeUniforms(
            tool: tool,
            dash: dash,
            baseWidth: baseWidth,
            color: color,
            proj: proj,
            alphaOverride: alphaOverride,
            alphaMultiplier: alphaMultiplier
        )
        encoder.setVertexBuffer(buf, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrokeUniformsGPU>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: verts.count)
    }

    private func makeUniforms(
        tool: InkToolKind,
        dash: InkDashPattern,
        baseWidth: Double,
        color: ColorRGBA,
        proj: simd_float4x4,
        alphaOverride: Float?,
        alphaMultiplier: Float = 1.0
    ) -> StrokeUniformsGPU {
        let displayColor = (isDarkPaper && contentMatchesTheme && tool != .highlighter)
            ? color.invertedForDarkPaper()
            : color
        let finalA = (alphaOverride ?? Float(displayColor.a)) * alphaMultiplier
        let kindVal: Float
        switch tool {
        case .pen: kindVal = 0
        case .fountain: kindVal = 1
        case .pencil: kindVal = 2
        case .calligraphy: kindVal = 3
        case .highlighter: kindVal = 4
        }
        let dashVal: Float
        switch dash {
        case .solid: dashVal = 0
        case .dashed: dashVal = 1
        case .dotted: dashVal = 2
        }
        return StrokeUniformsGPU(
            viewProjMatrix: proj,
            color: simd_float4(Float(displayColor.r), Float(displayColor.g), Float(displayColor.b), finalA),
            zoomScale: Float(viewport.zoom),
            toolKind: kindVal,
            timePhase: 0,
            grainStrength: 1.0,
            dashMode: dashVal,
            dashWidth: Float(max(baseWidth, 0.8)),
            screenScale: currentScreenScale,
            pad1: 0
        )
    }

    private func zoomBucket(for zoom: CGFloat) -> Int {
        Int((log2(max(Double(zoom), 0.25)) * 3.0).rounded())
    }

    private func makeProjectionMatrix(viewSize: CGSize, canvasTranslation: Vec2 = .zero) -> simd_float4x4 {
        let w = max(Float(viewSize.width), 1.0)
        let h = max(Float(viewSize.height), 1.0)
        let s = Float(viewport.zoom)
        let ox = Float(viewport.offset.x) + Float(canvasTranslation.x) * s
        let oy = Float(viewport.offset.y) + Float(canvasTranslation.y) * s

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

    private func ensurePencilTexture(size: CGSize) {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        if let existing = pencilTexture, existing.width == w, existing.height == h {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        pencilTexture = device.makeTexture(descriptor: desc)
    }

    /// Embedded Metal Shading Language source matching InkShaders.metal so CI/iPad builds never fail
    /// when external macOS MetalToolchain cryptex components are absent on CI runners.
    private static let embeddedInkShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct InkVertexIn {
        float x;
        float y;
        float edgeSign;
        float arcLength;
        float halfWidth;
        float force;
        float altitude;
        float azimuth;
    };

    struct StrokeUniforms {
        float4x4 viewProjMatrix;
        float4 color;
        float zoomScale;
        float toolKind;      // 0=pen, 1=fountain, 2=pencil, 3=calligraphy, 4=highlighter
        float timePhase;
        float grainStrength;
        float dashMode;      // 0=solid, 1=dashed, 2=dotted
        float dashWidth;     // base stroke width in canvas points
        float screenScale;   // display contentScaleFactor (e.g. 2.0 on Retina iPad)
        float pad1;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 worldPos;
        float edgeSign;
        float arcLength;
        float halfWidth;
        float force;
        float altitude;
    };

    // High-frequency deterministic noise for procedural graphite grain (no external texture needed)
    static inline float hash21(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031f);
        p3 += dot(p3, p3.yzx + 33.33f);
        return fract((p3.x + p3.y) * p3.z);
    }

    static inline float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0f - 2.0f * f);
        float a = hash21(i);
        float b = hash21(i + float2(1.0f, 0.0f));
        float c = hash21(i + float2(0.0f, 1.0f));
        float d = hash21(i + float2(1.0f, 1.0f));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    vertex VertexOut inkVertexShader(
        uint vertexID [[vertex_id]],
        const device InkVertexIn* vertices [[buffer(0)]],
        constant StrokeUniforms& uniforms [[buffer(1)]]
    ) {
        InkVertexIn v = vertices[vertexID];
        float4 world = float4(v.x, v.y, 0.0f, 1.0f);
        VertexOut out;
        out.position = uniforms.viewProjMatrix * world;
        out.worldPos = float2(v.x, v.y);
        out.edgeSign = v.edgeSign;
        out.arcLength = v.arcLength;
        out.halfWidth = v.halfWidth;
        out.force = v.force;
        out.altitude = v.altitude;
        return out;
    }

    fragment float4 inkFragmentShader(
        VertexOut in [[stage_in]],
        constant StrokeUniforms& uniforms [[buffer(1)]]
    ) {
        // 1-pixel physical screen outer feather AA across ribbon, caps, corners, and dash/dot SDF shapes
        float pxScale = max(uniforms.zoomScale * max(uniforms.screenScale, 1.0f), 0.25f);
        float pixelHalfWidth = max(in.halfWidth * pxScale, 0.55f);
        float featherCanvas = 1.0f / pxScale;
        float edgeDist = abs(in.edgeSign);
        float signedOutPx = (edgeDist - 1.0f) * pixelHalfWidth;
        float coverage = 1.0f - smoothstep(0.0f, 1.0f, signedOutPx);

        if (uniforms.dashMode > 0.5f) {
            float r = max(in.halfWidth, 0.45f);
            if (uniforms.dashMode < 1.5f) {
                // Dashed rounded-capsule SDF segments along arcLength
                float period = max(uniforms.dashWidth * 4.8f, 10.0f);
                float dashLen = max(uniforms.dashWidth * 2.6f, 5.2f);
                float halfBody = max((dashLen - 2.0f * r) * 0.5f, 0.0f);
                float shiftArc = in.arcLength + period * 0.5f;
                float phase = shiftArc - period * floor(shiftArc / period);
                float dx = max(abs(phase - period * 0.5f) - halfBody, 0.0f);
                float dy = edgeDist * r;
                float dist = length(float2(dx, dy));
                coverage = 1.0f - smoothstep(r, r + featherCanvas, dist);
            } else {
                // Dotted perfect anti-aliased circles at ANY zoom
                float period = max(uniforms.dashWidth * 2.6f, 5.5f);
                float shiftArc = in.arcLength + period * 0.5f;
                float phase = shiftArc - period * floor(shiftArc / period);
                float dx = abs(phase - period * 0.5f);
                float dy = edgeDist * r;
                float dist = length(float2(dx, dy));
                coverage = 1.0f - smoothstep(r, r + featherCanvas, dist);
            }
        }

        float alpha = uniforms.color.a * coverage;

        if (uniforms.toolKind > 1.5f && uniforms.toolKind < 2.5f) {
            // Fine realistic graphite grain: crisp concentrated tip upright -> soft feathery charcoal shading tilted
            float2 wp = in.worldPos;
            float2 wpR1 = float2(wp.x * 0.866025f - wp.y * 0.5f, wp.x * 0.5f + wp.y * 0.866025f);
            float2 wpR2 = float2(wp.x * 0.642788f + wp.y * 0.766044f, -wp.x * 0.766044f + wp.y * 0.642788f);
            float gMacro = valueNoise(wp * 0.95f);
            float gTooth = valueNoise(wpR1 * 2.15f + float2(5.1f, 9.7f));
            float gMicro = valueNoise(wpR2 * 4.10f + float2(14.3f, 22.9f));
            float speckA = hash21(floor(wp * 2.60f + float2(3.1f, 7.3f)));
            float speckB = hash21(floor(wpR1 * 3.80f + float2(19.7f, 11.4f)));
            float speckle = speckA * 0.55f + speckB * 0.45f;
            float rawGrain = gTooth * 0.36f + gMicro * 0.32f + speckle * 0.22f + gMacro * 0.10f;
            float paperGrain = clamp((rawGrain - 0.20f) / 0.56f, 0.0f, 1.0f);

            float tiltFactor = clamp((0.92f - in.altitude) / 0.68f, 0.0f, 1.0f);
            float forceDensity = clamp(in.force * 0.68f + 0.32f, 0.22f, 1.0f);

            // Upright: crisp textured core fading smoothly to dusty edges
            float uprightEdge = smoothstep(0.42f, 0.98f, edgeDist);
            float uprightCore = mix(0.52f, 1.0f, paperGrain);
            float uprightRim = smoothstep(mix(0.22f, 0.72f, uprightEdge) - 0.10f, mix(0.22f, 0.72f, uprightEdge) + 0.10f, paperGrain);
            float uprightAlpha = mix(uprightCore, uprightRim * 0.92f, uprightEdge) * 0.88f * mix(0.66f, 1.0f, forceDensity);

            // Tilted: broad velvety charcoal shading across fine paper tooth with soft feathered borders
            float shadedEdge = pow(max(0.0f, 1.0f - edgeDist), 0.72f);
            float shadedTooth = smoothstep(0.16f, 0.86f, paperGrain * 0.82f + speckA * 0.18f);
            float shadedAlpha = shadedEdge * mix(0.24f, 0.95f, shadedTooth) * 0.56f * mix(0.52f, 1.0f, forceDensity);

            alpha *= mix(uprightAlpha, shadedAlpha, tiltFactor);
        }

        return float4(uniforms.color.rgb * alpha, alpha);
    }

    // Full-screen textured quad helper for compositing highlighter & committed cache layers
    struct QuadVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex QuadVertexOut fullscreenQuadVertex(uint vertexID [[vertex_id]]) {
        const float2 positions[4] = {
            float2(-1.0f, -1.0f),
            float2( 1.0f, -1.0f),
            float2(-1.0f,  1.0f),
            float2( 1.0f,  1.0f)
        };
        const float2 uvs[4] = {
            float2(0.0f, 1.0f),
            float2(1.0f, 1.0f),
            float2(0.0f, 0.0f),
            float2(1.0f, 0.0f)
        };
        QuadVertexOut out;
        out.position = float4(positions[vertexID], 0.0f, 1.0f);
        out.uv = uvs[vertexID];
        return out;
    }

    fragment float4 compositeLayerFragment(
        QuadVertexOut in [[stage_in]],
        texture2d<float> layerTexture [[texture(0)]],
        constant float& opacity [[buffer(0)]]
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 texel = layerTexture.sample(s, in.uv);
        return texel * opacity;
    }
    """
}
