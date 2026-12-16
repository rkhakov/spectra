import Testing
@testable import SpectraCore

/// Builds a game from 9 rows of text: `.` is empty; r a l j z v o are red, pearl, green, cyan, blue, violet, yellow.
private func game(_ rows: [String], preview: [BallColor] = [.red, .red, .red], seed: UInt64 = 1) -> Game {
    let letters: [Character: BallColor] = ["r": .red, "a": .pearl, "l": .green, "j": .cyan, "z": .blue, "v": .violet, "o": .yellow]
    let padded = rows + Array(repeating: ".........", count: 9 - rows.count)
    let board = padded.flatMap { $0.map { letters[$0] } }
    return Game(board: board, preview: preview, seed: seed)
}

private func c(_ row: Int, _ col: Int) -> Cell { Cell(row: row, col: col) }

@Test func pathGoesAroundBalls() {
    let g = game([
        "z.a......",
        ".a.......",
    ])
    #expect(g.path(from: c(0, 0), to: c(0, 1)) == [c(0, 0), c(0, 1)])
    // (1,1) and (0,2) are taken, so the path to (1,2) goes around them.
    let p = g.path(from: c(0, 0), to: c(1, 2))!
    #expect(p.first == c(0, 0) && p.last == c(1, 2))
    #expect(!p.contains(c(1, 1)) && !p.contains(c(0, 2)))
}

@Test func noDiagonalStepsAndNoPathThroughBalls() {
    let g = game([
        "za.......",
        "a........",
    ])
    #expect(g.path(from: c(0, 0), to: c(1, 1)) == nil)
    #expect(g.path(from: c(0, 0), to: c(0, 0)) == nil)
}

@Test func lineOfFiveScoresFiveAndKeepsPreview() {
    var g = game([
        "rrrr.....",
        "....r....",
    ], preview: [.blue, .blue, .blue])
    let turn = g.move(from: c(1, 4), to: c(0, 4))!
    #expect(turn.moveClear?.points == 5)
    #expect(turn.moveClear?.balls.count == 5)
    #expect(turn.spawned.isEmpty)
    #expect(g.preview == [.blue, .blue, .blue])
    #expect(g.score == 5)
    #expect(g.balls.isEmpty)
}

@Test(arguments: [(5, 5), (6, 12), (7, 21), (8, 32), (9, 45)])
func lineScoresNTimesNMinusFour(length: Int, points: Int) {
    let row = String(repeating: "j", count: length - 1) + String(repeating: ".", count: 10 - length)
    var g = game([String(row.prefix(9)), "........j"])
    // Drop the missing ball into the last cell of the run.
    let target = c(0, length - 1)
    let turn = g.move(from: c(1, 8), to: target)!
    #expect(turn.moveClear?.points == points)
}

@Test func diagonalLinesCount() {
    var g = game([
        "v........",
        ".v.......",
        "..v......",
        "...v.....",
        ".........",
        ".........",
        "....v....",
    ])
    #expect(g.move(from: c(6, 4), to: c(4, 4))?.moveClear?.points == 5)
}

@Test func crossingLinesScoreFullyAndShareTheBallOnce() {
    var g = game([
        "....l....",
        "....l....",
        "....l....",
        "....l....",
        "llll.....",
        ".........",
        "........l",
    ])
    let clear = g.move(from: c(6, 8), to: c(4, 4))!.moveClear!
    #expect(clear.points == 10)
    #expect(clear.balls.count == 9)
}

@Test func moveWithoutLineDropsPreviewAndRefillsIt() {
    var g = game(["z........"], preview: [.red, .pearl, .green])
    let turn = g.move(from: c(0, 0), to: c(8, 8))!
    #expect(turn.moveClear == nil)
    #expect(turn.spawned.map(\.color) == [.red, .pearl, .green])
    #expect(g.balls.count == 4)
    #expect(g.preview.count == 3)
}

@Test func fillingTheBoardWithoutALineEndsTheGame() {
    // Two empty cells, three balls in preview: they fill the board and nothing lines up.
    let rows = (0..<9).map { r in
        String((0..<9).map { col in Array("razvjloaz")[(col + r * 3) % 9] })
    }
    var full = rows
    full[8] = String(full[8].dropLast(2)) + ".."
    var g = game(full, preview: [.yellow, .yellow, .yellow])
    #expect(!g.isOver)
    let turn = g.move(from: c(8, 6), to: c(8, 7))!
    #expect(turn.spawned.count == 2)
    #expect(g.isOver)
    #expect(g.move(from: c(0, 0), to: c(0, 1)) == nil)
}

@Test func newGameStartsWithFiveBallsAndThreeInPreview() {
    let g = Game(seed: 42)
    #expect(g.balls.count == Game.initialCount)
    #expect(g.preview.count == Game.previewCount)
    #expect(g.score == 0)
}
