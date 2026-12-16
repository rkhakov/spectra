import MetalKit
import SwiftUI

struct Instance {
    var geom: SIMD4<Float>
    var color: SIMD4<Float>
    var params: SIMD4<Float>
}

struct Uniforms {
    var view: SIMD4<Float>
    var misc: SIMD4<Float> = .zero
    var cells = SIMD4<Float>(-10, -10, -10, -10)
    var selColor: SIMD4<Float> = .zero
    var reject = SIMD4<Float>(-10, -10, 100, 0)
}

/// What to draw in one frame, in board units.
struct RenderFrame {
    var uniforms: Uniforms
    /// Per-cell path highlight; nil when this view has no board.
    var pathGlow: [Float]?
    var shadows: [Instance] = []
    var halos: [Instance] = []
    var balls: [Instance] = []
    var sparks: [Instance] = []
}

@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let board: MTLRenderPipelineState
    private let shadow: MTLRenderPipelineState
    private let ball: MTLRenderPipelineState
    private let glow: MTLRenderPipelineState
    private let makeFrame: (Double) -> RenderFrame

    init(view: MTKView, makeFrame: @escaping (Double) -> RenderFrame) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Metal is not available on this device")
        }
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: shaderSource, options: nil) } catch {
            fatalError("Shader compilation failed: \(error)")
        }
        func pipeline(_ vertex: String, _ fragment: String, additive: Bool = false) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let a = d.colorAttachments[0]!
            a.pixelFormat = view.colorPixelFormat
            a.isBlendingEnabled = true
            a.sourceRGBBlendFactor = .one
            a.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            a.sourceAlphaBlendFactor = additive ? .zero : .one
            a.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
            do { return try device.makeRenderPipelineState(descriptor: d) } catch {
                fatalError("Pipeline \(fragment) failed: \(error)")
            }
        }
        view.device = device
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.preferredFramesPerSecond = 120
        self.device = device
        self.queue = queue
        self.makeFrame = makeFrame
        board = pipeline("boardVertex", "boardFragment")
        shadow = pipeline("spriteVertex", "shadowFragment")
        ball = pipeline("spriteVertex", "ballFragment")
        glow = pipeline("spriteVertex", "glowFragment", additive: true)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let frame = makeFrame(CACurrentMediaTime())
        var uniforms = frame.uniforms
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        if var glow = frame.pathGlow {
            encoder.setRenderPipelineState(board)
            encoder.setFragmentBytes(&glow, length: MemoryLayout<Float>.stride * glow.count, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        draw(frame.shadows, with: shadow, encoder)
        draw(frame.halos, with: glow, encoder)
        draw(frame.balls, with: ball, encoder)
        draw(frame.sparks, with: glow, encoder)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private func draw(_ items: [Instance], with pipeline: MTLRenderPipelineState, _ encoder: MTLRenderCommandEncoder) {
        guard !items.isEmpty,
              let buffer = device.makeBuffer(bytes: items, length: MemoryLayout<Instance>.stride * items.count) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: items.count)
    }
}

/// A transparent Metal view that redraws every display frame from `makeFrame`.
@MainActor
struct MetalView {
    let makeFrame: (Double) -> RenderFrame

    final class Coordinator { var renderer: Renderer? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeView(_ context: Context) -> MTKView {
        let view = MTKView()
        let renderer = Renderer(view: view, makeFrame: makeFrame)
        context.coordinator.renderer = renderer
        view.delegate = renderer
        #if os(macOS)
        view.layer?.isOpaque = false
        #else
        view.isOpaque = false
        view.backgroundColor = .clear
        #endif
        return view
    }
}

#if os(macOS)
extension MetalView: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView { makeView(context) }
    func updateNSView(_ view: MTKView, context: Context) {}
}
#else
extension MetalView: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView { makeView(context) }
    func updateUIView(_ view: MTKView, context: Context) {}
}
#endif
