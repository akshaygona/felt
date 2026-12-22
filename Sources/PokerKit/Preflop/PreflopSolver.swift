import Foundation

enum PreflopSolver {
    /// Discounted counterfactual regret minimisation over the 169 starting hands, for all seats at once.
    /// The same spot always gives the same answer.
    static func solve(_ spot: Spot, effort: Effort) -> RoundSolution {
        let tree = PreflopTree(spot)
        let training = Training(tree, spot)
        if getenv("TREE") != nil { print("nodes \(tree.nodes.count) edges \(tree.edges.count) leaves \(tree.leaves.count) kinds \(tree.extras.count) depth \(tree.depth) shown \(tree.edges.count { $0.isShown })") }
        for round in 1...(effort == .quick ? 120 : 240) where !Task.isCancelled { training.improve(round) }
        let answer = training.answer()
        return RoundSolution(isEstimate: spot.start.alive.count > 2) { answer.node($0) }
    }
}

/// The finished strategy.
private struct Solved {
    let tree: PreflopTree
    /// 169 numbers for every edge.
    let frequency: [Float]
    let ev: [Float]

    func node(_ path: [Move]) -> NodeStrategy? {
        var index: Int32 = 0
        for move in path {
            guard index >= 0, let edge = edges(index).first(where: { tree.edges[$0].move == move }) else { return nil }
            index = tree.edges[edge].child
        }
        guard index >= 0 else { return nil }
        func spread(_ values: [Float]) -> [[Float]] {
            edges(index).map { edge in Combo.all.indices.map { values[edge * 169 + Self.square[$0]] } }
        }
        return NodeStrategy(seat: Int(tree.nodes[Int(index)].seat), moves: edges(index).map { tree.edges[$0].move },
                            frequency: spread(frequency), ev: spread(ev))
    }

    private func edges(_ node: Int32) -> Range<Int> {
        let node = tree.nodes[Int(node)]
        return Int(node.firstEdge)..<Int(node.firstEdge + node.edgeCount)
    }

    private static let square = Combo.all.map(\.handClass.index)
}

private typealias Wide = SIMD16<Float>
/// This many `Wide`s hold one number for each of the 169 starting hands. The last seven lanes are padding.
private let wides = 11
private let tiny = Wide(repeating: 1e-30)
private typealias Hands = UnsafeMutablePointer<Wide>

/// What the table knows about one seat on the current line, by the hand of whoever is asking.
private struct SeatRange {
    /// How often this seat plays its way here with each hand of its own.
    var reach: UnsafePointer<Wide>
    /// How likely that is when you hold each hand, because your cards are not in its range.
    var chance: UnsafePointer<Wide>
    /// The same, counting only the part of the range you beat all-in.
    var win: UnsafePointer<Wide>
}

private struct Arena {
    let base: Hands
    var used = 0
    mutating func take(_ count: Int = 1) -> Hands {
        defer { used += count * wides }
        return base + used
    }
}

private final class Training: @unchecked Sendable {
    /// Everyone slips this often, mostly towards moves that lose little. It never changes a chart by itself, but it
    /// means every line is reached by a sensible range, so the replies to a limp or a wild raise are trained too.
    private static let slip: Float = 0.01

    private let tree: PreflopTree
    private let seats: Int
    private let regret: Hands
    private let total: Hands
    private let extras: Hands
    private let start: [Hands]
    private let bigBlind: Float
    private let arenaSize: Int
    private var arenas: [Hands] = []
    private let lock = NSLock()

    // Set for each pass.
    private var gainKept: Float = 0
    private var totalKept: Float = 0
    private var isFinal = false

    init(_ tree: PreflopTree, _ spot: Spot) {
        self.tree = tree
        seats = spot.start.seatCount
        bigBlind = Float(spot.start.bigBlind)
        regret = Self.hands(tree.edges.count)
        total = Self.hands(tree.edges.count)
        extras = Self.hands(tree.extras.count)
        for (i, extra) in tree.extras.enumerated() { Self.store(extra, in: extras + i * wides) }
        arenaSize = (tree.depth + 2) * (8 + 5 * (2 + spot.start.seatCount))
        start = spot.ranges.map { range in
            let place = Self.hands(3)
            let weights = range.combos > 0 ? range.grid : [Float](repeating: 1, count: 169)
            Self.store(weights, in: place)
            spread(place, into: place + wides)
            multiply(place, into: place + 2 * wides)
            return place
        }
    }

    deinit { for memory in [regret, total, extras] + start + arenas { memory.deallocate() } }

    private static func hands(_ count: Int) -> Hands {
        let memory = Hands.allocate(capacity: max(count, 1) * wides)
        memory.initialize(repeating: .zero, count: max(count, 1) * wides)
        return memory
    }

    private static func store(_ values: [Float], in place: Hands) {
        for (i, value) in values.enumerated() { place[i >> 4][i & 15] = value }
    }

    // MARK: Passes over the tree

    func improve(_ round: Int) {
        let t = Float(round - 1)
        gainKept = pow(t, 1.5) / (pow(t, 1.5) + 1)
        totalKept = pow(t / (t + 1), 2)
        pass()
    }

    /// Averages the strategy over all rounds, drops noise, and works out what every move is worth against it.
    func answer() -> Solved {
        for node in tree.nodes {
            let edges = Int(node.firstEdge)..<Int(node.firstEdge + node.edgeCount)
            for i in 0..<169 {
                func value(_ edge: Int) -> Float { total[edge * wides + i >> 4][i & 15] }
                let sum = edges.reduce(Float(0)) { $0 + value($1) }
                var kept = edges.map { sum > 0 ? value($0) / sum : $0 == edges.lowerBound ? 1 : 0 }
                kept = kept.map { $0 < 0.03 ? 0 : $0 }
                let rest = kept.reduce(0, +)
                for (k, edge) in edges.enumerated() { total[edge * wides + i >> 4][i & 15] = kept[k] / rest }
            }
        }
        isFinal = true
        pass()
        func flat(_ values: Hands) -> [Float] {
            (0..<tree.edges.count).flatMap { edge in (0..<169).map { values[edge * wides + $0 >> 4][$0 & 15] } }
        }
        return Solved(tree: tree, frequency: flat(total), ev: flat(regret))
    }

    private func pass() {
        guard !tree.nodes.isEmpty else { return }
        var arena = borrow()
        let table = arena.take(4)
        let ranges = UnsafeMutableRawPointer(table).bindMemory(to: SeatRange.self, capacity: seats)
        let all = arena.take(), out = arena.take(seats)
        for i in 0..<wides { all[i] = Wide(repeating: 1) }
        for seat in 0..<seats {
            let place = start[seat]
            ranges[seat] = SeatRange(reach: place, chance: place + wides, win: place + 2 * wides)
            for i in 0..<wides { all[i] *= place[wides + i] }
        }
        tree.nodes.withUnsafeBufferPointer { nodes in
            tree.edges.withUnsafeBufferPointer { edges in
                visit(nodes.baseAddress!, edges.baseAddress!, 0, ranges, all, out, &arena)
            }
        }
        giveBack(arena)
    }

    private func borrow() -> Arena {
        lock.withLock { Arena(base: arenas.popLast() ?? Self.hands(arenaSize)) }
    }

    private func giveBack(_ arena: Arena) { lock.withLock { arenas.append(arena.base) } }

    /// Plays one node for all hands at once. `all` is how likely this line is for each hand you may hold, counting every seat.
    /// Writes what the hand is worth, times that likelihood, for every seat in `waiting`.
    private func visit(_ nodes: UnsafePointer<PreflopTree.Node>, _ edges: UnsafePointer<PreflopTree.Edge>, _ index: Int,
                       _ ranges: UnsafeMutablePointer<SeatRange>, _ all: UnsafePointer<Wide>, _ out: Hands, _ arena: inout Arena) {
        let node = nodes[index], count = Int(node.edgeCount), first = Int(node.firstEdge), me = Int(node.seat)
        let mark = arena.used
        defer { arena.used = mark }
        let others = arena.take(), play = arena.take(count), reach = arena.take(count), worth = arena.take(count * seats)
        for i in 0..<wides { others[i] = all[i] / ranges[me].chance[i] }
        choose(first, count, others, ranges[me].reach, play, reach)

        if node.size > 600 {
            nonisolated(unsafe) let nodes = nodes, edges = edges, ranges = ranges, others = others, reach = reach, worth = worth
            DispatchQueue.concurrentPerform(iterations: count) { k in
                var own = borrow()
                follow(nodes, edges, node, k, ranges, others, reach, worth, &own)
                giveBack(own)
            }
        } else {
            for k in 0..<count { follow(nodes, edges, node, k, ranges, others, reach, worth, &arena) }
        }

        let average = arena.take()
        for i in 0..<wides { average[i] = .zero }
        for k in 0..<count {
            let mine = worth + (k * seats + me) * wides, play = play + k * wides
            if edges[first + k].move == .fold { for i in 0..<wides { mine[i] = others[i] * -node.paid } }
            for i in 0..<wides { average[i].addProduct(play[i], mine[i]) }
        }
        for k in 0..<count {
            let mine = worth + (k * seats + me) * wides, play = play + k * wides
            let regret = regret + (first + k) * wides, total = total + (first + k) * wides, own = ranges[me].reach
            if isFinal {
                for i in 0..<wides { regret[i] = mine[i] / others[i] + node.paid }
            } else {
                for i in 0..<wides {
                    let old = regret[i]
                    let kept = old.replacing(with: old * gainKept, where: old .> 0).replacing(with: old * 0.5, where: old .<= 0)
                    regret[i] = kept + (mine[i] - average[i])
                    total[i] = (total[i] * totalKept).addingProduct(own[i], play[i])
                }
            }
        }
        var waiting = node.waiting
        while waiting != 0 {
            let seat = waiting.trailingZeroBitCount
            waiting &= waiting - 1
            let result = out + seat * wides
            if seat == me { for i in 0..<wides { result[i] = average[i] }; continue }
            for i in 0..<wides { result[i] = worth[seat * wides + i] }
            for k in 1..<max(count, 1) { for i in 0..<wides { result[i] += worth[(k * seats + seat) * wides + i] } }
        }
    }

    /// Goes on along edge `k` of `node`.
    private func follow(_ nodes: UnsafePointer<PreflopTree.Node>, _ edges: UnsafePointer<PreflopTree.Edge>, _ node: PreflopTree.Node,
                        _ k: Int, _ ranges: UnsafeMutablePointer<SeatRange>, _ others: Hands, _ reach: Hands, _ worth: Hands, _ arena: inout Arena) {
        let mark = arena.used
        defer { arena.used = mark }
        let edge = edges[Int(node.firstEdge) + k], me = Int(node.seat)
        let next = UnsafeMutableRawPointer(arena.take(4)).bindMemory(to: SeatRange.self, capacity: seats)
        next.update(from: ranges, count: seats)
        let chance = arena.take(), win = arena.take(), all = arena.take(), out = worth + k * seats * wides
        spread(reach + k * wides, into: chance)
        // The floor only matters many slips deep, where the product would vanish.
        for i in 0..<wides { all[i] = pointwiseMax(others[i] * chance[i], tiny) }
        next[me] = SeatRange(reach: reach + k * wides, chance: chance, win: win)
        if edge.isShown { multiply(reach + k * wides, into: win) }
        if edge.child >= 0 {
            visit(nodes, edges, Int(edge.child), next, all, out, &arena)
        } else {
            settle(tree.leaves[Int(~edge.child)], next, all, wanted: node.waiting | 1 << node.seat, out, &arena)
        }
    }

    /// Regret matching. `play` is the strategy, `reach` how often each hand gets past this node with each move, slips included.
    private func choose(_ first: Int, _ count: Int, _ others: Hands, _ own: UnsafePointer<Wide>, _ play: Hands, _ reach: Hands) {
        let regret = regret + first * wides, total = total + first * wides
        for i in 0..<wides {
            var sum = Wide.zero, slips = Wide.zero
            // Losing half a big blind makes a slip sixteen times rarer, and losing two or more 625 times.
            let scale = 1 / (others[i] * bigBlind)
            for k in 0..<count {
                let old = regret[k * wides + i]
                let value = isFinal ? total[k * wides + i] : pointwiseMax(old, .zero) + 1e-30
                play[k * wides + i] = value
                sum += value
                let loss = 1 + pointwiseMin(pointwiseMax(old * -scale, .zero), Wide(repeating: 4)), square = loss * loss
                let slip = Self.slip / (square * square)
                reach[k * wides + i] = slip
                slips += slip
            }
            let each = 1 / sum, rest = own[i] / (1 + slips)
            for k in 0..<count {
                play[k * wides + i] *= each
                reach[k * wides + i] = (play[k * wides + i] + reach[k * wides + i]) * rest
            }
        }
    }

    /// Splits the money when the betting is over.
    private func settle(_ leaf: PreflopTree.Leaf, _ ranges: UnsafeMutablePointer<SeatRange>, _ all: Hands, wanted: UInt16, _ out: Hands, _ arena: inout Arena) {
        let mark = arena.used
        defer { arena.used = mark }
        let stakes = Int(leaf.firstStake)..<Int(leaf.firstStake + leaf.stakeCount)
        let share = arena.take()
        for s in stakes where wanted >> tree.stakes[s].seat & 1 == 1 {
            let result = out + Int(tree.stakes[s].seat) * wides
            for i in 0..<wides { result[i] = Wide(repeating: -tree.stakes[s].paid) }
        }
        for p in Int(leaf.firstPot)..<Int(leaf.firstPot + leaf.potCount) {
            let pot = tree.pots[p], players = pot.seats.nonzeroBitCount
            // Extra shares are measured against the average extra of the others, and multiway equities are scaled to one pot.
            var extraSum: Float = 0, scale: Float = 1
            func extra(_ stake: PreflopTree.Stake) -> Float {
                pot.isLive ? mean(extras + Int(stake.extra) * wides, ranges[Int(stake.seat)].reach) : 0
            }
            if players > 1 { for s in stakes where pot.seats >> tree.stakes[s].seat & 1 == 1 { extraSum += extra(tree.stakes[s]) } }
            if players > 2 {
                var sum: Float = 0
                for s in stakes where pot.seats >> tree.stakes[s].seat & 1 == 1 {
                    equity(Int(tree.stakes[s].seat), pot.seats, ranges, into: share)
                    sum += mean(share, ranges[Int(tree.stakes[s].seat)].reach)
                }
                scale = 1 / sum
            }
            for s in stakes where (pot.seats & wanted) >> tree.stakes[s].seat & 1 == 1 {
                let stake = tree.stakes[s], result = out + Int(stake.seat) * wides
                if players == 1 { for i in 0..<wides { result[i] += pot.amount }; continue }
                equity(Int(stake.seat), pot.seats, ranges, into: share)
                if pot.isLive {
                    let shift = (extraSum - extra(stake)) / Float(players - 1), extras = extras + Int(stake.extra) * wides
                    for i in 0..<wides { result[i] += pointwiseMax(share[i] * scale + extras[i] - shift, .zero) * pot.amount }
                } else {
                    for i in 0..<wides { result[i] += share[i] * (scale * pot.amount) }
                }
            }
        }
        for s in stakes where wanted >> tree.stakes[s].seat & 1 == 1 {
            let seat = Int(tree.stakes[s].seat), result = out + seat * wides, chance = ranges[seat].chance
            for i in 0..<wides { result[i] *= all[i] / chance[i] }
        }
    }

    /// All-in equity of each hand of `seat` against the ranges of the other `seats`. Against one it is exact. Against
    /// several, each opponent is as strong as the odds of beating it alone, and the chance to win is one strength out of the sum.
    private func equity(_ seat: Int, _ seats: UInt16, _ ranges: UnsafeMutablePointer<SeatRange>, into share: Hands) {
        for i in 0..<wides { share[i] = Wide(repeating: 1) }
        var rest = seats & ~(1 << seat)
        while rest != 0 {
            let other = ranges[rest.trailingZeroBitCount]
            rest &= rest - 1
            for i in 0..<wides { share[i] += (other.chance[i] - other.win[i]) / (other.win[i] + 1e-30) }
        }
        for i in 0..<wides { share[i] = 1 / share[i] }
    }
}

// MARK: Sums over all 169 hands

/// The average of `values` over a range.
private func mean(_ values: UnsafePointer<Wide>, _ reach: UnsafePointer<Wide>) -> Float {
    var sum = Wide.zero, weight = Wide.zero
    for i in 0..<wides {
        let w = reach[i] * tables.combos[i]
        sum.addProduct(w, values[i])
        weight += w
    }
    return add(sum) / add(weight)
}

private func add(_ x: Wide) -> Float {
    let half = x.lowHalf + x.highHalf, quarter = half.lowHalf + half.highHalf, two = quarter.lowHalf + quarter.highHalf
    return two[0] + two[1]
}

/// How likely a range is next to each hand. The cards of a hand take 51 combos each out of the deck, so this only needs
/// the weight of each rank, not a 169 by 169 table.
private func spread(_ reach: UnsafePointer<Wide>, into chance: Hands) {
    let from = UnsafeRawPointer(reach), to = UnsafeMutableRawPointer(chance)
    var ranks = Wide.zero
    for row in 0..<13 {
        let x = from.loadUnaligned(fromByteOffset: row * 52, as: Wide.self) * tables.perCard[row]
        ranks += x
        ranks[row] += add(x)
    }
    let everything = 2 * add(ranks)
    for row in 0..<13 {
        let own = from.loadUnaligned(fromByteOffset: row * 52, as: Wide.self)
        to.storeBytes(of: (own + (everything - ranks[row]) - ranks) * (1 / 1225), toByteOffset: row * 52, as: Wide.self)
    }
    // Padding must stay harmless in products and divisions.
    chance[wides - 1].highHalf = SIMD8(repeating: 1)
    chance[wides - 1][7] = 1
}

/// How much of a range each hand beats all-in.
private func multiply(_ reach: UnsafePointer<Wide>, into win: Hands) {
    // In two parts, so that the running totals stay in registers.
    let numbers = UnsafeRawPointer(reach).assumingMemoryBound(to: Float.self)
    var (a, b, c, d, e, f) = (Wide.zero, Wide.zero, Wide.zero, Wide.zero, Wide.zero, Wide.zero)
    for hand in 0..<169 {
        let x = numbers[hand], beaten = tables.beaten + hand * wides
        a.addProduct(beaten[0], x); b.addProduct(beaten[1], x); c.addProduct(beaten[2], x)
        d.addProduct(beaten[3], x); e.addProduct(beaten[4], x); f.addProduct(beaten[5], x)
    }
    (win[0], win[1], win[2], win[3], win[4], win[5]) = (a, b, c, d, e, f)
    (a, b, c, d, e) = (Wide.zero, Wide.zero, Wide.zero, Wide.zero, Wide.zero)
    for hand in 0..<169 {
        let x = numbers[hand], beaten = tables.beaten + hand * wides
        a.addProduct(beaten[6], x); b.addProduct(beaten[7], x); c.addProduct(beaten[8], x)
        d.addProduct(beaten[9], x); e.addProduct(beaten[10], x)
    }
    (win[6], win[7], win[8], win[9], win[10]) = (a, b, c, d, e)
}

private struct Tables: @unchecked Sendable {
    /// Combos in each square.
    let combos: Hands
    /// `beaten[b][a]`: how likely an opponent holds `b` when you hold `a`, times your equity against it.
    let beaten: Hands
    /// Combos of each square that contain one given card, by row. Pairs count half because they sit in their row and their column.
    let perCard: [Wide]
}

/// Made once and kept.
private let tables: Tables = {
    let combos = Hands.allocate(capacity: wides), beaten = Hands.allocate(capacity: 169 * wides)
    combos.initialize(repeating: .zero, count: wides)
    beaten.initialize(repeating: .zero, count: 169 * wides)
    for hand in HandClass.all {
        combos[hand.index >> 4][hand.index & 15] = Float(hand.combos.count)
        for mine in 0..<169 {
            beaten[hand.index * wides + mine >> 4][mine & 15] = ClassEquity.chance[mine * 169 + hand.index] * ClassEquity.share[mine * 169 + hand.index]
        }
    }
    let perCard = (0..<13).map { row in
        var result = Wide.zero
        for column in 0..<13 { result[column] = row == column ? 1.5 : row < column ? 1 : 3 }
        return result
    }
    return Tables(combos: combos, beaten: beaten, perCard: perCard)
}()
