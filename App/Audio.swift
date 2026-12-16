import AVFoundation
import Observation

/// Sound effects and ambient music, all synthesized at runtime: the app ships no audio files.
/// The four settings persist in UserDefaults.
@MainActor @Observable
final class Audio {
    enum Effect {
        case select, move, land, reject, gameOver
        case spawn(index: Int)
        case clear(balls: Int)
    }

    var effectsOn: Bool { didSet { save(effectsOn, "effectsOn") } }
    var effectsVolume: Double { didSet { save(effectsVolume, "effectsVolume") } }
    var musicOn: Bool { didSet { save(musicOn, "musicOn") } }
    var musicVolume: Double { didSet { save(musicVolume, "musicVolume") } }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    @ObservationIgnored private let effectsMixer = AVAudioMixerNode()
    @ObservationIgnored private let musicMixer = AVAudioMixerNode()
    @ObservationIgnored private let music = AmbientMusic(sampleRate: 44_100)
    @ObservationIgnored private var players: [AVAudioPlayerNode] = []
    @ObservationIgnored private var nextPlayer = 0

    init() {
        let d = UserDefaults.standard
        d.register(defaults: ["effectsOn": true, "effectsVolume": 0.7, "musicOn": true, "musicVolume": 0.45])
        effectsOn = d.bool(forKey: "effectsOn")
        effectsVolume = d.double(forKey: "effectsVolume")
        musicOn = d.bool(forKey: "musicOn")
        musicVolume = d.double(forKey: "musicVolume")

        let effectsReverb = AVAudioUnitReverb()
        effectsReverb.loadFactoryPreset(.mediumHall)
        effectsReverb.wetDryMix = 18
        let musicReverb = AVAudioUnitReverb()
        musicReverb.loadFactoryPreset(.largeHall2)
        musicReverb.wetDryMix = 45
        let source = Self.sourceNode(music, format: format)
        for node in [effectsMixer, musicMixer, effectsReverb, musicReverb, source] as [AVAudioNode] { engine.attach(node) }
        for _ in 0..<10 {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: effectsMixer, format: format)
            players.append(player)
        }
        engine.connect(effectsMixer, to: effectsReverb, format: nil)
        engine.connect(effectsReverb, to: engine.mainMixerNode, format: nil)
        engine.connect(source, to: musicMixer, format: format)
        engine.connect(musicMixer, to: musicReverb, format: nil)
        engine.connect(musicReverb, to: engine.mainMixerNode, format: nil)
        apply()
        do {
            #if os(iOS)
            // Ambient: mixes with the player's own music and follows the silent switch.
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            #endif
            try engine.start()
            players.forEach { $0.play() }
        } catch {
            print("Spectra: audio is off, the engine did not start: \(error)")
        }
    }

    func play(_ effect: Effect) {
        guard effectsOn, engine.isRunning else { return }
        let player = players[nextPlayer]
        nextPlayer = (nextPlayer + 1) % players.count
        player.scheduleBuffer(render(effect), at: nil, options: .interrupts)
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        apply()
    }

    private func apply() {
        effectsMixer.outputVolume = Float(effectsVolume)
        musicMixer.outputVolume = Float(musicVolume)
        music.isOn = musicOn
    }

    /// Built outside the main actor: the render block runs on the audio thread.
    private nonisolated static func sourceNode(_ music: AmbientMusic, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, bufferList in
            let out = UnsafeMutableAudioBufferListPointer(bufferList)[0].mData!.assumingMemoryBound(to: Float.self)
            for i in 0..<Int(frameCount) { out[i] = music.next() }
            return noErr
        }
    }

    // MARK: Synthesis

    private static let pentatonic: [Double] = [0, 2, 4, 7, 9, 12, 14, 16, 19, 21, 24, 26, 28]

    private func render(_ effect: Effect) -> AVAudioPCMBuffer {
        switch effect {
        case .select:
            return buffer(0.5) { t in 0.22 * bell(t, hz(88), decay: 9) }
        case .move:
            var noise = Noise()
            return buffer(0.28) { t in
                let env = sin(.pi * min(1, t / 0.28))
                return 0.10 * env * env * noise.lowpassed(cutoff: 0.03 + 0.05 * t / 0.28)
            }
        case .land:
            return buffer(0.25) { (t: Double) -> Double in
                let thump: Double = sin(2 * .pi * 150 * t * (1 - 0.6 * t)) * exp(-t * 26)
                let click: Double = sin(2 * .pi * 2400 * t) * exp(-t * 180)
                return 0.30 * thump + 0.04 * click
            }
        case .spawn(let index):
            let f = hz(76 + Self.pentatonic[index * 2 % Self.pentatonic.count])
            return buffer(0.3) { t in
                let glide = f * (1 + 0.6 * (1 - exp(-t * 40)))
                return 0.14 * sin(2 * .pi * glide * t) * exp(-t * 20) * min(1, t * 300)
            }
        case .clear(let balls):
            let notes = min(balls + 1, Self.pentatonic.count)
            let gap = 0.055
            return buffer(gap * Double(notes) + 1.4) { t in
                var s = 0.0
                for i in 0..<notes where t >= gap * Double(i) {
                    s += bell(t - gap * Double(i), hz(72 + Self.pentatonic[i]), decay: 4)
                }
                return 0.11 * s
            }
        case .reject:
            return buffer(0.3) { t in 0.22 * (sin(2 * .pi * 98 * t) + 0.4 * sin(2 * .pi * 196 * t)) * exp(-t * 16) * min(1, t * 200) }
        case .gameOver:
            let notes: [Double] = [76, 72, 69, 64]
            return buffer(2.6) { t in
                var s = 0.0
                for (i, n) in notes.enumerated() where t >= 0.22 * Double(i) {
                    s += bell(t - 0.22 * Double(i), hz(n), decay: 2.2)
                }
                return 0.12 * s
            }
        }
    }

    private func buffer(_ duration: Double, _ sample: (Double) -> Double) -> AVAudioPCMBuffer {
        let count = AVAudioFrameCount(duration * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        let out = buffer.floatChannelData![0]
        for i in 0..<Int(count) {
            let t = Double(i) / format.sampleRate
            let fadeOut = min(1, (duration - t) / 0.02)
            out[i] = Float(sample(t) * fadeOut)
        }
        return buffer
    }
}

private func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

/// A struck glass bell: a few partials that die away at different speeds.
private func bell(_ t: Double, _ f: Double, decay: Double) -> Double {
    let attack = min(1, t * 400)
    let body = sin(2 * .pi * f * t) + 0.45 * sin(2 * .pi * 2.01 * f * t) * exp(-t * 4) + 0.2 * sin(2 * .pi * 2.76 * f * t) * exp(-t * 9)
    return attack * body * exp(-t * decay)
}

private struct Noise {
    private var state: UInt32 = 22_222
    private var low = 0.0

    mutating func lowpassed(cutoff: Double) -> Double {
        state = state &* 1_664_525 &+ 1_013_904_223
        let white = Double(state) / Double(UInt32.max) * 2 - 1
        low += cutoff * (white - low)
        return low * 6
    }
}

/// Slow pad chords with random bell notes on top. `next()` runs on the audio thread;
/// `isOn` is the only state the main thread touches.
final class AmbientMusic: @unchecked Sendable {
    var isOn = true

    private let sampleRate: Double
    private var sample = 0
    private var level = 0.0
    private var seed: UInt32 = 7
    private var nextBell = 2.0
    private var bells: [(start: Double, f: Double, gain: Double)] = []
    private var low = 0.0

    /// Am9, Fmaj9, Cmaj7, G6 as MIDI notes.
    private let chords: [[Double]] = [
        [45, 57, 60, 64, 67, 71],
        [41, 53, 57, 60, 64, 67],
        [48, 55, 59, 64, 67, 72],
        [43, 55, 59, 62, 64, 69],
    ]
    private let chordLength = 9.0
    private let scale: [Double] = [69, 72, 74, 76, 79, 81, 84, 86, 88]

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        bells.reserveCapacity(8)
    }

    func next() -> Float {
        level += ((isOn ? 1 : 0) - level) * 0.00005
        guard level > 0.0001 else { return 0 }
        let t = Double(sample) / sampleRate
        sample += 1

        let position = t / chordLength
        let index = Int(position) % chords.count
        let blend = smoothstep(0.7, 1.0, position - floor(position))
        var pad = voice(chords[index], t) * (1 - blend)
        if blend > 0 { pad += voice(chords[(index + 1) % chords.count], t) * blend }
        low += 0.08 * (pad - low)

        if t >= nextBell {
            if bells.count >= 8 { bells.removeFirst() }
            bells.append((t, hz(scale[Int(random() * Double(scale.count))]), 0.5 + 0.5 * random()))
            nextBell = t + 0.8 + random() * 2.6
        }
        var chime = 0.0
        for b in bells { chime += b.gain * bell(t - b.start, b.f, decay: 1.4) }
        bells.removeAll { t - $0.start > 4 }

        return Float(level * (0.11 * low + 0.035 * chime))
    }

    private func voice(_ notes: [Double], _ t: Double) -> Double {
        var s = 0.0
        for (i, n) in notes.enumerated() {
            let f = hz(n)
            let swell = 1 + 0.25 * sin(2 * .pi * (0.05 + 0.013 * Double(i)) * t + Double(i))
            let gain = i == 0 ? 1.3 : 0.7
            s += gain * swell * (sin(2 * .pi * f * t) + sin(2 * .pi * f * 1.003 * t) + 0.2 * sin(2 * .pi * 2 * f * t))
        }
        return s / Double(notes.count)
    }

    private func random() -> Double {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Double(seed) / Double(UInt32.max)
    }

    private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let k = min(1, max(0, (x - a) / (b - a)))
        return k * k * (3 - 2 * k)
    }
}
