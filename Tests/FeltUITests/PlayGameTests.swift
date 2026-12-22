import Foundation
import PokerKit
import Testing
@testable import FeltUI

private func cards(_ text: String) -> [Card] { text.split(separator: " ").map { Card($0)! } }

extension Game {
    fileprivate var chips: [Int] { setup.players.map { session.chips($0.id) } }
    fileprivate var dealer: String { hand.seats[hand.button].name }
}

@MainActor @Suite struct PlayGameTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let store: Store

    init() { store = Store(folder: folder) }

    /// Me in seat 0, then P1, P2… clockwise, at $0.50/$1. Advice is off, so nothing is solved until a hand is over.
    private func game(_ stacks: [Int] = [100_00, 100_00, 100_00], button: Int = 0, timing: AdviceTiming = .off) throws -> Game {
        let players = stacks.enumerated().map { Player(name: $0 == 0 ? "Me" : "P\($0)", stack: $1) }
        var setup = TableSetup(name: "Test", chips: TableSetup.standard().chips, smallBlind: 50, bigBlind: 1_00, players: players, hero: players[0].id)
        setup.button = players[button].id
        return try #require(Game(start: setup, store: store, timing: timing, advisor: Advisor(effort: .quick)))
    }

    @Test func aFoldedRoundEndsTheHandAndMovesTheButton() throws {
        let game = try game()
        #expect(game.step == .cards && game.cardsTitle == "Your cards" && game.picks.count == 2)
        game.run("As Kd,r300,f,f")
        #expect(game.step == .over)
        #expect(game.chips == [101_50, 99_50, 99_00])
        game.next()
        #expect(game.step == .cards && game.dealer == "P1" && game.session.hands.count == 1)
        #expect(game.hand.seats.map(\.stack) == [101_50, 99_50, 99_00])
    }

    @Test func aHandWithEveryStreetEndsWithTheWinner() throws {
        let game = try game()
        game.run("As Kd,r300,c,c")
        #expect(game.step == .cards && game.cardsTitle == "Flop" && game.picks.count == 3)
        game.run("Ah 7c 2s,k,k,r500,c,f")
        #expect(game.cardsTitle == "Turn" && game.picks.count == 1)
        game.run("9d,k,k")
        #expect(game.cardsTitle == "River")
        game.run("9s,r1000,c")
        #expect(game.step == .showdown && game.openPot.name == nil && game.openPot.amount == 39_00 && game.openPot.seats == [0, 1])
        game.award([0])
        #expect(game.step == .over && game.chips == [121_00, 82_00, 97_00])
    }

    @Test func sidePotsAreSettledOneByOne() throws {
        let game = try game([100_00, 20_00, 50_00])
        game.run("As Kd,r10000,c,c,2c 7d 9h,Jc,3s")
        #expect(game.step == .showdown && game.openPot.name == "Main pot" && game.openPot.amount == 60_00 && game.openPot.seats == [0, 1, 2])
        game.award([1])
        #expect(game.step == .showdown && game.openPot.name == "Side pot" && game.openPot.amount == 60_00 && game.openPot.seats == [0, 2])
        game.undo()
        #expect(game.openPot.name == "Main pot")
        game.award([1])
        game.award([2])
        #expect(game.step == .over && game.chips == [50_00, 60_00, 60_00])  // my last $50 was never called
    }

    @Test func splitPotsAndShownCardsAgree() throws {
        let game = try game()
        game.run("As Kd,r300,f,c,Ah 7c 2s,k,k,9d,k,k,9s,k,k")
        game.award([0, 2])
        #expect(game.chips == [100_25, 99_50, 100_25])
        game.undo()
        #expect(game.step == .showdown)
        game.show(2)
        #expect(game.step == .cards && game.cardsTitle == "P2's cards" && game.isUsed(Card("Ah")!) && game.isUsed(Card("As")!))
        game.run("Ac Kh")
        #expect(game.step == .over && game.hand.winners == [[0, 2]])
        game.undo()
        game.show(2)
        game.undo()
        #expect(game.step == .showdown && game.hand.cards[2] == cards("Ac Kh"))
        game.show(2)
        game.redo(1)
        game.run("Ad")
        #expect(game.hand.winners == [[2]] && game.hand.cards[2] == cards("Ac Ad"))
    }

    @Test func undoGoesBackAcrossCardsStreetsAndHands() throws {
        let game = try game()
        #expect(!game.canUndo)
        game.run("As Kd,f,f")
        game.next()
        game.pick(.hearts)
        game.undo()
        #expect(game.suit == nil && game.picks == [nil, nil])
        game.run("Qh Qd,c,c,k,2c 7d 9h,k")
        game.undo()
        #expect(game.step == .act(2) && game.state.street == .flop)
        game.undo()
        #expect(game.step == .cards && game.picks == cards("2c 7d 9h") && game.slot == 2)
        game.redo(0)
        game.run("3c")
        #expect(game.state.board == cards("3c 7d 9h"))
        for _ in 0..<4 { game.undo() }
        #expect(game.hand.events.isEmpty && game.step == .act(1))
        game.undo()
        #expect(game.step == .cards && game.picks == cards("Qh Qd"))
        game.undo()
        #expect(game.step == .over && game.session.hands.isEmpty && game.chips == [100_00, 99_50, 100_50])
        game.undo()
        #expect(game.step == .act(1) && game.dealer == "Me")
        game.run("c,k")
        #expect(game.cardsTitle == "Flop" && game.chips == [100_00, 99_00, 99_00])
    }

    @Test func tappingASeatPlaysEveryoneBeforeIt() throws {
        let game = try game([Int](repeating: 100_00, count: 6), button: 2)  // P3 and P4 post, P5 acts first, then me
        game.run("As")
        #expect(game.tap(4) == false && game.dealer == "P4")  // until I have my cards it moves the button
        game.tap(2)
        #expect(game.picks == [Card("As")!, nil])
        game.run("Kd")
        #expect(game.step == .act(5))
        #expect(game.tap(2) && game.step == .act(0))  // it stops at my turn
        #expect(game.hand.events == [.move(.fold)])
        #expect(game.tap(2) == false && game.step == .act(0))
        game.run("c")
        #expect(game.tap(5) == false)  // has folded, will not act again
        #expect(game.tap(4) && game.step == .act(4))
        #expect(game.hand.events.suffix(3) == [.move(.fold), .move(.fold), .move(.fold)])
        game.run("k,Ah 7c 2s")
        #expect(game.step == .act(4))
        #expect(game.tap(0) && game.step == .act(0) && game.hand.events.last == .move(.check))
        game.run("r200")
        #expect(game.tap(0) && game.step == .over && game.chips[0] == 101_50)  // everyone else folds
    }

    @Test func iCanSkipToTheWinnerAfterFolding() throws {
        let game = try game()
        game.run("7s 2d,f,r300")
        #expect(game.hasFolded && game.step == .act(2))
        game.skipToWinner()
        #expect(game.step == .showdown && game.openPot.seats == [1, 2])
        game.undo()
        #expect(game.step == .act(2))
        game.skipToWinner()
        game.award([2])
        #expect(game.step == .over && game.chips == [100_00, 99_00, 101_00])  // the $2 nobody called went back
        game.next()
        #expect(game.step == .cards && game.dealer == "P1")
    }

    @Test func skippingStillAsksWhoWonTheSidePot() throws {
        let game = try game([100_00, 20_00, 50_00, 100_00])
        game.run("7s 2d,r300,f,r2000,r5000,c")
        game.skipToWinner()
        game.award([1])
        #expect(game.step == .showdown && game.openPot.name == "Side pot" && game.openPot.amount == 60_00 && game.openPot.seats == [2, 3])
        game.award([2])
        #expect(game.step == .over && game.chips == [100_00, 60_00, 60_00, 50_00])
    }

    @Test func rebuysCountAsMoneyInOnlyForMe() throws {
        let game = try game()
        game.run("As Kd,r10000,c,c,2c 7d 9h,Jc,3s")
        game.award([1])
        #expect(game.busted.map(\.name) == ["Me", "P2"])
        game.next()
        #expect(game.step == .over)  // not before that is settled
        game.remove(game.busted[1].id)
        game.rebuy(game.setup.hero)
        game.undo()
        game.undo()  // both were slips of the finger
        #expect(game.session.moneyIn == 100_00 && game.busted.count == 2 && game.step == .over)
        game.rebuy(game.setup.hero)
        game.remove(game.busted[0].id)
        #expect(game.session.moneyIn == 200_00 && game.busted.isEmpty)
        game.next()
        #expect(game.dealer == "P1" && game.hand.seats.map(\.stack) == [100_00, 300_00])
        game.undo()
        game.undo()
        game.award([0])  // it was my pot after all, and the rebuy still stands
        #expect(game.chips == [400_00, 0])
    }

    @Test func theButtonSkipsPlayersWhoAreNotDealtIn() throws {
        let game = try game([Int](repeating: 100_00, count: 5), button: 0)
        let players = game.setup.players
        game.run("As Kd")
        game.change(players, away: [players[1].id])  // nobody has acted, so it counts at once
        #expect(game.hand.seats.map(\.name) == ["Me", "P2", "P3", "P4"] && game.hand.heroCards.count == 2)
        game.run("f")
        var left = players
        left.removeAll { $0.name == "P2" }
        game.change(left.map { Player(id: $0.id, name: $0.name, stack: game.session.chips($0.id)) }, away: [])
        #expect(game.hand.seats.count == 4)  // too late for this hand
        while game.step != .over { game.run("f") }
        game.next()
        #expect(game.hand.seats.map(\.name) == ["Me", "P1", "P3", "P4"] && game.dealer == "P1")
        game.run("As Kd,f,f,f")
        game.change(game.setup.players.filter { $0.name != "P1" }.map { Player(id: $0.id, name: $0.name, stack: game.session.chips($0.id)) }, away: [])
        game.next()
        #expect(game.dealer == "P3")  // the old dealer has left
    }

    @Test func theDealerStaysInOrder() throws {
        let game = try game([Int](repeating: 100_00, count: 4), button: 0)
        var order: [String] = []
        for _ in 0..<5 {
            order.append(game.dealer)
            game.run("As Kd")
            while game.step != .over { game.run("f") }
            game.next()
        }
        #expect(order == ["Me", "P1", "P2", "P3", "Me"])
    }

    @Test func editedStacksMeanChipsNow() throws {
        let game = try game()
        game.run("As Kd,r300")
        var players = game.setup.players
        for i in players.indices { players[i].stack = game.session.chips(players[i].id) }
        #expect(players.map(\.stack) == [97_00, 99_50, 99_00])
        players[1].stack = 150_00
        players[0].stack += 40_00
        players[1].name = "Sam"
        game.change(players, away: [], bought: 40_00)
        #expect(game.chips == [137_00, 150_00, 99_00] && game.session.moneyIn == 140_00)
        game.run("f,f")
        game.change(Array(game.setup.players.prefix(2)), away: [])
        game.undo()
        #expect(game.chips == [141_50, 150_00, 99_00] && game.step == .over)  // the players come back, and the hand stays
        game.next()
        #expect(game.hand.seats.map(\.stack) == [141_50, 150_00, 99_00] && game.hand.seats[1].name == "Sam")
        #expect(game.setup.players.map(\.stack) == [100_00, 100_00, 100_00])  // the buy-ins are remembered
    }

    @Test func aRestartCarriesOnMidHand() throws {
        let game = try game()
        game.run("As Kd,f,f")
        game.next()
        game.run("Qh Qd,r300,c,c,2c 7d 9h,k")
        let saved = try #require(Store(folder: folder).sessions.first)
        let again = try #require(Game(saved, store: store, timing: .off))
        #expect(again.id == game.id && again.hand == game.hand && again.step == game.step && again.chips == game.chips)
        again.undo()
        #expect(again.step == .act(2))
    }

    @Test func endingWritesMoneyInAndOut() throws {
        let game = try game()
        game.run("As Kd,r300,f,f")
        game.end(title: "Friday", notes: "Good", moneyIn: game.session.moneyIn, moneyOut: game.myStack)
        let saved = try #require(Store(folder: folder).sessions.first)
        #expect(saved.end != nil && saved.current == nil && saved.net == 1_50 && saved.hands.count == 1 && saved.title == "Friday")
        #expect(saved.stacks[game.setup.hero] == 101_50 && game.isClosed)
    }

    @Test func anEmptyGameCanBeDiscarded() throws {
        let game = try game()
        #expect(game.isEmpty)
        game.discard()
        #expect(Store(folder: folder).sessions.isEmpty)
        let other = try self.game()
        other.run("As Kd,f")
        #expect(!other.isEmpty)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<1_000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done())
    }

    @Test func adviceArrivesOnMyTurnAndNeverStays() async throws {
        let game = try game(timing: .atOnce)
        #expect(game.advice == nil && game.asked == nil)
        game.run("As Kd")
        try await wait { game.advice?.isFinal == true }
        #expect(game.asked == game.state)
        game.run("r300")
        #expect(game.advice == nil && game.asked == nil && game.step == .act(1))
        game.run("f,f")
        try await wait { game.grades != nil }
        #expect(game.grades?.map(\.move) == [.raise(to: 300)])
        game.undo()
        #expect(game.grades == nil)
    }

    @Test func afterIChooseShowsTheAnswerToMyMove() async throws {
        let game = try game(timing: .afterChoice)
        game.run("As Kd")
        let asked = game.state
        game.run("r300")
        #expect(game.step == .answer && game.chosen == .raise(to: 300) && game.hand.events.count == 1)
        try await wait { game.advice != nil }
        #expect(game.asked == asked && game.step == .answer)
        #expect(!game.tap(1) && game.step == .act(1))  // going on by tapping the table closes the answer too
        game.undo()
        #expect(game.step == .act(0) && game.chosen == nil && game.hand.events.isEmpty)
        game.run("c")
        try await wait { game.advice?.isFinal == true }
        #expect(game.advice?.options.contains { $0.move == .call } == true)
        game.proceed()
        #expect(game.step == .act(1) && game.advice == nil)
    }

    @Test func recordOnlyShowsNothingUntilTheHandIsOver() async throws {
        let game = try game(timing: .off)
        game.run("As Kd")
        try await Task.sleep(for: .milliseconds(200))
        #expect(game.advice == nil && game.grades == nil)
        game.run("f,f")
        #expect(game.advice == nil)
        try await wait { game.grades != nil }
        #expect(game.grades?.count == 1)
    }
}

@Suite struct PlaySizeTests {
    private func table(_ stack: Int = 100_00, chip: Int = 50, moves: [Move] = []) throws -> HandState {
        var state = HandState(stacks: [stack, stack, stack], button: 0, smallBlind: 50, bigBlind: 100, chip: chip)
        for move in moves { try state.play(move) }
        return state
    }

    @Test func preflopSizesAreMultiplesOfTheBetToMatch() throws {
        #expect(try table().raiseSizes.map(\.total) == [200, 250, 300, 400, 100_00])
        #expect(try table(moves: [.raise(to: 300)]).raiseSizes.map(\.total) == [600, 750, 900, 12_00, 100_00])
        #expect(try table(chip: 100).raiseSizes.map(\.label) == ["2x", "3x", "4x", "All-in"])  // 2.5x would round to 3x
        #expect(try table(3_50).raiseSizes.map(\.total) == [200, 250, 300, 350])
    }

    @Test func postflopSizesAreSharesOfThePot() throws {
        var state = try table(moves: [.raise(to: 300), .call, .call])
        try state.deal([Card("2c")!, Card("7d")!, Card("9h")!])
        #expect(state.raiseSizes.map(\.total) == [300, 450, 700, 900, 97_00])  // a third, half, three quarters and all of $9
        try state.play(.raise(to: 450))
        #expect(state.raiseSizes.map(\.total) == [10_50, 13_50, 18_00, 22_50, 97_00])  // on top of the $4.50, of an $18 pot after calling
    }

    @Test func everySizeIsLegalAndMadeOfChips() throws {
        for stack in stride(from: 1_00, through: 40_00, by: 1_30) {
            for chip in [25, 50, 1_00] {
                var state = HandState(stacks: [stack, 60_00, 60_00], button: 1, smallBlind: 50, bigBlind: 1_00, chip: chip)
                for move in [Move.raise(to: 3_00), .call] { try state.play(move) }
                guard let seat = state.actor, let range = state.raiseRange(seat) else { continue }
                let sizes = state.raiseSizes.map(\.total)
                #expect(sizes == Set(sizes).sorted() && sizes.last == range.upperBound)
                #expect(sizes.allSatisfy(range.contains) && sizes.dropLast().allSatisfy { $0 % chip == 0 })
            }
        }
    }

    @Test(arguments: [("0.25", 25), ("12", 12_00), ("12.50", 12_50), ("12.5", 12_50), (".5", 50), ("7.", 7_00), ("$1,200", 1_200_00), ("12,50", 12_50), (" 3 ", 3_00), ("0", 0)])
    func dollarsAreRead(text: String, cents: Int) { #expect(Int(dollars: text) == cents) }

    @Test(arguments: ["", ".", "$", "abc", "1.2.3", "12.345", "-5", "12a", "123456789"])
    func nonsenseIsNotMoney(text: String) { #expect(Int(dollars: text) == nil) }

    @Test func aSetupSaysWhatIsWrong() {
        let good = TableSetup.standard()
        #expect(good.problem == nil)
        func problem(_ change: (inout TableSetup) -> Void) -> String? {
            var setup = good
            change(&setup)
            return setup.problem
        }
        #expect(problem { $0.smallBlind = 0 } == "The blinds must be above zero.")
        #expect(problem { $0.smallBlind = 2_00 } == "The small blind is bigger than the big blind.")
        #expect(problem { $0.players[2].stack = 0 } == "Player 3 needs a buy-in.")
        #expect(problem { $0.players.removeLast(5) } == "Add at least one more player.")
        #expect(problem { $0.smallBlind = 25 } == "These chips cannot make $0.25.")
        #expect(problem { setup in setup.chips.indices.forEach { setup.chips[$0].value = 0 } } == nil)  // no chips, any amount
    }
}
