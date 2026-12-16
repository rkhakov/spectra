import QuartzCore
import SpectraCore

extension BallColor {
    var srgb: SIMD3<Float> {
        switch self {
        case .red: [0.92, 0.06, 0.18]
        case .yellow: [1.00, 0.86, 0.16]
        case .green: [0.22, 0.82, 0.28]
        case .cyan: [0.10, 0.80, 0.95]
        case .blue: [0.18, 0.36, 1.00]
        case .violet: [0.70, 0.30, 1.00]
        case .pearl: [0.93, 0.93, 0.97]
        }
    }

    var linear: SIMD3<Float> { SIMD3(pow(srgb.x, 2.2), pow(srgb.y, 2.2), pow(srgb.z, 2.2)) }
}

/// Visual state of the board: where every ball is drawn and how it is animating.
/// Game rules live in `Game`; this only replays what a `Turn` reports, on a timeline.
@MainActor
final class BoardScene {
    /// The board view shows cells 0..<9 plus this margin, so sparks can fly past the edge.
    static let margin: Float = 0.6
    static let extent: Float = Float(Game.size) + 2 * margin
    static let radius: Float = 0.42

    private struct Sprite {
        let color: BallColor
        let seed: Float
        let born: Double
        var path: [SIMD2<Float>]
        var moveStart = 0.0
        var moveDuration = 0.0
        var dies: Double?

        func center(at t: Double) -> SIMD2<Float> {
            guard path.count > 1, t > moveStart else { return path[0] }
            let k = min(1, (t - moveStart) / moveDuration)
            let eased = k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2
            let x = Float(eased) * Float(path.count - 1)
            let i = min(Int(x), path.count - 2)
            return path[i] + (path[i + 1] - path[i]) * (x - Float(i))
        }
    }

    private struct Spark {
        let origin: SIMD2<Float>
        let velocity: SIMD2<Float>
        let color: SIMD3<Float>
        let born: Double
        let life: Double
        let size: Float
        let kind: Float
    }

    private let epoch = CACurrentMediaTime()
    private var sprites: [Int: Sprite] = [:]
    private var spriteAt: [Cell: Int] = [:]
    private var nextID = 0
    private var sparks: [Spark] = []
    private var selection: (cell: Cell, id: Int, since: Double)?
    private var hover: Cell?
    private var reject: (cell: Cell, at: Double)?
    private var pathTarget = [Float](repeating: 0, count: Game.size * Game.size)
    private var pathGlow = [Float](repeating: 0, count: Game.size * Game.size)
    private var lastFrame = CACurrentMediaTime()
    private var preview: [BallColor] = []
    private var previewBorn = 0.0
    private(set) var busyUntil = 0.0

    static func center(_ cell: Cell) -> SIMD2<Float> { [Float(cell.col) + 0.5, Float(cell.row) + 0.5] }

    /// Shows `game` from scratch; with `appearing` the balls pop in one by one.
    func reset(to game: Game, appearing: Bool, at t: Double) {
        sprites = [:]
        spriteAt = [:]
        sparks = []
        selection = nil
        reject = nil
        pathTarget = pathTarget.map { _ in 0 }
        for (i, ball) in game.balls.enumerated() { add(ball, born: appearing ? t + 0.15 + 0.06 * Double(i) : t - 1) }
        preview = game.preview
        previewBorn = appearing ? t + 0.5 : t - 1
        busyUntil = appearing ? t + 0.3 : t
    }

    func setHover(_ cell: Cell?, path: [Cell]) {
        hover = cell
        pathTarget = pathTarget.map { _ in 0 }
        for c in path.dropFirst() { pathTarget[c.row * Game.size + c.col] = 1 }
    }

    func select(_ cell: Cell?, at t: Double) {
        selection = cell.flatMap { c in spriteAt[c].map { (c, $0, t) } }
    }

    func reject(_ cell: Cell, at t: Double) { reject = (cell, t) }

    /// When the parts of a turn happen on screen, so sound and score can follow the picture.
    struct Timeline {
        var landsAt = 0.0
        var spawnsAt: [Double] = []
        var clears: [(at: Double, clear: Clear)] = []
    }

    /// Schedules the animation of a turn.
    func play(_ turn: Turn, preview newPreview: [BallColor], at t: Double) -> Timeline {
        selection = nil
        pathTarget = pathTarget.map { _ in 0 }
        let id = spriteAt.removeValue(forKey: turn.path[0])!
        let duration = min(0.5, max(0.16, 0.05 * Double(turn.path.count - 1)))
        sprites[id]!.path = turn.path.map(Self.center)
        sprites[id]!.moveStart = t
        sprites[id]!.moveDuration = duration
        spriteAt[turn.path.last!] = id
        trail(sprites[id]!)

        var clock = t + duration
        var timeline = Timeline(landsAt: clock)
        if let clear = turn.moveClear {
            pop(clear, at: clock)
            timeline.clears.append((clock, clear))
            clock += 0.3
        }
        if !turn.spawned.isEmpty {
            clock += 0.03
            for (i, ball) in turn.spawned.enumerated() {
                add(ball, born: clock + 0.08 * Double(i))
                timeline.spawnsAt.append(clock + 0.08 * Double(i))
            }
            preview = newPreview
            previewBorn = clock + 0.15
            clock += 0.08 * Double(turn.spawned.count) + 0.12
            if let clear = turn.spawnClear {
                clock += 0.15
                pop(clear, at: clock)
                timeline.clears.append((clock, clear))
                clock += 0.3
            }
        }
        busyUntil = clock
        return timeline
    }

    /// Faint sparks left behind along the path of a moving ball.
    private func trail(_ sprite: Sprite) {
        let steps = 6 * (sprite.path.count - 1)
        for i in 0...steps {
            let at = sprite.moveStart + sprite.moveDuration * Double(i) / Double(steps)
            let p = sprite.center(at: at) + SIMD2(Float.random(in: -0.12...0.12), Float.random(in: -0.12...0.12))
            sparks.append(Spark(origin: p, velocity: [Float.random(in: -0.3...0.3), Float.random(in: -0.5...0.1)],
                                color: sprite.color.linear * 1.2, born: at, life: .random(in: 0.3...0.55),
                                size: .random(in: 0.04...0.08), kind: 0))
        }
    }

    private func add(_ ball: Placement, born: Double) {
        sprites[nextID] = Sprite(color: ball.color, seed: .random(in: 0...1), born: born, path: [Self.center(ball.cell)])
        spriteAt[ball.cell] = nextID
        nextID += 1
    }

    private func pop(_ clear: Clear, at t: Double) {
        for (i, ball) in clear.balls.enumerated() {
            let id = spriteAt.removeValue(forKey: ball.cell)!
            let dies = t + 0.025 * Double(i)
            sprites[id]!.dies = dies
            let burst = dies + 0.12
            let origin = Self.center(ball.cell)
            let color = ball.color.linear
            for _ in 0..<26 {
                let angle = Float.random(in: 0..<(2 * .pi))
                let speed = Float.random(in: 1.0...3.8)
                sparks.append(Spark(origin: origin, velocity: [cos(angle) * speed, sin(angle) * speed],
                                    color: color * 3.0, born: burst, life: .random(in: 0.5...1.0),
                                    size: .random(in: 0.06...0.15), kind: 0))
            }
            sparks.append(Spark(origin: origin, velocity: .zero, color: color * 1.4, born: burst, life: 0.45, size: 0, kind: 1))
            sparks.append(Spark(origin: origin, velocity: .zero, color: color * 1.6, born: burst - 0.04, life: 0.3, size: 1.0, kind: 2))
        }
    }

    // MARK: Frames

    func boardFrame(at t: Double) -> RenderFrame {
        let dt = Float(min(0.1, max(0, t - lastFrame)))
        lastFrame = t
        for i in pathGlow.indices { pathGlow[i] += (pathTarget[i] - pathGlow[i]) * min(1, dt * 14) }

        let m = Self.margin
        var frame = RenderFrame(uniforms: Uniforms(view: [-m, -m, Self.extent, Self.extent]), pathGlow: pathGlow)
        frame.uniforms.misc.x = Float(t - epoch)
        if let hover { frame.uniforms.cells.x = Float(hover.col); frame.uniforms.cells.y = Float(hover.row) }
        if let selection, let sprite = sprites[selection.id] {
            frame.uniforms.cells.z = Float(selection.cell.col)
            frame.uniforms.cells.w = Float(selection.cell.row)
            let pulse = 0.75 + 0.25 * sin(Float(t - selection.since) * 4)
            frame.uniforms.selColor = SIMD4(sprite.color.linear, pulse)
        }
        if let reject { frame.uniforms.reject = [Float(reject.cell.col), Float(reject.cell.row), Float(t - reject.at), 0] }

        var dead: [Int] = []
        for (id, sprite) in sprites.sorted(by: { $0.value.center(at: t).y < $1.value.center(at: t).y }) {
            let age = t - sprite.born
            guard age >= 0 else { continue }
            var scale = Float(1 - exp(-7 * age) * cos(11 * age))
            var glow: Float = 0
            if let dies = sprite.dies, t > dies {
                let x = Float(t - dies)
                if x >= 0.28 { dead.append(id); continue }
                if x < 0.12 {
                    scale *= 1 + 0.28 * x / 0.12
                    glow = x / 0.12
                } else {
                    let k = (x - 0.12) / 0.16
                    scale *= 1.28 * (1 - k * k)
                    glow = 1
                }
            }
            let ground = sprite.center(at: t)
            var center = ground
            var squash = SIMD2<Float>(1, 1)
            var hop: Float = 0
            let landed = Float(t - sprite.moveStart - sprite.moveDuration)
            if sprite.path.count > 1, landed > 0, landed < 0.4 {
                let wobble = exp(-landed * 11) * cos(landed * 32)
                squash = [1 + 0.12 * wobble, 1 - 0.12 * wobble]
            }
            if let selection, selection.id == id {
                let h = abs(sin(Float(t - selection.since) * 6))
                hop = h
                let s = pow(1 - h, 6)
                squash = [1 + 0.10 * s, 1 - 0.12 * s]
                center.y -= 0.15 * h
                frame.halos.append(Instance(geom: [ground.x, ground.y, 0.8, 0.8],
                                            color: SIMD4(sprite.color.linear * 0.9, 0),
                                            params: [0, 0.35 + 0.1 * sin(Float(t) * 4), 2, 0]))
            }
            let r = Self.radius * scale
            frame.shadows.append(Instance(geom: [ground.x + 0.07, ground.y + 0.10, r * (1.08 - 0.25 * hop), r * (1.08 - 0.25 * hop)],
                                          color: .zero, params: [0, 0.55 * (1 - 0.4 * hop) * min(1, scale), 0, 0]))
            // Light that went through the glass tints the floor around the ball.
            frame.halos.append(Instance(geom: [ground.x + 0.04, ground.y + 0.08, 0.72 * scale, 0.72 * scale],
                                        color: SIMD4(sprite.color.linear * 0.22, 0), params: [0, min(1, scale), 2, 0]))
            frame.balls.append(Instance(geom: [center.x, center.y + r * (1 - squash.y), r * squash.x, r * squash.y],
                                        color: SIMD4(sprite.color.linear, sprite.seed),
                                        params: [glow, 1, 0, 0]))
        }
        for id in dead { sprites[id] = nil }

        sparks.removeAll { t - $0.born > $0.life }
        for spark in sparks where t >= spark.born {
            let x = Float(t - spark.born)
            let k = x / Float(spark.life)
            let fade = (1 - k) * (1 - k)
            switch spark.kind {
            case 0:
                let p = spark.origin + spark.velocity * x * (1 - 0.45 * k) + SIMD2(0, 1.6) * x * x
                let s = spark.size * (1 - 0.5 * k)
                frame.sparks.append(Instance(geom: [p.x, p.y, s, s], color: SIMD4(spark.color, 0), params: [0, fade, 0, 0]))
            case 1:
                let s = 0.35 + 1.1 * (1 - (1 - k) * (1 - k))
                frame.sparks.append(Instance(geom: [spark.origin.x, spark.origin.y, s, s], color: SIMD4(spark.color, 0), params: [0, fade * 0.8, 1, 0]))
            default:
                frame.sparks.append(Instance(geom: [spark.origin.x, spark.origin.y, 0.9, 0.9], color: SIMD4(spark.color, 0), params: [0, fade, 2, 0]))
            }
        }
        return frame
    }

    /// Next three balls, laid out in a 3×1 strip.
    func previewFrame(at t: Double) -> RenderFrame {
        var frame = RenderFrame(uniforms: Uniforms(view: [0, 0, 3, 1]))
        frame.uniforms.misc.x = Float(t - epoch)
        for (i, color) in preview.enumerated() {
            let age = t - previewBorn - 0.07 * Double(i)
            guard age >= 0 else { continue }
            let r = 0.36 * Float(1 - exp(-7 * age) * cos(11 * age))
            let x = Float(i) + 0.5
            frame.shadows.append(Instance(geom: [x + 0.05, 0.58, r, r], color: .zero, params: [0, 0.5, 0, 0]))
            frame.balls.append(Instance(geom: [x, 0.5, r, r], color: SIMD4(color.linear, Float(i) * 0.31), params: [0, 1, 0, 0]))
        }
        return frame
    }
}
