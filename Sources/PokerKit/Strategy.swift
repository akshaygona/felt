/// What one seat should do at one decision point, for every hand it could hold.
public struct NodeStrategy: Sendable {
    public let seat: Int
    /// Fold first, then check or call, then raises from small to large.
    public let moves: [Move]
    /// `frequency[m][c]` is how often combo `c` plays `moves[m]`. The moves of one combo add up to 1.
    public let frequency: [[Float]]
    /// `ev[m][c]` is the money, in cents, combo `c` ends up with on average after `moves[m]`,
    /// compared with folding right now. Folding is 0.
    public let ev: [[Float]]

    public init(seat: Int, moves: [Move], frequency: [[Float]], ev: [[Float]]) {
        self.seat = seat
        self.moves = moves
        self.frequency = frequency
        self.ev = ev
    }
}

/// One betting round to solve: the table as the round began, and what each seat could hold then.
public struct Spot: Sendable {
    /// Before anyone acted this round: blinds just posted, or board cards just dealt.
    public var start: HandState
    /// By seat. Ranges of folded seats are ignored.
    public var ranges: [HandRange]
    /// Moves already made this round. Their exact sizes are always part of the solution.
    public var path: [Move]

    public init(start: HandState, ranges: [HandRange], path: [Move] = []) {
        self.start = start
        self.ranges = ranges
        self.path = path
    }
}

/// An approximate equilibrium for one betting round, for every seat in the hand.
public struct RoundSolution: Sendable {
    /// The strategy after these moves of the round, or nil if that line is not in the tree.
    public let node: @Sendable ([Move]) -> NodeStrategy?
    /// Two players left: converges to equilibrium. Three or more: a good estimate, with no such guarantee.
    public let isEstimate: Bool
    /// How far a perfect opponent could still beat this strategy, as a share of the pot, when it was measured.
    public let exploitability: Double?

    public init(isEstimate: Bool, exploitability: Double? = nil, node: @escaping @Sendable ([Move]) -> NodeStrategy?) {
        self.isEstimate = isEstimate
        self.exploitability = exploitability
        self.node = node
    }
}

public enum Effort: Sendable {
    /// For practice, where the next hand should appear at once.
    case quick
    /// For live advice.
    case full
}

public enum Solver {
    /// Solves the round `spot` describes. `progress` receives usable early answers while it keeps improving.
    /// Runs on the calling thread and stops early when the current task is cancelled.
    public static func solve(_ spot: Spot, effort: Effort = .full,
                             progress: ((RoundSolution) -> Void)? = nil) -> RoundSolution {
        spot.start.street == .preflop
            ? PreflopSolver.solve(spot, effort: effort)
            : PostflopSolver.solve(spot, effort: effort, progress: progress)
    }
}

extension NodeStrategy {
    /// How often each move is played by the combos in one grid square, weighted by how likely `range` makes them.
    /// All zeros when the range does not contain the square.
    public func mix(_ square: HandClass, range: HandRange) -> [Double] {
        let total = square.combos.reduce(Float(0)) { $0 + range.weights[$1] }
        guard total > 0 else { return moves.map { _ in 0 } }
        return moves.indices.map { m in
            Double(square.combos.reduce(Float(0)) { $0 + range.weights[$1] * frequency[m][$1] } / total)
        }
    }
}

extension HandState {
    /// "Fold", "Call $5", "Bet $12", "Raise to $12", "All-in $84", for the seat whose turn it is.
    /// `amount` writes the money, in dollars unless told otherwise.
    public func describe(_ move: Move, amount: (Int) -> String = { $0.money }) -> String {
        guard let seat = actor else { return "" }
        switch move {
        case .fold: return "Fold"
        case .check: return "Check"
        case .call: return toCall(seat) == stacks[seat] ? "Call all-in \(amount(toCall(seat)))" : "Call \(amount(toCall(seat)))"
        case .raise(let total):
            if total >= bets[seat] + stacks[seat] { return "All-in \(amount(total))" }
            return toMatch == 0 ? "Bet \(amount(total))" : "Raise to \(amount(total))"
        }
    }
}
