import Foundation

/// The 169 starting hands against each other. Everything here is exact and indexed by `HandClass.index`.
enum ClassEquity {
    /// `share[a * 169 + b]` is the part of an all-in pot hand `a` wins against hand `b`, over every board and suit.
    static let share: [Float] = {
        let bytes = [UInt8](Data(base64Encoded: equityText)!)
        var share = [Float](repeating: 0, count: 169 * 169)
        var i = 0
        for a in 0..<169 { for b in a..<169 {
            share[a * 169 + b] = Float(UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8) / equityScale
            share[b * 169 + a] = 1 - share[a * 169 + b]
            i += 2
        } }
        return share
    }()

    /// `chance[a * 169 + b]` is how likely another player is to be dealt `b` when you hold `a`.
    static let chance: [Float] = {
        let bits = HandClass.all.map { $0.combos.map { Combo.all[$0].bits } }
        return bits.flatMap { mine in
            bits.map { theirs in
                let pairs = mine.reduce(0) { sum, x in sum + theirs.count { $0 & x == 0 } }
                return Float(pairs) / Float(mine.count * 1225)
            }
        }
    }()
}

/// A stored equity of `equityScale` means 100%. It is even, so 50% is stored exactly.
let equityScale: Float = 60_000
