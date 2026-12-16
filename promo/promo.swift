// The 30 s Spectra trailer, rendered in-engine. The board, balls, path glow and sparks are
// drawn frame by frame by the game's own Metal shaders (App/Shaders.swift) from its own
// BoardScene and Game, on synthetic time, through a free 2D camera (Uniforms.view).
// Window footage comes from promo/build/ui-take.mov, a real capture of the same game.
//
//   promo/make-promo.sh                               # builds promo/build/promo
//   promo/build/promo                                 # promo/spectra-promo.mp4 (~6 Mbit/s)
//   promo/build/promo --github                        # promo/build/spectra-promo-github.mp4 (< 10 MB)
//   promo/build/promo --grab <dir> <t>...             # PNG frames rendered at exact times
//   promo/build/promo --grab-mp4 <mp4> <dir> <t>...   # PNG frames decoded from an encoded file
//   promo/build/promo --info <file>                   # duration, frames, codecs, bitrates
//   Add --audio <wav> to use another soundtrack (default promo/build/music.wav).
import AVFoundation
import AppKit
import CoreText
import Metal

let promoDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let rootDir = promoDir.deletingLastPathComponent()
let buildDir = promoDir.appendingPathComponent("build")

let W = 1920, H = 1080
let fps = 30.0
let frameTotal = 900
/// Motion-blur exposure, in frames.
let shutter = 0.5
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

// MARK: - Easing

func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
func progress(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp01((t - a) / (b - a)) }
func lerp(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }
func lerp(_ a: CGRect, _ b: CGRect, _ p: Double) -> CGRect {
    CGRect(x: lerp(a.minX, b.minX, p), y: lerp(a.minY, b.minY, p), width: lerp(a.width, b.width, p), height: lerp(a.height, b.height, p))
}
/// Smootherstep: zero speed and acceleration at both ends.
func smooth(_ x: Double) -> Double { let x = clamp01(x); return x * x * x * (x * (6 * x - 15) + 10) }
func easeIn(_ x: Double) -> Double { let x = clamp01(x); return x * x * x }
func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp01(x), 3) }
/// Quintic in-out, for whip-pans: slow start, a rush, a soft landing.
func whip(_ x: Double) -> Double { let x = clamp01(x); return x < 0.5 ? 16 * pow(x, 5) : 1 - pow(-2 * x + 2, 5) / 2 }
/// The game's pop-in spring (BoardScene: scale = 1 − e^(−7a)·cos(11a)).
func spring(_ a: Double) -> Double { a <= 0 ? 0 : 1 - exp(-7 * a) * cos(11 * a) }

func scaled(_ r: CGRect, _ k: Double) -> CGRect { r.insetBy(dx: r.width * (1 - k) / 2, dy: r.height * (1 - k) / 2) }

extension BallColor {
    var cg: CGColor { CGColor(srgbRed: CGFloat(srgb.x), green: CGFloat(srgb.y), blue: CGFloat(srgb.z), alpha: 1) }
}

// MARK: - Game time

/// Video time → game time. One slow-motion stretch on the first burst; elsewhere 1:1.
enum Clock {
    static func speed(_ v: Double) -> Double {
        if v < 2.0 { return 1 }
        if v < 2.15 { return 1 - 0.72 * smooth((v - 2.0) / 0.15) }
        if v < 2.85 { return 0.28 }
        if v < 3.25 { return 0.28 + 0.72 * smooth((v - 2.85) / 0.4) }
        return 1
    }
    static let step = 1.0 / 2400
    static let table: [Double] = {
        var g = [0.0]
        var acc = 0.0
        for i in 0..<Int(32 / step) {
            let v = Double(i) * step
            acc += 0.5 * (speed(v) + speed(v + step)) * step
            g.append(acc)
        }
        return g
    }()
    static func game(_ v: Double) -> Double {
        guard v > 0 else { return v }
        let x = v / step
        let i = min(Int(x), table.count - 2)
        return table[i] + (table[i + 1] - table[i]) * (x - Double(i))
    }
}

// MARK: - Camera

/// A view of the board: center and height in board units, always 16:9.
struct Cam {
    var cx, cy, h: Double
    init(_ cx: Double, _ cy: Double, _ h: Double) { (self.cx, self.cy, self.h) = (cx, cy, h) }
    var unit: Double { Double(H) / h }
    var view: SIMD4<Float> {
        let w = h * Double(W) / Double(H)
        return [Float(cx - w / 2), Float(cy - h / 2), Float(w), Float(h)]
    }
    func screen(_ b: SIMD2<Float>) -> CGPoint {
        CGPoint(x: Double(W) / 2 + (Double(b.x) - cx) * unit, y: Double(H) / 2 + (Double(b.y) - cy) * unit)
    }
    func board(_ p: CGPoint) -> SIMD2<Double> { [cx + (p.x - Double(W) / 2) / unit, cy + (p.y - Double(H) / 2) / unit] }

    /// Zooms move about the point that stays put on screen; pans move straight.
    static func mix(_ a: Cam, _ b: Cam, _ p: Double) -> Cam {
        let r = log(b.h / a.h)
        guard abs(r) > 0.15 else { return Cam(lerp(a.cx, b.cx, p), lerp(a.cy, b.cy, p), lerp(a.h, b.h, p)) }
        let h = a.h * exp(r * p)
        let k = (h - a.h) / (b.h - a.h)
        return Cam(lerp(a.cx, b.cx, k), lerp(a.cy, b.cy, k), h)
    }
}

enum Move { case smooth, whip }

/// Full board on the right two thirds, text space on the left.
let fullBoard = Cam(1.761, 4.5, 10.2)

let camKeys: [(t: Double, cam: Cam, move: Move)] = [
    (0.00, Cam(1.80, 5.60, 7.6), .smooth),  // over the yellow row, board right of the words
    (2.00, Cam(1.95, 5.50, 7.2), .smooth),  // drifting in until the burst
    (3.40, fullBoard, .smooth),  // pull back in slow motion
    (3.98, Cam(1.70, 4.52, 10.0), .smooth),
    (4.40, Cam(0.55, 1.55, 6.2), .whip),  // whip to the blue ball
    (5.60, Cam(0.00, 4.15, 9.4), .smooth),  // open up as the path grows
    (6.00, Cam(0.00, 4.15, 9.4), .smooth),
    (6.45, Cam(0.15, 4.45, 9.2), .smooth),  // lean after the ball
    (7.20, fullBoard, .smooth),  // see the three new balls
    (7.98, Cam(1.80, 4.60, 10.0), .smooth),
    (8.40, Cam(1.00, 9.15, 4.6), .whip),  // whip down to row 8
    (9.60, Cam(3.50, 9.25, 5.0), .smooth),  // track along it
    (10.0, Cam(3.55, 9.20, 5.1), .smooth),
    (11.2, Cam(3.60, 9.10, 6.0), .smooth),
    (11.95, Cam(3.70, 9.05, 6.1), .smooth),
    (12.55, Cam(7.05, 7.25, 1.55), .smooth),  // push into the violet glass
    (13.55, Cam(6.30, 6.95, 1.6), .smooth),
    (13.95, Cam(3.05, 5.60, 1.6), .whip),  // macro whip to the green ball
    (15.25, Cam(3.15, 5.55, 1.5), .smooth),
]

/// The window recording: 1160×1560 px, with the board at this origin and scale.
let recordingSize = CGSize(width: 1160, height: 1560)
let recordingBoardOrigin = CGPoint(x: 144.5, y: 463.5)
let recordingUnit = 96.67

/// The recording below this row is empty backdrop; the card shows only the part above it.
let recordingCrop = 1420.0
let cardRestA = CGRect(x: 900, y: 40, width: 1160 * 1000 / recordingCrop, height: 1000)
let cardRestB = CGRect(x: 800, y: 185, width: 580, height: 580 * recordingCrop / 1160)
let phoneRest = CGRect(x: 1430, y: 146, width: 378, height: 788)

/// Everything on screen leaves upward together before the ball letters.
func exitOffset(_ v: Double) -> Double { 1300 * easeIn(progress(v, 22.6, 23.0)) }

func cardRect(_ v: Double) -> CGRect {
    var r: CGRect
    if v < 20 {
        r = scaled(cardRestA, 1 + 0.015 * smooth((v - 16) / 4))
    } else {
        r = lerp(scaled(cardRestA, 1.015), cardRestB, smooth((v - 20) / 0.8))
        r = scaled(r, 1 + 0.012 * smooth((v - 20.8) / 2))
    }
    r.origin.y -= exitOffset(v)
    return r
}

func phoneRect(_ v: Double) -> CGRect {
    var r = phoneRest
    r.origin.y += 1000 * (1 - easeOut(progress(v, 20.4, 21.15))) - exitOffset(v - 0.05)
    return r
}

/// The camera that puts the in-engine board exactly onto the board in the window card.
func cardCam(_ v: Double) -> Cam {
    let r = cardRect(v)
    let s = r.width / recordingSize.width
    let unit = recordingUnit * s
    let ox = r.minX + recordingBoardOrigin.x * s, oy = r.minY + recordingBoardOrigin.y * s
    return Cam((Double(W) / 2 - ox) / unit, (Double(H) / 2 - oy) / unit, Double(H) / unit)
}

func camera(_ v: Double) -> Cam {
    if v >= 16 { return cardCam(v) }
    let keys = camKeys + [(16.0, cardCam(16), .smooth)]
    guard v > keys[0].t else { return keys[0].cam }
    for i in 1..<keys.count where v < keys[i].t {
        let a = keys[i - 1], b = keys[i]
        let p = (v - a.t) / (b.t - a.t)
        return Cam.mix(a.cam, b.cam, b.move == .whip ? whip(p) : smooth(p))
    }
    return keys.last!.cam
}

/// Where the recording plays inside the card.
func movieTime(_ v: Double) -> Double { v < 18 ? 13.8 + (v - 16) : 20.6 + (v - 18) }

// MARK: - The scripted game

func cell(_ row: Int, _ col: Int) -> Cell { Cell(row: row, col: col) }

let openingRows = [
    ".B.V..C.B",
    "P..R.G...",
    ".CY..V.R.",
    "V..Y..B.P",
    "..YY.YYY.",
    "RB.G.Y.C.",
    "..V..PY.R",
    "C...Y..V.",
    "GGG.GGG..",
]

func openingGame() -> Game {
    let colors: [Character: BallColor] = ["R": .red, "Y": .yellow, "G": .green, "C": .cyan, "B": .blue, "V": .violet, "P": .pearl]
    let board = openingRows.flatMap { $0.map { colors[$0] } }
    return Game(board: board, preview: [.pearl, .violet, .cyan], seed: 9)
}

struct Popup {
    let at: Double  // game time
    let points: Int
    let center: SIMD2<Float>
    let color: BallColor
}

/// Plays the scripted moves on a BoardScene at fixed video times, the way GameModel does.
@MainActor
final class BoardTrack {
    let scene = BoardScene()
    var game = openingGame()
    var afterSecondMove: Game?
    var popups: [Popup] = []
    var path: [Cell] = []
    private var events: [(v: Double, run: (BoardTrack, Double) -> Void)] = []
    private var next = 0

    init() {
        func move(_ from: Cell, _ to: Cell, expect clear: Int?) -> (BoardTrack, Double) -> Void {
            { track, g in
                track.scene.setHover(nil, path: [])
                guard let turn = track.game.move(from: from, to: to) else { fatalError("illegal move \(from) → \(to)") }
                if let clear { precondition(turn.moveClear?.points == clear, "move \(from) → \(to) scored \(turn.moveClear?.points ?? 0)") }
                let timeline = track.scene.play(turn, preview: track.game.preview, at: g)
                for (at, clear) in timeline.clears {
                    let sum = clear.balls.reduce(SIMD2<Float>.zero) { $0 + BoardScene.center($1.cell) }
                    track.popups.append(Popup(at: at + 0.14, points: clear.points, center: sum / Float(clear.balls.count), color: clear.balls[0].color))
                }
            }
        }
        events = [
            (0, { t, g in t.scene.reset(to: t.game, appearing: false, at: g) }),
            (0.02, { t, g in t.scene.select(cell(7, 4), at: g) }),
            (0.98, { t, g in t.scene.setHover(cell(4, 4), path: t.game.path(from: cell(7, 4), to: cell(4, 4))!) }),
            (1.72, move(cell(7, 4), cell(4, 4), expect: 17)),  // burst at 1.72 + 0.16 + 0.12 = 2.0
            (4.30, { t, g in
                t.scene.select(cell(0, 1), at: g)
                t.path = t.game.path(from: cell(0, 1), to: cell(6, 0))!
                precondition(t.path.count == 16, "blue path has \(t.path.count) cells")
            }),
            (4.50, { t, _ in t.scene.setHover(t.path[3], path: Array(t.path[..<4])) }),
            (4.75, { t, _ in t.scene.setHover(t.path[7], path: Array(t.path[..<8])) }),
            (5.00, { t, _ in t.scene.setHover(t.path[11], path: Array(t.path[..<12])) }),
            (5.25, { t, _ in t.scene.setHover(t.path[15], path: t.path) }),
            (6.00, { t, g in
                move(cell(0, 1), cell(6, 0), expect: nil)(t, g)  // 0.5 s: lands 6.5, spawns 6.53/6.61/6.69
                t.afterSecondMove = t.game
            }),
            (8.60, { t, g in t.scene.select(cell(5, 3), at: g) }),
            (9.20, { t, g in t.scene.setHover(cell(8, 3), path: t.game.path(from: cell(5, 3), to: cell(8, 3))!) }),
            (9.72, move(cell(5, 3), cell(8, 3), expect: 21)),  // burst at 10.0
            // Mid-whip, back to the board the window recording starts from: green selected.
            (13.75, { t, g in
                t.game = t.afterSecondMove!
                t.scene.reset(to: t.game, appearing: false, at: g)
                t.scene.setHover(nil, path: [])
            }),
            // Selected 0.487 s before movie 13.8 (as in the recording), minus 3 hop periods.
            (15.513 - .pi / 2, { t, g in t.scene.select(cell(5, 3), at: g) }),
            (16.038, { t, _ in t.scene.setHover(cell(8, 3), path: t.game.path(from: cell(5, 3), to: cell(8, 3))!) }),
        ]
    }

    func frame(at v: Double) -> RenderFrame {
        while next < events.count, events[next].v <= v {
            events[next].run(self, Clock.game(events[next].v))
            next += 1
        }
        let g = Clock.game(v)
        var frame = scene.boardFrame(at: g)
        frame.uniforms.misc.x = Float(g)
        frame.uniforms.view = camera(v).view
        return frame
    }
}

/// Ball moves, for motion blur on the moving ball.
let moveWindows: [(Double, Double)] = [(1.72, 1.88), (6.0, 6.5), (9.72, 9.88)]

// MARK: - SPECTRA in glass balls

let dotFont: [(BallColor, [String])] = [
    (.red, [".###.", "#...#", "#....", ".###.", "....#", "#...#", ".###."]),
    (.yellow, ["####.", "#...#", "#...#", "####.", "#....", "#....", "#...."]),
    (.green, ["#####", "#....", "#....", "####.", "#....", "#....", "#####"]),
    (.cyan, [".###.", "#...#", "#....", "#....", "#....", "#...#", ".###."]),
    (.blue, ["#####", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.."]),
    (.violet, ["####.", "#...#", "#...#", "####.", "#.#..", "#..#.", "#...#"]),
    (.pearl, [".###.", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"]),
]

let letterStart = 23.0
let letterStep = 0.25
let letterBurst = 26.0

struct Dot {
    let p: SIMD2<Float>
    let color: BallColor
    let letter: Int
    let order: Int
    let seed: Float
}

struct Spark {
    let origin, velocity: SIMD2<Float>
    let color: SIMD3<Float>
    let born, life: Double
    let size, kind: Float
}

struct Letters {
    let dots: [Dot]
    let sparks: [Spark]

    init() {
        var rng = SplitMix64(seed: 26)
        var dots: [Dot] = []
        for (i, (color, rows)) in dotFont.enumerated() {
            var order = 0
            for (r, row) in rows.enumerated() {
                for (c, ch) in row.enumerated() where ch == "#" {
                    dots.append(Dot(p: [Float(i * 6 + c) + 0.5, Float(r) + 0.5], color: color, letter: i, order: order,
                                    seed: .random(in: 0...1, using: &rng)))
                    order += 1
                }
            }
        }
        // BoardScene.pop: radial sparks, a shock ring and a flash per ball, all at the same instant.
        var sparks: [Spark] = []
        for d in dots {
            let c = d.color.linear
            for _ in 0..<18 {
                let angle = Float.random(in: 0..<(2 * .pi), using: &rng)
                let speed = Float.random(in: 1.0...3.8, using: &rng)
                sparks.append(Spark(origin: d.p, velocity: [cos(angle) * speed, sin(angle) * speed], color: c * 2.4,
                                    born: letterBurst, life: .random(in: 0.5...1.0, using: &rng),
                                    size: .random(in: 0.06...0.15, using: &rng), kind: 0))
            }
            sparks.append(Spark(origin: d.p, velocity: .zero, color: c * 1.2, born: letterBurst, life: 0.45, size: 0, kind: 1))
            sparks.append(Spark(origin: d.p, velocity: .zero, color: c * 1.2, born: letterBurst - 0.04, life: 0.3, size: 1, kind: 2))
        }
        self.dots = dots
        self.sparks = sparks
    }

    func frame(at v: Double) -> RenderFrame {
        let width = 46 - 1.5 * smooth(progress(v, 23, 26)) - 2.5 * smooth(progress(v, 25.9, 27.4))
        let height = width * Double(H) / Double(W)
        let center = SIMD2<Double>(20.5, 3.5 + 40 / (Double(W) / width))
        var frame = RenderFrame(uniforms: Uniforms(view: [Float(center.x - width / 2), Float(center.y - height / 2), Float(width), Float(height)]))
        frame.uniforms.misc.x = Float(v)
        let dies = letterBurst - 0.12
        for d in dots {
            let a = v - (letterStart + letterStep * Double(d.letter) + 0.012 * Double(d.order))
            guard a > 0 else { continue }
            var scale = Float(spring(a))
            // Hover: each letter bobs on its own phase; a sheen sweeps across before the burst.
            var p = d.p
            p.y += Float(0.12 * sin(2 * .pi * 0.55 * (v - 23) + Double(d.letter) * 0.8) * smooth(progress(a, 0.2, 0.8)))
            let sweep = -6 + 56 * progress(v, 24.6, 25.8)
            var glow = Float(0.45 * exp(-pow(Double(d.p.x) - sweep, 2) / 10))
            if v > dies {
                let x = Float(v - dies)
                if x >= 0.28 { continue }
                if x < 0.12 {
                    scale *= 1 + 0.28 * x / 0.12
                    glow = x / 0.12
                } else {
                    let k = (x - 0.12) / 0.16
                    scale *= 1.28 * (1 - k * k)
                    glow = 1
                }
            }
            let r = BoardScene.radius * scale
            frame.shadows.append(Instance(geom: [p.x + 0.07, p.y + 0.12, r * 1.05, r * 1.05], color: .zero, params: [0, 0.4 * min(1, scale), 0, 0]))
            frame.halos.append(Instance(geom: [p.x + 0.04, p.y + 0.08, 0.75 * scale, 0.75 * scale],
                                        color: SIMD4(d.color.linear * 0.3, 0), params: [0, min(1, scale), 2, 0]))
            frame.balls.append(Instance(geom: [p.x, p.y, r, r], color: SIMD4(d.color.linear, d.seed), params: [glow, 1, 0, 0]))
        }
        for s in sparks where v >= s.born && v - s.born < s.life {
            let x = Float(v - s.born)
            let k = x / Float(s.life)
            let fade = (1 - k) * (1 - k)
            switch s.kind {
            case 0:
                let p = s.origin + s.velocity * x * (1 - 0.45 * k) + SIMD2(0, 1.6) * x * x
                let size = s.size * (1 - 0.5 * k)
                frame.sparks.append(Instance(geom: [p.x, p.y, size, size], color: SIMD4(s.color, 0), params: [0, fade, 0, 0]))
            case 1:
                let size = 0.35 + 1.1 * (1 - (1 - k) * (1 - k))
                frame.sparks.append(Instance(geom: [s.origin.x, s.origin.y, size, size], color: SIMD4(s.color, 0), params: [0, fade * 0.8, 1, 0]))
            default:
                frame.sparks.append(Instance(geom: [s.origin.x, s.origin.y, 0.9, 0.9], color: SIMD4(s.color, 0), params: [0, fade, 2, 0]))
            }
        }
        return frame
    }
}

// MARK: - GPU

let promoShaders = """
fragment float4 backdropFragment(VOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    // ContentView's Backdrop: a slowly drifting 3×3 mesh of deep violet, navy and teal.
    float2 p = in.board;
    float t = u.misc.x;
    float2 pts[9] = {
        float2(0, 0), float2(0.5 + 0.1 * sin(t * 0.13), 0), float2(1, 0),
        float2(0, 0.5 + 0.1 * cos(t * 0.11)), float2(0.5 + 0.15 * sin(t * 0.21), 0.5 + 0.12 * cos(t * 0.17)), float2(1, 0.5 + 0.1 * sin(t * 0.09)),
        float2(0, 1), float2(0.5 + 0.1 * cos(t * 0.15), 1), float2(1, 1) };
    float3 cols[9] = {
        float3(0.10, 0.04, 0.20), float3(0.03, 0.03, 0.08), float3(0.14, 0.03, 0.14),
        float3(0.02, 0.08, 0.14), float3(0.03, 0.02, 0.07), float3(0.04, 0.03, 0.10),
        float3(0.01, 0.10, 0.11), float3(0.06, 0.03, 0.14), float3(0.12, 0.03, 0.10) };
    float3 c = 0;
    float ws = 0;
    for (int i = 0; i < 9; i++) {
        float2 d = (p - pts[i]) * float2(1.25, 1.0);
        float w = exp(-dot(d, d) * 7.0);
        c += cols[i] * w;
        ws += w;
    }
    c = c / ws * 1.15;
    // Static dither against banding in the dark gradient.
    float n = hash31(float3(floor(in.pos.xy), 3.1)) + hash31(float3(floor(in.pos.yx) + 11.0, 7.7)) - 1.0;
    c = max(c + n / 255.0, 0.0);
    return float4(pow(c, float3(2.2)), 1);
}

struct ImageU { float4 rect; float4 params; float4 color; float4 viewport; float4 uv; };
struct IOut { float4 pos [[position]]; float2 local; };

vertex IOut imageVertex(uint vid [[vertex_id]], constant ImageU& u [[buffer(0)]]) {
    float2 c = kQuad[vid] * 0.5 + 0.5;
    float2 corner = float2(c.x, 1 - c.y);
    float2 px = u.rect.xy + corner * u.rect.zw;
    IOut o;
    o.pos = float4(px.x / u.viewport.x * 2 - 1, 1 - px.y / u.viewport.y * 2, 0, 1);
    o.local = corner * u.rect.zw;
    return o;
}

// params: alpha, corner radius (px), kind (0 image, 1 soft shadow, 2 phone body), softness (px)
fragment float4 imageFragment(IOut in [[stage_in]], constant ImageU& u [[buffer(0)]],
                              texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
    float2 size = u.rect.zw;
    float2 q = in.local - size * 0.5;
    float alpha = u.params.x, radius = u.params.y, kind = u.params.z, soft = u.params.w;
    if (kind < 0.5) {
        float d = sdRoundBox(q, size * 0.5, radius);
        float m = 1 - smoothstep(-0.7, 0.7, d);
        return tex.sample(s, mix(u.uv.xy, u.uv.zw, in.local / size)) * (m * alpha);
    }
    if (kind < 1.5) {
        float d = sdRoundBox(q, size * 0.5 - soft, max(radius, 1.0));
        return float4(0, 0, 0, (1 - smoothstep(-soft, soft, d)) * alpha);
    }
    float d = sdRoundBox(q, size * 0.5, radius);
    float m = 1 - smoothstep(-0.7, 0.7, d);
    float rim = 1 - smoothstep(0.0, 2.0, abs(d + 1.6));
    float inner = 1 - smoothstep(0.0, 1.5, abs(d + 6.0));
    float sheen = 0.5 + 0.5 * (-q.x / size.x + -q.y / size.y);
    float3 col = u.color.rgb * (0.8 + 0.4 * sheen) + rim * float3(0.30, 0.30, 0.36) + inner * float3(0.02, 0.02, 0.03);
    return float4(col * m * alpha, m * alpha);
}

struct QOut { float4 pos [[position]]; };
vertex QOut quadVertex(uint vid [[vertex_id]]) { QOut o; o.pos = float4(kQuad[vid], 0, 1); return o; }
fragment float4 accumFragment(QOut in [[stage_in]], texture2d<float> tex [[texture(0)]], constant float& w [[buffer(0)]]) {
    return tex.read(uint2(in.pos.xy)) * w;
}
"""

struct ImageU {
    var rect: SIMD4<Float>
    var params: SIMD4<Float>
    var color: SIMD4<Float> = .zero
    var viewport: SIMD4<Float> = [Float(W), Float(H), 0, 0]
    var uv: SIMD4<Float> = [0, 0, 1, 1]
}

struct ImageDraw {
    enum Kind: Float { case image = 0, shadow = 1, body = 2 }
    var tex: MTLTexture?
    var rect: CGRect
    var alpha: Double
    var radius: Double
    var kind = Kind.image
    var soft = 0.0
    var color: SIMD3<Float> = .zero
    /// The part of the texture to show: u0, v0, u1, v1.
    var uv: SIMD4<Float> = [0, 0, 1, 1]
}

struct Layer {
    var frame: RenderFrame
    var alpha = 1.0
}

/// Everything Metal draws for one instant: backdrop, then images, then board-unit layers.
struct Shot {
    var time: Double
    var images: [ImageDraw] = []
    var layers: [Layer] = []
}

@MainActor
final class GPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let board, shadow, ball, glow, backdrop, image, accumulate, resolve: MTLRenderPipelineState
    let sampler: MTLSamplerState
    let out, sample, layer, accum, blank: MTLTexture

    init() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { fatalError("no Metal device") }
        self.device = device
        self.queue = queue
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: shaderSource + promoShaders, options: nil) } catch { fatalError("shaders: \(error)") }
        enum Blend { case none, over, add }
        func pipeline(_ vertex: String, _ fragment: String, _ blend: Blend = .over, format: MTLPixelFormat = .bgra8Unorm_srgb) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let a = d.colorAttachments[0]!
            a.pixelFormat = format
            a.isBlendingEnabled = blend != .none
            a.sourceRGBBlendFactor = .one
            a.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            a.sourceAlphaBlendFactor = blend == .add ? .zero : .one
            a.destinationAlphaBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            do { return try device.makeRenderPipelineState(descriptor: d) } catch { fatalError("pipeline \(fragment): \(error)") }
        }
        board = pipeline("boardVertex", "boardFragment")
        shadow = pipeline("spriteVertex", "shadowFragment")
        ball = pipeline("spriteVertex", "ballFragment")
        glow = pipeline("spriteVertex", "glowFragment", .add)
        backdrop = pipeline("boardVertex", "backdropFragment", .none)
        image = pipeline("imageVertex", "imageFragment")
        let acc = MTLRenderPipelineDescriptor()
        acc.vertexFunction = library.makeFunction(name: "quadVertex")
        acc.fragmentFunction = library.makeFunction(name: "accumFragment")
        acc.colorAttachments[0].pixelFormat = .rgba16Float
        acc.colorAttachments[0].isBlendingEnabled = true
        acc.colorAttachments[0].sourceRGBBlendFactor = .one
        acc.colorAttachments[0].destinationRGBBlendFactor = .one
        acc.colorAttachments[0].sourceAlphaBlendFactor = .one
        acc.colorAttachments[0].destinationAlphaBlendFactor = .one
        accumulate = try! device.makeRenderPipelineState(descriptor: acc)
        resolve = pipeline("quadVertex", "accumFragment", .none)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        sampler = device.makeSamplerState(descriptor: sd)!

        func target(_ format: MTLPixelFormat, shared: Bool = false) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: W, height: H, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = shared ? .shared : .private
            return device.makeTexture(descriptor: d)!
        }
        out = target(.bgra8Unorm_srgb, shared: true)
        sample = target(.bgra8Unorm_srgb)
        layer = target(.bgra8Unorm_srgb)
        accum = target(.rgba16Float)
        let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        blank = device.makeTexture(descriptor: bd)!
    }

    /// A mipmapped sRGB texture with premultiplied alpha.
    func texture(_ img: CGImage) -> MTLTexture {
        let w = img.width, h = img.height
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .shared
        let t = device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ctx.data!, bytesPerRow: w * 4)
        let cb = queue.makeCommandBuffer()!
        let blit = cb.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: t)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return t
    }

    private func pass(_ texture: MTLTexture, clear: Bool) -> MTLRenderPassDescriptor {
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = texture
        p.colorAttachments[0].loadAction = clear ? .clear : .load
        p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        p.colorAttachments[0].storeAction = .store
        return p
    }

    /// Renders the shots (sub-frame samples of one frame) and averages them into `out`.
    func render(_ shots: [Shot]) {
        let cb = queue.makeCommandBuffer()!
        for (j, shot) in shots.enumerated() {
            let target = shots.count == 1 ? out : sample
            encode(shot, into: target, cb)
            guard shots.count > 1 else { continue }
            let e = cb.makeRenderCommandEncoder(descriptor: pass(accum, clear: j == 0))!
            e.setRenderPipelineState(accumulate)
            e.setFragmentTexture(sample, index: 0)
            var w = 1 / Float(shots.count)
            e.setFragmentBytes(&w, length: 4, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            e.endEncoding()
        }
        if shots.count > 1 {
            let e = cb.makeRenderCommandEncoder(descriptor: pass(out, clear: true))!
            e.setRenderPipelineState(resolve)
            e.setFragmentTexture(accum, index: 0)
            var w: Float = 1
            e.setFragmentBytes(&w, length: 4, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            e.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
    }

    private func encode(_ shot: Shot, into target: MTLTexture, _ cb: MTLCommandBuffer) {
        var e = cb.makeRenderCommandEncoder(descriptor: pass(target, clear: true))!
        var u = Uniforms(view: [0, 0, 1, 1])
        u.misc.x = Float(shot.time + 40)
        e.setRenderPipelineState(backdrop)
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        for img in shot.images { draw(img, e) }
        for l in shot.layers where l.alpha > 0.001 {
            if l.alpha > 0.999 {
                draw(l.frame, e)
                continue
            }
            e.endEncoding()
            let le = cb.makeRenderCommandEncoder(descriptor: pass(layer, clear: true))!
            draw(l.frame, le)
            le.endEncoding()
            e = cb.makeRenderCommandEncoder(descriptor: pass(target, clear: false))!
            draw(ImageDraw(tex: layer, rect: CGRect(x: 0, y: 0, width: W, height: H), alpha: l.alpha, radius: 0), e)
        }
        e.endEncoding()
    }

    private func draw(_ img: ImageDraw, _ e: MTLRenderCommandEncoder) {
        guard img.alpha > 0.001 else { return }
        var u = ImageU(rect: [Float(img.rect.minX), Float(img.rect.minY), Float(img.rect.width), Float(img.rect.height)],
                       params: [Float(img.alpha), Float(img.radius), img.kind.rawValue, Float(img.soft)],
                       color: SIMD4(img.color, 1), uv: img.uv)
        e.setRenderPipelineState(image)
        e.setVertexBytes(&u, length: MemoryLayout<ImageU>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<ImageU>.stride, index: 0)
        e.setFragmentTexture(img.tex ?? blank, index: 0)
        e.setFragmentSamplerState(sampler, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    /// Same passes as the app's Renderer.draw.
    private func draw(_ frame: RenderFrame, _ e: MTLRenderCommandEncoder) {
        var uniforms = frame.uniforms
        e.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        e.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        if var glowCells = frame.pathGlow {
            e.setRenderPipelineState(board)
            e.setFragmentBytes(&glowCells, length: MemoryLayout<Float>.stride * glowCells.count, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        for (items, state) in [(frame.shadows, shadow), (frame.halos, glow), (frame.balls, ball), (frame.sparks, glow)] where !items.isEmpty {
            let buffer = device.makeBuffer(bytes: items, length: MemoryLayout<Instance>.stride * items.count)!
            e.setRenderPipelineState(state)
            e.setVertexBuffer(buffer, offset: 0, index: 0)
            e.setFragmentBuffer(buffer, offset: 0, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: items.count)
        }
    }
}

// MARK: - Kinetic type

func roundedBlack(_ size: CGFloat) -> CTFont {
    let base = NSFont.systemFont(ofSize: size, weight: .black)
    let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    return font as CTFont
}

struct Shaped {
    var glyphs: [CGPath] = []
    var width: CGFloat = 0
}

/// Glyph outlines in y-down coordinates, baseline at y = 0.
func shape(_ text: String, size: CGFloat, tracking: CGFloat = 0) -> Shaped {
    let attr = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): roundedBlack(size),
        NSAttributedString.Key(kCTKernAttributeName as String): tracking,
    ])
    let line = CTLineCreateWithAttributedString(attr)
    var out = Shaped(width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - (text.isEmpty ? 0 : tracking))
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let n = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: n)
        var positions = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &positions)
        let attrs = CTRunGetAttributes(run) as NSDictionary
        let font = attrs[kCTFontAttributeName as String] as! CTFont
        for i in 0..<n {
            var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: positions[i].x, ty: -positions[i].y)
            if let p = CTFontCreatePathForGlyph(font, glyphs[i], &t), !p.boundingBoxOfPath.isEmpty { out.glyphs.append(p) }
        }
    }
    return out
}

/// The largest size up to `size` at which every text fits `maxWidth`.
func fit(_ texts: [String], _ size: CGFloat, _ maxWidth: CGFloat, tracking: CGFloat = 0) -> CGFloat {
    var s = size
    while s > 20, texts.contains(where: { shape($0, size: s, tracking: tracking * s).width > maxWidth }) { s -= 1 }
    return s
}

enum Fill { case white(CGFloat), spectral(CGFloat, CGFloat) }

struct Glyph {
    let path: CGPath
    let center: CGPoint
    let enter: Double
    let fill: Fill
    let baseline: CGFloat
}

/// A group of glyphs that pops in with the game's spring; at `leave` each line rises and fades, one after another.
struct Block {
    var glyphs: [Glyph]
    var size: CGFloat
    var glow: CGColor
    var leave = Double.infinity
    var cut = Double.infinity
}

struct Word {
    let text: String
    let enter: Double
    var spectral = false
    init(_ text: String, _ enter: Double, spectral: Bool = false) { (self.text, self.enter, self.spectral) = (text, enter, spectral) }
}

enum Align { case left, center }

/// One line of words, each popping in at its own time, glyph by glyph.
func line(_ words: [Word], size: CGFloat, x: CGFloat, baseline: CGFloat, align: Align = .left,
          stagger: Double = 0.03, white: CGFloat = 1, tracking: CGFloat = 0) -> [Glyph] {
    let space = shape("a a", size: size).width - shape("aa", size: size).width
    let shapes = words.map { shape($0.text, size: size, tracking: tracking * size) }
    let total = shapes.map(\.width).reduce(0, +) + space * CGFloat(words.count - 1)
    var pen = align == .left ? x : x - total / 2
    var out: [Glyph] = []
    for (word, s) in zip(words, shapes) {
        let fill: Fill = word.spectral ? .spectral(pen, pen + s.width) : .white(white)
        for (i, g) in s.glyphs.enumerated() {
            var t = CGAffineTransform(translationX: pen, y: baseline)
            let p = g.copy(using: &t)!
            let b = p.boundingBoxOfPath
            out.append(Glyph(path: p, center: CGPoint(x: b.midX, y: b.midY), enter: word.enter + stagger * Double(i), fill: fill,
                             baseline: baseline))
        }
        pen += s.width + space
    }
    return out
}

let spectralGradient = CGGradient(colorsSpace: srgb, colors: [BallColor.red, .yellow, .green, .cyan, .blue, .violet].map(\.cg) as CFArray, locations: nil)!

/// Draws glyphs white (or spectral) with a two-layer glow, like the app's PopupLabel shadows.
func drawGlyphs(_ ctx: CGContext, _ items: [(CGPath, CGFloat, Fill)], glow: CGColor, size: CGFloat) {
    guard !items.isEmpty else { return }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: size * 0.5, color: glow.copy(alpha: 0.6)!)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(ctx, items)
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: size * 0.14, color: glow.copy(alpha: 0.95)!)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(ctx, items)
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

private func fill(_ ctx: CGContext, _ items: [(CGPath, CGFloat, Fill)]) {
    for (p, a, fill) in items {
        switch fill {
        case .white(let w):
            ctx.setFillColor(gray: 1, alpha: a * w)
            ctx.addPath(p)
            ctx.fillPath()
        case .spectral(let x0, let x1):
            ctx.saveGState()
            ctx.addPath(p)
            ctx.clip()
            ctx.setAlpha(a)
            ctx.drawLinearGradient(spectralGradient, start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
        }
    }
}

func draw(_ b: Block, _ ctx: CGContext, _ v: Double) {
    guard v < b.cut else { return }
    let rows = Array(Set(b.glyphs.map(\.baseline))).sorted()
    var items: [(CGPath, CGFloat, Fill)] = []
    for g in b.glyphs {
        let a = v - g.enter
        guard a > 0 else { continue }
        let s = spring(a)
        var alpha = clamp01(a / 0.07)
        // Exit: the line rises ~40 px and fades, smeared vertically like a short motion blur.
        var offsets: [CGFloat] = [0]
        if v > b.leave {
            let k = clamp01((v - b.leave - 0.07 * Double(rows.firstIndex(of: g.baseline)!)) / 0.3)
            let rise = -40 * smooth(k)
            let smear = 10 * sin(.pi * k)
            alpha *= 1 - smooth(k)
            offsets = smear > 0.5 ? [rise - smear, rise, rise + smear] : [rise]
            if offsets.count > 1 { alpha *= 0.45 }
        }
        guard alpha > 0.003, s > 0.001 else { continue }
        for dy in offsets {
            var t = CGAffineTransform(translationX: g.center.x, y: g.center.y + dy).scaledBy(x: s, y: s)
                .translatedBy(x: -g.center.x, y: -g.center.y)
            items.append((g.path.copy(using: &t)!, alpha, g.fill))
        }
    }
    drawGlyphs(ctx, items, glow: b.glow, size: b.size)
}

/// All the words of the trailer, on the beat (120 BPM: beats every 0.5 s).
func makeBlocks() -> [Block] {
    var out: [Block] = []
    let x: CGFloat = 120
    let lead = 0.04  // words start just before the beat so the spring peaks on it

    // 0–4: Line up five. / Rows. Columns. Diagonals.
    let s1 = fit(["Line", "up", "five."], 180, 590)
    for (i, w) in [Word("Line", -0.7), Word("up", 0.5 - lead), Word("five.", 1.0 - lead, spectral: true)].enumerated() {
        out.append(Block(glyphs: line([w], size: s1, x: x, baseline: 330 + 190 * CGFloat(i)), size: s1, glow: BallColor.yellow.cg, leave: 2.0))
    }
    let s2 = fit(["Rows.", "Columns.", "Diagonals."], 124, 590)
    for (i, w) in ["Rows.", "Columns.", "Diagonals."].enumerated() {
        out.append(Block(glyphs: line([Word(w, 2.5 + 0.5 * Double(i) - lead)], size: s2, x: x, baseline: 400 + s2 * 1.18 * CGFloat(i)),
                         size: s2, glow: BallColor.yellow.cg, leave: 3.9))
    }

    // 4–8: Through empty cells only.
    let s3 = fit(["Through empty", "cells only."], 104, 590)
    var through = line([Word("Through", 4.5 - lead), Word("empty", 4.75 - lead, spectral: true)], size: s3, x: x, baseline: 400)
    through += line([Word("cells", 5.0 - lead), Word("only.", 5.25 - lead)], size: s3, x: x, baseline: 400 + s3 * 1.15)
    out.append(Block(glyphs: through, size: s3, glow: BallColor.blue.cg, leave: 7.85))
    let sub3 = fit(["Miss a line, and", "three more drop in."], 46, 590)
    var miss = line([Word("Miss a line, and", 6.62)], size: sub3, x: x, baseline: 400 + s3 * 1.15 + 110, stagger: 0.012, white: 0.85)
    miss += line([Word("three more drop in.", 6.82)], size: sub3, x: x, baseline: 400 + s3 * 1.15 + 110 + sub3 * 1.3, stagger: 0.012, white: 0.85)
    out.append(Block(glyphs: miss, size: sub3, glow: BallColor.blue.cg, leave: 7.85))

    // 8–12: Longer lines pay more. + the points ladder, 7 → 21 lit on the burst.
    let s4 = fit(["Longer lines pay more."], 100, 1680)
    out.append(Block(glyphs: line([Word("Longer", 8.5 - lead), Word("lines", 8.75 - lead), Word("pay", 9.0 - lead),
                                   Word("more.", 9.25 - lead, spectral: true)], size: s4, x: x, baseline: 780),
                     size: s4, glow: BallColor.green.cg, leave: 11.85))
    let ladder = ["5 → 5", "6 → 12", "7 → 21", "8 → 32", "9 → 45"]
    var pen = x
    for (i, item) in ladder.enumerated() {
        let w = shape(item, size: 54).width
        let enter = 9.5 + 0.08 * Double(i)
        var dim = Block(glyphs: line([Word(item, enter)], size: 54, x: pen, baseline: 905, stagger: 0.015, white: 0.5),
                        size: 54, glow: BallColor.green.cg.copy(alpha: 0.35)!, leave: 11.85)
        if i == 2 {
            dim.cut = 10.0
            out.append(Block(glyphs: line([Word(item, 10.0, spectral: true)], size: 64, x: pen + w / 2, baseline: 910, align: .center, stagger: 0),
                             size: 64, glow: BallColor.green.cg, leave: 11.85))
        }
        out.append(dim)
        pen += w + 72
    }

    // 12–16: Every ball is glass.
    let s5 = fit(["Every ball is glass."], 112, 820)
    out.append(Block(glyphs: line([Word("Every", 12.5 - lead), Word("ball", 12.75 - lead), Word("is", 13.0 - lead),
                                   Word("glass.", 13.25 - lead, spectral: true)], size: s5, x: x, baseline: 790),
                     size: s5, glow: BallColor.violet.cg, leave: 15.2))
    out.append(Block(glyphs: line([Word("Drawn live in Metal.", 13.6)], size: 50, x: x, baseline: 880, stagger: 0.012, white: 0.85),
                     size: 50, glow: BallColor.violet.cg, leave: 15.2))

    // 16–20: the real window.
    let s6 = fit(["One step", "of undo: ⌘Z"], 104, 700)
    var undo = line([Word("One", 16.0), Word("step", 16.12)], size: s6, x: x, baseline: 480)
    undo += line([Word("of", 16.25), Word("undo:", 16.37), Word("⌘Z", 16.5 - lead, spectral: true)], size: s6, x: x, baseline: 480 + s6 * 1.15)
    out.append(Block(glyphs: undo, size: s6, glow: BallColor.cyan.cg, leave: 17.85))
    let s7 = fit(["Music and sound,", "made in code."], 104, 700)
    var music = line([Word("Music", 18.25 - lead), Word("and", 18.37 - lead), Word("sound,", 18.5 - lead)], size: s7, x: x, baseline: 450)
    music += line([Word("made", 18.75 - lead), Word("in", 18.87 - lead), Word("code.", 19.0 - lead, spectral: true)], size: s7, x: x, baseline: 450 + s7 * 1.15)
    out.append(Block(glyphs: music, size: s7, glow: BallColor.violet.cg, leave: 19.85))
    let sub7 = fit(["No audio files:", "every note is synthesized."], 44, 700)
    var notes = line([Word("No audio files:", 19.2)], size: sub7, x: x, baseline: 450 + s7 * 1.15 + 100, stagger: 0.01, white: 0.85)
    notes += line([Word("every note is synthesized.", 19.35)], size: sub7, x: x, baseline: 450 + s7 * 1.15 + 100 + sub7 * 1.3,
                  stagger: 0.01, white: 0.85)
    out.append(Block(glyphs: notes, size: sub7, glow: BallColor.violet.cg, leave: 19.85))

    // 20–23: platforms.
    let s8 = fit(["Mac, iPhone", "and iPad."], 104, 620)
    var macs = line([Word("Mac,", 20.25 - lead), Word("iPhone", 20.5 - lead)], size: s8, x: x, baseline: 470)
    macs += line([Word("and", 20.75 - lead), Word("iPad.", 21.0 - lead, spectral: true)], size: s8, x: x, baseline: 470 + s8 * 1.15)
    out.append(Block(glyphs: macs, size: s8, glow: BallColor.cyan.cg, leave: 22.5))
    let sub8 = fit(["macOS 15 or later · iOS 18 or later"], 42, 620)
    out.append(Block(glyphs: line([Word("macOS 15 or later · iOS 18 or later", 21.3)], size: sub8, x: x, baseline: 470 + s8 * 1.15 + 100,
                                  stagger: 0.008, white: 0.85),
                     size: sub8, glow: BallColor.cyan.cg, leave: 22.5))

    // 26–30: outro.
    let mark = fit(["SPECTRA"], 132, 1500, tracking: 0.16)
    out.append(Block(glyphs: line([Word("SPECTRA", 26.6, spectral: true)], size: mark, x: 960, baseline: 735, align: .center,
                                  stagger: 0.05, tracking: 0.16),
                     size: mark, glow: CGColor(srgbRed: 0.75, green: 0.6, blue: 1, alpha: 1)))
    let tag = fit(["A line-up game for Mac, iPhone and iPad"], 46, 1500)
    out.append(Block(glyphs: line([Word("A line-up game for Mac, iPhone and iPad", 27.1)], size: tag, x: 960, baseline: 830, align: .center,
                                  stagger: 0.01, white: 0.88),
                     size: tag, glow: BallColor.violet.cg))
    return out
}

// MARK: - Overlays

/// Dark gradient behind text that sits over the board.
func scrim(_ ctx: CGContext, from: CGPoint, to: CGPoint, alpha: Double) {
    guard alpha > 0.001 else { return }
    let c = CGColor(srgbRed: 0.02, green: 0.01, blue: 0.05, alpha: 1)
    let g = CGGradient(colorsSpace: srgb, colors: [c.copy(alpha: 0.8 * alpha)!, c.copy(alpha: 0.5 * alpha)!, c.copy(alpha: 0)!] as CFArray,
                       locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation])
}

func highlight(_ ctx: CGContext, _ r: CGRect, radius: CGFloat, alpha: Double, color: CGColor) {
    guard alpha > 0.001 else { return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.setShadow(offset: .zero, blur: 18, color: color)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(5)
    ctx.addPath(path)
    ctx.strokePath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.setStrokeColor(gray: 1, alpha: 0.95)
    ctx.setLineWidth(2.5)
    ctx.addPath(path)
    ctx.strokePath()
    ctx.restoreGState()
}

/// A rect in the recording's pixels, placed where the card is on screen.
func onCard(_ r: CGRect, _ v: Double) -> CGRect {
    let c = cardRect(v)
    let s = c.width / recordingSize.width
    return CGRect(x: c.minX + r.minX * s, y: c.minY + r.minY * s, width: r.width * s, height: r.height * s)
}

let scoreRect = CGRect(x: 855, y: 190, width: 257, height: 146)
let undoRect = CGRect(x: 200, y: 20, width: 66, height: 64)
let soundRect = CGRect(x: 268, y: 540, width: 624, height: 410)

// MARK: - Trailer

@MainActor
final class Trailer {
    let gpu = GPU()
    let track = BoardTrack()
    let letters = Letters()
    let blocks = makeBlocks()
    let movie: AVAssetImageGenerator
    let phone: MTLTexture
    let icon: MTLTexture
    private var movieCache: (time: CMTime, tex: MTLTexture)?

    init() {
        func load(_ path: String) -> CGImage {
            let url = rootDir.appendingPathComponent(path)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                fatalError("cannot read \(url.path)")
            }
            return img
        }
        phone = gpu.texture(load("docs/iphone.png"))
        icon = gpu.texture(load("App/Assets.xcassets/AppIcon.appiconset/icon-mac-512@2x.png"))
        let url = buildDir.appendingPathComponent("ui-take.mov")
        guard FileManager.default.fileExists(atPath: url.path) else { fatalError("missing \(url.path)") }
        movie = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        movie.requestedTimeToleranceBefore = .zero
        movie.requestedTimeToleranceAfter = .zero
    }

    func cardTexture(_ v: Double) -> MTLTexture? {
        guard v >= 15.75, v < 23.05 else { return nil }
        var actual = CMTime.zero
        guard let img = try? movie.copyCGImage(at: CMTime(seconds: movieTime(v), preferredTimescale: 60000), actualTime: &actual) else {
            fatalError("cannot decode ui-take.mov at \(movieTime(v))")
        }
        if let c = movieCache, c.time == actual { return c.tex }
        let tex = gpu.texture(img)
        movieCache = (actual, tex)
        return tex
    }

    /// The Metal part of instant `v`. Advances the board animation, so call with increasing `v`.
    func shot(at v: Double, card: MTLTexture?) -> Shot {
        var s = Shot(time: v)
        if let card, v >= 15.75, v < 23.05 {
            let r = cardRect(v)
            let k = r.width / recordingSize.width
            let a = smooth(progress(v, 15.75, 16.0))
            s.images.append(ImageDraw(rect: r.insetBy(dx: -40, dy: -40).offsetBy(dx: 0, dy: 24), alpha: 0.6 * a, radius: 52 * k + 40,
                                      kind: .shadow, soft: 40))
            s.images.append(ImageDraw(tex: card, rect: r.insetBy(dx: 1.5 * k, dy: 1.5 * k), alpha: a, radius: 50 * k,
                                      uv: [0, 0, 1, Float(recordingCrop / recordingSize.height)]))
        }
        if v >= 20.4, v < 23.1 {
            let body = phoneRect(v)
            let a = clamp01((v - 20.4) / 0.15)
            let bezel = 14.0
            s.images.append(ImageDraw(rect: body.insetBy(dx: -36, dy: -36).offsetBy(dx: 0, dy: 22), alpha: 0.6 * a, radius: 100, kind: .shadow, soft: 36))
            s.images.append(ImageDraw(rect: body, alpha: a, radius: 63, kind: .body, color: [0.035, 0.035, 0.045]))
            s.images.append(ImageDraw(tex: phone, rect: body.insetBy(dx: bezel, dy: bezel), alpha: a, radius: 49))
        }
        if v >= 26.3 {
            let k = 0.55 + 0.45 * spring(v - 26.3)
            let size = 400 * k
            s.images.append(ImageDraw(tex: icon, rect: CGRect(x: 960 - size / 2, y: 365 - size / 2, width: size, height: size),
                                      alpha: clamp01((v - 26.3) / 0.12), radius: 0))
        }
        if v < 16.35 {
            s.layers.append(Layer(frame: track.frame(at: v), alpha: 1 - smooth(progress(v, 16.0, 16.35))))
        }
        if v >= 22.9, v < 27.6 {
            s.layers.append(Layer(frame: letters.frame(at: v)))
        }
        return s
    }

    /// Sub-frame samples: about one per 3 px that anything moves during the exposure.
    func samples(_ v: Double) -> Int {
        let d = shutter / fps / 2
        var px = 0.0
        if v < 16.35 {
            let a = camera(v - d), b = camera(v + d)
            for p in [CGPoint(x: 0, y: 0), CGPoint(x: W, y: 0), CGPoint(x: 0, y: H), CGPoint(x: W, y: H)] {
                let q = a.board(p)
                let s = b.screen([Float(q.x), Float(q.y)])
                px = max(px, hypot(s.x - p.x, s.y - p.y))
            }
        }
        func rectMotion(_ r0: CGRect, _ r1: CGRect) -> Double {
            max(abs(r0.minX - r1.minX), abs(r0.minY - r1.minY), abs(r0.maxX - r1.maxX), abs(r0.maxY - r1.maxY))
        }
        if v >= 15.75, v < 23.05 { px = max(px, rectMotion(cardRect(v - d), cardRect(v + d))) }
        if v >= 20.4, v < 23.1 { px = max(px, rectMotion(phoneRect(v - d), phoneRect(v + d))) }
        var n = Int((px / 3).rounded(.up))
        if moveWindows.contains(where: { v > $0.0 - d && v < $0.1 + d }) { n = max(n, 28) }
        return min(max(n, 1), 40)
    }

    func render(_ v: Double, into base: UnsafeMutableRawPointer, bytesPerRow: Int) {
        let n = samples(v)
        let card = cardTexture(v)
        let shots = (0..<n).map { j in
            shot(at: n == 1 ? v : v + ((Double(j) + 0.5) / Double(n) - 0.5) * shutter / fps, card: card)
        }
        gpu.render(shots)
        gpu.out.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        let ctx = CGContext(data: base, width: W, height: H, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: srgb,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: 1, y: -1)
        overlay(ctx, v)
    }

    /// Advances the board animation without drawing (for grabs).
    func advance(_ v: Double) { if v < 16.35 { _ = track.frame(at: v) } }

    func overlay(_ ctx: CGContext, _ v: Double) {
        // Scrims where text sits over the board.
        let left = (1 - smooth(progress(v, 7.9, 8.3))) + smooth(progress(v, 12.2, 12.6)) - smooth(progress(v, 15.3, 15.9))
        scrim(ctx, from: .zero, to: CGPoint(x: 1000, y: 0), alpha: left)
        let bottom = smooth(progress(v, 8.1, 8.5)) - smooth(progress(v, 11.9, 12.3))
        scrim(ctx, from: CGPoint(x: 0, y: CGFloat(H)), to: CGPoint(x: 0, y: 560), alpha: 0.8 * bottom)

        // Highlights glued to the window card.
        let toUndo = smooth(progress(v, 17.35, 17.6))
        highlight(ctx, lerp(onCard(scoreRect, v), onCard(undoRect, v), toUndo),
                  radius: lerp(36, 32, toUndo) * cardRect(v).width / recordingSize.width,
                  alpha: smooth(progress(v, 16.65, 16.85)) * (1 - smooth(progress(v, 17.8, 17.98))), color: BallColor.cyan.cg)
        highlight(ctx, onCard(soundRect, v), radius: 28 * cardRect(v).width / recordingSize.width,
                  alpha: smooth(progress(v, 18.55, 18.75)) * (1 - smooth(progress(v, 19.8, 19.98))), color: BallColor.violet.cg)

        // Score popups, in board space, on game time (so they float in slow motion too).
        if v < 16 {
            let cam = camera(v)
            let g = Clock.game(v)
            for p in track.popups {
                let a = g - p.at
                guard a > 0, a < 1.3 else { continue }
                let rise = spring(a * 1.4)
                let size = 0.72 * cam.unit * (0.4 + 0.6 * rise)
                let alpha = 1 - easeIn((a - 0.15) / 1.0)
                let c = cam.screen(p.center)
                let s = shape("+\(p.points)", size: size)
                let at = CGPoint(x: c.x - s.width / 2, y: c.y - 0.95 * cam.unit * rise + size * 0.35)
                let items = s.glyphs.map { g -> (CGPath, CGFloat, Fill) in
                    var t = CGAffineTransform(translationX: at.x, y: at.y)
                    return (g.copy(using: &t)!, alpha, .white(1))
                }
                drawGlyphs(ctx, items, glow: p.color.cg, size: size)
            }
        }

        for b in blocks { draw(b, ctx, v) }
    }
}

// MARK: - Audio

/// The soundtrack as 48 kHz stereo 16-bit PCM, cut or padded to exactly the video's length.
func loadPCM(_ url: URL) -> [Int16] {
    let total = 48_000 * frameTotal / Int(fps) * 2
    guard FileManager.default.fileExists(atPath: url.path) else {
        print("warning: no soundtrack at \(url.path); rendering silence")
        return [Int16](repeating: 0, count: total)
    }
    let asset = AVURLAsset(url: url)
    guard let reader = try? AVAssetReader(asset: asset), let track = asset.tracks(withMediaType: .audio).first else {
        fatalError("cannot read audio from \(url.path)")
    }
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
    ])
    reader.add(out)
    reader.startReading()
    var pcm: [Int16] = []
    pcm.reserveCapacity(total)
    while let sb = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sb) {
        let n = CMBlockBufferGetDataLength(block)
        var chunk = [Int16](repeating: 0, count: n / 2)
        chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
        pcm += chunk
    }
    print(String(format: "soundtrack %@: %.3f s", url.lastPathComponent, Double(pcm.count / 2) / 48_000))
    if pcm.count < total { print("warning: soundtrack shorter than the video; padding with silence") }
    pcm = Array(pcm.prefix(total)) + [Int16](repeating: 0, count: max(0, total - pcm.count))
    return pcm
}

func audioBuffer(_ pcm: [Int16], from start: Int, frames: Int) -> CMSampleBuffer {
    var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                           mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                           mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
                                           mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    let bytes = frames * 4
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    pcm.withUnsafeBytes { raw in
        _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress! + start * 4, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
    }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: frames,
                                                         presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000),
                                                         packetDescriptions: nil, sampleBufferOut: &sample)
    return sample!
}

// MARK: - Encoding

final class Cursor: @unchecked Sendable { var frame = 0 }

@MainActor
func renderVideo(to url: URL, videoBitrate: Int, audioBitrate: Int, audioURL: URL) throws {
    try? FileManager.default.removeItem(at: url)
    let pcm = loadPCM(audioURL)
    let trailer = Trailer()
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: videoBitrate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoExpectedSourceFrameRateKey: Int(fps),
            AVVideoMaxKeyFrameIntervalKey: 60,
            AVVideoAllowFrameReorderingKey: true,
            AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
        ],
    ])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
    ])
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: audioBitrate,
    ])
    audio.expectsMediaDataInRealTime = false
    writer.add(video)
    writer.add(audio)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)

    let audioDone = DispatchSemaphore(value: 0)
    let cursor = Cursor()
    let audioFrames = pcm.count / 2
    audio.requestMediaDataWhenReady(on: DispatchQueue(label: "audio")) {
        while audio.isReadyForMoreMediaData {
            guard cursor.frame < audioFrames else {
                audio.markAsFinished()
                audioDone.signal()
                return
            }
            let n = min(4800, audioFrames - cursor.frame)
            audio.append(audioBuffer(pcm, from: cursor.frame, frames: n))
            cursor.frame += n
        }
    }

    let started = Date()
    for frame in 0..<frameTotal {
        while !video.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error! }
            Thread.sleep(forTimeInterval: 0.002)
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pb = buffer!
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pb, [])
        trailer.render(Double(frame) / fps, into: CVPixelBufferGetBaseAddress(pb)!, bytesPerRow: CVPixelBufferGetBytesPerRow(pb))
        CVPixelBufferUnlockBaseAddress(pb, [])
        guard adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
            throw writer.error ?? NSError(domain: "promo", code: 2)
        }
        if (frame + 1) % 150 == 0 { print(String(format: "frame %d/%d  %.0f s", frame + 1, frameTotal, Date().timeIntervalSince(started))) }
    }
    video.markAsFinished()
    audioDone.wait()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    if writer.status != .completed { throw writer.error ?? NSError(domain: "promo", code: 1) }
    print("wrote \(url.path)")
}

// MARK: - Checks

func writePNG(_ img: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    precondition(CGImageDestinationFinalize(dest), "cannot write \(url.path)")
}

/// Renders PNGs at exact times, replaying the board animation from the start.
@MainActor
func grab(times: [Double], into dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let trailer = Trailer()
    var frame = 0
    let bytesPerRow = W * 4
    let data = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * H, alignment: 64)
    defer { data.deallocate() }
    for t in times.sorted() {
        while Double(frame) / fps < t - 0.5 / fps {
            trailer.advance(Double(frame) / fps)
            frame += 1
        }
        trailer.render(t, into: data, bytesPerRow: bytesPerRow)
        let ctx = CGContext(data: data, width: W, height: H, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: srgb,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let out = dir.appendingPathComponent(String(format: "t%05.2f.png", t))
        writePNG(ctx.makeImage()!, out)
        print(out.path)
    }
}

func grabMP4(_ url: URL, times: [Double], into dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    for t in times {
        var actual = CMTime.zero
        let img = try gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: &actual)
        let out = dir.appendingPathComponent(String(format: "t%05.2f.png", t))
        writePNG(img, out)
        print(String(format: "%@  (asked %.3f s, got %.3f s, %dx%d)", out.path, t, actual.seconds, img.width, img.height))
    }
}

func info(_ url: URL) {
    let asset = AVURLAsset(url: url)
    let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    print("file: \(url.path)")
    print(String(format: "size: %d bytes (%.2f MB)", bytes, Double(bytes) / 1_000_000))
    print(String(format: "duration: %.3f s", asset.duration.seconds))
    for track in asset.tracks {
        let desc = track.formatDescriptions.first.map { $0 as! CMFormatDescription }
        let sub = desc.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
        let fourcc = String(bytes: withUnsafeBytes(of: sub.bigEndian) { Array($0) }, encoding: .ascii) ?? "?"
        var line = String(format: "%@ track: codec %@, %.3f s, %.0f kbit/s", track.mediaType.rawValue, fourcc,
                          track.timeRange.duration.seconds, track.estimatedDataRate / 1000)
        if track.mediaType == .video {
            let reader = try! AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(out)
            reader.startReading()
            var frames = 0
            while let s = out.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(s) }
            line += String(format: ", %.0fx%.0f, %.3f fps nominal, %d frames", track.naturalSize.width, track.naturalSize.height,
                           track.nominalFrameRate, frames)
            if let d = desc, let ext = CMFormatDescriptionGetExtensions(d) as? [String: Any] {
                line += ", primaries \(ext[kCVImageBufferColorPrimariesKey as String] ?? "-")"
                line += ", transfer \(ext[kCVImageBufferTransferFunctionKey as String] ?? "-")"
                line += ", matrix \(ext[kCVImageBufferYCbCrMatrixKey as String] ?? "-")"
                if let atoms = ext["SampleDescriptionExtensionAtoms"] as? [String: Any], let avcC = atoms["avcC"] as? Data, avcC.count > 3 {
                    line += ", profile_idc \(avcC[1]) level \(avcC[3])"
                }
            }
        } else if let d = desc, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
            line += String(format: ", %.0f Hz, %d ch", asbd.mSampleRate, asbd.mChannelsPerFrame)
        }
        print(line)
    }
}

// MARK: - Main

@main
enum PromoMain {
    @MainActor
    static func main() throws {
        var args = Array(CommandLine.arguments.dropFirst())
        var audioURL = buildDir.appendingPathComponent("music.wav")
        if let i = args.firstIndex(of: "--audio"), i + 1 < args.count {
            audioURL = URL(fileURLWithPath: args[i + 1])
            args.removeSubrange(i...(i + 1))
        }
        func times(_ list: ArraySlice<String>) -> [Double] {
            list.map { s in
                guard let t = Double(s), t >= 0, t < 30 else { fatalError("bad time \(s)") }
                return t
            }
        }
        switch args.first {
        case nil:
            let url = promoDir.appendingPathComponent("spectra-promo.mp4")
            try renderVideo(to: url, videoBitrate: 6_000_000, audioBitrate: 192_000, audioURL: audioURL)
            info(url)
        case "--github":
            // GitHub's limit for video attachments is 10 MB.
            let url = buildDir.appendingPathComponent("spectra-promo-github.mp4")
            try renderVideo(to: url, videoBitrate: 2_300_000, audioBitrate: 128_000, audioURL: audioURL)
            info(url)
        case "--grab" where args.count >= 3:
            try grab(times: times(args[2...]), into: URL(fileURLWithPath: args[1]))
        case "--grab-mp4" where args.count >= 4:
            try grabMP4(URL(fileURLWithPath: args[1]), times: times(args[3...]), into: URL(fileURLWithPath: args[2]))
        case "--info" where args.count == 2:
            info(URL(fileURLWithPath: args[1]))
        default:
            print("usage: promo [--github | --grab <dir> <t>... | --grab-mp4 <mp4> <dir> <t>... | --info <file>] [--audio <wav>]")
            exit(2)
        }
    }
}
