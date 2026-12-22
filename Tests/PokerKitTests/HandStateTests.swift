import Testing
@testable import PokerKit

@Suite struct HandStateTests {
    private func table(_ stacks: [Int], button: Int = 0, ante: Int = 0) -> HandState {
        HandState(stacks: stacks, button: button, smallBlind: 50, bigBlind: 100, ante: ante)
    }

    private func cards(_ text: String) -> [Card] { text.split(separator: " ").map { Card($0)! } }

    @Test func positionsByTableSize() {
        #expect(HandState.positions(2) == ["BTN", "BB"])
        #expect(HandState.positions(3) == ["BTN", "SB", "BB"])
        #expect(HandState.positions(4) == ["BTN", "SB", "BB", "CO"])
        #expect(HandState.positions(5) == ["BTN", "SB", "BB", "UTG", "CO"])
        #expect(HandState.positions(6) == ["BTN", "SB", "BB", "UTG", "HJ", "CO"])
        #expect(HandState.positions(9) == ["BTN", "SB", "BB", "UTG", "UTG+1", "UTG+2", "LJ", "HJ", "CO"])
    }

    @Test func preflopOrderAndBigBlindOption() throws {
        var state = table([10_000, 10_000, 10_000, 10_000])
        #expect(state.phase == .act(3))
        #expect(state.raiseRange(3) == 200...10_000)
        try state.play(.call); try state.play(.fold); try state.play(.call)
        #expect(state.phase == .act(2))  // the big blind may still raise
        #expect(state.toCall(2) == 0)
        try state.play(.check)
        #expect(state.phase == .deal(3))
        try state.deal(cards("As Kd 2c"))
        #expect(state.phase == .act(1) && state.pot == 300)
    }

    @Test func headsUpButtonPostsSmallAndActsFirstPreflopLastAfter() throws {
        var state = table([5_000, 5_000], button: 1)
        #expect(state.bets == [100, 50] && state.phase == .act(1))
        try state.play(.call); try state.play(.check)
        try state.deal(cards("As Kd 2c"))
        #expect(state.phase == .act(0))
    }

    @Test func everyoneFoldsToTheRaiser() throws {
        var state = table([10_000, 10_000, 10_000])
        try state.play(.raise(to: 300)); try state.play(.fold); try state.play(.fold)
        #expect(state.phase == .over)
        #expect(state.net(winners: state.pots.map { _ in state.alive }) == [150, -50, -100])
    }

    @Test func minimumRaiseFollowsTheLastRaise() throws {
        var state = table([10_000, 10_000, 10_000])
        try state.play(.raise(to: 700))
        #expect(state.raiseRange(1)?.lowerBound == 1_300)
    }

    /// Seat 1 goes all-in for less than a full raise, so the opener may call or fold but not raise again.
    @Test func shortAllInDoesNotReopenTheBetting() throws {
        var state = table([10_000, 900, 10_000])
        try state.play(.raise(to: 600)); try state.play(.raise(to: 900)); try state.play(.call)
        #expect(state.phase == .act(0) && state.toCall(0) == 300)
        #expect(state.raiseRange(0) == nil)
        #expect(throws: RuleError.illegalMove) { try state.play(.raise(to: 3_000)) }
        try state.play(.call)
        #expect(state.phase == .deal(3))
    }

    /// Two short all-ins that add up to a full raise do.
    @Test func shortAllInsCanAddUpToARaise() throws {
        var state = table([400, 500, 10_000, 10_000])
        try state.play(.raise(to: 300)); try state.play(.raise(to: 400)); try state.play(.raise(to: 500)); try state.play(.call)
        #expect(state.phase == .act(3) && state.raiseRange(3) == 700...10_000)
    }

    /// The big blind has less than the small blind put in, so there is nothing left to call.
    @Test func nobodyCallsMoneyThatCannotBeWon() throws {
        var state = table([10_000, 10_000, 30])
        try state.play(.fold)
        #expect(state.phase == .deal(3) && state.net(winners: [[2], [1]]) == [0, -30, 30])
    }

    @Test func sidePotsGoToTheRightPlayers() throws {
        var state = table([2_000, 5_000, 10_000])
        try state.play(.raise(to: 2_000)); try state.play(.raise(to: 5_000)); try state.play(.call)
        #expect(state.phase == .deal(3))
        try state.deal(cards("2c 7d 9h")); try state.deal(cards("Jc")); try state.deal(cards("3s"))
        #expect(state.phase == .showdown)
        #expect(state.pots == [.init(amount: 6_000, seats: [0, 1, 2]), .init(amount: 6_000, seats: [1, 2])])
        let hands = [0: cards("As Ah"), 1: cards("Ks Kh"), 2: cards("Qs Qh")]
        #expect(state.winners(cards: hands) == [[0], [1]])
        #expect(state.net(winners: [[0], [1]]) == [4_000, 1_000, -5_000])
    }

    @Test func aBlindLongerThanTheStackIsAllIn() throws {
        var state = table([10_000, 30, 60])
        #expect(state.bets == [0, 30, 60] && state.toCall(0) == 100)
        try state.play(.call)
        #expect(state.phase == .deal(3))
        #expect(state.pots.map(\.amount) == [90, 60, 40])
    }

    @Test func splitPotsGiveTheOddCentLeftOfTheButton() {
        var state = table([1_000, 1_000, 1_000], ante: 1)
        try? state.play(.fold); try? state.play(.call)
        #expect(state.pot == 203)
        #expect(state.net(winners: [[1, 2]]) == [-1, 1, 0])
    }

    /// Random legal play never creates or destroys money, and every hand finishes.
    @Test func randomHandsAlwaysFinishAndBalance() throws {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<1_500 {
            let count = Int.random(in: 2...10, using: &random)
            let stacks = (0..<count).map { _ in Int.random(in: 1...30_000, using: &random) }
            var state = HandState(stacks: stacks, button: Int.random(in: 0..<count, using: &random), smallBlind: 50, bigBlind: 100,
                                  ante: Bool.random(using: &random) ? 25 : 0)
            var deck = Card.deck.shuffled(using: &random)
            var steps = 0
            loop: while true {
                steps += 1
                try #require(steps < 400)
                #expect(state.stacks.reduce(0, +) + state.pot == stacks.reduce(0, +))
                #expect(state.stacks.allSatisfy { $0 >= 0 })
                switch state.phase {
                case .act(let seat):
                    var moves: [Move] = [state.toCall(seat) == 0 ? .check : .call]
                    if Int.random(in: 0..<4, using: &random) == 0 { moves = [.fold] }
                    if let range = state.raiseRange(seat), Bool.random(using: &random) {
                        moves = [.raise(to: Bool.random(using: &random) ? range.lowerBound : Int.random(in: range, using: &random))]
                    }
                    try state.play(moves[0])
                case .deal(let n):
                    try state.deal(Array(deck.prefix(n)))
                    deck.removeFirst(n)
                case .showdown, .over:
                    #expect(state.pots.reduce(0) { $0 + $1.amount } == state.pot)
                    let hands = Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, Array(deck[($0 * 2)..<($0 * 2 + 2)])) })
                    let winners = try #require(state.winners(cards: hands))
                    #expect(state.net(winners: winners).reduce(0, +) == 0)
                    break loop
                }
            }
        }
    }
}
