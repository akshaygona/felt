import Foundation
import Testing
@testable import PokerKit

func cards(_ text: String) -> [Card] { text.split(separator: " ").map { Card($0)! } }

/// A hand between equal stacks with the hero in seat 0, played through `script`: "f", "k", "c", "r300", or board cards.
func hand(_ hole: String, players: Int = 6, button: Int = 0, stack: Int = 100_00, _ script: String = "") throws -> Hand {
    var hand = Hand(seats: (0..<players).map { Seat(name: "P\($0)", stack: stack) }, button: button, hero: 0, smallBlind: 50, bigBlind: 100, chip: 50)
    hand.cards[0] = cards(hole)
    for step in script.split(separator: ",") {
        switch step.first! {
        case "f": try hand.play(.fold)
        case "k": try hand.play(.check)
        case "c": try hand.play(.call)
        case "r": try hand.play(.raise(to: Int(step.dropFirst())!))
        default: try hand.deal(cards(String(step)))
        }
    }
    return hand
}

@Suite struct EquityTests {
    private func share(_ hero: String, _ villains: String..., board: String = "") -> Double {
        equity(of: Combo(hero)!, against: villains.map { HandRange($0)! }, board: cards(board))
    }

    @Test func knownMatchups() {
        #expect(abs(share("AsAh", "KdKc") - 0.82) < 0.015)
        #expect(abs(share("AsKs", "QhQd") - 0.46) < 0.015)
        #expect(abs(share("2c2d", "AhKs") - 0.525) < 0.015)
        #expect(abs(equity(of: Combo("AsAh")!, against: [.full], board: []) - 0.852) < 0.015)
        #expect(abs(equity(of: Combo("AsAh")!, against: [.full, .full], board: []) - 0.734) < 0.015)
    }

    @Test func finishedBoardsAreExact() {
        #expect(share("AsKs", "QhQd", board: "Ts Js Qs 2d 3c") == 1)
        #expect(share("4c5d", "4d5c", board: "As Ks Qs Js Ts") == 0.5)
        #expect(share("2c3d", "AhAd", board: "As Ks 9h 8d 4c") == 0)
    }
}

@Suite struct ReadingTests {
    @Test(arguments: [
        ("AsKd", "", "Ace-king offsuit", Reading.Group.nothing), ("7c7d", "", "Pocket sevens", .nothing),
        ("AsKd", "Kh 7c 2s", "Top pair, kings with an ace kicker", .topPair),
        ("7s6s", "Kh 7c 2s", "Middle pair, sevens with a six kicker", .pair),
        ("QsQd", "Jh 7c 2s", "Overpair, queens", .topPair), ("9s9d", "Jh 7c 2s", "Pocket nines below the jack", .pair),
        ("7s7d", "Jh 7c 2s", "Set of sevens", .strong), ("As7d", "Jh 7c 7s", "Trip sevens", .strong),
        ("AsKs", "Js 7s 2d", "Ace high with the nut flush draw", .draw), ("9s8s", "Js 7s 2d", "Nine high with a flush draw and a gutshot", .draw),
        ("9d8c", "Ts 7h 2d", "Nine high with an open straight draw", .draw), ("AsQd", "Kh Jc 2s", "Ace high with a gutshot", .nothing),
        ("KdQc", "Kh Jc Ts 2d", "Top pair, kings with a queen kicker, plus an open straight draw", .topPair),
        ("Kd7c", "Kh 7s 2d", "Two pair, kings and sevens", .strong), ("AdKc", "7h 7s 2d", "Ace high", .nothing),
        ("KdKc", "7h 7s 2d", "Overpair, kings", .topPair), ("4c5d", "As Ks Qs Js Ts", "Playing the board: royal flush", .nothing),
    ])
    func words(hole: String, board: String, text: String, group: Reading.Group) {
        let reading = Reading(Combo(hole)!, board: cards(board))
        #expect(reading.text == text)
        #expect(reading.group == group)
    }

    @Test func aRangeSplitsIntoWholes() {
        let split = Reading.split(HandRange("22+,AK,KQs")!, board: cards("Kh 7c 2s"))
        #expect(abs(split.values.reduce(0, +) - 1) < 1e-6)
        #expect(abs(split[.strong]! - 9.0 / 84) < 1e-6)    // three sets, three combos each
        #expect(abs(split[.topPair]! - 21.0 / 84) < 1e-6)  // AK 12, KQs 3, AA 6
    }
}

@Suite struct AdvisorTests {
    @Test func verdictsScaleWithThePot() {
        func verdict(losing cents: Double, pot: Int, frequency: Double = 0) -> Verdict {
            let node = NodeStrategy(seat: 0, moves: [], frequency: [], ev: [])
            let options = [Advice.Option(move: .fold, frequency: frequency, ev: 1_000 - cents), .init(move: .call, frequency: 1 - frequency, ev: 1_000)]
            return Advice(options: options, equity: 0, price: nil, pot: pot, bigBlind: 100, reasons: [], node: node, ranges: [],
                          isEstimate: false, isFinal: true, best: options.max { $0.frequency < $1.frequency }!)
                .verdict(.fold)
        }
        // Before the flop the pot is small, so the scale is five big blinds: 5, 15 and 40 cents at $1.
        #expect([4, 10, 30, 60].map { verdict(losing: $0, pot: 150) } == [.good, .inaccuracy, .mistake, .blunder])
        #expect([40, 100, 300, 900].map { verdict(losing: $0, pot: 5_000) } == [.good, .inaccuracy, .mistake, .blunder])
        #expect(verdict(losing: 300, pot: 5_000, frequency: 0.2) == .good)
    }

    @Test func answersOnlyOnTheHeroTurn() async throws {
        let advisor = Advisor(effort: .quick)
        for await _ in advisor.advice(for: try hand("As Ah", button: 1)) { Issue.record("seat 0 is not first to act here") }
        var last: Advice?
        for await advice in advisor.advice(for: try hand("As Ah", button: 0, "f,f,f")) { last = advice }
        let advice = try #require(last)
        #expect(advice.isFinal)
        #expect(abs(advice.options.reduce(0) { $0 + $1.frequency } - 1) < 0.001)
        #expect(advice.options.first?.move == .fold && advice.price == 0.4)
        #expect(advice.loss(advice.best.move) == 0)
        #expect(advice.verdict(advice.best.move) == .best)
        #expect(!advice.reasons.isEmpty)
    }

    /// The solve of an open leaves out what follows a fold. After undo it must not pass for an answer to that fold.
    @Test func anOpenTakenBackAndFoldedStillGetsAnAnswer() async throws {
        let advisor = Advisor(effort: .quick)
        #expect(await advisor.strategy(for: try hand("As Kd", players: 3, button: 2, "r400")) != nil)
        #expect(await advisor.strategy(for: try hand("As Kd", players: 3, button: 2, "f"))?.seat == 0)
    }

    @Test func reviewGradesEveryHeroDecision() async throws {
        let played = try hand("As Ah", button: 0, "f,f,f,r250,f,c,Kh 7c 2s,k,r300,c,2d,k,k,3c,k,k")
        let graded = await Advisor(effort: .quick).review(played)
        #expect(graded.map(\.id) == [3, 8, 12, 15])
        #expect(graded.allSatisfy { $0.loss >= 0 })
        for grade in graded { #expect(played.events[grade.id] == .move(grade.move)) }
    }
}

/// Stands in for the solver: gives a first answer at once, and the last one when it is opened or cancelled.
private final class SlowSolver: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Street] = []
    private var isOpen = false
    /// How often it plays the last move, at first and in the end. Nil: every move equally often.
    private let raises: (first: Float, last: Float)?

    init(raises: (Float, Float)? = nil) { self.raises = raises }

    func open() { lock.withLock { isOpen = true } }
    func count(_ street: Street) -> Int { lock.withLock { asked.count { $0 == street } } }

    var advisor: Advisor {
        Advisor(effort: .quick) { spot, _, progress in
            self.lock.withLock { self.asked.append(spot.start.street) }
            progress(self.answer(spot, worth: 1, raise: self.raises?.first))
            while !Task.isCancelled, !self.lock.withLock({ self.isOpen }) { usleep(1_000) }
            return self.answer(spot, worth: 2, raise: self.raises?.last)
        }
    }

    /// Folding, calling, the smallest raise and the moves really made. Everything but folding is worth `worth`.
    private func answer(_ spot: Spot, worth: Float, raise: Float?) -> RoundSolution {
        RoundSolution(isEstimate: false) { path in
            var state = spot.start
            for move in path { guard (try? state.play(move)) != nil else { return nil } }
            guard let seat = state.actor else { return nil }
            var moves: [Move] = state.toCall(seat) > 0 ? [.fold, .call] : [.check]
            if let least = state.raiseRange(seat)?.lowerBound { moves.append(.raise(to: least)) }
            if spot.path.count > path.count, !moves.contains(spot.path[path.count]) { moves.append(spot.path[path.count]) }
            let often = moves.indices.map { m in
                raise.map { m == moves.count - 1 ? $0 : (1 - $0) / Float(moves.count - 1) } ?? 1 / Float(moves.count)
            }
            return NodeStrategy(seat: seat, moves: moves, frequency: often.map { [Float](repeating: $0, count: Combo.count) },
                                ev: moves.map { [Float](repeating: $0 == .fold ? 0 : worth, count: Combo.count) })
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct AdvisorPaceTests {
    private let flop = "f,f,f,r250,f,c,Kh 7c 2s,k"
    private let solver = SlowSolver()

    private func first(_ advisor: Advisor, _ hand: Hand) async -> Advice? {
        for await advice in advisor.advice(for: hand) { return advice }
        return nil
    }

    @Test func tappingOnKeepsTheSameSolve() async throws {
        let advisor = solver.advisor
        let early = try #require(await first(advisor, hand("As Ah", flop)))
        #expect(!early.isFinal && early.best.ev == 1)
        solver.open()
        let reply = try #require(await advisor.strategy(for: hand("As Ah", flop + ",r100")))
        #expect(reply.seat == 2 && reply.ev[1][0] == 2)
        #expect(solver.count(.preflop) == 1 && solver.count(.flop) == 1)
    }

    @Test func aSizeItDoesNotKnowIsSolvedAnew() async throws {
        let advisor = solver.advisor
        _ = try await first(advisor, hand("As Ah", flop))
        solver.open()
        #expect(try await advisor.strategy(for: hand("As Ah", flop + ",r350")) != nil)
        #expect(solver.count(.flop) == 2)
    }

    @Test func theNextStreetDoesNotWaitForTheLastOne() async throws {
        let advisor = solver.advisor
        _ = try await first(advisor, hand("As Ah", flop))
        let turn = try hand("As Ah", flop + ",k,9d,k")
        #expect(await first(advisor, turn)?.isFinal == false)
        #expect(solver.count(.flop) == 1 && solver.count(.turn) == 1)
        // Going back to a flop that was cut short solves it properly after all.
        _ = try await first(advisor, hand("As Ah", flop))
        #expect(solver.count(.flop) == 2)
    }

    @Test(arguments: [(0.3, true), (0.05, false)]) func theMoveOnScreenStaysWhileItIsGood(later: Float, stays: Bool) async throws {
        let solver = SlowSolver(raises: (0.7, later))
        var seen: [Advice] = []
        for await advice in try solver.advisor.advice(for: hand("As Ah", flop)) {
            seen.append(advice)
            solver.open()
        }
        let first = try #require(seen.first), last = try #require(seen.last)
        #expect(abs(first.best.frequency - 0.7) < 1e-6 && !first.isFinal && last.isFinal)
        #expect((last.best.move == first.best.move) == stays)
    }

    @Test func twoHandsTakeTurns() async throws {
        let advisor = solver.advisor, one = try hand("As Ah", "f"), other = try hand("As Ah", stack: 50_00, "f")
        async let a = advisor.strategy(for: one)
        async let b = advisor.strategy(for: other)
        try await Task.sleep(for: .milliseconds(50))
        #expect(solver.count(.preflop) == 1)
        solver.open()
        let answers = await [a, b]
        #expect(answers.allSatisfy { $0?.ev[1][0] == 2 })
    }

    @Test func whoeverStopsWaitingIsLetGo() async throws {
        let advisor = solver.advisor, one = try hand("As Ah", "f"), other = try hand("As Ah", stack: 50_00, "f,f,f")
        let work = Task { await advisor.strategy(for: one) }
        try await Task.sleep(for: .milliseconds(20))
        work.cancel()
        #expect(await work.value == nil)
        // Nobody needs the first hand any more, so the second one starts at once.
        #expect(await first(advisor, other) != nil)
    }
}
