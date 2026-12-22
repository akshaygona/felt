import Foundation

/// What came out of a postflop solve, with the numbers a benchmark or a test wants to see.
package struct PostflopReport: Sendable {
    package let solution: RoundSolution
    package let iterations: Int
    package let seconds: Double
    /// Average value for each player who was in the hand, in cents, before any money of this round is counted. Two players: adds up to the pot.
    package let worth: [Double]
}

package enum PostflopSolver {
    static func solve(_ spot: Spot, effort: Effort, progress: ((RoundSolution) -> Void)?) -> RoundSolution {
        run(spot, menus: menus(spot), iterations: 200).solution
    }

    static func menus(_ spot: Spot) -> [BetMenu] {
        [BetMenu(bets: [0.33, 0.75], raises: [0.6]), BetMenu(bets: [0.75], raises: [0.6]), BetMenu(bets: [0.75])].suffix(4 - spot.start.street.rawValue)
    }

    package static func run(_ spot: Spot, menus: [BetMenu], iterations: Int, target: Double = 0, measure: Bool = false,
                            progress: ((RoundSolution) -> Void)? = nil) -> PostflopReport {
        let clock = Date()
        let game = Equilibrium(start: spot.start, ranges: spot.ranges, path: spot.path, menus: menus)
        var random = SplitMix(state: 1)
        let cards = game.unseen.count
        // The rivers that follow each turn card, in an order that visits all of them before any comes back.
        let rivers = (0..<cards).map { i in game.unseen.enumerated().filter { $0.offset != i }.map(\.element).shuffled(using: &random) }
        let pot = Double(spot.start.pot)

        func picks(_ t: Int, rivers count: Int) -> [Equilibrium.Pick] {
            guard game.street != .river else { return [] }
            return game.picks((0..<cards).map { i in (i, game.street == .turn ? [] : (0..<count).map { rivers[i][(t + $0) % (cards - 1)] }) })
        }
        func exploitability() -> Double {
            let all = picks(0, rivers: cards - 1)
            return (game.worth(0, best: true, all) + game.worth(1, best: true, all) - pot) / 2 / pot
        }

        var done = 0, gap: Double?
        for t in 1...iterations {
            if Task.isCancelled { break }
            let now = picks(t, rivers: 1)
            let old = Double(t - 1)
            for p in 0..<game.players {
                game.sweep(.init(player: p, learn: true, above: Float(pow(old, 1.5) / (pow(old, 1.5) + 1)), below: 0.5,
                                 weight: Float(pow(Double(t) / 100, 2))), now)
            }
            done = t
            if target > 0, game.players == 2, t % 25 == 0 {
                gap = exploitability()
                if gap! < target { break }
            }
        }
        let seconds = Date().timeIntervalSince(clock)
        if measure, game.players == 2, gap == nil { gap = exploitability() }

        let all = picks(0, rivers: min(16, cards - 1))
        var worth: [Double] = []
        var strategies = [NodeStrategy?](repeating: nil, count: game.tree.moves.count)
        for p in 0..<game.players {
            worth.append(game.worth(p, best: false, all))
            for act in game.layouts[0].acts where act.player == p { strategies[act.slot - game.players] = game.strategy(act) }
        }
        let tree = game.tree, answers = strategies
        let solution = RoundSolution(isEstimate: game.players > 2, exploitability: gap) { path in
            var node = 0
            for move in path {
                guard let m = tree.moves[node].firstIndex(of: move) else { return nil }
                node = tree.nodes[node].child + m
            }
            return answers[node]
        }
        return PostflopReport(solution: solution, iterations: done, seconds: seconds, worth: worth)
    }
}

extension Equilibrium {
    /// What a player does at one node of the current round and what each move is worth, after a sweep for that player.
    fileprivate func strategy(_ act: Layout.Act) -> NodeStrategy {
        let node = act.slot - players, p = act.player, hands = root.hands[p], moves = tree.moves[node]
        let met = rivalWeight(p, node: act.slot), spent = Float(tree.spent[node][p])
        let stride = tableWidth(0, p) * 8
        var frequency = moves.map { _ in [Float](repeating: 0, count: Combo.count) }, ev = frequency
        for k in 0..<hands.full * 8 where k < hands.count || (k >= hands.width * 8 && k < hands.width * 8 + hands.tail) {
            let combo = Int(hands.from[k])
            var best = 0, total: Float = 0
            for m in moves.indices {
                let value = floats(frame.value + (act.child + m) * frame.width)[k]
                // No rival hand is left to meet: nothing to say about money.
                ev[m][combo] = moves[m] == .fold || met[k] < 1e-9 ? 0 : value / met[k] + spent
                if ev[m][combo] > ev[best][combo] { best = m }
                if k < hands.count { total += floats(sums[0] + act.table)[m * stride + k] }
            }
            for m in moves.indices {
                frequency[m][combo] = total > 0 ? floats(sums[0] + act.table)[m * stride + k] / total : m == best ? 1 : 0
            }
        }
        return NodeStrategy(seat: tree.seats[p], moves: moves, frequency: frequency, ev: ev)
    }
}
