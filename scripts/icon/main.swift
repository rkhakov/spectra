// Renders the app icon with the game's own ball shader.
// Built together with App/Shaders.swift and App/Renderer.swift by scripts/make-icon.sh.
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

let iconShader = """
fragment float4 iconBackground(VOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    float2 p = in.board;
    float aa = fwidth(p.x);
    float2 c = p - 0.5;

    float r = length(c - float2(0.06, -0.08));
    float3 col = mix(float3(0.030, 0.016, 0.070), float3(0.003, 0.002, 0.008), smoothstep(0.0, 0.75, r));

    // Faint recessed cells, a hint of the board.
    float2 q = fract(p * 6.0) - 0.5;
    float cell = sdRoundBox(q, float2(0.43), 0.16);
    col *= 1 - 0.45 * (1 - smoothstep(-0.02, 0.02, cell));

    // A spectral glow along the line of balls.
    float along = dot(c, normalize(float2(1, -1)));
    float across = dot(c, normalize(float2(1, 1)));
    col += spectrum(along * 0.85 + 0.58) * exp(-across * across * 26.0) * 0.06;

    if (u.misc.y < 0.5) return float4(col, 1);

    // macOS: draw the rounded tile, its rim and its drop shadow.
    float d = sdRoundBox(c, float2(0.5), 0.225);
    float mask = 1 - smoothstep(-aa, aa, d);
    float rim = 1 - smoothstep(0.0, aa * 2.5, abs(d + aa * 2.0));
    float3 rimColor = spectrum(atan2(c.y, c.x) / 6.28318 + 0.1);
    col += rim * (0.25 * rimColor * rimColor + 0.06);
    float drop = sdRoundBox(c - float2(0, 0.018), float2(0.5), 0.225);
    float shadow = (1 - smoothstep(-0.03, 0.05, drop)) * 0.5;
    return float4(col * mask, mask + shadow * (1 - mask));
}
"""

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let library = try device.makeLibrary(source: shaderSource + iconShader, options: nil)
let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb

func pipeline(_ vertex: String, _ fragment: String, additive: Bool = false) throws -> MTLRenderPipelineState {
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = library.makeFunction(name: vertex)
    d.fragmentFunction = library.makeFunction(name: fragment)
    let a = d.colorAttachments[0]!
    a.pixelFormat = pixelFormat
    a.isBlendingEnabled = true
    a.sourceRGBBlendFactor = .one
    a.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
    a.sourceAlphaBlendFactor = additive ? .zero : .one
    a.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
    return try device.makeRenderPipelineState(descriptor: d)
}

let background = try pipeline("boardVertex", "iconBackground")
let shadow = try pipeline("spriteVertex", "shadowFragment")
let ball = try pipeline("spriteVertex", "ballFragment")
let glow = try pipeline("spriteVertex", "glowFragment", additive: true)

/// Five balls in a diagonal line, red to violet: the goal of the game in spectrum order.
let colors: [SIMD3<Float>] = [[0.92, 0.06, 0.18], [1.00, 0.86, 0.16], [0.22, 0.82, 0.28], [0.18, 0.36, 1.00], [0.70, 0.30, 1.00]]
let radius: Float = 0.097
var halos: [Instance] = []
var shadows: [Instance] = []
var balls: [Instance] = []
for (i, srgb) in colors.enumerated() {
    let x = 0.2 + 0.15 * Float(i)
    let center = SIMD2<Float>(x, 1 - x)
    let linear = SIMD3(pow(srgb.x, 2.2), pow(srgb.y, 2.2), pow(srgb.z, 2.2))
    halos.append(Instance(geom: [center.x, center.y + 0.01, 0.2, 0.2], color: SIMD4(linear * 0.35, 0), params: [0, 1, 2, 0]))
    shadows.append(Instance(geom: [center.x + 0.012, center.y + 0.03, radius * 1.05, radius * 1.05], color: .zero, params: [0, 0.6, 0, 0]))
    balls.append(Instance(geom: [center.x, center.y, radius, radius], color: SIMD4(linear, 0.17 + 0.23 * Float(i)), params: [0, 1, 0, 0]))
}

/// iOS icons are full-bleed and opaque (the system rounds them); macOS icons carry their own tile.
func render(size: Int, mac: Bool) -> CGImage {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: size, height: size, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .shared
    let texture = device.makeTexture(descriptor: desc)!
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store

    // Apple's macOS grid: an 824-pixel tile centered in 1024.
    let inset: Float = mac ? 100 / 1024 : 0
    let span = 1 / (1 - 2 * inset)
    var uniforms = Uniforms(view: [-inset * span, -inset * span, span, span])
    uniforms.misc = [4.2, mac ? 1 : 0, 0, 0]

    let commands = queue.makeCommandBuffer()!
    let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
    encoder.setRenderPipelineState(background)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    for (items, state) in [(halos, glow), (shadows, shadow), (balls, ball)] {
        let buffer = device.makeBuffer(bytes: items, length: MemoryLayout<Instance>.stride * items.count)!
        encoder.setRenderPipelineState(state)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: items.count)
    }
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()

    var bytes = [UInt8](repeating: 0, count: size * size * 4)
    texture.getBytes(&bytes, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
    let alpha: CGImageAlphaInfo = mac ? .premultipliedFirst : .noneSkipFirst
    let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | alpha.rawValue)
    let context = CGContext(data: &bytes, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue)!
    return context.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest), "could not write \(url.path)")
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
write(render(size: 1024, mac: false), to: out.appendingPathComponent("icon-ios.png"))
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        write(render(size: points * scale, mac: true), to: out.appendingPathComponent("icon-mac-\(points)@\(scale)x.png"))
    }
}
print("Wrote icons to \(out.path)")
