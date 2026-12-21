/// How likely each of the 1,326 hole-card combos is, from 0 (never) to 1 (always), by `Combo.index`.
public struct HandRange: Hashable, Sendable {
    public var weights: [Float]

    public init(weights: [Float]) { self.weights = weights }

    public static let empty = HandRange(weights: [Float](repeating: 0, count: Combo.count))
    public static let full = HandRange(weights: [Float](repeating: 1, count: Combo.count))

    /// Reads "22+,A2s+,KTo+,A5s-A2s,AK,AhKh,76s:0.5".
    public init?(_ text: String) {
        self = .empty
        for token in text.split(separator: ",") {
            let parts = token.split(separator: ":")
            guard let name = parts.first, let weight = parts.count == 2 ? Float(parts[1]) : 1 else { return nil }
            if let combo = Combo(name) {
                weights[combo.index] = weight
                continue
            }
            guard let squares = Self.squares(name) else { return nil }
            for square in squares { for combo in square.combos { weights[combo] = weight } }
        }
    }

    private static func squares(_ name: Substring) -> [HandClass]? {
        if name.count == 2, name.first != name.last {  // "AK" means suited and offsuit
            guard let suited = squares(name + "s"), let offsuit = squares(name + "o") else { return nil }
            return suited + offsuit
        }
        let ends = name.split(separator: "-")
        guard let first = ends.first, let top = HandClass(first.filter { $0 != "+" }) else { return nil }
        let other = ends.count == 2 ? HandClass(ends[1]) : nil
        if ends.count == 2, other == nil { return nil }
        return HandClass.all.filter { square in
            guard square.isPair == top.isPair, square.isSuited == top.isSuited else { return false }
            if top.isPair {
                if let other { return square.high <= max(top, other, by: \.high) && square.high >= min(top, other, by: \.high) }
                return name.hasSuffix("+") ? square.high >= top.high : square == top
            }
            guard square.high == top.high else { return false }
            if let other { return square.low <= max(top, other, by: \.low) && square.low >= min(top, other, by: \.low) }
            return name.hasSuffix("+") ? square.low >= top.low : square == top
        }
    }

    private static func max(_ a: HandClass, _ b: HandClass, by key: KeyPath<HandClass, Rank>) -> Rank {
        Swift.max(a[keyPath: key], b[keyPath: key])
    }

    private static func min(_ a: HandClass, _ b: HandClass, by key: KeyPath<HandClass, Rank>) -> Rank {
        Swift.min(a[keyPath: key], b[keyPath: key])
    }

    public subscript(_ combo: Combo) -> Float {
        get { weights[combo.index] }
        set { weights[combo.index] = newValue }
    }

    /// Number of combos, counting a combo at half weight as half.
    public var combos: Float { weights.reduce(0, +) }

    /// Share of all starting hands, 0 to 1.
    public var share: Float { combos / Float(Combo.count) }

    /// The average weight in each square of the 13×13 grid, by `HandClass.index`.
    public var grid: [Float] {
        HandClass.all.map { square in square.combos.reduce(0) { $0 + weights[$1] } / Float(square.combos.count) }
    }

    /// The same range without the combos that use any of these cards.
    public func without(_ cards: [Card]) -> HandRange {
        let dead = cards.reduce(UInt64(0)) { $0 | $1.bit }
        var result = self
        for (i, combo) in Combo.all.enumerated() where combo.bits & dead != 0 { result.weights[i] = 0 }
        return result
    }
}
