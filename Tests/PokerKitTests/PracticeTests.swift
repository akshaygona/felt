import Foundation
import Testing
@testable import PokerKit

/// A made-up solver. Every hand has one right move, so what anyone did can be checked against the cards they held.
enum Toy {
    /// 0 for the best starting hand, 1 for the worst.
    static let place: [Double] = {
        let score = HandClass.all.map { square -> Int in
            let bonus: Int = square.isPair ? 140 : square.isSuited ? 25 : 0
            return Int(square.high.rawValue) * 10 + Int(square.low.rawValue) * 8 + bonus
        }
        let sorted = score.sorted(by: >)
        return Combo.all.map { Double(sorted.firstIndex(of: score[$0.handClass.index])!) / 169 }
    }()

    /// The share of hands that raise and that at least call: to check, to open, and to answer a bet.
    private static func node(raise: Double, call: Double, isFree: Bool) -> (ev: [[Float]], best: [Int]) {
        let fold = place.map { _ in Float(0) }
        let calls = place.map { Float(isFree ? 100 : 600 * (call - $0)) }
        let raises = place.map { place -> Float in
            let edge = 300 * (raise - place)
            return Float(edge + (isFree ? 100 + 2 * edge : 600 * (call - place)))
        }
        let ev = isFree ? [calls, raises] : [fold, calls, raises]
        return (ev, place.indices.map { c in ev.indices.max { ev[$0][c] < ev[$1][c] }! })
    }
    private static let free = node(raise: 0.3, call: 1, isFree: true)
    private static let open = node(raise: 0.25, call: 0.25, isFree: false)
    private static let answer = node(raise: 0.06, call: 0.35, isFree: false)

    @Sendable static func solve(_ hand: Hand) async -> NodeStrategy? {
        if !hand.cards.isEmpty { Issue.record("the strategy was asked with cards in sight") }
        let state = hand.state
        guard let seat = state.actor else { return nil }
        let isFree = state.toCall(seat) == 0
        var moves: [Move] = isFree ? [.check] : [.fold, .call]
        var (ev, best) = isFree ? free : state.street == .preflop && state.toMatch == state.bigBlind ? open : answer
        if let range = state.raiseRange(seat) {
            moves.append(.raise(to: min(range.upperBound, max(range.lowerBound, state.toMatch * 5 / 2, state.pot / 100 * 50))))
        } else {
            ev.removeLast()
            best = best.map { min($0, ev.count - 1) }
        }
        return NodeStrategy(seat: seat, moves: moves, frequency: moves.indices.map { m in best.map { $0 == m ? 1 : 0 } }, ev: ev)
    }
}

private func deal(_ seed: UInt64, players: Int = 6, depth: Int = 100, focus: Focus = .whole, topic: String? = nil, memory: Memory = Memory()) async -> PracticeHand? {
    await PracticeHand.next(at: PracticeTable(players: players, depth: depth), focus: focus, topic: topic, memory: memory, seed: seed, strategy: Toy.solve)
}

@Suite struct PracticeHandTests {
    /// Plays hundreds of hands with random choices for the hero.
    @Test(arguments: 2...9) func handsAreLegalAndFinish(players: Int) async throws {
        for seed in UInt64(0)..<24 {
            let focus = Focus.allCases[Int(seed) % 3]
            var random = SplitMix(state: seed)
            var hand = try #require(await deal(seed, players: players, depth: PracticeTable.depths[Int(seed) % 4], focus: focus))
            #expect(!hand.isOver && hand.hand.state.actor == hand.hand.hero && hand.hand.heroCards.count == 2)
            #expect(hand.hand.button == 0)
            // The focus does what it says.
            let first = hand.hand
            #expect((first.state.street == .preflop) == (focus != .afterFlop))
            if focus == .afterFlop { #expect(first.state.street == .flop && !first.state.folded[first.hero]) }
            var decisions = 0
            while !hand.isOver {
                decisions += 1
                try #require(decisions < 60)
                if focus == .preflop { #expect(hand.hand.state.street == .preflop) }
                var view = hand.hand
                view.cards = [:]
                let node = try #require(await Toy.solve(view))
                #expect(await hand.play(node.moves.randomElement(using: &random)!, strategy: Toy.solve))
            }
            let state = hand.hand.state
            if state.phase == .showdown, !state.folded[hand.hand.hero] {
                let sum = hand.hand.net!.reduce(0, +)
                #expect(sum == 0)
                #expect(state.alive.allSatisfy { hand.hand.cards[$0]?.count == 2 })
            } else {
                #expect(hand.hand.cards.count == 1)  // nobody has to show
            }
            #expect((hand.result == nil) == (focus == .preflop && !state.folded[hand.hand.hero] && state.phase != .over))
            #expect(Set(hand.hand.cards.values.joined()).isDisjoint(with: state.board))
        }
    }

    /// The toy solver never mixes, so every move an opponent made must be the one move for the cards they hold,
    /// both before the cards were dealt and after.
    @Test func opponentsPlayTheirOwnCards() async throws {
        var checked = 0
        for seed in UInt64(0)..<60 {
            var hand = try #require(await deal(seed, focus: seed % 2 == 0 ? .whole : .afterFlop))
            while !hand.isOver { #expect(await hand.play(hand.hand.state.toCall(hand.hand.hero) == 0 ? .check : .call, strategy: Toy.solve)) }
            var past = PracticeTable().hand()
            for event in hand.hand.events {
                switch event {
                case .deal(let cards): try past.deal(cards)
                case .move(let move):
                    let node = try #require(await Toy.solve(past))
                    if let combo = hand.holes[node.seat] {
                        #expect(node.frequency[try #require(node.moves.firstIndex(of: move))][combo.index] == 1)
                        checked += 1
                    }
                    try past.play(move)
                }
            }
        }
        #expect(checked > 200)
    }

    @Test func theSameSeedDealsTheSameHand() async throws {
        let (a, b) = (try #require(await deal(7)), try #require(await deal(7)))
        #expect(a.hand.question == b.hand.question && a.holes == b.holes)
        #expect(a.hand.question != (await deal(8))?.hand.question)
    }

    /// Only one hand in four opens here, so without help most first decisions would be obvious folds.
    @Test func dullHandsAreRare() async throws {
        var obvious = 0, close = 0
        for seed in UInt64(0)..<300 {
            let hand = try #require(await deal(seed)).hand
            let place = Toy.place[Combo(hand.heroCards[0], hand.heroCards[1]).index]
            guard hand.topic.hasPrefix("Open") else { continue }
            obvious += place > 0.6 ? 1 : 0
            close += abs(place - 0.25) < 0.12 ? 1 : 0
        }
        #expect(close > 5 * obvious, "\(close) close, \(obvious) obvious")
    }

    @Test(arguments: ["Flop, in position, facing a bet", "Flop, out of position, facing a raise", "Turn, out of position, no bet yet",
                      "River, in position, facing a bet", "BB vs BTN open and call", "BTN 3-bet vs CO 4-bet"])
    func aTopicCanBePractised(topic: String) async throws {
        for seed in UInt64(0)..<3 { #expect(try #require(await deal(seed, topic: topic)).hand.topic == topic) }
    }

    @Test func questionsSurviveBeingWrittenDown() async throws {
        var random = SplitMix(state: 1)
        for seed in UInt64(0)..<20 {
            let hand = try #require(await deal(seed, focus: seed % 2 == 0 ? .whole : .afterFlop)).hand
            let again = try #require(Hand(question: hand.question, using: &random))
            #expect(again.question == hand.question && again.topic == hand.topic && again.hero == hand.hero && again.events == hand.events)
        }
        for text in ["", "6-100-f,f-ZZ", "6-100-f,x-AKs", "6-100-k-AKs", "potOdds-12", "6-100-paint-BB vs BTN open"] {
            #expect(Hand(question: text, using: &random) == nil, "\(text)")
        }
    }
}

@Suite struct PracticeWordsTests {
    @Test(arguments: [
        ("", 3, "Open from UTG"), ("f,f", 5, "Open from CO"), ("f,f,f,f", 1, "Open from SB"), ("f,f,f,r250,f", 2, "BB vs BTN open"),
        ("f,f,f,f,c", 2, "BB vs SB limp"), ("c,f,f,f,f", 2, "BB vs 1 limper"), ("c,c", 5, "CO vs 2 limpers"),
        ("c,f,f,r400,f,f", 3, "UTG limp vs BTN raise"), ("c,f,f,r400", 1, "SB vs raise over limpers"),
        ("f,f,r250,c,f", 2, "BB vs CO open and call"), ("f,f,r250,r800,f,f", 5, "CO open vs BTN 3-bet"), ("f,f,r250,r800", 1, "SB vs 3-bet"),
        ("f,f,r250,r800,f,f,r2000", 0, "BTN 3-bet vs CO 4-bet"), ("f,f,r250,r800,f,f,r2000,r5000", 5, "CO vs 5-bet"),
        ("f,f,r250,f,f,c,Kh7c2s", 2, "Flop, out of position, no bet yet"), ("f,f,r250,f,f,c,Kh7c2s,k", 5, "Flop, in position, no bet yet"),
        ("f,f,r250,f,f,c,Kh7c2s,r300", 5, "Flop, in position, facing a bet"), ("f,f,r250,f,f,c,Kh7c2s,k,r300,r900", 5, "Flop, in position, facing a raise"),
        ("f,f,r250,f,f,c,Kh7c2s,k,k,Td,r300", 5, "Turn, in position, facing a bet"),
    ])
    func topics(line: String, seat: Int, topic: String) throws {
        var hand = PracticeTable().hand(hero: seat)
        try hand.replay(line)
        #expect(hand.state.actor == seat && hand.topic == topic)
    }

    @Test(arguments: [
        ("", 3, 0, "You act first."), ("f,f", 5, 0, "Everyone folds to you."), ("f,f,f,r250,f", 2, 0, "BTN opens to 2.5bb."),
        ("c,f,f,r400,f,f", 3, 1, "BTN raises to 4bb."), ("f,f,r250,r800,f,f", 5, 0, "You open to 2.5bb, BTN 3-bets to 8bb."),
        ("f,f,r250,f,f,c,Kh7c2s", 2, 0, "CO opens to 2.5bb, you call. Flop: you act first."),
        ("f,f,r250,f,f,c,Kh7c2s,k", 5, 3, "BB calls. Flop: BB checks."),
        ("f,f,r250,f,f,c,Kh7c2s,k,r300,r9750", 5, 9, "BB goes all-in for 97.5bb."),
    ])
    func stories(line: String, seat: Int, start: Int, story: String) throws {
        var hand = PracticeTable().hand(hero: seat)
        try hand.replay(line)
        #expect(hand.story(from: start) == story)
    }

    @Test(arguments: 2...9) func everySituationIsRealAndUnique(players: Int) async throws {
        let all = Situation.all(players: players)
        #expect(Set(all.map(\.topic)).count == all.count)
        #expect(all.allSatisfy { !$0.topic.isEmpty && !$0.position.isEmpty })
        #expect(all.count(where: { $0.kind == .open }) == players - 2 && all.count(where: { $0.kind == .blinds }) == 4)
        for depth in [20, 200] {
            for situation in all {
                let chart = try #require(await situation.chart(at: PracticeTable(players: players, depth: depth), strategy: Toy.solve), "\(situation.topic)")
                #expect(chart.hand.topic == situation.topic && abs(chart.totals.reduce(0, +) - 1) < 0.001)
            }
        }
    }

    @Test func titles() {
        let titles = Dictionary(uniqueKeysWithValues: Situation.all(players: 6).map { ($0.topic, $0.title) })
        #expect(titles["Open from CO"] == "First in" && titles["BB vs BTN open"] == "vs BTN open" && titles["CO open vs BB 3-bet"] == "vs BB 3-bet")
    }
}

@Suite struct ChartTests {
    private func chart(_ topic: String) async throws -> RangeChart {
        let situation = try #require(Situation.all(players: 6).first { $0.topic == topic })
        return try #require(await situation.chart(at: PracticeTable(), strategy: Toy.solve))
    }

    @Test func onlyHandsThatOpenedFaceAThreeBet() async throws {
        let chart = try await chart("CO open vs BTN 3-bet")
        #expect(chart.area(HandClass("AA")!) == .raise && chart.area(HandClass("72o")!) == nil)
        #expect(chart.range.share < 0.3)
    }

    /// Short stacks at a full table: the solver may leave nothing but a fold.
    @Test func aSpotWithOneMoveIsNeverAskedAndCanStillBeRead() async throws {
        let onlyFold: StrategySource = { hand in
            guard let node = await Toy.solve(hand), hand.state.toMatch > hand.state.bigBlind else { return await Toy.solve(hand) }
            let ones = [Float](repeating: 1, count: Combo.count), zeros = [Float](repeating: 0, count: Combo.count)
            return NodeStrategy(seat: node.seat, moves: [.fold], frequency: [ones], ev: [zeros])
        }
        let situation = try #require(Situation.all(players: 6).first { $0.topic == "BB vs BTN open" })
        let chart = try #require(await situation.chart(at: PracticeTable(), strategy: onlyFold))
        #expect(chart.why(HandClass("AA")!) == "There is only one move here.")
        let asked = await Situation.next(from: [situation], at: PracticeTable(), memory: Memory([]), seed: 1, strategy: onlyFold)
        let normal = await Situation.next(from: [situation], at: PracticeTable(), memory: Memory([]), seed: 1, strategy: Toy.solve)
        #expect(asked == nil && normal != nil)
    }

    /// Playing rubbish once costs little, so the price alone would ask about every hand that folds.
    @Test func foldsFarFromTheBorderAreRare() async throws {
        let cheap: StrategySource = { hand in
            guard let node = await Toy.solve(hand) else { return nil }
            return NodeStrategy(seat: node.seat, moves: node.moves, frequency: node.frequency, ev: node.ev.map { $0.map { $0 < 0 ? -15 : $0 } })
        }
        let situation = try #require(Situation.all(players: 6).first { $0.topic == "Open from CO" })
        let chart = try #require(await situation.chart(at: PracticeTable(), strategy: cheap))
        var near = 0
        for seed in 0..<100 {
            let next = await Situation.next(from: [situation], at: PracticeTable(), memory: Memory([]), seed: UInt64(seed), strategy: cheap)
            let cards = try #require(next).hand.heroCards
            if chart.isBorder(Combo(cards[0], cards[1]).handClass) { near += 1 }
        }
        #expect(near > 75, "\(near) of 100 near the border")
    }

    @Test func aRivalThatSeemsWorthMoreIsNoise() async throws {
        let hand = try await chart("BB vs BTN open").hand
        func all(_ value: Float) -> [Float] { [Float](repeating: value, count: Combo.count) }
        let node = NodeStrategy(seat: 2, moves: [.fold, .call, .raise(to: 1150)], frequency: [all(0), all(1), all(0)], ev: [all(0), all(103), all(111)])
        #expect(RangeChart(hand: hand, node: node, range: .full).why(HandClass("KTo")!) == "KTo wins about 1.03bb as a call here and about the same as a 3-bet.")
    }

    @Test func whyNamesTheBorder() async throws {
        let open = try await chart("Open from CO")
        let kings = HandClass.all.filter { $0.isSuited && $0.high == .king }.sorted { $0.low > $1.low }
        let last = try #require(kings.last { open.area($0) == .raise }), next = try #require(kings.first { open.area($0) == .fold })
        #expect(open.why(last).hasPrefix("\(last) ") && open.why(last).hasSuffix("as an open here; \(next) loses money."))
        #expect(open.why(next).contains(" loses about ") && open.why(next).hasSuffix("here; \(last) makes money."))
        let defence = try await chart("BB vs BTN open")
        #expect(defence.why(HandClass("AA")!).contains("as a 3-bet here and "))
        #expect(try await chart("BB vs SB limp").why(HandClass("72o")!).contains("as a check here"))
    }

    @Test func paintingIsMarkedByWholeAreas() async throws {
        let chart = try await chart("BB vs BTN open")
        var painted: [HandClass: Area] = [:]
        #expect(chart.mark(painted).score == 0 && !chart.mark(painted).missed.isEmpty)
        for square in HandClass.all where chart.area(square) != .fold { painted[square] = chart.area(square) }
        #expect(chart.mark(painted) == Marks(score: 1) && chart.mark(painted).hasPassed)
        painted[HandClass("AA")!] = .call
        painted[HandClass("AKs")!] = nil
        painted[HandClass("72o")!] = .raise
        let marks = chart.mark(painted)
        #expect(marks.swapped == [HandClass("AA")!] && marks.missed == [HandClass("AKs")!] && marks.extra == [HandClass("72o")!])
        #expect(marks.score < 1)
    }
}

@Suite struct MemoryTests {
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private func answer(_ question: String, _ correct: Bool, day: Double = 0, topic: String = "Open from UTG", loss: Double? = nil,
                        drill: Answer.Drill = .preflop) -> Answer {
        Answer(date: noon + day * 86_400, drill: drill, topic: topic, question: question, loss: loss ?? (correct ? 0 : 0.5), correct: correct)
    }

    private func isDue(_ answers: [Answer], day: Double) -> Bool { Memory(answers, now: noon + day * 86_400).due.contains("Q") }

    @Test func aMissReturnsSoonAndThenAtGrowingGaps() {
        var answers = [answer("Q", false)]
        let others = (0..<4).map { answer("other \($0)", true) }
        #expect(!isDue(answers, day: 0) && !isDue(answers + others.dropLast(), day: 0))
        #expect(isDue(answers + others, day: 0) && isDue(answers, day: 1))
        answers += others
        var day = 0.0
        for gap in [1.0, 3, 8, 22] {
            answers.append(answer("Q", true, day: day))
            #expect(!isDue(answers, day: day + gap / 2) && isDue(answers, day: day + gap))
            day += gap
        }
        #expect(!isDue(answers + [answer("Q", true, day: day)], day: 1_000))   // learned
        #expect(isDue(answers + [answer("Q", false, day: day)], day: day + 1)) // and missed again
        #expect(!isDue([answer("Q", true)], day: 100))                         // never missed
    }

    /// The same table, seeds and situation: a missed hand must come back far more often than one that was right.
    @Test func aMissedQuestionComesBackMoreOftenThanAKnownOne() async throws {
        let situations = Situation.all(players: 6).filter { $0.kind == .open }
        let fillers = (0..<50).map { answer("filler \($0)", true) }
        let memory = Memory([answer("6-100--KTo", false), answer("6-100--QTs", true)] + fillers, now: noon)
        var counts: [String: Int] = [:], repeats = 0
        for seed in UInt64(0)..<200 {
            let next = try #require(await Situation.next(from: situations, at: PracticeTable(), memory: memory, seed: seed, strategy: Toy.solve))
            counts[next.hand.question, default: 0] += 1
            repeats += next.isRepeat ? 1 : 0
        }
        #expect(counts["6-100--KTo", default: 0] > 10 * max(1, counts["6-100--QTs", default: 0]))
        #expect((60...140).contains(repeats))  // mixed in with new ones, not in a block
        // Hands come back in the same way, but never at another table.
        var hands = 0
        for seed in UInt64(0)..<40 {
            hands += try #require(await deal(seed, memory: memory)).isRepeat ? 1 : 0
            #expect(try #require(await deal(seed, players: 5, memory: memory)).isRepeat == false)
        }
        #expect((10...30).contains(hands))
    }

    @Test func aMissedFlopComesBackCardForCard() async throws {
        let missed = try #require(await deal(3, focus: .afterFlop)).hand
        let memory = Memory([answer(missed.question, false, topic: missed.topic, drill: .hands)], now: noon + 86_400)
        let again = try #require(await firstRepeat(memory, focus: .afterFlop))
        #expect(again.hand.question == missed.question && again.hand.state.board == missed.state.board)
        #expect(await firstRepeat(memory, focus: .preflop) == nil)
    }

    private func firstRepeat(_ memory: Memory, focus: Focus) async -> PracticeHand? {
        for seed in UInt64(0)..<12 { if let deal = await deal(seed, focus: focus, memory: memory), deal.isRepeat { return deal } }
        return nil
    }

    @Test func formComparesTwoStretchesAndCountsToday() throws {
        let old = (0..<200).map { answer("a\($0)", $0 % 2 == 0, day: -3, loss: 0.2) }
        let new = (0..<200).map { answer("b\($0)", $0 % 4 != 0, loss: 0.1) }
        let form = PracticeForm(old + new + [answer("n", false, drill: .numbers)], now: noon)
        let recent = try #require(form.recent), before = try #require(form.before)
        #expect(abs(recent.loss - 10) < 1e-9 && recent.accuracy == 0.75 && abs(before.loss - 20) < 1e-9 && before.accuracy == 0.5)
        #expect(form.today == 201)
        #expect(PracticeForm([], now: noon) == PracticeForm([answer("n", true, day: -9, drill: .paint)], now: noon))
        #expect(PracticeForm(new, now: noon).before == nil)
    }

    @Test func leaksRankByWhatTheyCost() {
        let answers = [
            answer("6-100--A2o", false, loss: 0.3), answer("6-100--A3o", false, loss: 0.3), answer("6-100--A4o", true),
            answer("9-40-f-A2o", false, topic: "BB vs BTN open", loss: 2, drill: .hands),
            answer("6-100-x", false, topic: "Flop, in position, facing a bet", loss: 1, drill: .hands),
            answer("potOdds-1", false, topic: "Pot odds", loss: 0, drill: .numbers),
            answer("combos-1", false, topic: "Counting combos", loss: 0, drill: .numbers), answer("combos-2", true, topic: "Counting combos", drill: .numbers),
            answer("6-100--AA", true, topic: "Open from CO"),
        ]
        let leaks = Leak.all(in: answers)
        #expect(leaks.map(\.topic) == ["BB vs BTN open", "Flop, in position, facing a bet", "Open from UTG", "Pot odds", "Counting combos"])
        #expect(leaks.map(\.drill) == [.preflop, .hands, .preflop, .numbers, .numbers])
        #expect(leaks[0].table == PracticeTable(players: 9, depth: 40) && leaks[3].table == nil)
        // Thirty right answers later it is gone.
        #expect(!Leak.all(in: answers + (0..<30).map { answer("6-100--\($0)", true) }).contains { $0.topic == "Open from UTG" })
    }
}

@Suite struct NumberTests {
    private func questions(_ kind: NumberQuestion.Kind) -> [NumberQuestion] {
        (0..<(kind == .matchup ? 30 : 120)).map { NumberQuestion(kind, number: $0 * 7919) }  // match-ups deal 20,000 boards each
    }
    private func percent(_ question: NumberQuestion) -> Double { Double(question.choices[question.answer].dropLast())! }
    private func numbers(_ text: String) -> [Double] { text.split { !$0.isNumber }.map { Double($0)! } }

    @Test(arguments: NumberQuestion.Kind.allCases) func exactlyOneChoiceIsRight(kind: NumberQuestion.Kind) {
        for question in questions(kind) {
            #expect(question.choices.count == (kind == .winner ? 3 : 4) && Set(question.choices).count == question.choices.count)
            #expect(question.choices.indices.contains(question.answer) && !question.text.isEmpty && !question.rule.isEmpty)
            let again = NumberQuestion(id: question.id)
            #expect(again?.text == question.text && again?.choices == question.choices && again?.hands == question.hands && again?.board == question.board)
        }
        #expect(Set(questions(kind).map(\.answer)).count > 1)
    }

    @Test func betsAreRight() {
        for question in questions(.potOdds) {
            let n = numbers(question.text)
            #expect(abs(percent(question) - 100 * n[1] / (n[0] + 2 * n[1])) <= 0.5)
        }
        for question in questions(.bluff) {
            let n = numbers(question.text)
            #expect(abs(percent(question) - 100 * n[1] / (n[0] + n[1])) <= 0.5)
        }
        for question in questions(.defence) {
            let n = numbers(question.text)
            #expect(abs(percent(question) - 100 * n[0] / (n[0] + n[1])) <= 0.5)
            #expect(question.rule.contains("bluff too little"))
        }
    }

    /// Outs counted by hand: suits first, then every run of five ranks.
    @Test func outsAreRight() {
        func isBig(_ cards: [Card]) -> Bool {
            let ranks = Set(cards.map { Int($0.rank.rawValue) } + cards.filter { $0.rank == .ace }.map { _ in -1 })
            return Suit.allCases.contains { suit in cards.count(where: { $0.suit == suit }) >= 5 } || (-1...8).contains { start in (start..<start + 5).allSatisfy(ranks.contains) }
        }
        var flushDraws = 0
        for question in questions(.outs) {
            let known = question.hands[0] + question.board
            let unseen = Card.deck.filter { !known.contains($0) }
            let outs = Double(unseen.count(where: { isBig(known + [$0]) })), left = Double(unseen.count)
            let misses = question.board.count == 3 ? (left - outs) / left * (left - outs - 1) / (left - 1) : (left - outs) / left
            #expect(abs(percent(question) - 100 * (1 - misses)) <= 0.5, "\(known)")
            if question.board.count == 3, outs == 9 { flushDraws += 1; #expect(percent(question) == 35) }
        }
        #expect(flushDraws > 3)
    }

    @Test func combosAreRight() {
        for question in questions(.combos) {
            let seen = question.hands[0] + question.board
            let name = Array(question.text.split(separator: " ")[6])
            let (a, b) = (Rank(letter: name[0])!, Rank(letter: name[1])!)
            var ways = 0
            for x in Suit.allCases { for y in Suit.allCases where a != b || x.rawValue < y.rawValue {
                if question.text.contains(" suited?"), x != y { continue }
                if !seen.contains(Card(a, x)), !seen.contains(Card(b, y)) { ways += 1 }
            } }
            #expect(question.choices[question.answer] == "\(ways)", "\(question.text) \(seen)")
        }
    }

    @Test func matchupsAgreeWithTheirRule() throws {
        for question in questions(.matchup) {
            let (a, b) = (Combo(question.hands[0][0], question.hands[0][1]), Combo(question.hands[1][0], question.hands[1][1]))
            let share = percent(question) / 100
            if let matchup = NumberQuestion.Matchup(a, b) { #expect(matchup.range.contains(share), "\(a) \(b) \(share)") }
            else { #expect(try #require(NumberQuestion.Matchup(b, a)).range.contains(1 - share), "\(a) \(b) \(share)") }
        }
    }

    /// The best of all 21 five-card hands, scored without the engine.
    @Test func winnersAreRight() {
        func score(_ five: [Card]) -> [Int] {
            let ranks = five.map { Int($0.rank.rawValue) + 2 }.sorted(by: >)
            let groups = Dictionary(grouping: ranks) { $0 }.values.sorted { ($0.count, $0[0]) > ($1.count, $1[0]) }
            let counts = groups.map(\.count), isFlush = Set(five.map(\.suit)).count == 1
            let run = ranks == [14, 5, 4, 3, 2] ? 5 : Set(ranks).count == 5 && ranks[0] - ranks[4] == 4 ? ranks[0] : 0
            let category = isFlush && run > 0 ? 8 : counts[0] == 4 ? 7 : counts == [3, 2] ? 6 : isFlush ? 5 : run > 0 ? 4 : counts[0] == 3 ? 3 : counts == [2, 2, 1] ? 2 : counts[0] == 2 ? 1 : 0
            return [category] + (run > 0 ? [run] : groups.map { $0[0] })
        }
        func best(_ seven: [Card]) -> [Int] {
            var best: [Int] = []
            for i in 0..<6 { for j in (i + 1)..<7 {
                let five = score(seven.enumerated().filter { $0.offset != i && $0.offset != j }.map(\.element))
                if best.lexicographicallyPrecedes(five) { best = five }
            } }
            return best
        }
        for question in questions(.winner).prefix(60) {
            let (a, b) = (best(question.hands[0] + question.board), best(question.hands[1] + question.board))
            #expect(question.answer == (a == b ? 2 : b.lexicographicallyPrecedes(a) ? 0 : 1), "\(question.hands) \(question.board)")
        }
    }

    @Test func weakKindsComeUpMore() {
        let answers = (0..<20).map { Answer(drill: .numbers, topic: "Outs to percent", question: "outs-\($0)", loss: 0, correct: false) }
            + (0..<20).map { Answer(drill: .numbers, topic: "Pot odds", question: "potOdds-\($0)", loss: 0, correct: true) }
        let kinds = (UInt64(0)..<300).map { NumberQuestion.next(from: [.potOdds, .outs], memory: Memory(answers), seed: $0).kind }
        #expect(kinds.count(where: { $0 == .outs }) > 2 * kinds.count(where: { $0 == .potOdds }))
    }
}
