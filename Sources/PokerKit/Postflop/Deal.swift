/// Eight hands at a time.
typealias Eight = SIMD8<Float>
typealias Four = SIMD4<Float>
typealias Row = UnsafeMutablePointer<Eight>
typealias Indexes = UnsafeMutablePointer<UInt16>

/// The cards of every combo, by `Combo.index`.
enum Combos {
    static let bits = Combo.all.map(\.bits)
    static let high = Combo.all.map { UInt8($0.high.index) }
    static let low = Combo.all.map { UInt8($0.low.index) }

    /// Marks the first combo of each new strength in `byStrength`.
    static let newLevel: UInt16 = 1 << 15

    /// The combos that miss the board, in natural order.
    static func free(_ board: UInt64) -> [UInt16] { (0..<1326).filter { bits[Int($0)] & board == 0 } }

    /// The combos that miss a full board, from weakest to strongest, with `newLevel` where the strength goes up.
    static func byStrength(_ board: UInt64) -> [UInt16] {
        var keys = [UInt64]()
        keys.reserveCapacity(1081)
        for (i, combo) in bits.enumerated() where combo & board == 0 {
            keys.append(UInt64(Strength(combo | board).value) << 11 | UInt64(i))
        }
        keys.sort()
        var last = UInt64.max
        return keys.map { key in
            defer { last = key >> 11 }
            return UInt16(key & 0x7FF) | (key >> 11 == last ? 0 : newLevel)
        }
    }
}

/// What every player can hold on one board, in the order the loops read it, and what they need to compare hands fast.
final class Deal {
    struct Hands {
        /// Hands inside the range come first and fill `width` vectors. Hands outside it follow and end at `full` vectors.
        var count = 0
        var width = 0
        var tail = 0
        var full = 0
        /// Where each hand sits in the deal this one came from, or its combo index at the start.
        var from: Indexes
        var high: UnsafeMutablePointer<UInt8>
        var low: UnsafeMutablePointer<UInt8>
        /// Where each combo sits in this deal, or `none`.
        var place: Indexes
        /// Hands of similar strength share a bucket. Only filled in where strategies are shared.
        var bucket: Indexes
    }

    /// Where one player's hands stand among another player's hands, which are sorted by strength on a full board.
    struct Rival {
        /// The position of the very same hand.
        var same: Indexes
        /// How many hands are weaker, and how many are weaker or equal.
        var below: Indexes
        var upTo: Indexes
        /// The last hand among those that shares the high or the low card. See `Meter`.
        var belowHigh: Indexes
        var belowLow: Indexes
        var upToHigh: Indexes
        var upToLow: Indexes
    }

    static let none = UInt16.max

    let isFull: Bool
    private let memory: UnsafeMutableRawPointer
    private(set) var hands: [Hands] = []
    /// `rivals[p * players + o]` compares player `p` with player `o`.
    private(set) var rivals: [Rival] = []

    /// `order` lists the combos that miss the board. With `isFull` it comes from `Combos.byStrength`.
    init(_ order: [UInt16], isFull: Bool, ranges: [[Float]], parent: Deal? = nil) {
        self.isFull = isFull
        let players = ranges.count
        // Each list is padded to whole vectors, with one spare vector after it.
        let slots = order.count + 24
        let lists = players * 2 + (players * (players - 1)) * (isFull ? 7 : 1)
        let bytes = lists * slots * 2 + players * (slots * 2 + Combo.count * 2)
        memory = .allocate(byteCount: bytes, alignment: 32)
        var next = memory
        func take<T>(_ type: T.Type, _ count: Int) -> UnsafeMutablePointer<T> {
            defer { next += count * MemoryLayout<T>.stride }
            return next.bindMemory(to: type, capacity: count)
        }

        for p in 0..<players {
            let place = take(UInt16.self, Combo.count)
            place.initialize(repeating: Self.none, count: Combo.count)
            var list = Hands(from: take(UInt16.self, slots), high: take(UInt8.self, slots), low: take(UInt8.self, slots), place: place,
                             bucket: take(UInt16.self, slots))
            // Empty slots hold no weight, so their cards do not matter.
            list.from.initialize(repeating: 0, count: slots)
            list.high.initialize(repeating: 0, count: slots)
            list.low.initialize(repeating: 0, count: slots)
            func add(_ inside: Bool, at start: Int) -> Int {
                var k = start
                for entry in order {
                    let combo = Int(entry & ~Combos.newLevel)
                    guard (ranges[p][combo] > 0) == inside else { continue }
                    list.from[k] = parent.map { $0.hands[p].place[combo] } ?? UInt16(combo)
                    list.high[k] = Combos.high[combo]
                    list.low[k] = Combos.low[combo]
                    place[combo] = UInt16(k)
                    k += 1
                }
                return k - start
            }
            list.count = add(true, at: 0)
            list.width = (list.count + 7) / 8
            list.tail = add(false, at: list.width * 8)
            list.full = list.width + (list.tail + 7) / 8
            hands.append(list)
        }

        for p in 0..<players {
            for o in 0..<players {
                guard o != p else {
                    let nothing = hands[0].from
                    rivals.append(Rival(same: nothing, below: nothing, upTo: nothing, belowHigh: nothing, belowLow: nothing, upToHigh: nothing, upToLow: nothing))
                    continue
                }
                let mine = hands[p].place, theirs = hands[o].place
                let same = take(UInt16.self, slots)
                same.initialize(repeating: UInt16(hands[o].count), count: slots)
                for entry in order {
                    let combo = Int(entry & ~Combos.newLevel)
                    if theirs[combo] < hands[o].count { same[Int(mine[combo])] = theirs[combo] }
                }
                guard isFull else {
                    rivals.append(Rival(same: same, below: same, upTo: same, belowHigh: same, belowLow: same, upToHigh: same, upToLow: same))
                    continue
                }
                let tables = (0..<6).map { _ in
                    let table = take(UInt16.self, slots)
                    table.initialize(repeating: 0, count: slots)
                    return table
                }
                let rival = Rival(same: same, below: tables[0], upTo: tables[1], belowHigh: tables[2], belowLow: tables[3],
                                  upToHigh: tables[4], upToLow: tables[5])
                Self.compare(order, mine, theirs, hands[o].count, rival)
                rivals.append(rival)
            }
        }
    }

    deinit { memory.deallocate() }

    private static func compare(_ order: [UInt16], _ mine: Indexes, _ theirs: Indexes, _ count: Int, _ rival: Rival) {
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 52) { last in
            last.initialize(repeating: 0)
            order.withUnsafeBufferPointer { order in
                var passed: UInt16 = 0
                var start = 0
                while start < order.count {
                    var end = start + 1
                    while end < order.count, order[end] & Combos.newLevel == 0 { end += 1 }
                    for entry in order[start..<end] {
                        let combo = Int(entry & ~Combos.newLevel), k = Int(mine[combo])
                        rival.below[k] = passed
                        rival.belowHigh[k] = last[Int(Combos.high[combo])]
                        rival.belowLow[k] = last[Int(Combos.low[combo])]
                    }
                    for entry in order[start..<end] {
                        let combo = Int(entry & ~Combos.newLevel)
                        guard theirs[combo] < count else { continue }
                        last[Int(Combos.high[combo])] = 2 * theirs[combo] + 2
                        last[Int(Combos.low[combo])] = 2 * theirs[combo] + 3
                        passed += 1
                    }
                    for entry in order[start..<end] {
                        let combo = Int(entry & ~Combos.newLevel), k = Int(mine[combo])
                        rival.upTo[k] = passed
                        rival.upToHigh[k] = last[Int(Combos.high[combo])]
                        rival.upToLow[k] = last[Int(Combos.low[combo])]
                    }
                    start = end
                }
            }
        }
    }
}
