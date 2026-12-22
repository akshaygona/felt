import Foundation

/// What came out of a postflop solve, with the numbers a benchmark or a test wants to see.
package struct PostflopReport: Sendable {
    package let solution: RoundSolution
    package let iterations: Int
    package let seconds: Double
    /// Average value for each player who was in the hand, in cents, before any money of this round is counted. Two players: adds up to the pot.
    package let worth: [Double]
    /// What one player could still gain by answering perfectly, averaged over the players, as a share of the pot. Only when measured.
    package let gap: Double?
}

/// How much work goes into one spot.
package struct PostflopPlan: Sendable {
    /// One menu per betting round, starting with the current one.
    package var menus: [BetMenu]
    package var iterations: Int
    /// Two players, not on the flop: stop as soon as the gap is below this share of the pot.
    package var target = 0.0
    /// Slower devices stop here, with what they have.
    package var seconds = Double.infinity
    /// Measure the gap at the end. On the flop that takes longer than solving.
    package var measure = false

    package init(menus: [BetMenu], iterations: Int, target: Double = 0, seconds: Double = .infinity, measure: Bool = false) {
        self.menus = menus
        self.iterations = iterations
        self.target = target
        self.seconds = seconds
        self.measure = measure
    }

    package init(_ start: HandState, _ effort: Effort) {
        let isFull = effort == .full
        seconds = isFull ? 5 : 1
        switch (start.alive.count, start.street) {
        case (2, .river):
            menus = [BetMenu(bets: [0.33, 0.75, 1.5], raises: [0.6], allIn: 1.5)]
            iterations = isFull ? 1000 : 150
            target = 0.001
        case (2, .turn):
            menus = [BetMenu(bets: [0.5, 1], raises: [0.6], allIn: 1.5, limit: 3), BetMenu(bets: [0.75], raises: [0.6], allIn: 1.5, limit: 2)]
            iterations = isFull ? 250 : 50
            target = 0.002
        case (2, _):
            menus = [BetMenu(bets: [0.33, 0.75], raises: [0.6], allIn: 1.5, limit: 2), BetMenu(bets: [0.66], raises: [0.6], allIn: 1, limit: 2),
                     BetMenu(bets: [0.75], raises: [0.6], allIn: 1, limit: 2)]
            iterations = isFull ? 200 : 40
        case (3, let street):
            menus = [BetMenu(bets: street == .river ? [0.5, 1] : [0.33, 0.75], raises: [0.6], allIn: 1.5, limit: 2)]
            iterations = isFull ? 150 : 40
        case (4, _):
            menus = [BetMenu(bets: [0.5], raises: [0.6], allIn: 1.5, limit: 2)]
            iterations = isFull ? 80 : 25
        case (let count, _):
            menus = [BetMenu(bets: [0.66], raises: [0.6], allIn: 1, limit: 1, crowd: count > 6 ? 2 : .max)]
            iterations = (isFull ? 300 : 90) / count
        }
    }
}

package enum PostflopSolver {
    /// A cancelled solve stops at once and knows no nodes.
    static func solve(_ spot: Spot, effort: Effort, progress: ((RoundSolution) -> Void)?) -> RoundSolution {
        run(spot, PostflopPlan(spot.start, effort), progress: progress).solution
    }

    package static func run(_ spot: Spot, _ plan: PostflopPlan, progress: ((RoundSolution) -> Void)? = nil) -> PostflopReport {
        let clock = Date()
        let cancelled = PostflopReport(solution: RoundSolution(isEstimate: true) { _ in nil }, iterations: 0, seconds: 0, worth: [], gap: nil)
        guard let game = Equilibrium(start: spot.start, ranges: spot.ranges, path: spot.path, menus: plan.menus) else { return cancelled }
        let cards = game.unseen.count, isHeadsUp = game.players == 2, pot = Double(spot.start.pot)
        var random = SplitMix(state: 1)
        // The order in which runouts are looked at. Every one comes up once before any comes back.
        let runouts: [[Equilibrium.Pick]] = switch spot.start.street {
        case .flop where isHeadsUp: (0..<cards).map { i in (0..<cards).filter { $0 != i }.shuffled(using: &random).map { .init(card: i, rivers: [$0]) } }
        case .flop: [(1..<cards).flatMap { b in (0..<b).map { .init(card: b, rivers: [$0]) } }.shuffled(using: &random)]
        case .turn: [(0..<cards).map { .init(card: $0) }.shuffled(using: &random)]
        default: []
        }

        /// The runouts for iteration `t`, or for an answer after `t` iterations. Two players: every card that can come next, and on the
        /// flop one river after each while learning.
        func picks(_ t: Int, isAnswer: Bool = false) -> [Equilibrium.Pick] {
            guard spot.start.street != .river else { return [] }
            if isHeadsUp, spot.start.street == .turn { return runouts[0] }
            let count = isAnswer ? isHeadsUp ? min(cards - 1, max(4, t / 4)) : min(runouts[0].count, max(96, 6 * t)) : isHeadsUp ? 1 : 12
            let start = isAnswer ? 0 : t * count
            if isHeadsUp { return runouts.map { list in .init(card: list[0].card, rivers: (0..<count).map { list[(start + $0) % list.count].rivers[0] }) } }
            return (0..<count).map { runouts[0][(start + $0) % runouts[0].count] }
        }
        func gap(_ worth: [Double]?) -> Double {
            let all = picks(1000, isAnswer: true)
            let best = (0..<game.players).reduce(0) { $0 + game.worth($1, best: true, all) }
            return (best - (worth?.reduce(0, +) ?? pot)) / Double(game.players) / pot
        }
        func answer(_ t: Int, gap: Double? = nil) -> (RoundSolution, [Double]) {
            let all = picks(t, isAnswer: true)
            var worth: [Double] = []
            var strategies = [NodeStrategy?](repeating: nil, count: game.tree.moves.count)
            for p in 0..<game.players where !Task.isCancelled {
                worth.append(game.worth(p, best: false, all))
                for act in game.layouts[0].acts where act.player == p { strategies[act.slot - game.players] = game.strategy(act, pot: spot.start.pot) }
            }
            let tree = game.tree, answers = strategies
            return (RoundSolution(isEstimate: !isHeadsUp, exploitability: isHeadsUp ? gap : nil) { path in
                var node = 0
                for move in path {
                    guard let m = tree.moves[node].firstIndex(of: move) else { return nil }
                    node = tree.nodes[node].child + m
                }
                return answers[node]
            }, worth)
        }

        // Answers along the way. After 12 rounds of learning the favourite gives up less than 1% of the pot, after 45 it hardly ever
        // changes again. `from` keeps them apart, and a slow phone waits no longer than `to`. In seconds.
        var early = [(rounds: 12, from: 0.15, to: 0.6), (rounds: 45, from: 0.5, to: 1.5)]
        var done = 0, reached: Double?
        while done < plan.iterations, !Task.isCancelled, Date().timeIntervalSince(clock) < plan.seconds {
            let old = Double(done)
            done += 1
            let now = picks(done)
            for p in 0..<game.players where !Task.isCancelled {
                // Discounted regrets: early mistakes fade, and the average leans on late strategies.
                game.sweep(.init(player: p, learn: true, above: Float(pow(old, 1.5) / (pow(old, 1.5) + 1)), below: Float(sqrt(old) / (sqrt(old) + 1)),
                                 weight: Float(pow(Double(done) / 100, 4))), now)
            }
            if plan.target > 0, done % 25 == 0 {
                reached = gap(nil)
                if reached! < plan.target { break }
            }
            let passed = Date().timeIntervalSince(clock)
            if let progress, let next = early.first, done >= 4, passed > (done >= next.rounds ? next.from : next.to) {
                early.removeFirst()
                let (solution, _) = answer(done)
                if !Task.isCancelled { progress(solution) }
            }
        }
        if Task.isCancelled { return cancelled }
        let seconds = Date().timeIntervalSince(clock)
        if plan.measure, isHeadsUp, reached == nil || done % 25 != 0 { reached = gap(nil) }
        let (solution, worth) = answer(done, gap: reached)
        if Task.isCancelled { return cancelled }
        return PostflopReport(solution: solution, iterations: done, seconds: seconds, worth: worth, gap: plan.measure ? isHeadsUp ? reached : gap(worth) : reached)
    }
}

extension Equilibrium {
    /// What a player does at one node of the current round and what each move is worth, after a sweep for that player.
    fileprivate func strategy(_ act: Layout.Act, pot: Int) -> NodeStrategy {
        let node = act.slot - players, p = act.player, hands = root.hands[p], moves = tree.moves[node]
        let met = rivalWeight(p, node: act.slot), spent = Float(tree.spent[node][p])
        let table = floats(layouts[0].sums + act.table), stride = layouts[0].strides[p] * 8
        var frequency = moves.map { _ in [Float](repeating: 0, count: Combo.count) }, ev = frequency
        // The first rounds of learning leave traces. A move this far below the best one, by the finished numbers, is not played.
        let mistake = 0.02 * Float(pot + tree.spent[node].reduce(0, +))
        for k in 0..<hands.full * 8 where k < hands.count || (k >= hands.width * 8 && k < hands.width * 8 + hands.tail) {
            let combo = Int(hands.from[k])
            var best = 0
            for m in moves.indices {
                let value = floats(frame.value + (act.child + m) * frame.width)[k]
                // No rival hand is left to meet: nothing to say about money.
                ev[m][combo] = moves[m] == .fold || met[k] < 1e-9 ? 0 : value / met[k] + spent
                if ev[m][combo] > ev[best][combo] { best = m }
            }
            let often = moves.indices.map { k < hands.count && ev[$0][combo] >= ev[best][combo] - mistake ? table[$0 * stride + k] : 0 }
            let total = often.reduce(0, +)
            for m in moves.indices { frequency[m][combo] = total > 0 ? often[m] / total : m == best ? 1 : 0 }
        }
        return NodeStrategy(seat: tree.seats[p], moves: moves, frequency: frequency, ev: ev)
    }
}
