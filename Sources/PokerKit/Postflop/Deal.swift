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
/// Never changes once it is made.
final class Deal: @unchecked Sendable {
    struct Hands {
        /// Hands inside the range come first and fill `width` vectors. Hands outside it follow and end at `full` vectors.
        var count = 0
        var width = 0
        var tail = 0
        var full = 0
        /// Where each hand sits in the deal this one came from, or its combo index at the start.
        let from: Indexes
        let high: UnsafeMutablePointer<UInt8>
        let low: UnsafeMutablePointer<UInt8>
        /// Hands of similar strength share a bucket. Only filled in where strategies are shared.
        let bucket: Indexes
    }

    /// Where one player's hands stand among another player's hands, which are sorted by strength on a full board.
    struct Rival {
        /// The position of the very same hand.
        let same: Indexes
        /// How many hands are weaker, and how many are weaker or equal.
        let below: Indexes
        let upTo: Indexes
        /// The last hand among those that shares the high or the low card. See `Meter`.
        let belowHigh: Indexes
        let belowLow: Indexes
        let upToHigh: Indexes
        let upToLow: Indexes
    }

    static let none = UInt16.max

    let isFull: Bool
    private let isFirst: Bool
    private let memory: UnsafeMutableRawPointer
    private(set) var hands: [Hands] = []
    /// `rivals[p * players + o]` compares player `p` with player `o`.
    private(set) var rivals: [Rival] = []
    /// Two players, by player and combo: where it sits, or `none`. Only a deal without a parent keeps this.
    let places: Indexes

    /// `order` lists the combos that miss the board. With `isFull` it comes from `Combos.byStrength`.
    /// Three or more players share one list with every hand in it, or the comparisons of all pairs would fill the memory.
    /// With `buckets`, two players' hands are also put in buckets.
    init(_ order: [UInt16], isFull: Bool, ranges: [[Float]], parent: Deal? = nil, buckets: Int = 0) {
        self.isFull = isFull
        isFirst = parent == nil
        let isShared = ranges.count > 2, players = isShared ? 1 : ranges.count, pairs = isShared ? 1 : players * (players - 1)
        // Each list is padded to whole vectors, with one spare vector after it.
        let slots = order.count + 24
        let lists = players * 3 + pairs * (isFull ? 7 : 1)
        memory = .allocate(byteCount: lists * slots * 2, alignment: 32)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: lists * slots * 2)
        var next = memory
        func take<T>(_ type: T.Type) -> UnsafeMutablePointer<T> {
            defer { next += slots * MemoryLayout<T>.stride }
            return next.bindMemory(to: type, capacity: slots)
        }
        places = .allocate(capacity: players * Combo.count)
        places.initialize(repeating: Self.none, count: players * Combo.count)
        let levels = Indexes.allocate(capacity: players * slots)
        defer {
            levels.deallocate()
            if parent != nil { places.deallocate() }
        }

        for p in 0..<players {
            let place = places + p * Combo.count, level = levels + p * slots, before = parent.map { $0.places + p * Combo.count }
            var list = Hands(from: take(UInt16.self), high: take(UInt8.self), low: take(UInt8.self), bucket: take(UInt16.self))
            func add(_ inside: Bool, at start: Int) -> Int {
                var k = start, rank: UInt16 = 0
                for entry in order {
                    rank += entry >> 15
                    let combo = Int(entry & ~Combos.newLevel)
                    guard (isShared || ranges[p][combo] > 0) == inside else { continue }
                    list.from[k] = before?[combo] ?? UInt16(combo)
                    list.high[k] = Combos.high[combo]
                    list.low[k] = Combos.low[combo]
                    place[combo] = UInt16(k)
                    level[k] = rank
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
                let mine = hands[p], theirs = hands[o], isPair = isShared || o != p, same = isPair ? take(UInt16.self) : mine.from
                let isRanked = isFull && isPair
                func table() -> Indexes { isRanked ? take(UInt16.self) : same }
                let rival = Rival(same: same, below: table(), upTo: table(), belowHigh: table(), belowLow: table(), upToHigh: table(), upToLow: table())
                rivals.append(rival)
                if !isPair { continue }
                let place = places + o * Combo.count
                for part in [0..<mine.count, mine.width * 8..<mine.width * 8 + mine.tail] {
                    for k in part {
                        let high = Int(mine.high[k]), at = place[high * (high - 1) / 2 + Int(mine.low[k])]
                        same[k] = min(at, UInt16(theirs.count))
                    }
                    if isFull { Self.compare(part, mine, levels + p * slots, theirs, levels + o * slots, rival) }
                }
                for k in mine.count..<mine.width * 8 { same[k] = UInt16(theirs.count) }
            }
        }
        if isShared {
            hands = ranges.map { _ in hands[0] }
            rivals = [Rival](repeating: rivals[0], count: ranges.count * ranges.count)
        }
        if buckets > 0 { for p in 0..<2 { share(p, ranges[1 - p], buckets) } }
    }

    deinit {
        memory.deallocate()
        if isFirst { places.deallocate() }
    }

    /// Finds where each hand in `part` stands among `theirs`, in one walk up through the strengths of both.
    private static func compare(_ part: Range<Int>, _ mine: Hands, _ level: Indexes, _ theirs: Hands, _ theirLevel: Indexes, _ rival: Rival) {
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 52) { last in
            last.initialize(repeating: 0)
            var j = 0, start = part.lowerBound
            func pass() {
                last[Int(theirs.high[j])] = UInt16(2 * j + 2)
                last[Int(theirs.low[j])] = UInt16(2 * j + 3)
                j += 1
            }
            while start < part.upperBound {
                let now = level[start]
                while j < theirs.count, theirLevel[j] < now { pass() }
                var end = start
                while end < part.upperBound, level[end] == now {
                    rival.below[end] = UInt16(j)
                    rival.belowHigh[end] = last[Int(mine.high[end])]
                    rival.belowLow[end] = last[Int(mine.low[end])]
                    end += 1
                }
                while j < theirs.count, theirLevel[j] == now { pass() }
                for k in start..<end {
                    rival.upTo[k] = UInt16(j)
                    rival.upToHigh[k] = last[Int(mine.high[k])]
                    rival.upToLow[k] = last[Int(mine.low[k])]
                }
                start = end
            }
        }
    }

    /// Puts hands in buckets by how much of the rival's starting range they beat, with ties as half.
    private func share(_ p: Int, _ range: [Float], _ buckets: Int) {
        let mine = hands[p], theirs = hands[1 - p], rival = rivals[p * 2 + 1 - p]
        withUnsafeTemporaryAllocation(of: Float.self, capacity: theirs.count + 1) { before in
            var sum: Float = 0
            for k in 0..<theirs.count {
                before[k] = sum
                let high = Int(theirs.high[k])
                sum += range[high * (high - 1) / 2 + Int(theirs.low[k])]
            }
            before[theirs.count] = sum
            let scale = Float(buckets) / (2 * sum)
            for part in [0..<mine.count, mine.width * 8..<mine.width * 8 + mine.tail] {
                for k in part {
                    let share = (before[Int(rival.below[k])] + before[Int(rival.upTo[k])]) * scale
                    mine.bucket[k] = UInt16(min(buckets - 1, Int(share)))
                }
            }
        }
    }
}
