/// The smallest regret that counts. Hands with nothing above it play every move equally often.
private let speck = Eight(repeating: 1e-12)

@inline(__always)
private func positive(_ x: Eight) -> Eight { x.replacing(with: speck, where: x .< speck) }

/// One core's working space, and the loops that run on it.
final class Walker {
    private unowned let game: Equilibrium
    private let players: Int
    private var meter: Meter
    /// For the betting round after the next card.
    private let frame: Frame
    /// For the river after that: one entry per bucket, and one per hand when a player answers perfectly.
    private let small: Frame
    private let deep: Frame
    /// Rows for the open leaves of a later round.
    private let opened: Row
    /// Eight rows to rearrange hands in.
    private let spare: Row
    private let blank: Row
    private let waste: Row
    private let split, shown, met, shownSum, metSum: UnsafeMutablePointer<Four>
    private let mass: Row

    /// Every current-round move is played at least this often, so that no line is ever judged against an empty range.
    private static let slip: Float = 0.002
    /// What a hand that never gets somewhere still counts for in the average strategy there.
    private static let trace: Float = 1e-7

    init(_ game: Equilibrium, _ arena: Arena, slots: Int, width: Int) {
        self.game = game
        players = game.players
        meter = Meter(arena, hands: width * 8)
        let isMany = players > 2, buckets = game.buckets
        frame = Frame(arena, slots: slots, width: width, isMany: isMany)
        small = Frame(arena, slots: slots, width: buckets / 8, isMany: false)
        deep = Frame(arena, slots: slots, width: width, isMany: false)
        opened = arena.take(Eight.self, slots * width)
        spare = arena.take(Eight.self, 9 * width)
        blank = arena.take(Eight.self, width)
        waste = arena.take(Eight.self, width)
        split = arena.take(Four.self, buckets)
        shown = arena.take(Four.self, buckets)
        met = arena.take(Four.self, buckets)
        shownSum = arena.take(Four.self, buckets)
        metSum = arena.take(Four.self, buckets)
        mass = arena.take(Eight.self, buckets)
    }

    // MARK: A betting round

    private func play(_ layout: Layout, _ deal: Deal, block: Int, _ pick: Equilibrium.Pick, _ pass: Equilibrium.Pass) {
        down(layout, frame, deal, block: block, pass)
        ends(layout, frame, deal, pass)
        let open = layout.open[pass.player]
        if !open.isEmpty, !deal.isFull {
            let width = frame.width, vectors = deal.hands[pass.player].full
            opened.update(repeating: .zero, count: open.count * width)
            self.open(layout, frame, pick, pass, into: opened)
            for (i, leaf) in open.enumerated() {
                let scale = Float(game.unseen.count - 1) / (Float(pick.rivers.count) * Equilibrium.cards(dealt: 4, alive: leaf.alive))
                let row = frame.value + leaf.slot * width, from = opened + i * width
                for v in 0..<vectors { row[v] = from[v] * scale }
                times(row, leaf.folded, frame, vectors)
            }
        }
        up(layout, frame, deal.hands[pass.player], block: block, pass)
    }

    /// Follows everyone but the learner through the round: what each of them still holds after every move.
    func down(_ layout: Layout, _ frame: Frame, _ deal: Deal, block: Int, _ pass: Equilibrium.Pass) {
        let start = block * game.blockSize[layout.depth]
        let table = (pass.learn ? game.regrets : game.sums)[layout.depth] + start
        let sums = game.sums[layout.depth] + start
        let slip = layout.depth == 0 ? Self.slip : 0
        for act in layout.acts where act.player != pass.player {
            let width = deal.hands[act.player].width
            let average = pass.learn && act.listener == pass.player ? sums + act.table : nil
            move(act, table + act.table, average, frame, stride: game.tableWidth(layout.depth, act.player), width, weight: pass.weight, slip) { _, reach in reach }
        }
    }

    @inline(__always)
    private func move(_ act: Layout.Act, _ table: Row, _ sums: Row?, _ frame: Frame, stride: Int, _ width: Int, weight: Float, _ slip: Float,
                      mass: (Int, Eight) -> Eight) {
        let reach = frame.reach + act.source * frame.width, out = frame.reach + act.child * frame.width
        switch act.count {
        case 2: move(2, table, sums, stride, reach, out, frame.width, width, weight, slip, mass)
        case 3: move(3, table, sums, stride, reach, out, frame.width, width, weight, slip, mass)
        default: move(act.count, table, sums, stride, reach, out, frame.width, width, weight, slip, mass)
        }
    }

    @inline(__always)
    private func move(_ count: Int, _ table: Row, _ sums: Row?, _ stride: Int, _ reach: Row, _ out: Row, _ outStride: Int, _ width: Int,
                      _ weight: Float, _ slip: Float, _ mass: (Int, Eight) -> Eight) {
        let keep = Eight(repeating: 1 - slip * Float(count)), slip = Eight(repeating: slip)
        let weight = Eight(repeating: weight), trace = Eight(repeating: Self.trace)
        if let sums {
            for v in 0..<width {
                var total = Eight.zero
                for m in 0..<count { total += positive(table[m * stride + v]) }
                let inverse = 1 / total, reach = reach[v], due = (mass(v, reach) + trace) * weight
                for m in 0..<count {
                    let share = positive(table[m * stride + v]) * inverse
                    sums[m * stride + v] += share * due
                    out[m * outStride + v] = reach * (share * keep + slip)
                }
            }
        } else {
            for v in 0..<width {
                var total = Eight.zero
                for m in 0..<count { total += positive(table[m * stride + v]) }
                let inverse = 1 / total, reach = reach[v]
                for m in 0..<count { out[m * outStride + v] = reach * (positive(table[m * stride + v]) * inverse * keep + slip) }
            }
        }
    }

    /// Brings the values of the ends back to the start of the round, and lets the learner learn on the way.
    func up(_ layout: Layout, _ frame: Frame, _ mine: Deal.Hands, block: Int, _ pass: Equilibrium.Pass) {
        up(layout, frame, inside: mine.width, all: mine.full, block: block, pass)
    }

    private func up(_ layout: Layout, _ frame: Frame, inside: Int, all: Int, block: Int, _ pass: Equilibrium.Pass) {
        let table = (pass.learn ? game.regrets : game.sums)[layout.depth] + block * game.blockSize[layout.depth]
        let stride = game.tableWidth(layout.depth, pass.player), width = frame.width
        for act in layout.acts.reversed() {
            let children = frame.value + act.child * width, out = frame.value + act.slot * width
            if act.player != pass.player {
                let vectors = pass.learn ? inside : all
                for v in 0..<vectors {
                    var total = children[v]
                    for m in 1..<act.count { total += children[m * width + v] }
                    out[v] = total
                }
                continue
            }
            let table = table + act.table
            if pass.learn {
                switch act.count {
                case 2: learn(2, table, stride, children, width, out, inside, pass)
                case 3: learn(3, table, stride, children, width, out, inside, pass)
                default: learn(act.count, table, stride, children, width, out, inside, pass)
                }
                continue
            }
            if !pass.best {
                for v in 0..<inside {
                    var total = Eight.zero, sum = Eight.zero
                    for m in 0..<act.count {
                        let share = positive(table[m * stride + v])
                        total += share
                        sum += share * children[m * width + v]
                    }
                    out[v] = sum / total
                }
            }
            // Hands outside the range have no strategy of their own: they play whatever is best.
            for v in (pass.best ? 0 : inside)..<all {
                var most = children[v]
                for m in 1..<act.count {
                    let value = children[m * width + v]
                    most = most.replacing(with: value, where: value .> most)
                }
                out[v] = most
            }
        }
    }

    @inline(__always)
    private func learn(_ count: Int, _ table: Row, _ stride: Int, _ children: Row, _ childStride: Int, _ out: Row, _ width: Int, _ pass: Equilibrium.Pass) {
        let above = Eight(repeating: pass.above), below = Eight(repeating: pass.below)
        for v in 0..<width {
            var total = Eight.zero, sum = Eight.zero
            for m in 0..<count {
                let share = positive(table[m * stride + v])
                total += share
                sum += share * children[m * childStride + v]
            }
            let value = sum / total
            out[v] = value
            for m in 0..<count {
                let regret = table[m * stride + v]
                table[m * stride + v] = regret * below.replacing(with: above, where: regret .> 0) + children[m * childStride + v] - value
            }
        }
    }

    // MARK: Ends

    private func address(_ row: Row) -> Int { Int(bitPattern: row) }

    /// Values of the ends that this deal settles: folds, and on a full board showdowns.
    func ends(_ layout: Layout, _ frame: Frame, _ deal: Deal, _ pass: Equilibrium.Pass) {
        let p = pass.player, mine = deal.hands[p], width = frame.width
        let vectors = pass.learn ? mine.width : mine.full
        if players == 2 {
            let looks = deal.isFull ? layout.looks[p] : layout.folds[p], rival = deal.rivals[p * 2 + 1 - p]
            for start in stride(from: 0, to: looks.count, by: 4) {
                var source = SIMD4(repeating: address(blank)), show = SIMD4(repeating: address(waste)), fold = show
                var half = Four.zero, paid = Four.zero, lost = Four.zero
                for (i, look) in looks[start..<min(start + 4, looks.count)].enumerated() {
                    source[i] = address(frame.reach + look.source * width)
                    if look.show >= 0 { show[i] = address(frame.value + look.show * width) }
                    if look.fold >= 0 { fold[i] = address(frame.value + look.fold * width) }
                    (half[i], paid[i], lost[i]) = (look.half, look.paid, look.lost)
                }
                let isRanked = deal.isFull && looks[start].show >= 0
                meter.load(deal.hands[1 - p], source, ranked: isRanked)
                if isRanked {
                    meter.settle(mine, rival, vectors: vectors, half: half, paid: paid, lost: lost, show: show, fold: fold)
                } else {
                    meter.meetings(mine, rival, vectors: vectors, scale: lost, into: fold)
                }
            }
            return
        }

        for o in layout.players where o != p {
            let rival = deal.rivals[p * players + o]
            batches(layout.met[p][o]) { slots in
                meter.load(deal.hands[o], rows(frame.reach, slots, width, blank), ranked: false)
                meter.meetings(mine, rival, vectors: vectors, scale: Four(repeating: 1), into: rows(frame.met, slots, width, waste))
            }
        }
        for close in layout.closes[p] {
            let out = frame.value + close.slot * width
            out.update(repeating: Eight(repeating: close.amount), count: vectors)
            times(out, close.rivals, frame, vectors)
        }
        if deal.isFull {
            showdowns(layout, frame, deal, isSame: true, pass, into: frame.value)
        }
    }

    private func batches(_ slots: [Int], _ body: (ArraySlice<Int>) -> Void) {
        for start in stride(from: 0, to: slots.count, by: 4) { body(slots[start..<min(start + 4, slots.count)]) }
    }

    private func rows(_ base: Row, _ slots: ArraySlice<Int>, _ width: Int, _ empty: Row) -> SIMD4<Int> {
        var rows = SIMD4(repeating: address(empty))
        for (i, slot) in slots.enumerated() { rows[i] = address(base + slot * width) }
        return rows
    }

    /// Multiplies by the chance that these rivals held something the hand can meet.
    func times(_ row: Row, _ slots: [Int], _ frame: Frame, _ vectors: Int) {
        for slot in slots {
            let met = frame.met + slot * frame.width
            for v in 0..<vectors { row[v] *= met[v] }
        }
    }

    /// How much rival weight each hand can meet at a node.
    func meetings(_ layout: Layout, _ frame: Frame, _ deal: Deal, _ p: Int, _ slot: Int) -> UnsafeMutablePointer<Float> {
        let mine = deal.hands[p], one = spare + 8 * frame.width
        spare.update(repeating: Eight(repeating: 1), count: mine.full)
        for o in layout.players where o != p {
            let source = layout.source(slot, o)
            meter.load(deal.hands[o], rows(frame.reach, [source], frame.width, blank), ranked: false)
            meter.meetings(mine, deal.rivals[p * players + o], vectors: mine.full, scale: Four(repeating: 1), into: SIMD4(address(one), address(waste), address(waste), address(waste)))
            for v in 0..<mine.full { spare[v] *= one[v] }
        }
        return floats(spare)
    }

    // MARK: Cards to come

    /// Adds up what the open leaves of a round are worth after the cards in `pick`, one row per leaf.
    func open(_ layout: Layout, _ frame: Frame, _ pick: Equilibrium.Pick, _ pass: Equilibrium.Pass, into rows: Row) {
        let p = pass.player, width = frame.width
        for (i, leaf) in layout.open[p].enumerated() where leaf.round >= 0 {
            let out = floats(rows + i * width)
            if layout.depth == 0 {
                let deal = game.next[pick.card]
                for (o, slot) in leaf.rivals { gather(frame.reach + slot * width, deal.hands[o], into: self.frame.reach + o * width) }
                play(game.layouts[leaf.round], deal, block: pick.card, pick, pass)
                scatter(self.frame.value + players * width, deal.hands[p], pass, into: out)
            } else if pass.best {
                for deal in pick.rivers { perfectRiver(game.layouts[leaf.round], frame, leaf.rivals[0].slot, deal, block: pick.card, pass, into: out) }
            } else {
                for deal in pick.rivers { river(game.layouts[leaf.round], frame, leaf.rivals[0].slot, deal, block: pick.card, pass, into: out) }
            }
        }
        if layout.open[p].contains(where: { $0.round < 0 }) {
            for deal in layout.depth == 0 ? pick.ends : pick.rivers { showdowns(layout, frame, deal, isSame: false, pass, into: rows) }
        }
    }

    private func gather(_ row: Row, _ hands: Deal.Hands, into out: Row) {
        let row = floats(row), out = floats(out)
        for k in 0..<hands.count { out[k] = row[Int(hands.from[k])] }
        for k in hands.count..<hands.width * 8 { out[k] = 0 }
    }

    private func scatter(_ row: Row, _ hands: Deal.Hands, _ pass: Equilibrium.Pass, into out: UnsafeMutablePointer<Float>) {
        let row = floats(row)
        for k in 0..<hands.count { out[Int(hands.from[k])] += row[k] }
        if pass.learn { return }
        for k in hands.width * 8..<hands.width * 8 + hands.tail { out[Int(hands.from[k])] += row[k] }
    }

    /// Showdowns on a full board. When the board is a later one (not `isSame`), hands are rearranged for it, and the results are
    /// added to one row per open leaf instead of being written to the node itself.
    private func showdowns(_ layout: Layout, _ frame: Frame, _ deal: Deal, isSame: Bool, _ pass: Equilibrium.Pass, into out: Row) {
        let p = pass.player, mine = deal.hands[p], width = frame.width
        let vectors = pass.learn ? mine.width : mine.full
        if players == 2 {
            let looks = layout.looks[p].prefix { $0.show >= 0 }, o = 1 - p
            for start in stride(from: 0, to: looks.count, by: 4) {
                let batch = looks[start..<min(start + 4, looks.count)]
                var source = SIMD4(repeating: address(blank)), show = SIMD4(repeating: address(waste))
                let fold = show
                var half = Four.zero, paid = Four.zero
                for (i, look) in batch.enumerated() {
                    gather(frame.reach + look.source * width, deal.hands[o], into: spare + i * width)
                    source[i] = address(spare + i * width)
                    show[i] = address(spare + (4 + i) * width)
                    (half[i], paid[i]) = (look.half, look.paid)
                }
                meter.load(deal.hands[o], source, ranked: true)
                meter.settle(mine, deal.rivals[p * 2 + o], vectors: vectors, half: half, paid: paid, lost: .zero, show: show, fold: fold)
                for (i, look) in batch.enumerated() { scatter(spare + (4 + i) * width, mine, pass, into: floats(out + look.open * width)) }
            }
            return
        }

        for o in layout.players where o != p {
            batches(layout.ranked[p][o]) { slots in
                var source = rows(frame.reach, slots, width, blank)
                if !isSame {
                    for (i, slot) in slots.enumerated() {
                        gather(frame.reach + slot * width, deal.hands[o], into: spare + i * width)
                        source[i] = address(spare + i * width)
                    }
                }
                meter.load(deal.hands[o], source, ranked: true)
                meter.ranks(mine, deal.rivals[p * players + o], vectors: vectors, all: rows(self.frame.all, slots, width, waste),
                            won: rows(self.frame.won, slots, width, waste), notLost: rows(self.frame.notLost, slots, width, waste))
            }
        }
        for show in layout.shows[p] {
            let row = isSame ? out + show.slot * width : spare
            share(show, vectors, into: row)
            if isSame { times(row, show.folded, frame, vectors) } else { scatter(row, mine, pass, into: floats(out + show.open * width)) }
        }
    }

    /// Three or more players: every pot goes to the best hand among the players in it, and ties share it. Rivals' hands are taken to
    /// be independent of each other. A hand that ties with k rivals gets 1 / (k + 1), which is the average of x to the k for x from 0
    /// to 1, so the expected share is the average over x of the product of (chance to win + x * chance to tie) over the rivals.
    private func share(_ show: Layout.Show, _ vectors: Int, into out: Row) {
        // Gauss-Legendre points: exact for up to three rivals, and for nine.
        let points: [(x: Float, weight: Float)] = show.rivals.count <= 3
            ? [(0.211324865, 0.5), (0.788675135, 0.5)]
            : [(0.046910077, 0.118463443), (0.230765345, 0.239314335), (0.5, 0.284444444), (0.769234655, 0.239314335), (0.953089923, 0.118463443)]
        let width = frame.width
        let rivals = show.rivals.map { (all: frame.all + $0 * width, won: frame.won + $0 * width, notLost: frame.notLost + $0 * width) }
        out.update(repeating: Eight(repeating: -show.paid), count: vectors)
        for rival in rivals { for v in 0..<vectors { out[v] *= rival.all[v] } }
        for pot in show.pots {
            for point in points {
                for v in 0..<vectors {
                    var part = Eight(repeating: pot.amount * point.weight)
                    for i in pot.inside { part *= rivals[i].won[v] + (rivals[i].notLost[v] - rivals[i].won[v]) * point.x }
                    for i in pot.outside { part *= rivals[i].all[v] }
                    out[v] += part
                }
            }
        }
    }

    // MARK: Shared river strategies

    /// Sorts the hands on a full board into buckets by how much of the rival's starting range they beat.
    func share(_ deal: Deal) {
        for p in 0..<2 {
            let o = 1 - p, theirs = deal.hands[o], row = floats(spare)
            for k in 0..<theirs.width * 8 { row[k] = 0 }
            for k in 0..<theirs.count {
                let high = Int(theirs.high[k])
                row[k] = game.ranges[o][high * (high - 1) / 2 + Int(theirs.low[k])]
            }
            meter.load(theirs, SIMD4(repeating: address(spare)), ranked: true)
            let mine = deal.hands[p], rival = deal.rivals[p * 2 + o], most = game.buckets - 1
            for k in 0..<mine.full * 8 where k < mine.count || (k >= mine.width * 8 && k < mine.width * 8 + mine.tail) {
                mine.bucket[k] = UInt16(min(most, Int(meter.share(k, rival) * Float(game.buckets))))
            }
        }
    }

    /// The river after a sampled turn, for two players. Hands in one bucket play alike, on every river that can follow the turn card,
    /// but each hand still gets its own exact value.
    private func river(_ layout: Layout, _ above: Frame, _ slot: Int, _ deal: Deal, block: Int, _ pass: Equilibrium.Pass, into out: UnsafeMutablePointer<Float>) {
        let p = pass.player, o = 1 - p, width = small.width, buckets = game.buckets
        let mine = deal.hands[p], theirs = deal.hands[o], rival = deal.rivals[p * 2 + o]
        let weights = floats(spare), value = floats(spare + frame.width)
        gather(above.reach + slot * above.width, theirs, into: spare)
        (spare + frame.width).update(repeating: .zero, count: mine.full)

        let start = block * game.blockSize[2]
        let table = (pass.learn ? game.regrets : game.sums)[2] + start, sums = game.sums[2] + start
        for player in 0..<2 { (small.reach + player * width).update(repeating: Eight(repeating: 1), count: width) }
        if pass.learn {
            // Four running totals per bucket, because neighbouring hands are often in the same one.
            shownSum.update(repeating: .zero, count: buckets)
            let tally = UnsafeMutableRawPointer(shownSum).assumingMemoryBound(to: Float.self), mass = floats(mass)
            for k in 0..<theirs.count { tally[4 * Int(theirs.bucket[k]) + k & 3] += weights[k] }
            for b in 0..<buckets { mass[b] = shownSum[b].sum() }
        }
        let mass = mass
        for act in layout.acts {
            let average = pass.learn && act.player == o ? sums + act.table : nil
            move(act, table + act.table, average, small, stride: width, width, weight: pass.weight, 0) { v, reach in reach * mass[v] }
        }

        let looks = layout.looks[p]
        for start in stride(from: 0, to: looks.count, by: 4) {
            let batch = looks[start..<min(start + 4, looks.count)]
            for b in 0..<buckets { (split[b], shown[b], met[b]) = (.zero, .zero, .zero) }
            for (i, look) in batch.enumerated() {
                let reach = floats(small.reach + look.source * width)
                for b in 0..<buckets { split[b][i] = reach[b] }
                if look.show >= 0 {
                    let own = floats(small.reach + look.showOwn * width)
                    for b in 0..<buckets {
                        shown[b][i] = look.half * own[b]
                        met[b][i] = look.paid * own[b]
                    }
                }
                if look.fold >= 0 {
                    let own = floats(small.reach + look.foldOwn * width)
                    for b in 0..<buckets { met[b][i] += look.lost * own[b] }
                }
            }
            meter.load(theirs, weights, split: split)
            shownSum.update(repeating: .zero, count: buckets)
            metSum.update(repeating: .zero, count: buckets)
            meter.settle(mine, rival, 0..<mine.count, shown: shown, met: met, shownSum: shownSum, metSum: metSum, value: value)
            if pass.learn {
                for (i, look) in batch.enumerated() {
                    let show = floats(look.show >= 0 ? small.value + look.show * width : waste)
                    let fold = floats(look.fold >= 0 ? small.value + look.fold * width : waste)
                    for b in 0..<buckets {
                        show[b] = look.half * shownSum[b][i] + look.paid * metSum[b][i]
                        fold[b] = look.lost * metSum[b][i]
                    }
                }
            } else {
                meter.settle(mine, rival, mine.width * 8..<mine.width * 8 + mine.tail, shown: shown, met: met, shownSum: shownSum, metSum: metSum, value: value)
            }
        }
        if pass.learn { up(layout, small, inside: width, all: width, block: block, pass) }
        scatter(spare + frame.width, mine, pass, into: out)
    }

    /// The same river when the learner picks the best move with every single hand, to measure how much the shared strategies give away.
    private func perfectRiver(_ layout: Layout, _ above: Frame, _ slot: Int, _ deal: Deal, block: Int, _ pass: Equilibrium.Pass, into out: UnsafeMutablePointer<Float>) {
        let p = pass.player, o = 1 - p, theirs = deal.hands[o]
        let table = game.sums[2] + block * game.blockSize[2]
        (small.reach + o * small.width).update(repeating: Eight(repeating: 1), count: small.width)
        for act in layout.acts where act.player == o {
            move(act, table + act.table, nil, small, stride: small.width, small.width, weight: 0, 0) { _, reach in reach }
        }
        gather(above.reach + slot * above.width, theirs, into: spare)
        let weights = floats(spare)
        for look in layout.looks[p] {
            let reach = floats(small.reach + look.source * small.width), row = floats(deep.reach + look.source * deep.width)
            for k in 0..<theirs.width * 8 { row[k] = k < theirs.count ? weights[k] * reach[Int(theirs.bucket[k])] : 0 }
        }
        ends(layout, deep, deal, pass)
        up(layout, deep, deal.hands[p], block: block, pass)
        scatter(deep.value + players * deep.width, deal.hands[p], pass, into: out)
    }
}
