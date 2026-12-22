import Foundation
import Testing
@testable import PokerKit

/// Spots where every strong player agrees, and random hands that must never get an illegal or absurd answer.
@Suite struct AdviceSanityTests {
    private func advice(_ hand: Hand) async throws -> Advice {
        var last: Advice?
        for await advice in Advisor(effort: .quick).advice(for: hand) { last = advice }
        return try #require(last)
    }

    private func frequency(_ advice: Advice, _ matches: (Move) -> Bool) -> Double {
        advice.options.filter { matches($0.move) }.reduce(0) { $0 + $1.frequency }
    }

    private func isRaise(_ move: Move) -> Bool { if case .raise = move { true } else { false } }

    /// Seat 0 is first to act of six when the button is seat 3.
    @Test(arguments: [("As Ah", true), ("Kd Kc", true), ("As Ks", true), ("Qs Qh", true), ("7d 2c", false), ("9h 3c", false), ("Jd 4s", false)])
    func opensFromFirstPosition(hole: String, raises: Bool) async throws {
        let answer = try await advice(hand(hole, button: 3))
        #expect((frequency(answer, isRaise) > 0.95) == raises)
        #expect((frequency(answer, { $0 == .fold }) > 0.95) == !raises)
    }

    @Test func acesNeverFold() async throws {
        for script in ["r250", "r250,r900", "r250,r900,r2200", "r10000", "c,c", "r250,c,c"] {
            let answer = try await advice(hand("As Ah", button: 0, script + String(repeating: ",f", count: 3 - script.split(separator: ",").count)))
            #expect(frequency(answer, { $0 == .fold }) < 0.01, "\(script)")
            #expect(answer.best.ev > 0, "\(script)")
        }
    }

    @Test func rubbishFoldsToAnAllIn() async throws {
        let answer = try await advice(hand("7d 2c", button: 0, "r10000,f,f"))
        #expect(answer.best.move == .fold)
        #expect(answer.loss(.call) > 20_00)
    }

    /// The button opens, the big blind calls, and it is checked to the river, where the hero has the nuts.
    @Test func theNutsAreNeverFoldedAndWorthMoreThanThePot() async throws {
        let line = "f,f,f,r250,f,c,Qs 7s 2d,k,k,9h,k,k,3s"
        let facingABet = try await advice(hand("As Ks", button: 0, line + ",r400"))
        #expect(facingABet.best.move != .fold)
        #expect(facingABet.options.first { $0.move == .call }!.ev > 9_00)
        #expect(frequency(facingABet, isRaise) > 0.9)
        let checkedTo = try await advice(hand("As Ks", button: 0, line + ",k"))
        #expect(frequency(checkedTo, isRaise) > 0.9)
    }

    @Test func theWorstHandCannotCallARiverBet() async throws {
        let answer = try await advice(hand("5h 4h", button: 0, "f,f,f,r250,f,c,Qs 7s 2d,k,k,9h,k,k,Kc,r550"))
        #expect(answer.options.first { $0.move == .call }!.ev < -3_00)
        #expect(answer.best.move != .call)
    }

    /// Tiny and huge stacks, antes, limps, odd sizes and all-ins, with random cards.
    @Test(arguments: [2, 3, 4, 6, 9, 10]) func randomHandsAlwaysGetALegalAnswer(players: Int) async throws {
        var random = SplitMix(state: UInt64(players))
        var asked: [Street: Int] = [:]
        for round in 0..<6 {
            let stacks = [40, 3_00, 25_00, 100_00, 100_00, 250_00, 1_000_00]
            var deck = Card.deck.shuffled(using: &random)
            var hand = Hand(seats: (0..<players).map { Seat(name: "P\($0)", stack: $0 == 0 ? 100_00 : stacks.randomElement(using: &random)!) },
                            button: Int.random(in: 0..<players, using: &random), hero: 0, smallBlind: 50, bigBlind: 100,
                            ante: round == 3 ? 25 : 0, chip: [1, 25, 50].randomElement(using: &random)!)
            hand.cards[0] = [deck.removeLast(), deck.removeLast()]
            let advisor = Advisor(effort: .quick)
            var began = players
            loop: while true {
                let state = hand.state
                switch state.phase {
                case .deal:
                    began = state.alive.count
                    try hand.deal(Array(deck.suffix(state.street == .preflop ? 3 : 1)))
                    deck.removeLast(state.street == .preflop ? 3 : 1)
                case .act(let seat):
                    if seat == 0 {
                        var last: Advice?
                        for await advice in advisor.advice(for: hand) { last = advice }
                        let answer = try #require(last, "No answer: \(hand.events)")
                        asked[state.street, default: 0] += 1
                        check(answer, state: state, hand: hand, began: began)
                    }
                    // Mostly calls, and the hero never folds, so that some hands reach the river.
                    var moves = [Move](repeating: state.toCall(seat) > 0 ? .call : .check, count: 6)
                    if seat != 0, state.toCall(seat) > 0 { moves += [.fold, .fold, .fold] }
                    if let range = state.raiseRange(seat) {
                        moves += [.raise(to: range.lowerBound), .raise(to: Int.random(in: range, using: &random))]
                        if round % 3 == 0 { moves.append(.raise(to: range.upperBound)) }
                    }
                    try hand.play(moves.randomElement(using: &random)!)
                default: break loop
                }
            }
        }
        print("  \(players) players, questions by street: \(Street.allCases.map { asked[$0, default: 0] })")
        #expect(players > 4 || asked.count == 4, "Every street should come up")
    }

    /// `began` is how many players were in when the betting round started.
    private func check(_ answer: Advice, state: HandState, hand: Hand, began: Int) {
        let context: Comment = "\(hand.heroCards) \(state.board) \(hand.seats.map(\.stack)) button \(hand.button) \(hand.events)"
        #expect(answer.isFinal, context)
        #expect(abs(answer.options.reduce(0) { $0 + $1.frequency } - 1) < 0.001, context)
        #expect((0...1).contains(answer.equity), context)
        #expect(answer.isEstimate == (began > 2), context)
        let most = Double(state.pot + state.stacks.reduce(0, +))
        for option in answer.options {
            var after = state
            #expect(throws: Never.self, context) { try after.play(option.move) }
            #expect(option.frequency.isFinite && option.ev.isFinite && abs(option.ev) <= most + 1, context)
            if option.move == .fold { #expect(option.ev == 0 && state.toCall(0) > 0, context) }
            if case .raise(let total) = option.move, total < state.bets[0] + state.stacks[0] { #expect(total % hand.chip == 0, context) }
        }
        // Folding is free, so the best move never costs money, give or take what the solver cannot tell apart.
        let slack = 0.021 * Double(max(state.pot, 5 * state.bigBlind)), top = answer.options.map(\.ev).max()!
        #expect(answer.best.ev >= top - slack && (state.toCall(0) == 0 || answer.best.ev >= -slack), context)
    }
}
