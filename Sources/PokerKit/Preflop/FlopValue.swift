/// What seeing the flop is worth, as a share of the pot, when there is money left to bet.
///
/// share = equity + weight * (range + place + hands * (hand - average of hand over the own range))
///   range = power * (E - 1 / players)     the stronger range wins more than its equity
///   place = position * -1...1             first to act to last to act
///   hands = 2 / players
///   hand  = slope * d + curve * d^2 + top * d^3 (only above 0) + extra
///   where E is the average equity of the own range and d = equity - E
///
/// The shares of all seats add up to one pot by construction.
///
/// Where the numbers come from: 15 kinds of pot (limped, raised, 3-bet and 4-bet, 20 to 200 big blinds, two and three
/// players) were solved to the river on 24 flops each with a separate solver. That gave this form and the first values,
/// and showed that depth hardly matters. A search then moved the values, held near the measured ones, until the totals
/// at 6 seats and 100 big blinds matched published solver ranges without rake.
/// shortcut: one smooth rule for all boards and ranges, replace with solved flop values if single hands must be exact
enum FlopValue {
    static let position: Float = 0.041
    static let slope: Float = 0.795
    static let curve: Float = 0.38
    static let top: Float = 5.07

    /// A 4-bet pot leaves little to play for, so the stronger range turns its lead into money more easily.
    static func power(raises: Int) -> Float { raises > 2 ? 1.03 : 0.38 }

    /// By `HandClass.index`: what a hand wins beyond its equity. Suited and connected hands gain, big offsuit cards lose,
    /// and small pairs lose more in a re-raised pot, where a set has less left to win.
    static func extra(isReraised: Bool) -> [Float] {
        HandClass.all.map { hand in
            let high = Float(hand.high.rawValue) / 12, low = Float(hand.low.rawValue) / 12
            if hand.isPair { return -0.091 + 0.062 * max(0, 8 - high * 12) / 8 - (isReraised ? 0.024 * (1 - high) : 0) }
            let straights = Float(Self.straights(Int(hand.high.rawValue), Int(hand.low.rawValue))) / 4
            let isAce = hand.high == .ace
            let suited: Float = hand.isSuited ? 0.065 - 0.024 * straights + (isAce ? 0.029 : 0) : 0
            return -0.099 * high - 0.012 * low - (isAce ? 0.032 : 0) + 0.05 * straights + suited
        }
    }

    /// How much of all this counts: none when there is nothing left to bet, everything from one and a half pots on.
    static func weight(stackToPot: Float) -> Float { min(1, stackToPot / 1.5) }

    /// The number of straights that use both cards.
    private static func straights(_ high: Int, _ low: Int) -> Int {
        (3...12).count { top in
            let run = (top - 4...top).map { $0 < 0 ? 12 : $0 }
            return run.contains(high) && run.contains(low)
        }
    }
}
