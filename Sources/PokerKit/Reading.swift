/// What two hole cards amount to on a board, in the words players use.
public struct Reading: Hashable, Sendable {
    /// Broad groups for showing what an opponent can hold.
    public enum Group: Int, CaseIterable, Sendable {
        case strong, topPair, pair, draw, nothing

        public var name: String {
            ["Two pair or better", "Top pair or overpair", "Weaker pair", "Draw", "Nothing yet"][rawValue]
        }
    }

    public let group: Group
    /// "Top pair, kings with an ace kicker and a flush draw".
    public let text: String

    public init(_ combo: Combo, board: [Card]) {
        let (a, b) = (combo.high, combo.low)
        guard !board.isEmpty else {
            group = .nothing
            text = a.rank == b.rank ? "Pocket \(a.rank.plural)"
                : "\(a.rank.name.capitalized)-\(b.rank.name) \(a.suit == b.suit ? "suited" : "offsuit")"
            return
        }

        let strength = Strength(combo.cards + board)
        let boardRanks = Set(board.map(\.rank)).sorted(by: >)
        let isPocket = a.rank == b.rank
        let paired = [a, b].filter { boardRanks.contains($0.rank) }
        var made = strength.description
        var level = Group.strong

        if board.count == 5, strength == Strength(board) {
            (made, level) = ("Playing the board: \(strength.description.lowercased())", .nothing)
        } else if strength.category <= .twoPair, isPocket {
            let isOver = a.rank > boardRanks[0]
            made = isOver ? "Overpair, \(a.rank.plural)" : "Pocket \(a.rank.plural) below the \(boardRanks[0].name)"
            level = isOver ? .topPair : .pair
        } else if strength.category <= .twoPair, paired.count == 2 {
            made = "Two pair, \(a.rank.plural) and \(b.rank.plural)"
        } else if strength.category <= .twoPair, let hit = paired.first {
            let kicker = hit == a ? b.rank : a.rank
            let place = hit.rank == boardRanks[0] ? "Top pair" : hit.rank == boardRanks.last ? "Bottom pair" : "Middle pair"
            made = "\(place), \(hit.rank.plural) with \(kicker == .ace || kicker == .eight ? "an" : "a") \(kicker.name) kicker"
            level = hit.rank == boardRanks[0] ? .topPair : .pair
        } else if strength.category <= .twoPair {
            made = "\(a.rank.name.capitalized) high"
            level = .nothing
        } else if strength.category == .trips {
            if isPocket {
                made = "Set of \(a.rank.plural)"
            } else if let hit = paired.first {
                made = "Trip \(hit.rank.plural)"
            } else {
                made = "\(a.rank.name.capitalized) high with trips on the board"
                level = .nothing
            }
        }

        var draws: [String] = []
        if board.count < 5 {
            var isStrong = false
            if strength.category < .flush, let suit = Suit.allCases.first(where: { suit in
                (combo.cards + board).filter { $0.suit == suit }.count == 4 && combo.cards.contains { $0.suit == suit }
            }) {
                let best = Rank.allCases.last { rank in !board.contains(Card(rank, suit)) }!
                draws.append(combo.cards.contains(Card(best, suit)) ? "the nut flush draw" : "a flush draw")
                isStrong = true
            }
            if strength.category < .straight {
                let onBoard = board.reduce(UInt32(0)) { $0 | 1 << UInt32($1.rank.rawValue) }
                let all = combo.cards.reduce(onBoard) { $0 | 1 << UInt32($1.rank.rawValue) }
                let ways = (0..<13).filter { Strength.straight(all | 1 << $0) > Strength.straight(onBoard | 1 << $0) }.count
                if ways > 0 { draws.append(ways > 1 ? "an open straight draw" : "a gutshot") }
                isStrong = isStrong || ways > 1
            }
            if isStrong, level == .pair || level == .nothing { level = .draw }
        }
        group = level
        text = draws.isEmpty ? made : made + (level == .pair || made.contains(" with ") ? ", plus " : " with ") + draws.joined(separator: " and ")
    }

    /// How a range splits into the groups on this board, each from 0 to 1.
    public static func split(_ range: HandRange, board: [Card], without dead: [Card] = []) -> [Group: Double] {
        var sums: [Group: Double] = [:], total = 0.0
        let live = range.without(board + dead)
        for (i, weight) in live.weights.enumerated() where weight > 0 {
            sums[Reading(Combo.all[i], board: board).group, default: 0] += Double(weight)
            total += Double(weight)
        }
        return total == 0 ? [:] : sums.mapValues { $0 / total }
    }
}

extension Strength.Category: Comparable {
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
