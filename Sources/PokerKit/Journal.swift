import Foundation

public enum ChipColor: String, Codable, CaseIterable, Sendable {
    case white, red, blue, green, black
}

public struct Chip: Codable, Hashable, Identifiable, Sendable {
    public var color: ChipColor
    /// Cents. A chip worth 0 is not in play.
    public var value: Int
    public var id: ChipColor { color }

    public init(_ color: ChipColor, _ value: Int) {
        self.color = color
        self.value = value
    }

    /// The fewest chips that make `amount`, largest first, and the cents these chips cannot make.
    public static func stack(_ amount: Int, from chips: [Chip]) -> (chips: [(chip: Chip, count: Int)], rest: Int) {
        var rest = amount
        var result: [(chip: Chip, count: Int)] = []
        for chip in chips.filter({ $0.value > 0 }).sorted(by: { $0.value > $1.value }) where rest >= chip.value {
            result.append((chip, rest / chip.value))
            rest %= chip.value
        }
        return (result, rest)
    }
}

public struct Player: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Buy-in, in cents.
    public var stack: Int

    public init(id: UUID = UUID(), name: String, stack: Int) {
        self.id = id
        self.name = name
        self.stack = stack
    }
}

/// Everything decided before the first card. Saved ones are the presets.
public struct TableSetup: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var chips: [Chip]
    public var smallBlind: Int
    public var bigBlind: Int
    public var ante: Int
    /// Clockwise.
    public var players: [Player]
    /// The player who is you.
    public var hero: UUID
    /// The player who has the dealer button in the first hand. Nil means you.
    public var button: UUID?

    public init(id: UUID = UUID(), name: String, chips: [Chip], smallBlind: Int, bigBlind: Int, ante: Int = 0,
                players: [Player], hero: UUID) {
        self.id = id
        self.name = name
        self.chips = chips
        self.smallBlind = smallBlind
        self.bigBlind = bigBlind
        self.ante = ante
        self.players = players
        self.hero = hero
    }

    /// The smallest chip in play, in cents.
    public var smallestChip: Int { chips.map(\.value).filter { $0 > 0 }.min() ?? 1 }

    /// A six-handed $0.50/$1 table with $100 stacks.
    public static func standard() -> TableSetup {
        let you = Player(name: "You", stack: 100_00)
        let others = (2...6).map { Player(name: "Player \($0)", stack: 100_00) }
        return TableSetup(name: "Home game", chips: [Chip(.white, 50), Chip(.red, 1_00), Chip(.blue, 5_00), Chip(.green, 25_00), Chip(.black, 100_00)],
                          smallBlind: 50, bigBlind: 1_00, players: [you] + others, hero: you.id)
    }
}

/// One sitting: money in, money out, and any hands recorded while playing.
public struct Session: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var start: Date
    /// Nil while the game is still running.
    public var end: Date?
    public var smallBlind: Int
    public var bigBlind: Int
    /// All buy-ins, in cents.
    public var moneyIn: Int
    public var moneyOut: Int?
    public var notes: String
    /// Nil for a result typed in afterwards.
    public var setup: TableSetup?
    public var hands: [Hand]
    /// Each player's stack between hands, by player id. Changes made during a hand count from the next one.
    public var stacks: [UUID: Int]
    /// Players who are sitting out, by id.
    public var away: Set<UUID>?
    /// The hand being played, saved after every tap so nothing is lost if the app closes.
    public var current: Hand?

    public init(id: UUID = UUID(), title: String, start: Date = .now, end: Date? = nil, smallBlind: Int, bigBlind: Int,
                moneyIn: Int, moneyOut: Int? = nil, notes: String = "", setup: TableSetup? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.smallBlind = smallBlind
        self.bigBlind = bigBlind
        self.moneyIn = moneyIn
        self.moneyOut = moneyOut
        self.notes = notes
        self.setup = setup
        hands = []
        stacks = Dictionary(uniqueKeysWithValues: (setup?.players ?? []).map { ($0.id, $0.stack) })
        current = nil
    }

    public var net: Int? { moneyOut.map { $0 - moneyIn } }
}

/// One graded practice decision. The whole list is the player's learning history.
public struct Answer: Codable, Hashable, Sendable {
    public enum Drill: String, Codable, CaseIterable, Sendable { case hands, preflop, paint, numbers }

    public var date: Date
    public var drill: Drill
    /// What leaks are grouped by: "BB vs BTN open", "Flop, in position", "Pot odds".
    public var topic: String
    /// The exact question, so a miss can come back later: "6-100-BB-vs-BTN-K9o".
    public var question: String
    /// Expected value given up, in big blinds. 0 is perfect.
    public var loss: Double
    public var correct: Bool

    public init(date: Date = .now, drill: Drill, topic: String, question: String, loss: Double, correct: Bool) {
        self.date = date
        self.drill = drill
        self.topic = topic
        self.question = question
        self.loss = loss
        self.correct = correct
    }
}

extension Collection where Element == Answer {
    /// Share of right answers, 0 to 1.
    public var accuracy: Double { isEmpty ? 0 : Double(count(where: \.correct)) / Double(count) }
    /// Big blinds given up per decision, on average.
    public var averageLoss: Double { isEmpty ? 0 : reduce(0) { $0 + $1.loss } / Double(count) }
}

extension Int {
    /// Cents as money: "$12", "$12.50", "-$3".
    public var money: String {
        let cents = abs(self) % 100
        let whole = (abs(self) / 100).formatted(.number.locale(Locale(identifier: "en_US")))
        return (self < 0 ? "-$" : "$") + whole + (cents == 0 ? "" : cents < 10 ? ".0\(cents)" : ".\(cents)")
    }
}
