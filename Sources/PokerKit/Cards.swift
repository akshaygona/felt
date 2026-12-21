public enum Suit: UInt8, CaseIterable, Sendable {
    case clubs, diamonds, hearts, spades

    public var letter: String { ["c", "d", "h", "s"][Int(rawValue)] }
    public var symbol: String { ["♣", "♦", "♥", "♠"][Int(rawValue)] }
    public var name: String { ["clubs", "diamonds", "hearts", "spades"][Int(rawValue)] }
}

public enum Rank: UInt8, CaseIterable, Comparable, Sendable {
    case two, three, four, five, six, seven, eight, nine, ten, jack, queen, king, ace

    private static let letters = ["2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K", "A"]
    private static let names = ["two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                                "jack", "queen", "king", "ace"]
    public var letter: String { Self.letters[Int(rawValue)] }
    public var name: String { Self.names[Int(rawValue)] }
    public var plural: String { self == .six ? "sixes" : name + "s" }

    public init?(letter: Character) {
        guard let index = Self.letters.firstIndex(of: String(letter).uppercased()) else { return nil }
        self.init(rawValue: UInt8(index))
    }

    public static func < (a: Rank, b: Rank) -> Bool { a.rawValue < b.rawValue }
}

public struct Card: Hashable, Comparable, Identifiable, Sendable, CustomStringConvertible {
    /// `rank * 4 + suit`: 0 is 2♣ and 51 is A♠.
    public let index: Int

    public init(index: Int) { self.index = index }
    public init(_ rank: Rank, _ suit: Suit) { index = Int(rank.rawValue) * 4 + Int(suit.rawValue) }

    /// Reads "As", "Td", "2c".
    public init?(_ text: some StringProtocol) {
        guard text.count == 2, let rank = Rank(letter: text.first!),
              let suit = Suit.allCases.first(where: { $0.letter == text.last!.lowercased() }) else { return nil }
        self.init(rank, suit)
    }

    public var rank: Rank { Rank(rawValue: UInt8(index >> 2))! }
    public var suit: Suit { Suit(rawValue: UInt8(index & 3))! }
    public var id: Int { index }
    public var description: String { rank.letter + suit.letter }
    public var spoken: String { "\(rank.name) of \(suit.name)" }

    /// One bit per card, 16 bits per suit. This is the form the evaluator reads.
    public var bit: UInt64 { 1 << UInt64((index & 3) * 16 + index >> 2) }

    public static let deck = (0..<52).map(Card.init(index:))
    public static func < (a: Card, b: Card) -> Bool { a.index < b.index }
}

extension Card: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let card = Card(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a card")
        }
        self = card
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Two hole cards. `index` numbers all 1,326 of them; every range and strategy array in the app uses it.
public struct Combo: Hashable, Sendable, CustomStringConvertible {
    public let high: Card
    public let low: Card

    public init(_ a: Card, _ b: Card) { high = max(a, b); low = min(a, b) }

    /// Reads "AsKd".
    public init?(_ text: some StringProtocol) {
        guard text.count == 4, let a = Card(text.prefix(2)), let b = Card(text.suffix(2)), a != b else { return nil }
        self.init(a, b)
    }

    public var index: Int { high.index * (high.index - 1) / 2 + low.index }
    public var bits: UInt64 { high.bit | low.bit }
    public var cards: [Card] { [high, low] }
    public var description: String { high.description + low.description }

    public var handClass: HandClass {
        let (r, c) = (12 - Int(high.rank.rawValue), 12 - Int(low.rank.rawValue))
        return HandClass(index: high.suit == low.suit ? r * 13 + c : c * 13 + r)
    }

    public static let count = 1326
    public static let all: [Combo] = (1..<52).flatMap { h in (0..<h).map { Combo(Card(index: h), Card(index: $0)) } }
}

/// One square of the 13×13 starting-hand grid: AKs, AKo, 77. Aces are row 0 and column 0,
/// suited hands sit above the diagonal and offsuit hands below it.
public struct HandClass: Hashable, Identifiable, Sendable, CustomStringConvertible {
    public let index: Int

    public init(index: Int) { self.index = index }

    /// Reads "AKs", "AKo", "77".
    public init?(_ text: some StringProtocol) {
        guard let match = Self.all.first(where: { $0.description == text }) else { return nil }
        self = match
    }

    public var row: Int { index / 13 }
    public var column: Int { index % 13 }
    public var isPair: Bool { row == column }
    public var isSuited: Bool { row < column }
    public var high: Rank { Rank(rawValue: UInt8(12 - min(row, column)))! }
    public var low: Rank { Rank(rawValue: UInt8(12 - max(row, column)))! }
    public var id: Int { index }
    public var description: String { high.letter + low.letter + (isPair ? "" : isSuited ? "s" : "o") }

    /// The 6 (pair), 4 (suited) or 12 (offsuit) combos in this square, as `Combo.index` values.
    public var combos: [Int] { Self.combosByClass[index] }

    public static let all = (0..<169).map(HandClass.init(index:))
    private static let combosByClass: [[Int]] = {
        var result = [[Int]](repeating: [], count: 169)
        for combo in Combo.all { result[combo.handClass.index].append(combo.index) }
        return result
    }()
}
