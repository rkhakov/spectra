/// Six hues spread around the spectrum plus white pearl, far enough apart to tell at a glance.
public enum BallColor: Int, CaseIterable, Sendable {
    case red, yellow, green, cyan, blue, violet, pearl
}

public struct Cell: Hashable, Sendable {
    public let row: Int
    public let col: Int

    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }
}

public struct Placement: Hashable, Sendable {
    public let cell: Cell
    public let color: BallColor
}

/// Balls removed at once, possibly from several lines, and the points they scored.
public struct Clear: Equatable, Sendable {
    public let balls: [Placement]
    public let points: Int
}

/// Everything one move did, in the order it happened.
public struct Turn: Sendable {
    public let path: [Cell]
    public let moveClear: Clear?
    public let spawned: [Placement]
    public let spawnClear: Clear?
}

public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public struct Game: Sendable {
    public static let size = 9
    public static let previewCount = 3
    public static let initialCount = 5
    public static let minLine = 5

    public private(set) var preview: [BallColor]
    public private(set) var score = 0
    private var board: [BallColor?]
    private var rng: SplitMix64

    public init(seed: UInt64 = .random(in: .min ... .max)) {
        rng = SplitMix64(seed: seed)
        board = Array(repeating: nil, count: Self.size * Self.size)
        preview = []
        preview = randomColors(Self.initialCount)
        _ = spawn()
    }

    init(board: [BallColor?], preview: [BallColor], seed: UInt64 = 1) {
        precondition(board.count == Self.size * Self.size)
        self.board = board
        self.preview = preview
        rng = SplitMix64(seed: seed)
    }

    #if DEBUG
    /// Four reds in a row with a fifth one nearby, among a crowd of every color, to look at
    /// a clear and at color contrast without playing for them (launch with SPECTRA_DEMO=1).
    public static func demo() -> Game {
        var board = [BallColor?](repeating: nil, count: size * size)
        var rng = SplitMix64(seed: 7)
        for i in board.indices where Int.random(in: 0..<10, using: &rng) < 5 {
            board[i] = BallColor.allCases.dropFirst().randomElement(using: &rng)
        }
        for col in 2..<6 { board[4 * size + col] = .red }
        board[4 * size + 6] = nil
        board[7 * size + 6] = .red
        for (row, col) in [(5, 6), (6, 6), (3, 6), (8, 6)] { board[row * size + col] = nil }
        return Game(board: board, preview: [.pearl, .violet, .yellow])
    }
    #endif

    /// The game ends when the falling balls filled the board and made no line.
    public var isOver: Bool { !board.contains(nil) }

    public subscript(cell: Cell) -> BallColor? { board[index(cell)] }

    public var balls: [Placement] {
        board.indices.compactMap { i in board[i].map { Placement(cell: cell(i), color: $0) } }
    }

    /// Shortest orthogonal path through empty cells, both ends included.
    public func path(from start: Cell, to goal: Cell) -> [Cell]? {
        guard inBounds(start), inBounds(goal), self[start] != nil, self[goal] == nil else { return nil }
        var previous: [Int: Int] = [index(start): index(start)]
        var queue = [index(start)]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            if current == index(goal) {
                var path = [current]
                while path[0] != index(start) { path.insert(previous[path[0]]!, at: 0) }
                return path.map(cell)
            }
            let c = cell(current)
            for (dr, dc) in [(0, 1), (1, 0), (0, -1), (-1, 0)] {
                let next = Cell(row: c.row + dr, col: c.col + dc)
                guard inBounds(next), self[next] == nil, previous[index(next)] == nil else { continue }
                previous[index(next)] = current
                queue.append(index(next))
            }
        }
        return nil
    }

    /// Plays one move. Returns nil, and changes nothing, when the move is illegal.
    public mutating func move(from start: Cell, to goal: Cell) -> Turn? {
        guard !isOver, let path = path(from: start, to: goal) else { return nil }
        board[index(goal)] = board[index(start)]
        board[index(start)] = nil
        if let clear = clearLines() {
            return Turn(path: path, moveClear: clear, spawned: [], spawnClear: nil)
        }
        let spawned = spawn()
        return Turn(path: path, moveClear: nil, spawned: spawned, spawnClear: clearLines())
    }

    private mutating func spawn() -> [Placement] {
        let empties = board.indices.filter { board[$0] == nil }.shuffled(using: &rng)
        var placed: [Placement] = []
        for (i, color) in zip(empties, preview) {
            board[i] = color
            placed.append(Placement(cell: cell(i), color: color))
        }
        preview = randomColors(Self.previewCount)
        return placed
    }

    private mutating func clearLines() -> Clear? {
        var hit = Set<Int>()
        var points = 0
        for (dr, dc) in [(0, 1), (1, 0), (1, 1), (1, -1)] {
            for i in board.indices {
                guard let color = board[i] else { continue }
                let c = cell(i)
                let before = Cell(row: c.row - dr, col: c.col - dc)
                if inBounds(before), self[before] == color { continue }  // not the start of a run
                var run = [i]
                var next = Cell(row: c.row + dr, col: c.col + dc)
                while inBounds(next), self[next] == color {
                    run.append(index(next))
                    next = Cell(row: next.row + dr, col: next.col + dc)
                }
                if run.count >= Self.minLine {
                    hit.formUnion(run)
                    points += run.count * (run.count - 4)
                }
            }
        }
        guard !hit.isEmpty else { return nil }
        let balls = hit.sorted().map { Placement(cell: cell($0), color: board[$0]!) }
        for i in hit { board[i] = nil }
        score += points
        return Clear(balls: balls, points: points)
    }

    private mutating func randomColors(_ count: Int) -> [BallColor] {
        (0..<count).map { _ in BallColor.allCases.randomElement(using: &rng)! }
    }

    private func inBounds(_ c: Cell) -> Bool {
        (0..<Self.size).contains(c.row) && (0..<Self.size).contains(c.col)
    }

    private func index(_ c: Cell) -> Int { c.row * Self.size + c.col }
    private func cell(_ i: Int) -> Cell { Cell(row: i / Self.size, col: i % Self.size) }
}
