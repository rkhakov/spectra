import QuartzCore
import SpectraCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ScorePopup: Identifiable {
    let id = UUID()
    let points: Int
    /// Where the cleared balls were, in board units.
    let at: SIMD2<Float>
    let color: BallColor
}

@MainActor @Observable
final class GameModel {
    private(set) var game = GameModel.freshGame()
    /// Score as the player has seen it land; trails `game.score` while clears animate.
    private(set) var shownScore = 0
    private(set) var best = UserDefaults.standard.integer(forKey: "best")
    private(set) var popups: [ScorePopup] = []
    private(set) var showsGameOver = false
    private(set) var hasMoved = false
    var showsSettings = false
    /// The game before the last move, for one step of undo.
    private var previous: Game?
    var showsPathPreview = UserDefaults.standard.object(forKey: "pathPreview") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsPathPreview, forKey: "pathPreview") }
    }

    private var selected: Cell?
    private var generation = 0
    @ObservationIgnored let scene = BoardScene()
    @ObservationIgnored let audio: Audio

    init(audio: Audio) {
        self.audio = audio
        scene.reset(to: game, appearing: true, at: CACurrentMediaTime())
    }

    var canUndo: Bool { previous != nil }

    func toggleSettings() {
        withAnimation(.spring(duration: 0.35, bounce: 0.2)) { showsSettings.toggle() }
    }

    func newGame() {
        restart(with: Self.freshGame(), appearing: true)
        previous = nil
    }

    func undo() {
        guard let previous else { return }
        restart(with: previous, appearing: false)
        self.previous = nil
    }

    func resetBest() {
        best = shownScore
        UserDefaults.standard.set(best, forKey: "best")
    }

    func hover(_ cell: Cell?) {
        let path = showsPathPreview ? cell.flatMap { target in selected.flatMap { game.path(from: $0, to: target) } } ?? [] : []
        scene.setHover(cell, path: path)
    }

    func tap(_ cell: Cell) {
        let now = CACurrentMediaTime()
        guard !game.isOver, now >= scene.busyUntil else { return }
        if game[cell] != nil {
            selected = selected == cell ? nil : cell
            scene.select(selected, at: now)
            if selected != nil { feedback(.select) }
            #if os(macOS)
            hover(cell)  // refresh the path preview under the pointer; touch screens have no hover
            #endif
            return
        }
        guard let from = selected else { return }
        let before = game
        guard let turn = game.move(from: from, to: cell) else {
            scene.reject(cell, at: now)
            feedback(.reject)
            return
        }
        previous = before
        selected = nil
        hasMoved = true
        feedback(.move)
        let timeline = scene.play(turn, preview: game.preview, at: now)
        if timeline.clears.first?.at != timeline.landsAt { after(timeline.landsAt - now) { self.feedback(.land) } }
        for (i, at) in timeline.spawnsAt.enumerated() { after(at - now) { self.feedback(.spawn(index: i)) } }
        for (at, clear) in timeline.clears { after(at - now) { self.land(clear) } }
        if game.isOver {
            after(scene.busyUntil - now + 0.4) {
                self.showsGameOver = true
                self.feedback(.gameOver)
            }
        }
    }

    private func restart(with game: Game, appearing: Bool) {
        generation += 1
        self.game = game
        shownScore = game.score
        popups = []
        selected = nil
        showsGameOver = false
        scene.reset(to: game, appearing: appearing, at: CACurrentMediaTime())
    }

    private func land(_ clear: Clear) {
        feedback(.clear(balls: clear.balls.count))
        let sum = clear.balls.reduce(SIMD2<Float>.zero) { $0 + BoardScene.center($1.cell) }
        let popup = ScorePopup(points: clear.points, at: sum / Float(clear.balls.count), color: clear.balls[0].color)
        popups.append(popup)
        withAnimation(.snappy) { shownScore += clear.points }
        if shownScore > best {
            best = shownScore
            UserDefaults.standard.set(best, forKey: "best")
        }
        after(1.2) { self.popups.removeAll { $0.id == popup.id } }
    }

    /// Sound, and on iPhone a matching tap of the haptic engine.
    private func feedback(_ effect: Audio.Effect) {
        audio.play(effect)
        #if os(iOS)
        switch effect {
        case .select: UISelectionFeedbackGenerator().selectionChanged()
        case .move: break
        case .land: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .spawn: UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
        case .clear: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .reject: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .gameOver: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
        #endif
    }

    /// Runs `action` after `delay` unless the board was restarted meanwhile.
    private func after(_ delay: Double, _ action: @escaping @MainActor () -> Void) {
        let started = generation
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0, delay)))
            if generation == started { action() }
        }
    }

    private static func freshGame() -> Game {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SPECTRA_DEMO"] != nil { return .demo() }
        #endif
        return Game()
    }
}
