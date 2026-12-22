import Foundation

/// One generated question about poker arithmetic. The answer always comes out of the engine.
public struct NumberQuestion: Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case potOdds, bluff, defence, outs, combos, matchup, winner

        /// Also the topic its answers are stored under.
        public var name: String {
            switch self {
            case .potOdds: "Pot odds"
            case .bluff: "Bluffing odds"
            case .defence: "Minimum defence"
            case .outs: "Outs to percent"
            case .combos: "Counting combos"
            case .matchup: "Preflop match-ups"
            case .winner: "Which hand wins"
            }
        }
    }

    public let kind: Kind
    /// "potOdds-8124". The same id always builds the same question, so a missed one can be asked again.
    public let id: String
    public private(set) var text = ""
    /// Hole cards to show: mine, or the two hands to compare.
    public private(set) var hands: [[Card]] = []
    public private(set) var board: [Card] = []
    public private(set) var choices: [String] = []
    /// Where the right answer stands in `choices`.
    public private(set) var answer = 0
    /// The rule of thumb, filled in with the numbers of this question.
    public private(set) var rule = ""

    public init?(id: String) {
        let parts = id.split(separator: "-")
        guard parts.count == 2, let kind = Kind(rawValue: String(parts[0])), let number = Int(parts[1]) else { return nil }
        self.init(kind, number: number)
    }

    public static func next(from kinds: [Kind], memory: Memory, seed: UInt64) -> NumberQuestion {
        var random = SplitMix(state: seed)
        if Bool.random(using: &random), let old = memory.due.lazy.compactMap(NumberQuestion.init(id:)).first(where: { kinds.contains($0.kind) }) { return old }
        let kind = kinds[kinds.map { memory.weight(topic: $0.name) }.pick(using: &random) ?? 0]
        return NumberQuestion(kind, number: Int.random(in: 0..<1_000_000, using: &random))
    }

    public init(_ kind: Kind, number: Int) {
        self.kind = kind
        id = "\(kind.rawValue)-\(number)"
        var random = SplitMix(state: UInt64(truncatingIfNeeded: number))
        switch kind {
        case .potOdds, .bluff, .defence: askAboutBet(&random)
        case .outs: askAboutOuts(&random)
        case .combos: askAboutCombos(&random)
        case .matchup: askAboutMatchup(&random)
        case .winner: askWhoWins(&random)
        }
    }

    private static func percent(_ part: Int, _ whole: Int) -> Int { Int((100 * Double(part) / Double(whole)).rounded()) }

    /// Puts three wrong numbers next to the right one, at least `step` apart. Likely mistakes are used first.
    private mutating func offer(_ right: Int, mistakes: [Int], step: Int = 5, in range: ClosedRange<Int> = 2...98, unit: String = "%",
                                _ random: inout SplitMix) {
        let near = (1...20).flatMap { away -> [Int] in
            let up = Int.random(in: 0...(step / 2), using: &random), down = Int.random(in: 0...(step / 2), using: &random)
            return [right + away * step + up, right - away * step - down]
        }
        var numbers = [right]
        for number in mistakes.shuffled(using: &random) + near.prefix(6).shuffled(using: &random) + near where numbers.count < 4 && range.contains(number) {
            if numbers.allSatisfy({ abs($0 - number) >= step }) { numbers.append(number) }
        }
        numbers.sort()
        choices = numbers.map { "\($0)\(unit)" }
        answer = numbers.firstIndex(of: right)!
    }

    private mutating func askAboutBet(_ random: inout SplitMix) {
        // The sizes worth knowing by heart: a third, half, two thirds, three quarters, all and twice the pot.
        let pot = [12, 24, 36, 48, 60].randomElement(using: &random)!
        let bet = [pot / 3, pot / 2, pot * 2 / 3, pot * 3 / 4, pot, pot * 2].randomElement(using: &random)!
        let call = Self.percent(bet, pot + 2 * bet), fold = Self.percent(bet, pot + bet)
        switch kind {
        case .bluff:
            text = "The pot is \(pot)bb. You bet \(bet)bb with nothing. How often must they fold to break even?"
            rule = "Bet ÷ (pot + bet): \(bet) ÷ \(pot + bet) = \(fold)%."
            offer(fold, mistakes: [call, 100 - fold, Self.percent(bet, pot)], &random)
        case .defence:
            text = "The pot is \(pot)bb and they bet \(bet)bb. How much of your range must you keep, so that bluffing with anything earns them nothing?"
            rule = "Pot ÷ (pot + bet): \(pot) ÷ \(pot + bet) = \(100 - fold)%. Fold more on the river at small stakes, where people bluff too little."
            offer(100 - fold, mistakes: [fold, call, 100 - call], &random)
        default:
            text = "River. The pot is \(pot)bb and they bet \(bet)bb. How often must you win to call?"
            rule = "Call ÷ (pot + bet + call): \(bet) ÷ \(pot + 2 * bet) = \(call)%."
            offer(call, mistakes: [fold, 100 - fold, Self.percent(bet, pot)], &random)
        }
    }

    private mutating func askAboutOuts(_ random: inout SplitMix) {
        var outs: Set<Card> = [], unseen: [Card] = []
        repeat {
            let deck = Card.deck.shuffled(using: &random)
            hands = [Array(deck.prefix(2))]
            board = Array(deck[2..<(Bool.random(using: &random) ? 5 : 6)])
            unseen = Card.deck.filter { !(hands[0] + board).contains($0) }
            let known = hands[0] + board
            // No pairs, so that a straight or a flush is the only way to a big hand.
            guard Set(known.map(\.rank)).count == known.count, Strength(known).category < .straight else { outs = []; continue }
            outs = Set(unseen.filter { Strength(known + [$0]).category >= .straight })
            if board.count == 4, unseen.contains(where: { Strength(board + [$0]).category >= .straight }) { outs = [] }
        } while outs.count < 4
        let isFlop = board.count == 3
        var hits = 0, all = 0
        for (i, card) in unseen.enumerated() {
            guard isFlop else { all += 1; hits += outs.contains(card) ? 1 : 0; continue }
            for next in unseen[(i + 1)...] { all += 1; hits += outs.contains(card) || outs.contains(next) ? 1 : 0 }
        }
        let share = Self.percent(hits, all), times = isFlop ? 4 : 2
        text = "You need a straight or a flush. How often does it come \(isFlop ? "by" : "on") the river?"
        rule = "\(outs.count) outs times \(times) is \(outs.count * times). The exact figure is \(share)%."
        offer(share, mistakes: [outs.count * (isFlop ? 2 : 4), outs.count], &random)
    }

    private mutating func askAboutCombos(_ random: inout SplitMix) {
        var ways = 0
        repeat {
            let deck = Card.deck.shuffled(using: &random)
            hands = [Array(deck.prefix(2))]
            board = Array(deck[2..<5])
            let seen = hands[0] + board
            let dead = seen.reduce(UInt64(0)) { $0 | $1.bit }
            let a = seen.randomElement(using: &random)!.rank
            let b = Int.random(in: 0..<3, using: &random) == 0 ? a : (seen + deck.suffix(3)).map(\.rank).filter { $0 != a }.randomElement(using: &random) ?? a
            let (high, low) = (max(a, b), min(a, b))
            let isSuited = high != low && Int.random(in: 0..<3, using: &random) == 0
            ways = Combo.all.count(where: { $0.high.rank == high && $0.low.rank == low && $0.bits & dead == 0 && (!isSuited || $0.high.suit == $0.low.suit) })
            func left(_ rank: Rank) -> Int { 4 - seen.count(where: { $0.rank == rank }) }
            text = "How many ways can they hold \(high.letter)\(low.letter)\(high == low ? "" : isSuited ? " suited" : ", suited or not")?"
            rule = high == low ? "\(left(high)) \(high.plural) left: \(left(high)) × \(left(high) - 1) ÷ 2 = \(ways)."
                : isSuited ? "One way per suit, if neither card is gone: \(ways)."
                : "\(left(high)) \(high.plural) left × \(left(low)) \(low.plural) left = \(ways)."
        } while ways == 0
        offer(ways, mistakes: [16, 12, 9, 8, 6, 4, 3], step: 1, in: 1...16, unit: "", &random)
    }

    /// The preflop match-ups worth knowing, and the share of the favourite that the words stand for.
    enum Matchup: CaseIterable {
        case bigPair, coinFlip, oneOver, twoUnder, kicker, twoOver

        var rule: String {
            switch self {
            case .bigPair: "The bigger pair wins about 4 times in 5"
            case .coinFlip: "A pair against two bigger cards is close to a coin flip"
            case .oneOver: "A pair against one bigger card wins about 7 times in 10"
            case .twoUnder: "A pair against two smaller cards wins about 5 times in 6"
            case .kicker: "With the same high card, the better kicker wins about 7 times in 10"
            case .twoOver: "Two bigger cards win about 6 times in 10"
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .bigPair: 0.77...0.85
            case .coinFlip: 0.44...0.59
            case .oneOver: 0.62...0.74
            case .twoUnder: 0.75...0.92
            case .kicker: 0.64...0.80
            case .twoOver: 0.52...0.71
            }
        }

        /// Nil unless `a` is the hand the rule is about.
        init?(_ a: Combo, _ b: Combo) {
            let (high, low, x, y) = (a.high.rank, a.low.rank, b.high.rank, b.low.rank)
            switch (high == low, x == y) {
            case (true, true): guard high > x else { return nil }; self = .bigPair
            case (true, false):
                if y > high { self = .coinFlip } else if x > high && y < high { self = .oneOver } else if x < high { self = .twoUnder } else { return nil }
            case (false, true): return nil
            case (false, false):
                if high == x, low > y, low >= .ten { self = .kicker } else if low > x { self = .twoOver } else { return nil }
            }
        }
    }

    private mutating func askAboutMatchup(_ random: inout SplitMix) {
        let wanted = Matchup.allCases.randomElement(using: &random)!
        var first: Combo, second: Combo
        repeat {
            let deck = Card.deck.shuffled(using: &random)
            (first, second) = (Combo(deck[0], deck[1]), Combo(deck[2], deck[3]))
        } while Matchup(first, second) != wanted
        if Bool.random(using: &random) { swap(&first, &second) }
        var range = HandRange.empty
        range[second] = 1
        let share = Int((equity(of: first, against: [range], board: []) * 100).rounded())
        hands = [first.cards, second.cards]
        text = "All-in before the flop. How often does the first hand win?"
        rule = "\(wanted.rule). Here the first hand wins \(share)%."
        offer(share, mistakes: [100 - share], step: 8, &random)
    }

    private mutating func askWhoWins(_ random: inout SplitMix) {
        let isSplit = Int.random(in: 0..<5, using: &random) == 0
        var a: Strength, b: Strength
        // Close enough to need a second look.
        repeat {
            let deck = Card.deck.shuffled(using: &random)
            hands = [Array(deck[0..<2]), Array(deck[2..<4])]
            board = Array(deck[4..<9])
            (a, b) = (Strength(hands[0] + board), Strength(hands[1] + board))
        } while (a == b) != isSplit || max(a, b).category == .highCard || abs(Int(a.category.rawValue) - Int(b.category.rawValue)) > 1
        text = "Which hand wins?"
        choices = ["First hand", "Second hand", "Split pot"]
        answer = a == b ? 2 : a > b ? 0 : 1
        let (best, other) = (max(a, b).description, min(a, b).description.lowercasedFirst)
        rule = a == b ? "\(best) for both, from the same five cards." : best.lowercasedFirst == other ? "\(best) for both. The better kicker wins." : "\(best) beats \(other)."
    }
}
