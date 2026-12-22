/// Regrets above zero. Hands without any play every move equally often, thanks to the speck.
@inline(__always)
private func positive(_ x: Eight) -> Eight {
    let speck = Eight(repeating: 1e-12)
    return x.replacing(with: speck, where: x .< speck)
}

/// One core's working space, and the loops that run on it.
final class Walker {
    private unowned(unsafe) let game: Equilibrium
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
    /// Three or more players: what each hand meets, beats, and does not lose to, for every entry of `Layout.ranked`.
    private let all, won, notLost: Row
    /// Twelve rows of buckets.
    private let lanes: Row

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
        mass = arena.take(Eight.self, buckets / 8)
        let ranked = isMany ? game.layouts[0].ranked.map(\.count).max()! : 0
        all = arena.take(Eight.self, ranked * width)
        won = arena.take(Eight.self, ranked * width)
        notLost = arena.take(Eight.self, ranked * width)
        lanes = arena.take(Eight.self, 12 * buckets / 8)
    }

    // MARK: A betting round

    private func play(_ layout: Layout, _ deal: Deal, _ pick: Equilibrium.Pick, _ pass: Equilibrium.Pass) {
        let open = layout.open[pass.player], mine = deal.hands[pass.player]
        down(layout, frame, deal, block: pick.card, pass)
        ends(layout, frame, deal, pass)
        if !open.isEmpty, !deal.isFull {
            let width = frame.width, vectors = pass.learn ? mine.width : mine.full
            opened.update(repeating: .zero, count: open.count * width)
            self.open(layout, frame, pick, pass, into: opened)
            for (i, leaf) in open.enumerated() {
                let scale = Float(game.unseen.count - 1) / Float(pick.rivers.count * 44)
                let row = frame.value + leaf.slot * width, from = opened + i * width
                for v in 0..<vectors { row[v] = from[v] * scale }
            }
        }
        up(layout, frame, mine, block: pick.card, pass)
    }

    /// Follows everyone but the learner through the round: what each of them still holds after every move.
    func down(_ layout: Layout, _ frame: Frame, _ deal: Deal, block: Int, _ pass: Equilibrium.Pass) {
        let start = block * layout.blockSize
        let table = (pass.learn ? layout.regrets : layout.sums) + start, sums = layout.sums + start
        let slip = layout.depth == 0 ? Self.slip : 0
        for act in layout.acts where act.player != pass.player {
            let width = deal.hands[act.player].width
            let average = pass.learn && act.listener == pass.player ? sums + act.table : nil
            move(act, table + act.table, average, frame, stride: layout.strides[act.player], width, weight: pass.weight, slip) { _, reach in reach }
        }
    }

    /// One player's move at a node: splits what it holds over the moves, in proportion to its table.
    @inline(__always)
    private func move(_ act: Layout.Act, _ table: Row, _ sums: Row?, _ frame: Frame, stride: Int, _ width: Int, weight: Float, _ slip: Float,
                      mass: (Int, Eight) -> Eight) {
        let start = frame.reach + act.source * frame.width, out = frame.reach + act.child * frame.width, outStride = frame.width, count = act.count
        let keep = Eight(repeating: 1 - slip * Float(count)), slip = Eight(repeating: slip)
        let weight = Eight(repeating: weight), trace = Eight(repeating: Self.trace), one = Eight(repeating: 1)
        for v in 0..<width {
            var total = Eight.zero
            var from = table + v, to = out + v
            for _ in 0..<count {
                total += positive(from.pointee)
                from += stride
            }
            let inverse = one / total, reach = start[v]
            from = table + v
            if let sums {
                var sum = sums + v
                let due = (mass(v, reach) + trace) * weight
                for _ in 0..<count {
                    let share = positive(from.pointee) * inverse
                    sum.pointee += share * due
                    to.pointee = reach * (share * keep + slip)
                    from += stride
                    sum += stride
                    to += outStride
                }
            } else {
                for _ in 0..<count {
                    to.pointee = reach * (positive(from.pointee) * inverse * keep + slip)
                    from += stride
                    to += outStride
                }
            }
        }
    }

    /// Brings the values of the ends back to the start of the round, and lets the learner learn on the way.
    func up(_ layout: Layout, _ frame: Frame, _ mine: Deal.Hands, block: Int, _ pass: Equilibrium.Pass) {
        up(layout, frame, inside: mine.width, all: mine.full, block: block, pass)
    }

    private func up(_ layout: Layout, _ frame: Frame, inside: Int, all: Int, block: Int, _ pass: Equilibrium.Pass) {
        let table = (pass.learn ? layout.regrets : layout.sums) + block * layout.blockSize
        let stride = layout.strides[pass.player], width = frame.width
        for act in layout.acts.reversed() {
            let children = frame.value + act.child * width, out = frame.value + act.slot * width
            if act.player != pass.player {
                for v in 0..<(pass.learn ? inside : all) {
                    var child = children + v
                    var total = child.pointee
                    for _ in 1..<act.count {
                        child += width
                        total += child.pointee
                    }
                    out[v] = total
                }
                continue
            }
            let table = table + act.table
            if pass.learn {
                learn(act.count, table, stride, children, width, out, inside, pass)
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

    private func learn(_ count: Int, _ table: Row, _ stride: Int, _ children: Row, _ childStride: Int, _ out: Row, _ width: Int, _ pass: Equilibrium.Pass) {
        let above = Eight(repeating: pass.above), below = Eight(repeating: pass.below), zero = Eight.zero
        for v in 0..<width {
            var total = zero, sum = zero
            var regrets = table + v, child = children + v
            for _ in 0..<count {
                let share = positive(regrets.pointee)
                total += share
                sum += share * child.pointee
                regrets += stride
                child += childStride
            }
            let value = sum / total
            out[v] = value
            regrets = table + v
            child = children + v
            for _ in 0..<count {
                let regret = regrets.pointee
                regrets.pointee = regret * below.replacing(with: above, where: regret .> zero) + (child.pointee - value)
                regrets += stride
                child += childStride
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

        batches(layout.met[p]) { o, _, slots in
            meter.load(deal.hands[o], rows(frame.reach, slots, width, blank), ranked: false)
            meter.meetings(mine, deal.rivals[p * players + o], vectors: vectors, scale: Four(repeating: 1), into: rows(frame.met, slots, width, waste))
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

    /// Four rows at a time. Players share their lists of hands when there are three or more, so any four will do.
    private func batches(_ list: [(player: Int, slot: Int)], _ body: (Int, ArraySlice<Int>, [Int]) -> Void) {
        for start in stride(from: 0, to: list.count, by: 4) {
            let range = start..<min(start + 4, list.count)
            body(list[start].player, Array(list.indices)[range], list[range].map(\.slot))
        }
    }

    private func rows(_ base: Row, _ slots: some Collection<Int>, _ width: Int, _ empty: Row) -> SIMD4<Int> {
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
        let p = pass.player, width = frame.width, open = layout.open[p]
        if layout.depth == 0 {
            let deal = game.after(pick.card)
            for (i, leaf) in open.enumerated() where leaf.round >= 0 {
                enter(frame.reach + leaf.rival * width, deal, 1 - p, pick.card, into: self.frame.reach + (1 - p) * width)
                play(game.layouts[leaf.round], deal, pick, pass)
                leave(self.frame.value + players * width, deal, pick.card, pass, into: rows + i * width)
            }
        }
        let hasEnds = open.contains { $0.round < 0 }
        guard hasEnds || layout.depth == 1 else { return }
        for j in 0..<max(1, pick.rivers.count) {
            let deal = game.board(pick, j)
            if layout.depth == 1 {
                for (i, leaf) in open.enumerated() where leaf.round >= 0 {
                    let out = floats(rows + i * width), next = game.layouts[leaf.round], slot = leaf.rival
                    if pass.best {
                        perfectRiver(next, frame, slot, deal, block: pick.card, pass, into: out)
                    } else {
                        river(next, frame, slot, deal, block: pick.card, pass, into: out)
                    }
                }
            }
            if hasEnds { showdowns(layout, frame, deal, isSame: false, pass, into: rows) }
        }
    }

    /// Takes what a player holds past the next card. After a turn card everyone keeps the same list of hands.
    private func enter(_ row: Row, _ deal: Deal, _ player: Int, _ card: Int, into out: Row) {
        if deal.isFull { return gather(row, deal.hands[player], into: out) }
        out.update(from: row, count: deal.hands[player].width)
        clear(out, deal, player, card)
    }

    /// Takes the learner's values back to before the card.
    private func leave(_ row: Row, _ deal: Deal, _ card: Int, _ pass: Equilibrium.Pass, into out: Row) {
        if deal.isFull { return scatter(row, deal.hands[pass.player], pass, into: floats(out)) }
        clear(row, deal, pass.player, card)
        for v in 0..<(pass.learn ? deal.hands[pass.player].width : deal.hands[pass.player].full) { out[v] += row[v] }
    }

    /// Empties the hands that hold the card.
    private func clear(_ row: Row, _ deal: Deal, _ player: Int, _ card: Int) {
        let row = floats(row), place = deal.places + player * Combo.count, card = game.unseen[card]
        for other in 0..<52 where other != card {
            let high = max(card, other), at = place[high * (high - 1) / 2 + min(card, other)]
            if at != Deal.none { row[Int(at)] = 0 }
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

        batches(layout.ranked[p]) { o, places, slots in
            var source = rows(frame.reach, slots, width, blank)
            if !isSame {
                for (i, slot) in slots.enumerated() {
                    gather(frame.reach + slot * width, deal.hands[o], into: spare + i * width)
                    source[i] = address(spare + i * width)
                }
            }
            meter.load(deal.hands[o], source, ranked: true)
            meter.ranks(mine, deal.rivals[p * players + o], vectors: vectors, all: rows(all, places, width, waste),
                        won: rows(won, places, width, waste), notLost: rows(notLost, places, width, waste))
        }
        for show in layout.shows[p] {
            let row = isSame ? out + show.slot * width : spare, weight = spare + width
            share(show, width, vectors, into: row, weight)
            if isSame {
                times(row, show.folded, frame, vectors)
            } else {
                scatter(row, mine, pass, into: floats(out + show.open * width))
                scatter(weight, mine, pass, into: floats(out + (layout.open[p].count + show.open) * width))
            }
        }
    }

    /// Gauss-Legendre points: n of them average a product of up to 2n - 1 rivals exactly.
    private static let points: [[(x: Float, weight: Float)]] = [
        [(0.5, 1)],
        [(0.211324865, 0.5), (0.788675135, 0.5)],
        [(0.112701665, 0.277777778), (0.5, 0.444444444), (0.887298335, 0.277777778)],
        [(0.069431844, 0.173927423), (0.330009478, 0.326072577), (0.669990522, 0.326072577), (0.930568156, 0.173927423)],
        [(0.046910077, 0.118463443), (0.230765345, 0.239314335), (0.5, 0.284444444), (0.769234655, 0.239314335), (0.953089923, 0.118463443)],
    ]

    /// Three or more players: every pot goes to the best hand among the players in it, and ties share it. Rivals' hands are taken to
    /// be independent of each other. A hand that ties with k rivals gets 1 / (k + 1), which is the average of x to the k for x from 0
    /// to 1, so the expected share is the average over x of the product of (chance to win + x * chance to tie) over the rivals.
    /// `weight` gets the chance that the rivals held anything at all.
    private func share(_ show: Layout.Show, _ width: Int, _ vectors: Int, into out: Row, _ weight: Row) {
        let rivals = show.rivals.map { (all: all + $0 * width, won: won + $0 * width, notLost: notLost + $0 * width) }
        weight.update(repeating: Eight(repeating: 1), count: vectors)
        for rival in rivals { for v in 0..<vectors { weight[v] *= rival.all[v] } }
        for v in 0..<vectors { out[v] = weight[v] * -show.paid }
        for pot in show.pots {
            for point in Self.points[pot.inside.count / 2] {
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

    /// The river after a sampled turn, for two players. Hands in one bucket play alike, on every river that can follow the turn card,
    /// but each hand still gets its own exact value.
    private func river(_ layout: Layout, _ above: Frame, _ slot: Int, _ deal: Deal, block: Int, _ pass: Equilibrium.Pass,
                       into out: UnsafeMutablePointer<Float>) {
        let p = pass.player, o = 1 - p, width = small.width, buckets = game.buckets
        let mine = deal.hands[p], theirs = deal.hands[o], rival = deal.rivals[p * 2 + o]
        let weights = floats(spare), value = floats(spare + frame.width)
        gather(above.reach + slot * above.width, theirs, into: spare)
        (spare + frame.width).update(repeating: .zero, count: mine.full)

        let start = block * layout.blockSize
        let table = (pass.learn ? layout.regrets : layout.sums) + start, sums = layout.sums + start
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
            var half = Four.zero, paid = Four.zero, lost = Four.zero
            for i in 0..<4 {
                let reach = lanes + i * width, showing = lanes + (4 + i) * width, meeting = lanes + (8 + i) * width
                guard i < batch.count else {
                    for v in 0..<width { (reach[v], showing[v], meeting[v]) = (.zero, .zero, .zero) }
                    continue
                }
                let look = batch[start + i]
                (half[i], paid[i], lost[i]) = (look.show < 0 ? 0 : look.half, look.show < 0 ? 0 : look.paid, look.fold < 0 ? 0 : look.lost)
                let source = small.reach + look.source * width, show = small.reach + look.showOwn * width, fold = small.reach + look.foldOwn * width
                for v in 0..<width {
                    reach[v] = source[v]
                    showing[v] = show[v] * half[i]
                    meeting[v] = show[v] * paid[i] + fold[v] * lost[i]
                }
            }
            braid(lanes, width: width, into: split)
            braid(lanes + 4 * width, width: width, into: shown)
            braid(lanes + 8 * width, width: width, into: met)
            meter.load(theirs, weights, split: split)
            shownSum.update(repeating: .zero, count: buckets)
            metSum.update(repeating: .zero, count: buckets)
            meter.settle(mine, rival, 0..<mine.count, shown: shown, met: met, shownSum: shownSum, metSum: metSum, value: value)
            if pass.learn {
                unbraid(shownSum, width: width, into: lanes)
                unbraid(metSum, width: width, into: lanes + 4 * width)
                for (i, look) in batch.enumerated() {
                    let showing = lanes + i * width, meeting = lanes + (4 + i) * width
                    if look.show >= 0 {
                        let out = small.value + look.show * width
                        for v in 0..<width { out[v] = showing[v] * half[i] + meeting[v] * paid[i] }
                    }
                    if look.fold >= 0 {
                        let out = small.value + look.fold * width
                        for v in 0..<width { out[v] = meeting[v] * lost[i] }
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
        let table = layout.sums + block * layout.blockSize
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
