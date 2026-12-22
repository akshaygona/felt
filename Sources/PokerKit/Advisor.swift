/// The best move for the hero at one decision, and why.
public struct Advice: Sendable {
    public struct Option: Hashable, Identifiable, Sendable {
        public let move: Move
        /// How often perfect play picks this move with exactly this hand.
        public let frequency: Double
        /// Average result in cents from here on. Folding is 0.
        public let ev: Double
        public var id: Move { move }
    }

    /// Fold first, then check or call, then raises from small to large.
    public let options: [Option]
    /// The hero's share of the pot at showdown against what the others can hold.
    public let equity: Double
    /// The share a call needs to break even, when there is something to call.
    public let price: Double?
    /// Cents in the middle when the hero acts.
    public let pot: Int
    public let bigBlind: Int
    /// Short facts behind the answer, most useful first.
    public let reasons: [String]
    /// What the hero should do with every hand here, not only this one.
    public let node: NodeStrategy
    /// What each seat can hold now, judged by everything it did. By seat.
    public let ranges: [HandRange]
    /// Three or more players are still in, so this is a strong estimate and not a solved answer.
    public let isEstimate: Bool
    /// False while the solver is still improving the answer.
    public let isFinal: Bool

    public var best: Option { options.max { $0.frequency < $1.frequency }! }

    /// Cents given up by choosing `move` instead of the best one. Never negative: moves that perfect play mixes are
    /// worth the same, apart from solver noise.
    public func loss(_ move: Move) -> Double {
        options.first { $0.move == move }.map { max(0, best.ev - $0.ev) } ?? 0
    }

    /// Losses are measured against the pot, but never against less than five big blinds: before the flop the pot is
    /// so small that a trivial slip would look like a disaster. A move perfect play picks one time in ten is right.
    public func verdict(_ move: Move) -> Verdict {
        if move == best.move { return .best }
        let share = loss(move) / Double(max(pot, 5 * bigBlind))
        if share < 0.01 || options.contains(where: { $0.move == move && $0.frequency >= 0.1 }) { return .good }
        return share < 0.03 ? .inaccuracy : share < 0.08 ? .mistake : .blunder
    }
}

/// How good a move was, by how much of the pot it gives up on average.
public enum Verdict: Int, CaseIterable, Comparable, Sendable {
    case best, good, inaccuracy, mistake, blunder

    public var name: String { ["Best move", "Also good", "Inaccuracy", "Mistake", "Blunder"][rawValue] }
    /// Best and good both count as right.
    public var isRight: Bool { self <= .good }
    public static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
}

/// One decision the hero made in a finished hand.
public struct GradedMove: Identifiable, Sendable {
    /// Position in `Hand.events`.
    public let id: Int
    public let move: Move
    public let advice: Advice
    /// Cents given up.
    public let loss: Double
}

/// Follows a hand street by street, keeps track of what everyone can hold, and answers what to do.
public actor Advisor {
    private struct Round {
        let spot: Spot
        let solution: RoundSolution
    }

    /// Nobody plays exactly like the solver, so a hand it would never play this way keeps a small chance.
    private static let doubt: Float = 0.005

    private let effort: Effort
    private let amount: @Sendable (Int) -> String
    /// Solved betting rounds of the current hand, by street.
    private var solved: [Street: Round] = [:]

    /// `amount` writes the money in the reasons, in dollars unless told otherwise.
    public init(effort: Effort = .full, amount: @escaping @Sendable (Int) -> String = { $0.money }) {
        self.effort = effort
        self.amount = amount
    }

    /// The best move for the hero, first quickly and then refined. Finishes at once when it is not the hero's turn.
    /// Stop reading the stream to cancel the work.
    public nonisolated func advice(for hand: Hand) -> AsyncStream<Advice> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await self.advise(hand) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The strategy for whoever acts next. Practice opponents play from it, and calling it early means the
    /// answer is ready by the time it is needed.
    @discardableResult
    public func strategy(for hand: Hand) -> NodeStrategy? {
        guard let (rounds, ranges) = follow(hand), let last = rounds.last else { return nil }
        let spot = Spot(start: last.start, ranges: ranges, path: last.path)
        return solve(spot)?.node(last.path)
    }

    /// Grades every decision the hero made.
    public func review(_ hand: Hand) -> [GradedMove] {
        guard let hero = hand.cards[hand.hero], hero.count == 2 else { return [] }
        var graded: [GradedMove] = []
        var ranges = [HandRange](repeating: .full, count: hand.seats.count)
        var event = 0
        for round in Self.rounds(of: hand) {
            let spot = Spot(start: round.start, ranges: ranges, path: round.path)
            guard let solution = solve(spot) else { return graded }
            var state = round.start
            for (i, move) in round.path.enumerated() {
                let path = Array(round.path.prefix(i))
                guard let node = solution.node(path) else { return graded }
                if node.seat == hand.hero {
                    let advice = Self.advice(hand: hand, state: state, node: node, solution: solution, path: path, ranges: ranges, isFinal: true, amount: amount)
                    graded.append(GradedMove(id: event, move: move, advice: advice, loss: advice.loss(move)))
                }
                Self.narrow(&ranges, by: move, at: node)
                try? state.play(move)
                event += 1
            }
            event += 1  // the board cards that ended the round
        }
        return graded
    }

    private func advise(_ hand: Hand, report: @escaping @Sendable (Advice) -> Void) {
        let state = hand.state
        guard state.actor == hand.hero, hand.heroCards.count == 2, let (rounds, ranges) = follow(hand), let last = rounds.last else { return }
        let spot = Spot(start: last.start, ranges: ranges, path: last.path)

        func answer(_ solution: RoundSolution, isFinal: Bool) -> Advice? {
            var now = ranges
            for (i, move) in last.path.enumerated() {
                guard let node = solution.node(Array(last.path.prefix(i))) else { return nil }
                Self.narrow(&now, by: move, at: node)
            }
            return solution.node(last.path).map {
                Self.advice(hand: hand, state: state, node: $0, solution: solution, path: last.path, ranges: now, isFinal: isFinal, amount: amount)
            }
        }

        let solution = solve(spot) { early in answer(early, isFinal: false).map(report) }
        if let solution, let advice = answer(solution, isFinal: true) { report(advice) }
    }

    /// Replays the finished betting rounds, and returns every round plus the ranges at the start of the last one.
    private func follow(_ hand: Hand) -> (rounds: [(start: HandState, path: [Move])], ranges: [HandRange])? {
        let rounds = Self.rounds(of: hand)
        var ranges = [HandRange](repeating: .full, count: hand.seats.count)
        for round in rounds.dropLast() {
            guard let solution = solve(Spot(start: round.start, ranges: ranges, path: round.path)) else { return nil }
            for (i, move) in round.path.enumerated() {
                guard let node = solution.node(Array(round.path.prefix(i))) else { return nil }
                Self.narrow(&ranges, by: move, at: node)
            }
        }
        return (rounds, ranges)
    }

    private static func rounds(of hand: Hand) -> [(start: HandState, path: [Move])] {
        var state = hand.opening
        var rounds: [(start: HandState, path: [Move])] = [(state, [])]
        for event in hand.events {
            switch event {
            case .move(let move):
                try? state.play(move)
                rounds[rounds.count - 1].path.append(move)
            case .deal(let cards):
                try? state.deal(cards)
                rounds.append((state, []))
            }
        }
        return rounds
    }

    private static func narrow(_ ranges: inout [HandRange], by move: Move, at node: NodeStrategy) {
        guard let m = node.moves.firstIndex(of: move) else { return }
        for c in 0..<Combo.count { ranges[node.seat].weights[c] *= node.frequency[m][c] + doubt }
    }

    /// Solves a round, or reuses the last answer for it when that already covers these moves.
    /// Returns nil when the work was cancelled.
    private func solve(_ spot: Spot, progress: ((RoundSolution) -> Void)? = nil) -> RoundSolution? {
        if let round = solved[spot.start.street], round.spot.start == spot.start, round.spot.ranges == spot.ranges,
           covers(round.solution, spot.path) { return round.solution }
        let solution = Solver.solve(spot, effort: effort, progress: progress)
        if Task.isCancelled { return nil }
        solved[spot.start.street] = Round(spot: spot, solution: solution)
        return solution
    }

    private func covers(_ solution: RoundSolution, _ path: [Move]) -> Bool {
        for (i, move) in path.enumerated() {
            guard let node = solution.node(Array(path.prefix(i))), node.moves.contains(move) else { return false }
        }
        return true
    }

    private static func advice(hand: Hand, state: HandState, node: NodeStrategy, solution: RoundSolution, path: [Move],
                               ranges: [HandRange], isFinal: Bool, amount: (Int) -> String) -> Advice {
        let hero = Combo(hand.heroCards[0], hand.heroCards[1])
        let options = node.moves.indices.map { m in
            Advice.Option(move: node.moves[m], frequency: Double(node.frequency[m][hero.index]), ev: Double(node.ev[m][hero.index]))
        }
        let others = state.alive.filter { $0 != hand.hero }
        let share = equity(of: hero, against: others.map { ranges[$0] }, board: state.board)
        let toCall = state.toCall(hand.hero)
        let price = toCall > 0 ? Double(toCall) / Double(state.pot + toCall) : nil
        let best = options.max { $0.frequency < $1.frequency }!
        let runnerUp = options.filter { $0.move != best.move }.max { $0.frequency < $1.frequency }

        var reasons = [Reading(hero, board: state.board).text + "."]
        let who = others.count == 1 ? "\(state.position(others[0])) can hold" : "the other \(others.count) can hold"
        if let price {
            reasons.append("A call needs \(percent(price)) to break even. You have about \(percent(share)) against what \(who).")
            if best.move == .fold, share > price {
                reasons.append("The price looks fine, but bets on later streets make this hand lose money.")
            } else if best.move == .call, share < price {
                reasons.append("You are a little short on price, but you win extra when you improve.")
            }
        } else {
            reasons.append("You have about \(percent(share)) against what \(who).")
        }
        if case .raise(let total) = best.move, others.count == 1, let reply = solution.node(path + [best.move]), let fold = reply.moves.firstIndex(of: .fold) {
            let range = ranges[others[0]].without(hero.cards + state.board)
            let folds = zip(range.weights, reply.frequency[fold]).reduce(0) { $0 + Double($1.0 * $1.1) } / max(Double(range.combos), 1e-6)
            let risk = total - state.bets[hand.hero]
            reasons.append("They should fold about \(percent(folds)). As a pure bluff it needs \(percent(Double(risk) / Double(risk + state.pot))).")
        }
        if let runnerUp, runnerUp.frequency > 0.2 {
            reasons.append("It is close: perfect play mixes this with \(state.describe(runnerUp.move, amount: amount).lowercasedFirst) \(percent(runnerUp.frequency)) of the time.")
        }
        return Advice(options: options, equity: share, price: price, pot: state.pot, bigBlind: state.bigBlind, reasons: reasons, node: node, ranges: ranges,
                      isEstimate: solution.isEstimate, isFinal: isFinal)
    }

    private static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
