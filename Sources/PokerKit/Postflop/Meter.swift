import Darwin

/// Rows become columns: the first results of all four, then the second, and so on.
@inline(__always)
func transpose(_ a: Four, _ b: Four, _ c: Four, _ d: Four) -> (Four, Four, Four, Four) {
    let ab = Eight(lowHalf: a, highHalf: b), cd = Eight(lowHalf: c, highHalf: d)
    let even = Eight(lowHalf: ab.evenHalf, highHalf: cd.evenHalf)
    let odd = Eight(lowHalf: ab.oddHalf, highHalf: cd.oddHalf)
    return (even.evenHalf, odd.evenHalf, even.oddHalf, odd.oddHalf)
}

/// Compares one player's hands with a rival's, for four sets of rival weights at once and with exact card removal.
///
/// One walk over the rival's hands, weakest first, keeps running totals: over all hands, and per card. What a hand beats is
/// then the running total where it stands, minus the hands there that share its high card, minus those that share its low card.
struct Meter {
    /// The weight of the hands before each position.
    private let before: UnsafeMutablePointer<Four>
    /// The weight of one hand, and zero after the last.
    private let single: UnsafeMutablePointer<Four>
    /// At `2k + 2` and `2k + 3`: the weight of all hands up to position `k` with the same high, or low, card as hand `k`.
    private let sharing: UnsafeMutablePointer<Four>
    /// The weight of all hands that hold a card.
    private let byCard: UnsafeMutablePointer<Four>
    private var sum = Four.zero

    init(_ arena: Arena, hands: Int) {
        before = arena.take(Four.self, hands + 9)
        single = arena.take(Four.self, hands + 9)
        sharing = arena.take(Four.self, 2 * hands + 18)
        byCard = arena.take(Four.self, 52)
    }

    /// Reads the rival's weights. Without `ranked`, only `meetings` can follow.
    mutating func load(_ list: Deal.Hands, _ rows: SIMD4<Int>, ranked: Bool) {
        if ranked { load(list, rows, ranked: true, ()) } else { load(list, rows, ranked: false, ()) }
    }

    @inline(__always)
    private mutating func load(_ list: Deal.Hands, _ rows: SIMD4<Int>, ranked: Bool, _: Void) {
        byCard.update(repeating: .zero, count: 52)
        let (high, low) = (list.high, list.low)
        let (byCard, single, before, sharing) = (byCard, single, before, sharing)
        let r0 = UnsafePointer<Four>(bitPattern: rows[0])!, r1 = UnsafePointer<Four>(bitPattern: rows[1])!
        let r2 = UnsafePointer<Four>(bitPattern: rows[2])!, r3 = UnsafePointer<Four>(bitPattern: rows[3])!
        var sum = Four.zero
        @inline(__always) func step(_ k: Int, _ x: Four) {
            if ranked { before[k] = sum }
            single[k] = x
            sum += x
            let h = Int(high[k]), l = Int(low[k])
            let a = byCard[h] + x
            byCard[h] = a
            let b = byCard[l] + x
            byCard[l] = b
            if ranked {
                sharing[2 &* k &+ 2] = a
                sharing[2 &* k &+ 3] = b
            }
        }
        for q in 0..<2 * list.width {
            let x = transpose(r0[q], r1[q], r2[q], r3[q])
            step(4 * q, x.0)
            step(4 * q + 1, x.1)
            step(4 * q + 2, x.2)
            step(4 * q + 3, x.3)
        }
        single[8 * list.width] = .zero
        if ranked {
            before[8 * list.width] = sum
            sharing[0] = .zero
            sharing[1] = .zero
        }
        self.sum = sum
    }

    /// The same for one set of weights, split four ways by what each bucket of the rival's hands does.
    mutating func load(_ list: Deal.Hands, _ weights: UnsafePointer<Float>, split: UnsafePointer<Four>) {
        byCard.update(repeating: .zero, count: 52)
        let (byCard, single, before, sharing) = (byCard, single, before, sharing)
        var sum = Four.zero
        for k in 0..<list.count {
            let x = weights[k] * split[Int(list.bucket[k])]
            before[k] = sum
            single[k] = x
            sum += x
            let h = Int(list.high[k]), l = Int(list.low[k])
            let a = byCard[h] + x
            byCard[h] = a
            let b = byCard[l] + x
            byCard[l] = b
            sharing[2 &* k &+ 2] = a
            sharing[2 &* k &+ 3] = b
        }
        before[list.count] = sum
        single[list.count] = .zero
        sharing[0] = .zero
        sharing[1] = .zero
        self.sum = sum
    }

    /// Hands that share strategies: adds to `value` what each hand is worth when its bucket weighs the four showdown results by
    /// `shown` and the four totals by `met`, and leaves the sums of both over the hands of each bucket in `shownSum` and `metSum`.
    func settle(_ mine: Deal.Hands, _ rival: Deal.Rival, _ hands: Range<Int>, shown: UnsafePointer<Four>, met: UnsafePointer<Four>,
                shownSum: UnsafeMutablePointer<Four>, metSum: UnsafeMutablePointer<Four>, value: UnsafeMutablePointer<Float>) {
        var k = hands.lowerBound
        while k < hands.upperBound {
            let bucket = mine.bucket[k], b = Int(bucket)
            let (x, y) = (shown[b], met[b])
            var (xs, ys) = (Four.zero, Four.zero)
            repeat {
                let all = all(k, mine, rival), showdown = won(k, rival) + notLost(k, rival)
                xs += showdown
                ys += all
                value[k] += (x * showdown + y * all).sum()
                k &+= 1
            } while k < hands.upperBound && mine.bucket[k] == bucket
            shownSum[b] += xs
            metSum[b] += ys
        }
    }

    /// The rival weight a hand can meet at all.
    @inline(__always)
    private func all(_ k: Int, _ mine: Deal.Hands, _ rival: Deal.Rival) -> Four {
        sum - byCard[Int(mine.high[k])] - byCard[Int(mine.low[k])] + single[Int(rival.same[k])]
    }

    @inline(__always)
    private func won(_ k: Int, _ rival: Deal.Rival) -> Four {
        before[Int(rival.below[k])] - sharing[Int(rival.belowHigh[k])] - sharing[Int(rival.belowLow[k])]
    }

    @inline(__always)
    private func notLost(_ k: Int, _ rival: Deal.Rival) -> Four {
        before[Int(rival.upTo[k])] - sharing[Int(rival.upToHigh[k])] - sharing[Int(rival.upToLow[k])] + single[Int(rival.same[k])]
    }

    /// Writes `scale` times the rival weight each hand can meet.
    func meetings(_ mine: Deal.Hands, _ rival: Deal.Rival, vectors: Int, scale: Four, into rows: SIMD4<Int>) {
        let out = Outputs(rows)
        for q in 0..<2 * vectors {
            let k = 4 * q
            out.write(q, transpose(scale * all(k, mine, rival), scale * all(k + 1, mine, rival),
                                   scale * all(k + 2, mine, rival), scale * all(k + 3, mine, rival)))
        }
    }

    /// Two players: `show` gets `half * (won + not lost) + all * paid`, which is the showdown value when `half` is half the pot,
    /// and `fold` gets `lost * all`.
    func settle(_ mine: Deal.Hands, _ rival: Deal.Rival, vectors: Int, half: Four, paid: Four, lost: Four,
                show: SIMD4<Int>, fold: SIMD4<Int>) {
        let show = Outputs(show), fold = Outputs(fold)
        @inline(__always) func one(_ k: Int) -> (Four, Four) {
            let all = all(k, mine, rival)
            return (half * (won(k, rival) + notLost(k, rival)) + paid * all, lost * all)
        }
        for q in 0..<2 * vectors {
            let k = 4 * q
            let a = one(k), b = one(k + 1), c = one(k + 2), d = one(k + 3)
            show.write(q, transpose(a.0, b.0, c.0, d.0))
            fold.write(q, transpose(a.1, b.1, c.1, d.1))
        }
    }

    /// Writes the three totals each hand needs against this rival: all, won, and not lost.
    func ranks(_ mine: Deal.Hands, _ rival: Deal.Rival, vectors: Int, all: SIMD4<Int>, won: SIMD4<Int>, notLost: SIMD4<Int>) {
        let outAll = Outputs(all), outWon = Outputs(won), outNotLost = Outputs(notLost)
        for q in 0..<2 * vectors {
            let k = 4 * q
            outAll.write(q, transpose(self.all(k, mine, rival), self.all(k + 1, mine, rival), self.all(k + 2, mine, rival), self.all(k + 3, mine, rival)))
            outWon.write(q, transpose(self.won(k, rival), self.won(k + 1, rival), self.won(k + 2, rival), self.won(k + 3, rival)))
            outNotLost.write(q, transpose(self.notLost(k, rival), self.notLost(k + 1, rival), self.notLost(k + 2, rival), self.notLost(k + 3, rival)))
        }
    }

    private struct Outputs {
        let a, b, c, d: UnsafeMutablePointer<Four>
        init(_ rows: SIMD4<Int>) {
            a = .init(bitPattern: rows[0])!
            b = .init(bitPattern: rows[1])!
            c = .init(bitPattern: rows[2])!
            d = .init(bitPattern: rows[3])!
        }
        @inline(__always) func write(_ q: Int, _ x: (Four, Four, Four, Four)) {
            a[q] = x.0
            b[q] = x.1
            c[q] = x.2
            d[q] = x.3
        }
    }
}

/// Zeroed memory that is freed in one go.
final class Arena {
    private var blocks: [UnsafeMutableRawPointer] = []
    private(set) var bytes = 0

    func take<T>(_ type: T.Type, _ count: Int) -> UnsafeMutablePointer<T> {
        let size = max(1, count) * MemoryLayout<T>.stride
        // Fresh pages are already zero and only become real memory when they are first touched.
        let block = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)!
        precondition(block != MAP_FAILED, "out of memory")
        blocks.append(block)
        sizes.append(size)
        bytes += size
        return block.bindMemory(to: type, capacity: count)
    }

    private var sizes: [Int] = []
    deinit { for (block, size) in zip(blocks, sizes) { munmap(block, size) } }
}

/// Four rows, one entry per bucket, become one list with four entries per bucket, and back.
func braid(_ rows: Row, width: Int, into list: UnsafeMutablePointer<Four>) {
    let rows = UnsafeMutableRawPointer(rows).assumingMemoryBound(to: Four.self), stride = 2 * width
    for q in 0..<stride {
        let x = transpose(rows[q], rows[q &+ stride], rows[q &+ 2 &* stride], rows[q &+ 3 &* stride])
        (list[4 &* q], list[4 &* q &+ 1], list[4 &* q &+ 2], list[4 &* q &+ 3]) = x
    }
}

func unbraid(_ list: UnsafeMutablePointer<Four>, width: Int, into rows: Row) {
    let rows = UnsafeMutableRawPointer(rows).assumingMemoryBound(to: Four.self), stride = 2 * width
    for q in 0..<stride {
        let x = transpose(list[4 &* q], list[4 &* q &+ 1], list[4 &* q &+ 2], list[4 &* q &+ 3])
        (rows[q], rows[q &+ stride], rows[q &+ 2 &* stride], rows[q &+ 3 &* stride]) = x
    }
}
