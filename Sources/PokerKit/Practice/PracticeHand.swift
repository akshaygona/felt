/// Which part of a hand to practise.
public enum Focus: String, CaseIterable, Sendable {
    case whole, preflop, afterFlop

    public var name: String { ["Whole hands", "Before the flop", "After the flop"][Self.allCases.firstIndex(of: self)!] }
}

/// A practice hand being played. `hand` is what the hero can see. The other cards stay in `holes` until showdown.
public struct PracticeHand: Sendable {
    public private(set) var hand: Hand
    public private(set) var isOver = false
    /// The hero missed this very decision before, and it is being asked again.
    public let isRepeat: Bool
    let focus: Focus
    let holes: [Int: Combo]
    private var random: SplitMix

    /// Sets up a hand and stops at the hero's first decision: one that was missed and is due, or a new one worth
    /// thinking about. With a `topic`, that decision is about exactly this.
    /// Nil when the work was cancelled, or when the topic did not come up.
    public static func next(at table: PracticeTable, focus: Focus = .whole, topic: String? = nil, memory: Memory, seed: UInt64,
                            strategy: StrategySource) async -> PracticeHand? {
        var random = SplitMix(state: seed)
        if Bool.random(using: &random) {
            for question in memory.due where question.hasPrefix(table.prefix) {
                guard let old = Hand(question: question, using: &random), topic == nil || topic == old.topic,
                      focus == .whole || topic != nil || (focus == .preflop) == (old.state.street == .preflop) else { continue }
                let mine = Combo(old.heroCards[0], old.heroCards[1])
                if let line = await Line(replaying: old, at: table, strategy: strategy),
                   let deal = await deal(line, holding: mine, focus: focus, memory: memory, strategy: strategy, using: &random) { return deal }
                break
            }
        }

        let street = topic.map { topic in Street.allCases.first { topic.hasPrefix($0.name + ",") } ?? .preflop }
            ?? (focus == .afterFlop ? .flop : .preflop)
        var boards = 0
        for _ in 0..<400 {
            if Task.isCancelled || boards == 8 { return nil }
            var line = Line(table)
            while line.hand.state.street < street, await line.advance(to: street, isSearch: topic != nil, strategy: strategy, using: &random) {}
            guard line.hand.state.street == street else { continue }
            // Looking for a topic can take many tries, but this street is solved now, so they are cheap.
            if topic != nil { boards += 1 }
            for _ in 0..<(topic == nil ? 1 : 200) {
                var attempt = line
                let hero = line.hand.state.alive.randomElement(using: &random)
                while let seat = attempt.hand.state.actor {
                    if topic.map({ $0 == attempt.hand.topic }) ?? (seat == hero) {
                        if let deal = await deal(attempt, focus: focus, memory: memory, strategy: strategy, using: &random) { return deal }
                        break
                    }
                    guard await attempt.advance(to: street, isSearch: topic != nil, strategy: strategy, using: &random) else { break }
                }
            }
        }
        return nil
    }

    private static func deal(_ line: Line, holding old: Combo? = nil, focus: Focus, memory: Memory, strategy: StrategySource,
                             using random: inout SplitMix) async -> PracticeHand? {
        let state = line.hand.state
        guard let hero = state.actor, let node = await strategy(line.hand) else { return nil }
        let chosen = old == nil ? line.cards(at: node, memory: memory, using: &random) : old
        guard let mine = chosen, let hand = line.hand(holding: mine),
              let holes = line.holes(of: state.alive.filter { $0 != hero }, besides: mine.cards + state.board, using: &random) else { return nil }
        return PracticeHand(hand: hand, isRepeat: old != nil, focus: focus, holes: holes, random: random)
    }

    /// Plays the hero's move and then everybody else, until the hero has to act again or the hand is over.
    /// The others follow their strategy for the cards they really hold, and see nothing else.
    /// False when the work was cancelled.
    public mutating func play(_ move: Move, strategy: StrategySource) async -> Bool {
        guard (try? hand.play(move)) != nil else { return false }
        while true {
            let state = hand.state
            if state.folded[hand.hero] { isOver = true; return true }
            switch state.phase {
            case .act(let seat):
                if seat == hand.hero { return true }
                var view = hand
                view.cards = [:]
                guard let combo = holes[seat]?.index, let node = await strategy(view),
                      let m = node.frequency.map({ Double($0[combo]) }).pick(using: &random),
                      (try? hand.play(node.moves[m])) != nil else { return false }
            case .deal(let count):
                if focus == .preflop { isOver = true; return true }
                let used = hand.usedCards.union(holes.values.flatMap(\.cards))
                let deck = Card.deck.filter { !used.contains($0) }.shuffled(using: &random)
                guard (try? hand.deal(Array(deck.prefix(count)))) != nil else { return false }
            case .showdown:
                for seat in state.alive { hand.cards[seat] = hand.cards[seat] ?? holes[seat]?.cards }
                hand.winners = state.winners(cards: hand.cards)
                isOver = true
                return true
            case .over:
                isOver = true
                return true
            }
        }
    }

    /// Cents the hero won or lost, once the hand is over. Nil when practice stopped before the flop.
    public var result: Int? {
        guard isOver else { return nil }
        let state = hand.state
        return state.folded[hand.hero] ? -state.paid[hand.hero] : hand.net?[hand.hero]
    }
}
