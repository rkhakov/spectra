// Original 30 s trailer track for Spectra, synthesized from scratch (no samples):
// glassy future-bass / glitch-pop in D major, 120 BPM with a half-time feel (kick on 1, clap on 3),
// Gmaj7 – A6 – F#m7 – Bm9 (IV–V–iii–vi), one chord per 2 s bar. Pumping detuned supersaw chords,
// FM glass bells (the same partials as the game's own bell in App/Audio.swift), formant "vocal" chops
// on a saw, a round sub, shuffled hats, noise risers and reverse swells, and a final D add9 that rings out.
//
//   swiftc -O promo/music.swift -o promo/build/music
//   promo/build/music promo/build/music.wav             render, then run the level checks
//   promo/build/music --analyze promo/build/music.wav   run the level checks only
//
// The checks exit with status 1 if any of them fails.

import AVFoundation
import Foundation

let sampleRate = 48_000.0
let length = 30.0
let frameCount = Int(sampleRate * length)
let beat = 0.5
let bar = 2.0
let barCount = 15
let finalHit = 26.0
let ceilingDB = -1.5
let targetBodyRMSDB = -15.0

/// Scene changes the video cuts on. 0.0 is the opening downbeat (no "before" to compare).
let accents: [Double] = [2, 4, 8, 10, 12, 16, 18, 20, 23, 26]
/// The music dips for this long before every accent so the accent lands in a gap.
let preHitGap = 0.11

/// Bars 7-8 (12-16 s) are the breakdown, bars 14-15 (26-30 s) the ring-out; both are exempt from the ±3 dB rule.
enum BarRole: String {
    case body, breakdown, ringOut = "ring-out"

    init(bar: Int) {
        switch bar {
        case 6, 7: self = .breakdown
        case 13, 14: self = .ringOut
        default: self = .body
        }
    }
}

func midiHz(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }
func dB(_ x: Double) -> Double { 20 * log10(max(x, 1e-9)) }
func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let k = min(1, max(0, (x - a) / (b - a)))
    return k * k * (3 - 2 * k)
}

// Seeded so every render is identical.
struct Noise {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(Int64(bitPattern: state) >> 11) / Double(1 << 52)
    }
    mutating func unit() -> Double { 0.5 + 0.5 * next() }
}

var seedCounter: UInt64 = 0
func freshNoise() -> Noise {
    seedCounter += 1
    return Noise(state: seedCounter &* 0x9E37_79B9_7F4A_7C15)
}

/// Topology-preserving state-variable filter; stays stable while the cutoff moves every sample.
/// `band` is normalised to unity gain at the centre frequency.
struct SVF {
    var ic1 = 0.0, ic2 = 0.0
    mutating func run(_ x: Double, cutoff: Double, q: Double) -> (low: Double, band: Double, high: Double) {
        let g = tan(.pi * min(max(cutoff, 20), 0.45 * sampleRate) / sampleRate)
        let k = 1 / q
        let a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2
        let v3 = x - ic2
        let v1 = a1 * ic1 + a2 * v3
        let v2 = ic2 + a2 * ic1 + a3 * v3
        ic1 = 2 * v1 - ic1
        ic2 = 2 * v2 - ic2
        return (v2, k * v1, x - k * v1 - v2)
    }
}

final class Bus {
    var l = [Float](repeating: 0, count: frameCount)
    var r = [Float](repeating: 0, count: frameCount)

    /// Adds `dur` seconds of the stereo `voice(timeSinceStart)` starting at `start`.
    func add(at start: Double, dur: Double, gain: Double, _ voice: (Double) -> (Double, Double)) {
        let first = Int((start * sampleRate).rounded())
        for i in 0..<Int((dur * sampleRate).rounded()) {
            let n = first + i
            guard n >= 0, n < frameCount else { continue }
            let (a, b) = voice(Double(i) / sampleRate)
            l[n] += Float(a * gain)
            r[n] += Float(b * gain)
        }
    }

    /// Mono voice, panned -1...1.
    func add(at start: Double, dur: Double, pan: Double, gain: Double, _ voice: (Double) -> Double) {
        let gl = cos((pan + 1) * .pi / 4), gr = sin((pan + 1) * .pi / 4)
        add(at: start, dur: dur, gain: gain) { x in
            let s = voice(x)
            return (s * gl, s * gr)
        }
    }
}

// One cycle of a band-limited, slightly softened sawtooth.
let tableSize = 4096
let sawTable: [Double] = (0..<tableSize).map { i in
    let x = Double(i) / Double(tableSize) * 2 * .pi
    var s = 0.0
    for k in 1...40 { s += sin(Double(k) * x) / Double(k) * exp(-Double(k) / 24) }
    return s * 0.6
}

func saw(_ phase: Double) -> Double {
    let p = (phase - floor(phase)) * Double(tableSize)
    let i = Int(p)
    let frac = p - Double(i)
    return sawTable[i] * (1 - frac) + sawTable[(i + 1) % tableSize] * frac
}

// MARK: - Drums

func kick(_ bus: Bus, at t: Double, gain: Double) {
    bus.add(at: t, dur: 0.5, pan: 0, gain: gain) { x in
        let phase = 48 * x + 140 * 0.04 * (1 - exp(-x / 0.04))
        let body = tanh(2.0 * sin(2 * .pi * phase) * exp(-x / 0.22))
        let click = sin(2 * .pi * 3200 * x) * exp(-x / 0.0025) * 0.3
        return (body + click) * min(1, x / 0.001)
    }
}

/// Big half-time clap: three tight noise slaps, a pitched snare body and a wide airy tail.
func clap(_ bus: Bus, at t: Double, gain: Double) {
    var nl = freshNoise(), nr = freshNoise()
    var fl = SVF(), fr = SVF(), tl = SVF(), tr = SVF()
    bus.add(at: t, dur: 0.45, gain: gain) { x in
        let a = nl.next(), b = nr.next()
        var slaps = 0.0
        for k in 0..<3 {
            let s = x - Double(k) * 0.011
            if s >= 0 { slaps += exp(-s / (k == 2 ? 0.05 : 0.008)) }
        }
        let tone = 0.6 * sin(2 * .pi * 205 * x) * exp(-x / 0.045)
        let tail = exp(-x / 0.12)
        let attack = min(1, x / 0.0006)
        return ((fl.run(a, cutoff: 1400, q: 1.2).band * slaps * 1.6 + tl.run(a, cutoff: 6500, q: 0.7).low * tail * 0.7 + tone) * attack,
                (fr.run(b, cutoff: 1400, q: 1.2).band * slaps * 1.6 + tr.run(b, cutoff: 6500, q: 0.7).low * tail * 0.7 + tone) * attack)
    }
}

func hat(_ bus: Bus, at t: Double, gain: Double, decay: Double, pan: Double) {
    var noise = freshNoise()
    var f = SVF()
    bus.add(at: t, dur: decay * 6, pan: pan, gain: gain) { x in
        f.run(noise.next(), cutoff: 9000, q: 0.8).high * min(1, x / 0.0005) * exp(-x / decay)
    }
}

func snareTick(_ bus: Bus, at t: Double, gain: Double) {
    var noise = freshNoise()
    var f = SVF()
    bus.add(at: t, dur: 0.12, pan: 0.1, gain: gain) { x in
        (f.run(noise.next(), cutoff: 2600, q: 0.9).band * 1.5 + 0.4 * sin(2 * .pi * 230 * x)) * min(1, x / 0.0005) * exp(-x / 0.03)
    }
}

// MARK: - Accent and effect sounds

/// Sub "boom" whose pitch drops from `fromHz` to 36 Hz.
func impact(_ bus: Bus, at t: Double, fromHz: Double, decay: Double, gain: Double) {
    bus.add(at: t, dur: decay * 5, pan: 0, gain: gain) { x in
        let phase = 36 * x + (fromHz - 36) * 0.09 * (1 - exp(-x / 0.09))
        return tanh(1.6 * sin(2 * .pi * phase)) * min(1, x / 0.0015) * exp(-x / decay)
    }
}

func crash(_ bus: Bus, at t: Double, decay: Double, cutoff: Double, gain: Double) {
    var nl = freshNoise(), nr = freshNoise()
    var fl = SVF(), fr = SVF()
    bus.add(at: t, dur: decay * 5, gain: gain) { x in
        let env = min(1, x / 0.001) * (0.6 * exp(-x / 0.05) + 0.4 * exp(-x / decay))
        return (fl.run(nl.next(), cutoff: cutoff, q: 0.6).high * env, fr.run(nr.next(), cutoff: cutoff, q: 0.6).high * env)
    }
}

/// Shattering glass: a wide bright noise burst plus a spray of tiny high bell sparks.
func shatter(_ bus: Bus, at t: Double, sparks: Int, gain: Double) {
    var nl = freshNoise(), nr = freshNoise()
    var fl = SVF(), fr = SVF()
    bus.add(at: t, dur: 0.6, gain: gain) { x in
        let env = min(1, x / 0.0008) * (0.7 * exp(-x / 0.03) + 0.3 * exp(-x / 0.16))
        return (fl.run(nl.next(), cutoff: 3500, q: 0.7).high * env, fr.run(nr.next(), cutoff: 3500, q: 0.7).high * env)
    }
    var dice = freshNoise()
    let sparkNotes: [Double] = [86, 88, 90, 93, 95, 98, 100, 102]
    var when = 0.0
    for _ in 0..<sparks {
        let note = sparkNotes[Int(dice.unit() * Double(sparkNotes.count)) % sparkNotes.count]
        glassBell(bus, note: note, at: t + when, gain: gain * 0.35 * (1 - when), pan: dice.next() * 0.8, decay: 0.09)
        when += 0.012 + 0.05 * dice.unit() * (0.3 + when)
    }
}

/// Reverse swell: band-passed noise whose level and brightness rise over `len` and stop dead at `end`.
func swell(_ bus: Bus, endingAt end: Double, len: Double, gain: Double) {
    var nl = freshNoise(), nr = freshNoise()
    var fl = SVF(), fr = SVF()
    bus.add(at: end - len, dur: len, gain: gain) { x in
        let p = x / len
        let c = 1200 + 9000 * p * p
        let env = pow(p, 3) * min(1, (len - x) / 0.004)
        return (fl.run(nl.next(), cutoff: c, q: 1.1).band * env, fr.run(nr.next(), cutoff: c, q: 1.1).band * env)
    }
}

/// White-noise riser with a climbing tone under it, stopping dead at `end`.
func riser(_ bus: Bus, endingAt end: Double, len: Double, gain: Double) {
    var nl = freshNoise(), nr = freshNoise()
    var fl = SVF(), fr = SVF()
    var phase = 0.0
    bus.add(at: end - len, dur: len, gain: gain) { x in
        let p = x / len
        let c = 400 * pow(30, p)
        let env = (0.1 + 0.9 * p * p) * min(1, (len - x) / 0.004)
        phase += midiHz(62 + 24 * p * p) / sampleRate
        let tone = 0.25 * saw(phase) * p
        return ((fl.run(nl.next(), cutoff: c, q: 0.8).high + tone) * env, (fr.run(nr.next(), cutoff: c, q: 0.8).high + tone) * env)
    }
}

/// The ball's trip across the board: a band-pass sweep that swells and stops on the landing.
func whoosh(_ bus: Bus, at t: Double, len: Double, gain: Double) {
    var nl = freshNoise(), nr = freshNoise()
    var fl = SVF(), fr = SVF()
    bus.add(at: t, dur: len, gain: gain) { x in
        let p = x / len
        let c = 500 + 5000 * p
        let env = sin(.pi * min(1, p * 0.6 + 0.0)) * smoothstep(0, 0.25, p) * min(1, (len - x) / 0.01)
        let pan = -0.8 + 1.6 * p
        let gl = cos((pan + 1) * .pi / 4), gr = sin((pan + 1) * .pi / 4)
        return (fl.run(nl.next(), cutoff: c, q: 2).band * env * gl * 1.4, fr.run(nr.next(), cutoff: c, q: 2).band * env * gr * 1.4)
    }
}

/// The game's "land" sound, a little bigger.
func landing(_ bus: Bus, at t: Double, gain: Double) {
    bus.add(at: t, dur: 0.3, pan: 0, gain: gain) { (x: Double) -> Double in
        let thump: Double = sin(2 * .pi * 150 * x * (1 - 0.6 * x)) * exp(-x * 24)
        let click: Double = sin(2 * .pi * 2400 * x) * exp(-x * 160)
        return (thump + 0.25 * click) * min(1, x / 0.0008)
    }
}

/// The game's "spawn" pop: a sine that glides up and dies fast.
func blip(_ bus: Bus, note: Double, at t: Double, gain: Double, pan: Double) {
    let f = midiHz(note)
    bus.add(at: t, dur: 0.25, pan: pan, gain: gain) { x in
        let glide = f * (1 + 0.6 * (1 - exp(-x * 40)))
        return sin(2 * .pi * glide * x) * exp(-x * 18) * min(1, x * 400)
    }
}

// MARK: - Tonal voices

/// Struck glass: the partials of `bell()` in App/Audio.swift (1, 2.01, 2.76) plus an FM strike transient.
func glassBell(_ bus: Bus, note: Double, at t: Double, gain: Double, pan: Double, decay: Double) {
    let w = 2 * .pi * midiHz(note)
    bus.add(at: t, dur: min(decay * 6, 3), pan: pan, gain: gain) { x in
        let body = sin(w * x) + 0.45 * sin(2.01 * w * x) * exp(-x * 4) + 0.2 * sin(2.76 * w * x) * exp(-x * 9)
        let strike = 0.5 * sin(w * x + 2.2 * exp(-x / 0.04) * sin(3.5 * w * x)) * exp(-x / 0.06)
        return min(1, x * 400) * (body * exp(-x / decay) + strike)
    }
}

/// Seven detuned saws per note, spread across the stereo field, through a moving low-pass.
let superDetune: [Double] = [-0.24, -0.15, -0.06, 0, 0.07, 0.16, 0.25]
func supersaw(_ bus: Bus, notes: [Double], at t: Double, dur: Double, attack: Double, release: Double, gain: Double,
              cutoff: @escaping (Double) -> Double) {
    var dice = freshNoise()
    for note in notes {
        let hz = superDetune.map { midiHz(note + $0) }
        let offsets = hz.map { _ in dice.unit() }
        var fl = SVF(), fr = SVF()
        bus.add(at: t, dur: dur + release, gain: gain) { x in
            var sl = 0.0, sr = 0.0
            for v in 0..<hz.count {
                let s = saw(hz[v] * x + offsets[v])
                let side = Double(v - 3) / 3
                sl += s * (1 - 0.6 * side)
                sr += s * (1 + 0.6 * side)
            }
            let env = min(1, x / attack) * (x < dur ? 1 : exp(-(x - dur) / (release / 4)))
            let fc = cutoff(t + x)
            return (fl.run(sl, cutoff: fc, q: 0.8).low * env / 3, fr.run(sr, cutoff: fc, q: 0.8).low * env / 3)
        }
    }
}

func sub(_ bus: Bus, note: Double, at t: Double, dur: Double, gain: Double) {
    let w = 2 * .pi * midiHz(note)
    bus.add(at: t, dur: dur, pan: 0, gain: gain) { x in
        tanh(1.3 * sin(w * x)) * min(1, x / 0.006) * min(1, max(0, dur - x) / 0.02)
    }
}

/// Formant "vocal" chop: a saw through three vowel band-passes that glide from one vowel to another.
enum Vowel {
    case ah, ee, oh, oo
    var formants: [(hz: Double, gain: Double)] {
        switch self {
        case .ah: [(800, 1), (1150, 0.6), (2900, 0.3)]
        case .ee: [(300, 1), (2300, 0.55), (3000, 0.4)]
        case .oh: [(450, 1), (800, 0.6), (2830, 0.2)]
        case .oo: [(325, 1), (700, 0.4), (2530, 0.15)]
        }
    }
}

func chop(_ bus: Bus, note: Double, at t: Double, dur: Double, from a: Vowel, to b: Vowel, gain: Double, pan: Double,
          bendDown: Double = 0) {
    let hz = midiHz(note)
    var phase = 0.0
    var filters = [SVF(), SVF(), SVF()]
    let fa = a.formants, fb = b.formants
    bus.add(at: t, dur: dur + 0.03, pan: pan, gain: gain) { x in
        let p = min(1, x / dur)
        let vib = 1 + 0.006 * sin(2 * .pi * 5.5 * x) * smoothstep(0.08, 0.2, x)
        phase += hz * vib * pow(2, -bendDown * p * p / 12) / sampleRate
        let src = saw(phase) + 0.3 * saw(phase * 1.005)
        var out = 0.0
        for k in 0..<3 {
            let f = fa[k].hz + (fb[k].hz - fa[k].hz) * smoothstep(0, 1, p)
            let g = fa[k].gain + (fb[k].gain - fa[k].gain) * p
            out += filters[k].run(src, cutoff: f, q: 6).band * g
        }
        let env = min(1, x / 0.006) * (x < dur ? 1 : max(0, 1 - (x - dur) / 0.03))
        return tanh(1.5 * out) * env
    }
}

// MARK: - Effects

/// Eighth-note ping-pong, darker on every repeat.
func pingPong(_ l: [Float], _ r: [Float], time: Double, feedback: Float) -> (l: [Float], r: [Float]) {
    let d = Int(time * sampleRate)
    var wl = [Float](repeating: 0, count: frameCount), wr = wl
    var dampL: Float = 0, dampR: Float = 0
    let coef = Float(1 - exp(-2 * .pi * 4500 / sampleRate))
    for n in d..<frameCount {
        dampL += coef * (wr[n - d] - dampL)
        dampR += coef * (wl[n - d] - dampR)
        wl[n] = 0.5 * (l[n - d] + r[n - d]) + feedback * dampL
        wr[n] = feedback * dampR
    }
    return (wl, wr)
}

/// A small Freeverb: eight damped combs into four allpasses, with a different spread per side.
func reverb(_ x: [Float], spread: Int, room: Float) -> [Float] {
    let scale = sampleRate / 44_100
    var out = [Float](repeating: 0, count: frameCount)
    for len in [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617] {
        let size = Int(Double(len + spread) * scale)
        var buf = [Float](repeating: 0, count: size)
        var i = 0
        var store: Float = 0
        for n in 0..<frameCount {
            let y = buf[i]
            store = y * 0.6 + store * 0.4
            buf[i] = x[n] + store * room
            out[n] += y
            i = i + 1 == size ? 0 : i + 1
        }
    }
    for len in [556, 441, 341, 225] {
        let size = Int(Double(len + spread) * scale)
        var buf = [Float](repeating: 0, count: size)
        var i = 0
        for n in 0..<frameCount {
            let b = buf[i]
            buf[i] = out[n] + b * 0.5
            out[n] = b - out[n]
            i = i + 1 == size ? 0 : i + 1
        }
    }
    return out.map { $0 * 0.05 }
}

// MARK: - Arrangement

struct Chord {
    let pad: [Double]
    let root: Double      // sub bass, MIDI
    let tones: [Double]   // chord tones around D5 for bells and chops, low to high
}

let gMaj7 = Chord(pad: [55, 59, 62, 66, 71], root: 31, tones: [71, 74, 78, 79, 83])
let a6 = Chord(pad: [57, 61, 64, 66, 69], root: 33, tones: [73, 76, 78, 81, 85])
let fSharpMin7 = Chord(pad: [54, 57, 61, 64, 69], root: 30, tones: [73, 76, 78, 81, 85])
let bMin9 = Chord(pad: [50, 57, 61, 66, 69], root: 35, tones: [73, 74, 78, 81, 86])
let cycle = [gMaj7, a6, fSharpMin7, bMin9]
let dAdd9 = Chord(pad: [50, 57, 62, 64, 66, 69, 74], root: 26, tones: [74, 76, 78, 81, 86])

/// Layers change at (almost) every scene.
enum Section {
    case intro       // 0-4: pumping chords, sub, kick + clap, straight hats, bell cues
    case path        // 4-8: shuffled 16th hats, chords filtered down, bell path and whoosh
    case chops       // 8-12: full, vocal chops enter
    case breakdown   // 12-16: no drums; open pad, slow bells, soft sub, riser
    case drop        // 16-20: everything, bell counter-line over the chops
    case glitch      // 20-24: chops pitched up and stuttered, bell run at 23
    case lift        // 24-26: IV-V into the final hit, snare roll and riser

    init(bar: Int) {
        switch bar {
        case 0, 1: self = .intro
        case 2, 3: self = .path
        case 4, 5: self = .chops
        case 6, 7: self = .breakdown
        case 8, 9: self = .drop
        case 10, 11: self = .glitch
        default: self = .lift
        }
    }
}

/// Chord segments: one chord per bar, except the lift splits into G then A so the final hit resolves to D.
let segments: [(start: Double, dur: Double, chord: Chord)] = (0..<13).flatMap { b -> [(Double, Double, Chord)] in
    let start = Double(b) * bar
    return b == 12 ? [(start, 1, gMaj7), (start + 1, 1, a6)] : [(start, bar, cycle[b % 4])]
}

func padCutoff(_ t: Double) -> Double {
    let barPos = (t.truncatingRemainder(dividingBy: bar)) / bar
    switch Section(bar: Int(t / bar)) {
    case .intro: return 2600 + 1200 * barPos
    case .path: return 1500 + 600 * barPos
    case .chops, .glitch: return 2800 + 1400 * barPos
    case .breakdown: return 900 + 2500 * smoothstep(14.5, 16, t) + 300 * sin(2 * .pi * t / 4)
    case .drop: return 3600 + 1800 * barPos
    case .lift: return 3000 + 3000 * (t - 24) / 2
    }
}

/// Future-bass pump on every beat; none in the breakdown or the ring-out.
func pump(_ t: Double) -> Double {
    guard t < finalHit else { return 1 }
    let depth: Double
    switch Section(bar: Int(t / bar)) {
    case .breakdown: return 1
    case .path: depth = 0.55
    default: depth = 0.8
    }
    let x = t.truncatingRemainder(dividingBy: beat)
    return 1 - depth * min(1, x / 0.004) * (1 - smoothstep(0.02, 0.36, x))
}

let hatVelocity: [Double] = [0.25, 0.5, 0.8, 0.4, 0.3, 0.55, 0.9, 0.45, 0.25, 0.5, 0.8, 0.4, 0.3, 0.6, 0.95, 0.5]
let shuffle = 0.03

/// Chop rhythms as (16th step, tone index, length in 16ths, vowels).
let chopRiffA: [(Int, Int, Int, Vowel, Vowel)] = [
    (0, 2, 2, .oh, .ah), (3, 3, 1, .ee, .ee), (6, 4, 2, .ah, .ee), (8, 3, 1, .oh, .oh), (10, 2, 2, .ah, .oo),
    (13, 1, 1, .ee, .ah),
]
let chopRiffB: [(Int, Int, Int, Vowel, Vowel)] = [
    (0, 4, 1, .ee, .ee), (2, 3, 1, .ah, .ah), (3, 4, 2, .oh, .ee), (6, 2, 1, .ah, .ah), (7, 3, 1, .ee, .ee),
    (8, 4, 3, .oh, .ah), (12, 3, 1, .ee, .oh),
]

struct Hit {
    let t: Double
    let dropFromHz: Double
    let impactGain: Double
    let crashDecay: Double
    let crashCutoff: Double
    let sparks: Int      // 0: no shatter
    let swell: Double    // reverse swell length into the hit, 0 for none
}

let hits = [
    Hit(t: 0, dropFromHz: 110, impactGain: 0.45, crashDecay: 0.6, crashCutoff: 5000, sparks: 0, swell: 0),
    Hit(t: 2, dropFromHz: 160, impactGain: 0.75, crashDecay: 1.1, crashCutoff: 3500, sparks: 22, swell: 0.6),
    Hit(t: 4, dropFromHz: 100, impactGain: 0.45, crashDecay: 0.7, crashCutoff: 5500, sparks: 0, swell: 1.0),
    Hit(t: 8, dropFromHz: 120, impactGain: 0.5, crashDecay: 0.8, crashCutoff: 4500, sparks: 6, swell: 0),
    Hit(t: 10, dropFromHz: 170, impactGain: 0.75, crashDecay: 1.2, crashCutoff: 3500, sparks: 24, swell: 0.8),
    Hit(t: 12, dropFromHz: 95, impactGain: 0.6, crashDecay: 1.6, crashCutoff: 3000, sparks: 0, swell: 1.2),
    Hit(t: 16, dropFromHz: 150, impactGain: 0.7, crashDecay: 1.0, crashCutoff: 4000, sparks: 10, swell: 0),
    Hit(t: 18, dropFromHz: 110, impactGain: 0.45, crashDecay: 0.6, crashCutoff: 6000, sparks: 0, swell: 0.5),
    Hit(t: 20, dropFromHz: 130, impactGain: 0.55, crashDecay: 0.9, crashCutoff: 4500, sparks: 8, swell: 1.0),
    Hit(t: 23, dropFromHz: 0, impactGain: 0, crashDecay: 0.5, crashCutoff: 7000, sparks: 0, swell: 0.4),
    Hit(t: finalHit, dropFromHz: 180, impactGain: 0.8, crashDecay: 2.2, crashCutoff: 3000, sparks: 30, swell: 0),
]

func render() -> (l: [Float], r: [Float]) {
    let drums = Bus(), bassBus = Bus(), pads = Bus(), bells = Bus(), chops = Bus(), fx = Bus()
    var kicks: [Double] = []
    func kickAt(_ t: Double, _ gain: Double) {
        kick(drums, at: t, gain: gain)
        kicks.append(t)
    }

    // Chords and sub.
    for seg in segments {
        let section = Section(bar: Int(seg.start / bar))
        let breakdown = section == .breakdown
        supersaw(pads, notes: seg.chord.pad, at: seg.start, dur: seg.dur, attack: breakdown ? 0.25 : 0.01,
                 release: breakdown ? 0.6 : 0.12, gain: breakdown ? 0.07 : 0.085, cutoff: padCutoff)
        sub(bassBus, note: seg.chord.root, at: seg.start, dur: seg.dur, gain: breakdown ? 0.22 : 0.42)
        if section == .drop || section == .glitch || section == .lift {
            sub(bassBus, note: seg.chord.root + 12, at: seg.start, dur: seg.dur, gain: 0.1)
        }
    }

    for b in 0..<13 {
        let start = Double(b) * bar
        let section = Section(bar: b)
        guard section != .breakdown else { continue }

        // Half-time: kick on 1, clap on 3, ghost kicks that change per section.
        kickAt(start, 1)
        if section != .intro { kickAt(start + 1.75, 0.55) }
        if section == .drop || section == .glitch { kickAt(start + 0.75, 0.45) }
        clap(drums, at: start + 1, gain: 0.75)

        for k in 0..<16 {
            let t = start + Double(k) * 0.125 + (k % 2 == 1 ? shuffle : 0)
            let nextAccent = accents.first { $0 > start + Double(k) * 0.125 } ?? length
            guard t < nextAccent - preHitGap - 0.01 else { continue }
            switch section {
            case .intro:
                if k % 2 == 0 { hat(drums, at: t, gain: 0.3 * hatVelocity[k], decay: 0.02, pan: 0.25) }
            case .path, .chops, .drop:
                hat(drums, at: t, gain: 0.34 * hatVelocity[k], decay: 0.022, pan: 0.25)
                if section != .path, k % 8 == 4 { hat(drums, at: t, gain: 0.16, decay: 0.09, pan: -0.25) }
            case .glitch:
                hat(drums, at: t, gain: 0.34 * hatVelocity[k], decay: 0.018, pan: 0.25)
                if k % 4 == 3 { hat(drums, at: t + 0.0625, gain: 0.14, decay: 0.012, pan: -0.4) }
            case .lift:
                if k % 2 == 0 { hat(drums, at: t, gain: 0.32 * hatVelocity[k], decay: 0.02, pan: 0.25) }
            case .breakdown:
                break
            }
        }

        // Vocal chops.
        if section == .chops || section == .drop || section == .glitch {
            let riff = (section == .chops || b % 2 == 0) ? chopRiffA : chopRiffB
            let c = cycle[b % 4]
            let up = section == .glitch ? 12.0 : 0
            for (step, tone, len, va, vb) in riff {
                let t = start + Double(step) * 0.125 + (step % 2 == 1 ? shuffle : 0)
                let nextAccent = accents.first { $0 > start + Double(step) * 0.125 } ?? length
                guard t + Double(len) * 0.125 < nextAccent - preHitGap else { continue }
                chop(chops, note: c.tones[tone] + up - 12, at: t, dur: Double(len) * 0.125 * 0.8, from: va, to: vb,
                     gain: 0.17, pan: step % 3 == 0 ? -0.25 : 0.25)
            }
        }
    }

    // Glitch stutters: one chop retriggered in 32nds, pitching down, before the next scene's dip.
    for (s, note) in [(11.45, 78.0), (19.45, 81.0), (21.45, 85.0)] {
        for k in 0..<6 {
            chop(chops, note: note - Double(k), at: s + Double(k) * 0.0625, dur: 0.045, from: .ah, to: .ee,
                 gain: 0.13, pan: k % 2 == 0 ? -0.5 : 0.5)
        }
    }

    // Breakdown: a slow "ooh" chop per bar under the pad.
    for (k, note) in [74.0, 73].enumerated() {
        chop(chops, note: note - 12, at: 12.5 + Double(k) * 2, dur: 1.2, from: .oo, to: .oh, gain: 0.09, pan: 0)
    }

    // Lift snare roll 25.0-25.875, getting denser and louder; stops before the dip.
    for k in 0..<14 {
        let t = 25.0 + Double(k) * 0.0625
        guard t < finalHit - preHitGap - 0.02 else { break }
        snareTick(drums, at: t, gain: 0.2 + 0.03 * Double(k))
    }

    // MARK: Choreographed cues

    // 0.5 / 1.0 / 1.5: three bell notes as the words appear.
    for (k, note) in [78.0, 83, 86].enumerated() {
        glassBell(bells, note: note, at: 0.5 + Double(k) * 0.5, gain: 0.2, pan: [-0.3, 0.3, 0][k], decay: 0.3)
    }
    // 2.5 / 3.0 / 3.5: three lighter blips after the first explosion.
    for (k, note) in [88.0, 85, 90].enumerated() {
        blip(bells, note: note, at: 2.5 + Double(k) * 0.5, gain: 0.14, pan: [0.4, -0.4, 0.2][k])
    }
    // 4.5-5.25: the path lights up cell by cell (F#m7, rising).
    for (k, note) in [73.0, 76, 78, 81].enumerated() {
        glassBell(bells, note: note + 12, at: 4.5 + Double(k) * 0.25, gain: 0.17, pan: -0.45 + 0.3 * Double(k), decay: 0.28)
    }
    // 6.0 the ball travels, 6.5 it lands, three balls drop in right after.
    whoosh(fx, at: 6.0, len: 0.5, gain: 0.35)
    landing(fx, at: 6.5, gain: 0.5)
    for (k, note) in [86.0, 90, 93].enumerated() {
        glassBell(bells, note: note, at: [6.53, 6.61, 6.69][k], gain: 0.13, pan: [-0.35, 0.35, 0][k], decay: 0.12)
    }
    // Chops section: sparse bell answers on the off-beats.
    for b in 4...5 {
        let c = cycle[b % 4]
        for (k, step) in [5, 9, 15].enumerated() {
            let t = Double(b) * bar + Double(step) * 0.125 + shuffle
            guard t < Double(b + 1) * bar - preHitGap - 0.05 else { continue }
            glassBell(bells, note: c.tones[4 - k] + 12, at: t, gain: 0.08, pan: k % 2 == 0 ? 0.4 : -0.4, decay: 0.2)
        }
    }
    // Breakdown: slow arpeggio with long tails.
    for b in 6...7 {
        let c = cycle[b % 4]
        for (k, idx) in [0, 2, 4, 3, 1, 2, 4, 3].enumerated() {
            let t = Double(b) * bar + Double(k) * 0.25
            glassBell(bells, note: c.tones[idx], at: t, gain: 0.1, pan: k % 2 == 0 ? -0.35 : 0.35, decay: 0.7)
        }
    }
    // Drop: a bell counter-line over the chops.
    let counter: [(Double, Int)] = [(0.25, 4), (0.75, 3), (1.25, 2), (1.5, 4)]
    for b in 8...9 {
        let c = cycle[b % 4]
        for (k, (pos, idx)) in counter.enumerated() {
            glassBell(bells, note: c.tones[idx] + 12, at: Double(b) * bar + pos, gain: 0.08,
                      pan: k % 2 == 0 ? 0.35 : -0.35, decay: 0.25)
        }
    }
    // 23.0-24.5: seven balls pop in, a D major run up to the leading tone.
    for (k, note) in [74.0, 76, 78, 79, 81, 83, 85].enumerated() {
        let t = 23.0 + Double(k) * 0.25
        glassBell(bells, note: note + 12, at: t, gain: 0.17, pan: -0.6 + 0.2 * Double(k), decay: 0.3)
        blip(bells, note: note, at: t, gain: 0.07, pan: 0)
    }

    // Risers into the breakdown's end and the final hit.
    riser(fx, endingAt: 16 - preHitGap, len: 1.5 - preHitGap, gain: 0.35)
    riser(fx, endingAt: finalHit - preHitGap, len: 1.25 - preHitGap, gain: 0.33)

    for hit in hits {
        if hit.impactGain > 0 {
            impact(fx, at: hit.t, fromHz: hit.dropFromHz, decay: hit.t == finalHit ? 0.8 : 0.32, gain: hit.impactGain)
        }
        crash(fx, at: hit.t, decay: hit.crashDecay, cutoff: hit.crashCutoff, gain: hit.t == 23 ? 0.28 : 0.22)
        if hit.sparks > 0 { shatter(fx, at: hit.t, sparks: hit.sparks, gain: 0.3) }
        if hit.swell > 0 { swell(fx, endingAt: hit.t - preHitGap, len: hit.swell, gain: 0.25) }
    }
    // The breakdown has no drums, so its opening accent gets its own kick.
    kick(fx, at: 12, gain: 0.9)

    // 26.0: the word made of balls bursts; D add9 rings out to silence.
    kick(fx, at: finalHit, gain: 1)
    supersaw(fx, notes: dAdd9.pad, at: finalHit, dur: 0.05, attack: 0.004, release: 3.9, gain: 0.08) { t in
        5000 - 4200 * smoothstep(finalHit, finalHit + 3, t)
    }
    fx.add(at: finalHit, dur: length - finalHit, pan: 0, gain: 0.35) { x in
        sin(2 * .pi * midiHz(dAdd9.root + 12) * x) * min(1, x / 0.005) * exp(-x / 0.9)
    }
    for (k, note) in [86.0, 90, 93, 98, 102].enumerated() {
        glassBell(fx, note: note, at: finalHit + Double(k) * 0.06, gain: 0.12, pan: -0.5 + 0.25 * Double(k), decay: 0.7)
    }

    // Mix.
    let echo = pingPong(bells.l, bells.r, time: 0.25, feedback: 0.35)
    let side = sidechain(kicks)
    let gate = musicGate()
    var l = [Float](repeating: 0, count: frameCount), r = l
    var send = l
    for n in 0..<frameCount {
        let t = Double(n) / sampleRate
        let p = Float(pump(t))
        let bl = bells.l[n] + 0.5 * echo.l[n], br = bells.r[n] + 0.5 * echo.r[n]
        let g = gate[n], s = side[n]
        let cl = chops.l[n] * (0.6 + 0.4 * p), cr = chops.r[n] * (0.6 + 0.4 * p)
        let ml = (pads.l[n] * p + bassBus.l[n] * s + bl + cl + drums.l[n]) * g
        let mr = (pads.r[n] * p + bassBus.r[n] * s + br + cr + drums.r[n]) * g
        l[n] = ml + fx.l[n]
        r[n] = mr + fx.r[n]
        send[n] = (0.4 * (drums.l[n] + drums.r[n]) + 0.7 * (bl + br) + 0.5 * (cl + cr)
            + 0.25 * (pads.l[n] + pads.r[n]) * p) * g + 0.3 * (fx.l[n] + fx.r[n])
    }
    let wetL = reverb(send, spread: 0, room: 0.86), wetR = reverb(send, spread: 23, room: 0.86)
    for n in 0..<frameCount {
        l[n] += wetL[n]
        r[n] += wetR[n]
    }
    return (l, r)
}

/// Kick-triggered duck for the sub.
func sidechain(_ kicks: [Double]) -> [Float] {
    var g = [Float](repeating: 1, count: frameCount)
    for k in kicks {
        let first = Int(k * sampleRate)
        for i in 0..<Int(0.4 * sampleRate) where first + i < frameCount {
            let x = Double(i) / sampleRate
            g[first + i] = min(g[first + i], Float(1 - 0.85 * min(1, x / 0.003) * exp(-x / 0.12)))
        }
    }
    return g
}

/// Dips the music just before each accent and cuts it under the final chord.
func musicGate() -> [Float] {
    var g = [Float](repeating: 1, count: frameCount)
    for a in accents {
        for n in Int((a - preHitGap) * sampleRate)..<Int(a * sampleRate) {
            let into = Double(n) / sampleRate - (a - preHitGap)
            g[n] = Float(1 - 0.75 * min(1, into / 0.012))
        }
    }
    for n in Int(finalHit * sampleRate)..<frameCount {
        g[n] = Float(0.25 * exp(-(Double(n) / sampleRate - finalHit) / 0.04))
    }
    return g
}

/// Look-ahead peak limiter: gain ramps down over 2 ms before a peak and recovers over 150 ms.
func limit(_ l: [Float], _ r: [Float], gain: Float) -> (l: [Float], r: [Float], gain: [Float]) {
    let ceiling = Float(pow(10, ceilingDB / 20))
    let attack = Float(1 / (0.002 * sampleRate)), release = Float(1 / (0.15 * sampleRate))
    var g = (0..<frameCount).map { n in min(1, ceiling / max(abs(l[n] * gain), abs(r[n] * gain), 1e-9)) }
    for n in stride(from: frameCount - 2, through: 0, by: -1) { g[n] = min(g[n], g[n + 1] + attack) }
    for n in 1..<frameCount { g[n] = min(g[n], g[n - 1] + release) }
    let out = { (x: [Float]) in (0..<frameCount).map { n in max(-ceiling, min(ceiling, x[n] * gain * g[n])) } }
    return (out(l), out(r), g)
}

func rms(_ l: [Float], _ r: [Float], ranges: [(Double, Double)]) -> Double {
    var sum = 0.0, count = 0
    for (a, b) in ranges {
        let lo = max(0, Int(a * sampleRate)), hi = min(frameCount, Int(b * sampleRate))
        guard hi > lo else { continue }
        for n in lo..<hi { sum += Double(l[n] * l[n] + r[n] * r[n]) }
        count += 2 * (hi - lo)
    }
    return count == 0 ? 0 : sqrt(sum / Double(count))
}

func rms(_ l: [Float], _ r: [Float], from a: Double, to b: Double) -> Double { rms(l, r, ranges: [(a, b)]) }

let bodyRanges: [(Double, Double)] = (0..<barCount).filter { BarRole(bar: $0) == .body }.map { (Double($0) * bar, Double($0 + 1) * bar) }

func master(_ mix: (l: [Float], r: [Float])) -> (l: [Float], r: [Float]) {
    let target = pow(10, targetBodyRMSDB / 20)
    var gain = Float(target / rms(mix.l, mix.r, ranges: bodyRanges))
    var out = limit(mix.l, mix.r, gain: gain)
    // The limiter takes a little level off; correct once for it.
    gain *= Float(target / rms(out.l, out.r, ranges: bodyRanges))
    out = limit(mix.l, mix.r, gain: gain)

    var active = 0, engagements = 0, deepest: Float = 1
    var wasActive = false
    for g in out.gain {
        let on = g < 0.999
        if on { active += 1; deepest = min(deepest, g) }
        if on, !wasActive { engagements += 1 }
        wasActive = on
    }
    print(String(format: "Limiter: ceiling %.1f dBFS, makeup %.2f dB; acts on %d of %d samples (%.2f%%) in %d engagements; deepest reduction %.2f dB",
                 ceilingDB, dB(Double(gain)), active, frameCount, 100 * Double(active) / Double(frameCount), engagements,
                 dB(Double(deepest))))

    let fadeIn = Int(0.010 * sampleRate), fadeOut = Int(1.0 * sampleRate)
    for n in 0..<frameCount {
        var f: Float = 1
        if n < fadeIn { f = Float(n) / Float(fadeIn) }
        let left = frameCount - 1 - n
        if left < fadeOut { f *= Float(left) / Float(fadeOut) }
        out.l[n] *= f
        out.r[n] *= f
    }
    return (out.l, out.r)
}

func writeWav(_ url: URL, _ l: [Float], _ r: [Float]) throws {
    var data = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = UInt32(frameCount * 4)
    data.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
    data.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16)
    u16(1); u16(2); u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 4); u16(4); u16(16)
    data.append(contentsOf: Array("data".utf8)); u32(bytes)
    data.reserveCapacity(data.count + Int(bytes))
    for n in 0..<frameCount {
        for s in [l[n], r[n]] { u16(UInt16(bitPattern: Int16((s * 32767).rounded()))) }
    }
    try data.write(to: url)
}

// MARK: - Level checks

func analyze(_ url: URL) throws -> Bool {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let frames = AVAudioFrameCount(file.length)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return false }
    try file.read(into: buffer)
    let bits = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int ?? 0
    print("File: \(url.path)")
    print(String(format: "Format: %.0f Hz, %d ch, %d-bit PCM; %lld frames = %.4f s",
                 file.fileFormat.sampleRate, format.channelCount, bits, file.length,
                 Double(file.length) / file.fileFormat.sampleRate))
    var ok = true
    func check(_ pass: Bool, _ what: String) {
        print("\(pass ? "PASS" : "FAIL"): \(what)")
        ok = ok && pass
    }
    check(file.fileFormat.sampleRate == sampleRate && format.channelCount == 2 && Int(file.length) == frameCount
            && (bits == 16 || bits == 24), "48 kHz stereo 16/24-bit PCM, exactly 30.0 s (1,440,000 frames)")
    guard format.channelCount == 2, Int(file.length) == frameCount, let ch = buffer.floatChannelData else {
        return false
    }
    let l = Array(UnsafeBufferPointer(start: ch[0], count: frameCount))
    let r = Array(UnsafeBufferPointer(start: ch[1], count: frameCount))

    func peak(from a: Double, to b: Double) -> Double {
        let lo = Int(a * sampleRate), hi = min(frameCount, Int(b * sampleRate))
        var p: Float = 0
        for n in lo..<hi { p = max(p, abs(l[n]), abs(r[n])) }
        return Double(p)
    }

    let body = dB(rms(l, r, ranges: bodyRanges))
    print("\nBar  Time          RMS dBFS  Peak dBFS  vs body  Role")
    var worst = 0.0
    for i in 0..<barCount {
        let a = Double(i) * bar
        let v = dB(rms(l, r, from: a, to: a + bar))
        let role = BarRole(bar: i)
        let note: String
        switch role {
        case .body:
            worst = max(worst, abs(v - body))
            note = abs(v - body) <= 3 ? "body" : "body  OUT OF RANGE"
        case .breakdown, .ringOut:
            note = "\(role.rawValue) (exempt from ±3 dB)"
        }
        print(String(format: "%3d  %4.1f-%4.1f s  %8.2f  %9.2f  %+7.2f  %@", i + 1, a, a + bar, v,
                     dB(peak(from: a, to: a + bar)), v - body, note))
    }
    let overallPeak = dB(peak(from: 0, to: length))
    var nearCeiling = 0
    let near = Float(pow(10, (ceilingDB - 0.1) / 20))
    for n in 0..<frameCount where max(abs(l[n]), abs(r[n])) >= near { nearCeiling += 1 }
    print(String(format: "\nBody RMS (bars 1-6, 9-13): %.2f dBFS; max body-bar deviation %.2f dB", body, worst))
    print(String(format: "Overall peak: %.2f dBFS; samples within 0.1 dB of the %.1f dBFS ceiling: %d", overallPeak, ceilingDB, nearCeiling))
    print(String(format: "First 30 ms RMS: %.1f dBFS; last 50 ms RMS: %.1f dBFS",
                 dB(rms(l, r, from: 0, to: 0.03)), dB(rms(l, r, from: length - 0.05, to: length))))

    print("\nAccent  RMS 100 ms before  RMS 100 ms after  Delta")
    var accentsOK = true
    for a in accents {
        let after = dB(rms(l, r, from: a, to: a + 0.1))
        let before = dB(rms(l, r, from: a - 0.1, to: a))
        let pass = after >= before + 3
        accentsOK = accentsOK && pass
        print(String(format: "%5.2f s  %17.2f  %16.2f  %+6.2f  %@", a, before, after, after - before, pass ? "ok" : "FAIL"))
    }
    print("")
    check(overallPeak <= -1.0, "peak <= -1.0 dBFS")
    check(worst <= 3, "body bars within ±3 dB of body RMS (breakdown 12-16 s and ring-out 26-30 s exempt)")
    check(body >= -16 && body <= -14, "body RMS in -16...-14 dBFS")
    check(accentsOK, "every accent is at least 3 dB louder in the 100 ms after than the 100 ms before")
    check(dB(rms(l, r, from: length - 0.05, to: length)) < -60, "rings out to silence by 30.0 s (last 50 ms < -60 dBFS)")
    return ok
}

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())
do {
    let path: String
    if args.count == 2, args[0] == "--analyze" {
        path = args[1]
    } else if args.count == 1, !args[0].hasPrefix("-") {
        path = args[0]
        let out = master(render())
        try writeWav(URL(fileURLWithPath: path), out.l, out.r)
    } else {
        FileHandle.standardError.write("usage: music <out.wav> | --analyze <in.wav>\n".data(using: .utf8)!)
        exit(2)
    }
    exit(try analyze(URL(fileURLWithPath: path)) ? 0 : 1)
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
