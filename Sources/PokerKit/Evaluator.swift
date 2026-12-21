/// The strength of the best five cards out of 5, 6 or 7. A higher value wins and equal values split.
public struct Strength: Hashable, Comparable, Sendable {
    public enum Category: UInt32, Sendable {
        case highCard, pair, twoPair, trips, straight, flush, fullHouse, quads, straightFlush
    }

    /// Category, then the ranks that make it, then the kickers. The rank groups are 13-bit masks,
    /// so comparing two values compares hands the way poker does.
    public let value: UInt32

    /// `cards` is a union of `Card.bit`.
    @inlinable public init(_ cards: UInt64) {
        let c = UInt32(truncatingIfNeeded: cards) & 0x1FFF
        let d = UInt32(truncatingIfNeeded: cards >> 16) & 0x1FFF
        let h = UInt32(truncatingIfNeeded: cards >> 32) & 0x1FFF
        let s = UInt32(truncatingIfNeeded: cards >> 48) & 0x1FFF

        // With seven cards a flush rules out quads and full houses, so it can be settled first.
        let suited = c.nonzeroBitCount >= 5 ? c : d.nonzeroBitCount >= 5 ? d
            : h.nonzeroBitCount >= 5 ? h : s.nonzeroBitCount >= 5 ? s : 0
        if suited != 0 {
            let straight = Self.straight(suited)
            value = straight != 0 ? Self.pack(8, 0, straight) : Self.pack(5, 0, Self.top(5, suited))
            return
        }

        let ranks = c | d | h | s
        let twice = (c & d) | (h & s) | ((c | d) & (h | s))
        if twice == 0 {
            let straight = Self.straight(ranks)
            value = straight != 0 ? Self.pack(4, 0, straight) : Self.pack(0, 0, Self.top(5, ranks))
            return
        }
        let quads = c & d & h & s
        if quads != 0 {
            value = Self.pack(7, quads, Self.top(1, ranks & ~quads))
            return
        }
        let thrice = (c & d & (h | s)) | (h & s & (c | d))
        if thrice != 0 {
            let trips = Self.top(1, thrice)
            let pairs = twice & ~trips
            if pairs != 0 {
                value = Self.pack(6, trips, Self.top(1, pairs))
                return
            }
        }
        let straight = Self.straight(ranks)
        if straight != 0 {
            value = Self.pack(4, 0, straight)
        } else if thrice != 0 {
            value = Self.pack(3, thrice, Self.top(2, ranks & ~thrice))
        } else {
            let pairs = Self.top(2, twice)
            let isTwoPair = pairs & (pairs - 1) != 0
            value = Self.pack(isTwoPair ? 2 : 1, pairs, Self.top(isTwoPair ? 1 : 3, ranks & ~pairs))
        }
    }

    public init(_ cards: [Card]) { self.init(cards.reduce(UInt64(0)) { $0 | $1.bit }) }

    @inlinable static func pack(_ category: UInt32, _ made: UInt32, _ kickers: UInt32) -> UInt32 {
        category << 26 | made << 13 | kickers
    }

    /// The highest `n` set bits.
    @inlinable static func top(_ n: Int, _ mask: UInt32) -> UInt32 {
        var mask = mask
        var extra = mask.nonzeroBitCount - n
        while extra > 0 { mask &= mask - 1; extra -= 1 }
        return mask
    }

    /// The top card of the best straight as a rank bit, or 0. The ace also counts below the two.
    @inlinable static func straight(_ ranks: UInt32) -> UInt32 {
        let r = ranks << 1 | ranks >> 12
        let run = r & r >> 1 & r >> 2 & r >> 3 & r >> 4
        return run == 0 ? 0 : 1 << UInt32(34 - run.leadingZeroBitCount)
    }

    public var category: Category { Category(rawValue: value >> 26)! }

    private static func ranks(_ mask: UInt32) -> [Rank] { Rank.allCases.reversed().filter { mask >> $0.rawValue & 1 == 1 } }

    /// "Pair of kings", "Full house, tens over fours", "Ace-high flush".
    public var description: String {
        let made = Self.ranks(value >> 13 & 0x1FFF), kickers = Self.ranks(value & 0x1FFF)
        let high = kickers.first.map { $0.name.prefix(1).uppercased() + $0.name.dropFirst() } ?? ""
        switch category {
        case .highCard: return "\(high) high"
        case .pair: return "Pair of \(made[0].plural)"
        case .twoPair: return "Two pair, \(made[0].plural) and \(made[1].plural)"
        case .trips: return "Three \(made[0].plural)"
        case .straight: return "\(high)-high straight"
        case .flush: return "\(high)-high flush"
        case .fullHouse: return "Full house, \(made[0].plural) over \(kickers[0].plural)"
        case .quads: return "Four \(made[0].plural)"
        case .straightFlush: return kickers[0] == .ace ? "Royal flush" : "\(high)-high straight flush"
        }
    }

    public static func < (a: Strength, b: Strength) -> Bool { a.value < b.value }
}
