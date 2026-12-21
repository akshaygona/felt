import Foundation

public struct Seat: Codable, Identifiable, Hashable, Sendable {
    /// The player's id, the same in every hand they play.
    public var id: UUID
    public var name: String
    /// Cents at the start of the hand.
    public var stack: Int

    public init(id: UUID = UUID(), name: String, stack: Int) {
        self.id = id
        self.name = name
        self.stack = stack
    }
}

/// One hand as it was played: the setup plus everything that happened, in order. All other facts come from
/// replaying `events`, so undo is dropping the last one and a saved hand can be stepped through again.
public struct Hand: Codable, Identifiable, Hashable, Sendable {
    public enum Event: Codable, Hashable, Sendable {
        case move(Move)
        case deal([Card])
    }

    public let id: UUID
    public let date: Date
    /// Clockwise.
    public let seats: [Seat]
    public let button: Int
    public let hero: Int
    public let smallBlind: Int
    public let bigBlind: Int
    public let ante: Int
    public let chip: Int
    /// Hole cards that are known, by seat: the hero's, and any that were shown.
    public var cards: [Int: [Card]] = [:]
    public private(set) var events: [Event] = []
    /// The seats that won each of `state.pots`. Set it at showdown.
    public var winners: [[Int]]?

    public init(id: UUID = UUID(), date: Date = .now, seats: [Seat], button: Int, hero: Int,
                smallBlind: Int, bigBlind: Int, ante: Int = 0, chip: Int = 1) {
        self.id = id
        self.date = date
        self.seats = seats
        self.button = button
        self.hero = hero
        self.smallBlind = smallBlind
        self.bigBlind = bigBlind
        self.ante = ante
        self.chip = chip
    }

    public var opening: HandState {
        HandState(stacks: seats.map(\.stack), button: button, smallBlind: smallBlind, bigBlind: bigBlind, ante: ante, chip: chip)
    }

    /// The table now.
    public var state: HandState { state(after: events.count) }

    /// The table after the first `count` events, for replays.
    public func state(after count: Int) -> HandState {
        var state = opening
        for event in events.prefix(count) {
            switch event {
            case .move(let move): try? state.play(move)
            case .deal(let cards): try? state.deal(cards)
            }
        }
        return state
    }

    public var heroCards: [Card] { cards[hero] ?? [] }

    /// Every card that is already somewhere, so it cannot be picked again.
    public var usedCards: Set<Card> { Set(state.board + cards.values.joined()) }

    public mutating func play(_ move: Move) throws {
        var next = state
        try next.play(move)
        events.append(.move(move))
    }

    public mutating func deal(_ board: [Card]) throws {
        guard usedCards.isDisjoint(with: board) else { throw RuleError.wrongCards }
        var next = state
        try next.deal(board)
        events.append(.deal(board))
    }

    /// Takes back the last thing that happened.
    public mutating func undo() {
        if winners != nil { winners = nil } else if !events.isEmpty { events.removeLast() }
    }

    /// Cents won or lost by each seat, once the hand is finished.
    public var net: [Int]? {
        let state = state
        switch state.phase {
        case .over: return state.net(winners: state.pots.map { _ in state.alive })
        case .showdown: return winners.map(state.net(winners:))
        default: return nil
        }
    }
}
