import Foundation

/// Where drills get their strategies: `Advisor.strategy(for:)` in the app, something made up in tests.
/// Nil means the work was cancelled.
public typealias StrategySource = @Sendable (Hand) async -> NodeStrategy?

/// The three areas of a range, whatever the sizes.
public enum Area: Int, CaseIterable, Sendable {
    case fold, call, raise

    public init(_ move: Move) {
        switch move {
        case .fold: self = .fold
        case .check, .call: self = .call
        case .raise: self = .raise
        }
    }
}

extension NodeStrategy {
    /// What combo `c` earns with its best move in each area, in cents. Minus infinity where there is no such move.
    func values(_ c: Int) -> [Float] {
        var values = [Float](repeating: -.infinity, count: Area.allCases.count)
        for m in moves.indices { values[Area(moves[m]).rawValue] = max(values[Area(moves[m]).rawValue], ev[m][c]) }
        return values
    }

    /// How much this decision teaches with combo `c`. It peaks where the second-best idea is a small mistake, and is
    /// close to nothing where the answer is obvious or either choice is fine. `scale` is the one verdicts use.
    func interest(_ c: Int, scale: Double) -> Double {
        guard moves.count > 1 else { return 0 }
        let sorted = values(c).sorted(by: >)
        let gap = Double(sorted[0] - sorted[1]) / scale / 0.03
        return 0.002 + (gap.isFinite ? pow(gap * exp(1 - gap), 4) : 0)
    }
}

extension [Double] {
    /// A random index, each as likely as its weight. Nil when nothing has any weight.
    func pick(using random: inout SplitMix) -> Int? {
        let total = reduce(0, +)
        guard total > 0 else { return nil }
        var target = Double.random(in: 0..<total, using: &random)
        for (i, weight) in enumerated() where weight > 0 {
            if target < weight { return i }
            target -= weight
        }
        return lastIndex { $0 > 0 }
    }
}

/// A hand set up in public, before any cards are dealt: what everyone did, and what each seat can hold because of it.
struct Line: Sendable {
    let table: PracticeTable
    private(set) var hand: Hand
    private(set) var ranges: [HandRange]

    init(_ table: PracticeTable) {
        self.table = table
        hand = table.hand()
        ranges = .init(repeating: .full, count: table.players)
    }

    /// The same line as `old`, followed with the solver so that the ranges are known.
    init?(replaying old: Hand, at table: PracticeTable, strategy: StrategySource) async {
        self.init(table)
        for event in old.events {
            switch event {
            case .deal(let cards): guard (try? hand.deal(cards)) != nil else { return nil }
            case .move(let move): guard let node = await strategy(hand), (try? play(move, at: node)) != nil else { return nil }
            }
        }
    }

    mutating func play(_ move: Move, at node: NodeStrategy?) throws {
        if let node, let m = node.moves.firstIndex(of: move) {
            for c in 0..<Combo.count { ranges[node.seat].weights[c] *= node.frequency[m][c] }
        }
        try hand.play(move)
    }

    /// One more move or board card on the way to `street`. A move is picked as often as the player's whole range makes
    /// it, and the cards are drawn from the ranges afterwards. That gives the same hands as dealing the cards first,
    /// without throwing most of them away. `isSearch` flattens the odds, to reach rare spots sooner.
    /// False when the hand cannot go on.
    mutating func advance(to street: Street, isSearch: Bool, strategy: StrategySource, using random: inout SplitMix) async -> Bool {
        let state = hand.state
        switch state.phase {
        case .deal(let count):
            return (try? hand.deal(Array(Card.deck.filter { !state.board.contains($0) }.shuffled(using: &random).prefix(count)))) != nil
        case .act(let seat):
            guard let node = await strategy(hand) else { return false }
            let range = ranges[seat].without(state.board).weights
            let isOnTheWay = state.street > .preflop && state.street < street
            let weights = node.moves.enumerated().map { m, move in
                if isOnTheWay, Self.ends(move, state) { return 0.0 }
                let share = zip(range, node.frequency[m]).reduce(0.0) { $0 + Double($1.0 * $1.1) }
                return isSearch ? share.squareRoot() : share
            }
            guard let m = weights.pick(using: &random) else { return false }
            return (try? play(node.moves[m], at: node)) != nil
        case .showdown, .over: return false
        }
    }

    /// Whether this move leaves nobody to bet against on later streets.
    private static func ends(_ move: Move, _ state: HandState) -> Bool {
        var next = state
        guard (try? next.play(move)) != nil else { return true }
        return next.alive.count(where: { next.stacks[$0] > 0 }) < 2
    }

    /// Two cards for the player to act, out of those this line allows. The more there is to learn, the more likely.
    /// Nil when there is nothing to choose here.
    func cards(at node: NodeStrategy, memory: Memory, using random: inout SplitMix) -> Combo? {
        let state = hand.state
        let scale = Double(max(state.pot, 5 * state.bigBlind))
        let range = ranges[node.seat].without(state.board).weights
        let question = hand.question(""), chart = RangeChart(hand: hand, node: node, range: ranges[node.seat])
        var weights = [Double](repeating: 0, count: Combo.count)
        for square in HandClass.all {
            // Before the flop a square is one question, so AKo is asked no more often than AKs. And rubbish costs little to
            // play once, so the price alone does not make a hand worth asking: the answer has to change close by.
            let worth = state.street == .preflop
                ? memory.weight(question + square.description) / Double(square.combos.count) * (chart.isBorder(square) ? 1 : 0.03) : 1
            for c in square.combos where range[c] > 0 { weights[c] = Double(range[c]) * worth * node.interest(c, scale: scale) }
        }
        return weights.pick(using: &random).map { Combo.all[$0] }
    }

    /// Cards for these seats, out of what each of them can hold. Nil when that is impossible.
    func holes(of seats: [Int], besides known: [Card], using random: inout SplitMix) -> [Int: Combo]? {
        let pools = seats.map { ranges[$0].without(known).weights.map(Double.init) }
        // Two players drew the same card: start over with everybody, which keeps the odds right.
        attempts: for _ in 0..<1_000 {
            var used = UInt64(0), result: [Int: Combo] = [:]
            for (seat, pool) in zip(seats, pools) {
                guard let c = pool.pick(using: &random) else { return nil }
                if used & Combo.all[c].bits != 0 { continue attempts }
                used |= Combo.all[c].bits
                result[seat] = Combo.all[c]
            }
            return result
        }
        return nil
    }

    /// The hand as the player to act sees it, holding `combo`.
    func hand(holding combo: Combo) -> Hand? {
        guard let seat = hand.state.actor else { return nil }
        var result = table.hand(hero: seat)
        result.cards[seat] = combo.cards
        return (try? result.replay(hand.line)) == nil ? nil : result
    }
}
