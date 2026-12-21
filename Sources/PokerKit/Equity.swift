/// A small seeded generator, so the same question always gets the same answer.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
        return z ^ z >> 31
    }
}

/// The hero's average share of the pot if everybody still in went to showdown from here.
/// Sampled: 20,000 deals put it within about 0.7 points.
public func equity(of hero: Combo, against ranges: [HandRange], board: [Card], samples: Int = 20_000) -> Double {
    let known = board.reduce(hero.bits) { $0 | $1.bit }
    let opponents: [(combos: [UInt64], sums: [Float])] = ranges.map { range in
        var combos: [UInt64] = [], sums: [Float] = [], sum: Float = 0
        for (i, combo) in Combo.all.enumerated() where range.weights[i] > 0 && combo.bits & known == 0 {
            sum += range.weights[i]
            combos.append(combo.bits)
            sums.append(sum)
        }
        return (combos, sums)
    }
    guard !opponents.isEmpty, opponents.allSatisfy({ !$0.combos.isEmpty }) else { return 1 }

    let deck = Card.deck.map(\.bit)
    let missing = 5 - board.count
    let start = board.reduce(UInt64(0)) { $0 | $1.bit }
    var random = SplitMix(state: 1)
    var share = 0.0, count = 0
    var hands = [UInt64](repeating: 0, count: opponents.count)

    sampling: for _ in 0..<samples {
        var used = known
        for (i, opponent) in opponents.enumerated() {
            let target = Float.random(in: 0..<opponent.sums.last!, using: &random)
            var low = 0, high = opponent.sums.count - 1
            while low < high {
                let middle = (low + high) / 2
                if opponent.sums[middle] > target { high = middle } else { low = middle + 1 }
            }
            // Two opponents drew the same card: throw the whole deal away, which keeps the odds right.
            if used & opponent.combos[low] != 0 { continue sampling }
            used |= opponent.combos[low]
            hands[i] = opponent.combos[low]
        }
        var full = start, needed = missing
        while needed > 0 {
            let card = deck[Int(random.next() % 52)]
            if used & card == 0 { used |= card; full |= card; needed -= 1 }
        }
        let mine = Strength(full | hero.bits)
        var ties = 1
        var won = true
        for hand in hands {
            let theirs = Strength(full | hand)
            if theirs > mine { won = false; break }
            if theirs == mine { ties += 1 }
        }
        if won { share += 1 / Double(ties) }
        count += 1
    }
    return count == 0 ? 0 : share / Double(count)
}
