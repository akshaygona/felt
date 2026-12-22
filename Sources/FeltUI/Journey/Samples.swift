#if os(macOS)
import Foundation
import PokerKit

/// Believable data for the pictures. The same seed gives the same year every time.
@MainActor enum Samples {
    static let today = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 18))!
    private static var dice = Dice(state: 11)

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
            return z ^ z >> 31
        }
    }

    private static func newStore() -> Store { Store(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) }
    private static func chance() -> Double { .random(in: 0..<1, using: &dice) }

    static let empty = newStore()

    static let one: Store = {
        let store = newStore()
        store.save(typed)
        for i in 0..<24 { store.add(answer(today - Double(i) * 60, skill: 0.6)) }
        return store
    }()

    static let typed: Session = {
        var session = Session(title: "Kitchen table", start: today - 46 * 3600, end: today - 41.5 * 3600, smallBlind: 50, bigBlind: 1_00, moneyIn: 150_00, moneyOut: 212_50)
        session.notes = "One rebuy after losing with kings. Played much better once I stopped calling raises from the small blind."
        return session
    }()

    static let recorded = record("Sam's place", start: today - 9.9 * 86_400, count: 34)

    /// A year of Friday games, some at other stakes, and practice on most days.
    static let year: Store = {
        let store = newStore()
        for week in 2..<52 {
            for day in [1, 5] where chance() < (day == 1 ? 0.85 : 0.35) {
                let stakes = [(50, 1_00), (50, 1_00), (50, 1_00), (25, 50), (1_00, 2_00)].randomElement(using: &dice)!
                let days = Double(week * 7 + day), start: Date = today - days * 86_400 + 7200
                let buyIn = stakes.1 * 100
                let luck: Double = chance() + chance() + chance() - 1.43 - 0.002 * Double(week)
                let swing = Int(luck * Double(buyIn) * 1.3) / 50 * 50
                let title = ["Kitchen table", "Sam's place", "Club night"].randomElement(using: &dice)!
                let quarters: Double = (Double.random(in: 2.5...6, using: &dice) * 4).rounded()
                store.save(Session(title: title, start: start, end: start + quarters * 900, smallBlind: stakes.0, bigBlind: stakes.1,
                                   moneyIn: buyIn, moneyOut: max(0, buyIn + swing)))
            }
        }
        store.save(typed)
        store.save(recorded)
        var running = Session(title: "Kitchen table", start: today - 3600, smallBlind: 50, bigBlind: 1_00, moneyIn: 100_00, setup: .standard())
        running.hands = Array(recorded.hands.prefix(7))
        store.save(running)
        for day in (1..<362).reversed() where day < 7 || (chance() < 0.72 && !(150..<170).contains(day)) {
            let skill: Double = 0.6 + 0.24 * (1 - Double(day) / 362)
            for i in 0..<Int.random(in: 8...40, using: &dice) { store.add(answer(today - Double(day * 86_400 - i * 30), skill: skill)) }
        }
        return store
    }()

    private static func answer(_ date: Date, skill: Double) -> Answer {
        let isRight = chance() < skill
        let worst: Double = isRight ? 0.03 : 3 * (1.1 - skill)
        return Answer(date: date, drill: .hands, topic: "BB vs BTN open", question: "", loss: chance() * worst, correct: isRight)
    }

    /// Ace-king on the button in a reraised pot, with a check on the turn that is worth talking about.
    static let hand: Hand = {
        func cards(_ text: String) -> [Card] { text.split(separator: " ").map { Card($0)! } }
        var hand = Hand(date: today, seats: ["You", "Kim", "Ana", "Leo", "Priya", "Sam"].map { Seat(name: $0, stack: 100_00) }, button: 0, hero: 0,
                        smallBlind: 50, bigBlind: 1_00, chip: 50)
        hand.cards = [0: cards("As Kd"), 5: cards("Qh Jh")]
        for move in [Move.fold, .fold, .raise(to: 3_00), .raise(to: 9_00), .fold, .fold, .call] { try! hand.play(move) }
        try! hand.deal(cards("Kh 7c 2s"))
        for move in [Move.check, .raise(to: 6_00), .call] { try! hand.play(move) }
        try! hand.deal(cards("9d"))
        for move in [Move.check, .check] { try! hand.play(move) }
        try! hand.deal(cards("Qc"))
        for move in [Move.raise(to: 20_00), .call] { try! hand.play(move) }
        hand.winners = hand.state.winners(cards: hand.cards)
        return hand
    }()

    /// A full table, the tightest fit for the replay.
    static let ten = deal(["You", "Kim", "Ana", "Leo", "Priya", "Sam", "Tom", "Mia", "Raj", "Zoe"].map { Seat(name: $0, stack: 100_00) }, button: 6, date: today)

    private static func record(_ title: String, start: Date, count: Int) -> Session {
        let setup = TableSetup.standard()
        let names = ["You", "Kim", "Ana", "Leo", "Priya", "Sam"]
        var session = Session(title: title, start: start, end: start + 4.75 * 3600, smallBlind: 50, bigBlind: 1_00, moneyIn: 100_00, setup: setup)
        var stacks = setup.players.map(\.stack)
        for number in 0..<count {
            for seat in stacks.indices where stacks[seat] < 15_00 {
                if seat == 0 { session.moneyIn += 100_00 }
                stacks[seat] += 100_00
            }
            let seats = setup.players.indices.map { Seat(id: setup.players[$0].id, name: names[$0], stack: stacks[$0]) }
            let hand = deal(seats, button: number % 6, date: start + Double(number) * 480)
            stacks = zip(stacks, hand.net!).map(+)
            session.hands.append(hand)
        }
        session.moneyOut = stacks[0]
        session.notes = "Quiet table. Folded a lot, and one big hand near the end paid for the night."
        return session
    }

    /// One hand between players who bet when they have something and mostly fold when they do not.
    private static func deal(_ seats: [Seat], button: Int, date: Date) -> Hand {
        var deck = Card.deck.shuffled(using: &dice)
        let holes = seats.map { _ in [deck.removeLast(), deck.removeLast()] }
        var hand = Hand(date: date, seats: seats, button: button, hero: 0, smallBlind: 50, bigBlind: 1_00, chip: 50)
        hand.cards[0] = holes[0]
        while true {
            let state = hand.state
            switch state.phase {
            case .act(let seat):
                let combo = Combo(holes[seat][0], holes[seat][1])
                let pair: Double = combo.high.rank == combo.low.rank ? 0.5 : 0
                let ranks: Double = Double(combo.high.rank.rawValue) / 24 + Double(combo.low.rank.rawValue) / 30
                let worth: Double = if state.board.isEmpty { pair + ranks } else { [0.95, 0.72, 0.45, 0.5, 0.1][Reading(combo, board: state.board).group.rawValue] }
                let price = Double(state.toCall(seat)) / Double(state.pot + state.toCall(seat)), roll = chance()
                let bet: Int = max(1_00, (state.pot + state.toCall(seat)) * 2 / 3)
                let size: Int = (state.street == .preflop ? state.toMatch * 3 : state.toMatch + bet) / 50 * 50
                if let range = state.raiseRange(seat), worth > (state.toMatch > 6_00 ? 0.8 : 0.6), roll < 0.55 {
                    try! hand.play(.raise(to: min(max(size, range.lowerBound), range.upperBound)))
                } else if state.toCall(seat) == 0 {
                    try! hand.play(.check)
                } else {
                    try! hand.play(worth > 0.4 + price * 0.6 ? .call : .fold)
                }
            case .deal(let count):
                try! hand.deal((0..<count).map { _ in deck.removeLast() })
            case .showdown:
                for seat in state.alive { hand.cards[seat] = holes[seat] }
                hand.winners = state.winners(cards: hand.cards)
                return hand
            case .over:
                return hand
            }
        }
    }
}
#endif
