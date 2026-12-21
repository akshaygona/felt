import Testing
@testable import PokerKit

@Suite struct CardTests {
    @Test func comboIndexesAreAPerfectNumbering() {
        #expect(Combo.all.count == Combo.count)
        for (i, combo) in Combo.all.enumerated() { #expect(combo.index == i) }
        #expect(HandClass.all.map(\.combos.count).reduce(0, +) == 1326)
        #expect(HandClass("AKs")!.combos.count == 4 && HandClass("AKo")!.combos.count == 12 && HandClass("77")!.combos.count == 6)
        #expect(Combo("AsKs")!.handClass.description == "AKs" && Combo("2cAd")!.handClass.description == "A2o")
        #expect(HandClass("AKs")!.row == 0 && HandClass("AKs")!.column == 1)
    }

    @Test(arguments: [("22+", 78), ("A2s+", 48), ("KTo+", 36), ("A5s-A2s", 16), ("77-55", 18), ("AK", 16), ("AhKh", 1), ("99", 6), ("22+,AA:0.5", 75)])
    func rangeText(text: String, combos: Float) { #expect(HandRange(text)!.combos == combos) }

    @Test func badRangeTextIsRejected() { for text in ["A", "ZZ", "AKx", "77-AKs1", "AK:x"] { #expect(HandRange(text) == nil, "\(text)") } }
}

@Suite struct StrengthTests {
    /// Every five-card hand, counted by category. These totals are known exactly.
    @Test func fiveCardCategoryCounts() {
        var counts = [Int](repeating: 0, count: 9)
        let bits = Card.deck.map(\.bit)
        for a in 0..<48 { for b in (a + 1)..<49 { for c in (b + 1)..<50 { for d in (c + 1)..<51 { for e in (d + 1)..<52 {
            counts[Int(Strength(bits[a] | bits[b] | bits[c] | bits[d] | bits[e]).value >> 26)] += 1
        } } } } }
        #expect(counts == [1_302_540, 1_098_240, 123_552, 54_912, 10_200, 5_108, 3_744, 624, 40])
    }

    /// Seven cards must score the same as their best five.
    @Test func sevenCardsEqualTheBestFive() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<3_000 {
            let cards = Array(Card.deck.shuffled(using: &random).prefix(7))
            var best = Strength(Array(cards.prefix(5)))
            for skipA in 0..<6 { for skipB in (skipA + 1)..<7 {
                best = max(best, Strength(cards.enumerated().filter { $0.offset != skipA && $0.offset != skipB }.map(\.element)))
            } }
            #expect(Strength(cards) == best, "\(cards)")
        }
    }

    private func strength(_ text: String) -> Strength { Strength(text.split(separator: " ").map { Card($0)! }) }

    @Test func kickersAndSpecialCases() {
        #expect(strength("As Ah Kd 7c 2s") > strength("Ac Ad Qd Jc Ts"))
        #expect(strength("Ah 2c 3d 4s 5h").description == "Five-high straight")
        #expect(strength("Ah 2c 3d 4s 5h") < strength("2h 3c 4d 5s 6h"))
        #expect(strength("Ks Kh Kd 9c 9s 9h 2d").description == "Full house, kings over nines")
        #expect(strength("Ts Js Qs Ks As 2d 3c").description == "Royal flush")
        #expect(strength("6s 6h 2d 2c Qs").description == "Two pair, sixes and twos")
        #expect(strength("As Ks 9d 9c 4h 4s 2d") == strength("Ad 9d 9c 4h 4s 3d 2c"))
    }
}
