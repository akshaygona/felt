import Foundation

enum PreflopSolver {
    /// Discounted counterfactual regret minimisation over the 169 starting hands, for all seats at once.
    /// The same spot always gives the same answer.
    static func solve(_ spot: Spot, effort: Effort) -> RoundSolution {
        let tree = PreflopTree(spot), training = Training(tree, spot)
        // A cancelled answer is still used to guess what everyone holds, so it gets a few rounds too.
        for round in 1...rounds(nodes: tree.nodes.count, effort) where round <= 5 || !Task.isCancelled { training.improve(round) }
        training.finish()
        return RoundSolution(isEstimate: spot.start.alive.count > 2) { training.node($0) }
    }

    /// Full tables have big trees, and there an answer in time is worth more than the last bit of precision.
    static func rounds(nodes: Int, _ effort: Effort) -> Int { max(10, min(400, 1_000_000 / max(1, nodes)) / (effort == .quick ? 2 : 1)) }
}

extension Training {
    /// The strategy after these moves, for all 1,326 combos.
    fileprivate func node(_ path: [Move]) -> NodeStrategy? {
        var index: Int32 = 0
        for move in path {
            guard index >= 0, let edge = edgeRange(index).first(where: { tree.edges[$0].move == move }) else { return nil }
            index = tree.edges[edge].child
        }
        guard index >= 0, index < tree.nodes.count else { return nil }
        let edges = edgeRange(index)
        let worth = edges.map { edge in (0..<169).map { ev(edge, $0) } }
        var often = edges.map { edge in (0..<169).map { frequency(edge, $0) } }
        // Somebody really called here. People call more than they should, mostly with hands that lose little by it, and
        // whoever guesses their cards from this answer needs to know.
        if let called = edges.firstIndex(where: { tree.edges[$0].isPlanned && tree.edges[$0].move == .call }).map({ $0 - edges.lowerBound }) {
            for i in 0..<169 {
                let loss = 1 + 2 * (worth.map { $0[i] }.max()! - worth[called][i]) / bigBlind, slip = 0.08 / (loss * loss * loss * loss)
                for k in often.indices { often[k][i] = often[k][i] * (1 - slip) + (k == called ? slip : 0) }
            }
        }
        func combos(_ values: [Float]) -> [Float] { Self.square.map { values[$0] } }
        return NodeStrategy(seat: Int(tree.nodes[Int(index)].seat), moves: edges.map { tree.edges[$0].move },
                            frequency: often.map(combos), ev: worth.map(combos))
    }

    private func edgeRange(_ node: Int32) -> Range<Int> {
        let node = tree.nodes[Int(node)]
        return Int(node.firstEdge)..<Int(node.firstEdge + node.edgeCount)
    }

    private static let square = Combo.all.map(\.handClass.index)
}

private typealias Wide = SIMD16<Float>
/// This many `Wide`s hold one number for each of the 169 starting hands. The last seven lanes are padding.
private let wides = 11
private typealias Hands = UnsafeMutablePointer<Wide>

/// What the table knows about one seat on the current line.
private struct Standing {
    /// How often it plays its way here with each hand of its own, slips included.
    var reach: UnsafePointer<Wide>
    /// The same without the hands that are too rare to matter to the others.
    var range: UnsafePointer<Wide>
    /// How likely `range` is when you hold each hand, because your cards are not in it.
    var chance: UnsafePointer<Wide>
    /// How likely it is, counting only the part of `range` you beat all-in.
    var win: UnsafePointer<Wide>
}

/// Scratch memory that is handed out and given back in order.
private struct Shelf {
    let base: Hands
    var used = 0
    mutating func take(_ count: Int = 1) -> Hands {
        defer { used += count * wides }
        return base + used
    }
}

private final class Training: @unchecked Sendable {
    let tree: PreflopTree
    private let seats: Int
    fileprivate let bigBlind: Float
    private let regret: Hands
    private let total: Hands
    /// How likely each node was, added up over the rounds with the fading of the gains (x) and of the losses (y).
    private let weight: UnsafeMutablePointer<SIMD2<Float>>
    private let start: [Hands]
    private let nodes: UnsafeMutablePointer<PreflopTree.Node>
    private let edges: UnsafeMutablePointer<PreflopTree.Edge>
    private let leaves: UnsafeMutablePointer<PreflopTree.Leaf>
    private let pots: UnsafeMutablePointer<PreflopTree.Pot>
    private let stakes: UnsafeMutablePointer<PreflopTree.Stake>
    private let shelfSize: Int
    private var shelves: [Hands] = []
    private let lock = NSLock()

    init(_ tree: PreflopTree, _ spot: Spot) {
        self.tree = tree
        seats = spot.start.seatCount
        bigBlind = Float(spot.start.bigBlind)
        regret = Self.hands(tree.edges.count)
        total = Self.hands(tree.edges.count)
        weight = .allocate(capacity: max(tree.nodes.count, 1))
        weight.initialize(repeating: .zero, count: tree.nodes.count)
        func copy<T>(_ array: [T]) -> UnsafeMutablePointer<T> {
            let memory = UnsafeMutablePointer<T>.allocate(capacity: max(array.count, 1))
            memory.initialize(from: array, count: array.count)
            return memory
        }
        nodes = copy(tree.nodes); edges = copy(tree.edges); leaves = copy(tree.leaves); pots = copy(tree.pots); stakes = copy(tree.stakes)
        shelfSize = (tree.depth + 2) * (12 + spot.start.seatCount + 5 * (2 + spot.start.seatCount))
        start = spot.ranges.map { range in
            let place = Self.hands(3)
            store(range.combos > 0 ? range.grid : [Float](repeating: 1, count: 169), in: place)
            spread(place, into: place + wides)
            multiply(place, into: place + 2 * wides)
            return place
        }
    }

    deinit {
        for memory in [regret, total] + start + shelves { memory.deallocate() }
        edges.deinitialize(count: tree.edges.count)
        weight.deallocate(); nodes.deallocate(); edges.deallocate(); leaves.deallocate(); pots.deallocate(); stakes.deallocate()
    }

    private static func hands(_ count: Int) -> Hands {
        let memory = Hands.allocate(capacity: max(count, 1) * wides)
        memory.initialize(repeating: .zero, count: max(count, 1) * wides)
        return memory
    }

    func frequency(_ edge: Int, _ square: Int) -> Float { total[edge * wides + square >> 4][square & 15] }
    func ev(_ edge: Int, _ square: Int) -> Float { regret[edge * wides + square >> 4][square & 15] }

    /// Regrets and strategies of early rounds fade, because they were answers to bad opponents. Losses fade fastest, so
    /// that a move which only looked bad at first gets another chance.
    func improve(_ round: Int) {
        let t = Float(round - 1), kept = t / Float(round)
        run(Pass(self, round: Float(round), gainKept: t * t.squareRoot() / (t * t.squareRoot() + 1), totalKept: kept * kept))
    }

    /// Turns the sum of all rounds into frequencies, and works out what every move is worth against them when you play
    /// the rest of the hand well. The sum still holds old mistakes, so moves that turn out clearly worse are dropped.
    func finish() {
        for node in tree.nodes {
            let edges = Int(node.firstEdge)..<Int(node.firstEdge + node.edgeCount)
            for i in 0..<wides {
                // The tiny part makes hands that never get here fold.
                total[edges.lowerBound * wides + i] += 1e-30
                normalise(edges, i)
                for edge in edges { total[edge * wides + i].replace(with: 0, where: total[edge * wides + i] .< 0.03) }
                normalise(edges, i)
            }
        }
        run(Pass(self, round: 0, gainKept: 0, totalKept: 0, isFinal: true))
        for node in tree.nodes {
            let edges = Int(node.firstEdge)..<Int(node.firstEdge + node.edgeCount)
            for i in 0..<wides {
                let best = edges.reduce(Wide(repeating: -.infinity)) { pointwiseMax($0, regret[$1 * wides + i]) }
                for edge in edges {
                    let worth = regret[edge * wides + i], often = total[edge * wides + i]
                    // The tiny part is for hands that never made a good move: they get the best one.
                    total[edge * wides + i] = often.replacing(with: 0, where: worth .< best - bigBlind / 20)
                        .replacing(with: often + 1e-30, where: worth .== best)
                }
                normalise(edges, i)
            }
        }
        for shelf in shelves { shelf.deallocate() }
        shelves = []
    }

    private func normalise(_ edges: Range<Int>, _ i: Int) {
        let sum = edges.reduce(Wide.zero) { $0 + total[$1 * wides + i] }
        for edge in edges { total[edge * wides + i] /= sum }
    }

    private func run(_ pass: Pass) {
        guard !tree.nodes.isEmpty else { return }
        var shelf = borrow()
        let table = shelf.seats(seats), all = shelf.take(), out = shelf.take(seats)
        for i in 0..<wides { all[i] = Wide(repeating: 1) }
        for seat in 0..<seats {
            let place = start[seat]
            table[seat] = Standing(reach: place, range: place, chance: place + wides, win: place + 2 * wides)
            for i in 0..<wides { all[i] *= place[wides + i] }
        }
        pass.visit(0, table, all, out, &shelf)
        giveBack(shelf)
    }

    fileprivate func borrow() -> Shelf { lock.withLock { Shelf(base: shelves.popLast() ?? Self.hands(shelfSize)) } }
    fileprivate func giveBack(_ shelf: Shelf) { lock.withLock { shelves.append(shelf.base) } }

    /// One walk through the whole tree, for all hands of all seats at once.
    private struct Pass: @unchecked Sendable {
        /// Everyone slips this often, mostly towards moves that lose little. It never changes a chart by itself, but it
        /// means every line is reached by a sensible range, so the replies to a limp or a wild raise are trained too.
        private static let slip: Float = 0.01

        private unowned(unsafe) let training: Training
        private let count: Int
        private let bigBlind: Float
        private let regret: Hands, total: Hands
        private let weight: UnsafeMutablePointer<SIMD2<Float>>
        private let nodes: UnsafeMutablePointer<PreflopTree.Node>
        private let edges: UnsafeMutablePointer<PreflopTree.Edge>
        private let leaves: UnsafeMutablePointer<PreflopTree.Leaf>
        private let pots: UnsafeMutablePointer<PreflopTree.Pot>
        private let stakes: UnsafeMutablePointer<PreflopTree.Stake>
        private let combos = tables.combos, extra = tables.extra, extraReraised = tables.extraReraised
        private let round: Float, gainKept: Float, totalKept: Float, isFinal: Bool

        init(_ training: Training, round: Float, gainKept: Float, totalKept: Float, isFinal: Bool = false) {
            self.training = training
            (count, bigBlind, regret, total, weight) = (training.seats, training.bigBlind, training.regret, training.total, training.weight)
            (nodes, edges, leaves, pots, stakes) = (training.nodes, training.edges, training.leaves, training.pots, training.stakes)
            (self.round, self.gainKept, self.totalKept, self.isFinal) = (round, gainKept, totalKept, isFinal)
        }

        /// `all` is how likely this line is for each hand you may hold, counting every seat. Writes what the hand is worth,
        /// times that likelihood, for every seat in `waiting`.
        func visit(_ index: Int, _ table: UnsafeMutablePointer<Standing>, _ all: UnsafePointer<Wide>, _ out: Hands, _ shelf: inout Shelf) {
            let node = nodes[index], moves = Int(node.edgeCount), first = Int(node.firstEdge), me = Int(node.seat)
            let mark = shelf.used
            defer { shelf.used = mark }
            let others = shelf.take(), play = shelf.take(moves), reach = shelf.take(moves), worth = shelf.take(moves * count)
            for i in 0..<wides { others[i] = all[i] / table[me].chance[i] }
            choose(node, weight[index].y, table[me].reach, play, reach)

            if node.size > 100 {
                nonisolated(unsafe) let table = table, others = others, reach = reach, worth = worth
                DispatchQueue.concurrentPerform(iterations: moves) { k in
                    var own = training.borrow()
                    follow(node, k, table, others, reach, worth, &own)
                    training.giveBack(own)
                }
            } else {
                for k in 0..<moves { follow(node, k, table, others, reach, worth, &shelf) }
            }

            // What the hand is worth from here on: with the strategy of this round, and in the end with the best move.
            let average = shelf.take()
            for i in 0..<wides { average[i] = isFinal ? Wide(repeating: -.infinity) : .zero }
            for k in 0..<moves {
                let mine = worth + (k * count + me) * wides, play = play + k * wides
                if edges[first + k].move == .fold { for i in 0..<wides { mine[i] = others[i] * -node.paid } }
                if isFinal {
                    for i in 0..<wides { average[i] = pointwiseMax(average[i], mine[i]) }
                } else {
                    for i in 0..<wides { average[i].addProduct(play[i], mine[i]) }
                }
            }
            if isFinal {
                for k in 0..<moves {
                    let mine = worth + (k * count + me) * wides, regret = regret + (first + k) * wides
                    let isFold = edges[first + k].move == .fold
                    for i in 0..<wides { regret[i] = isFold ? .zero : mine[i] / others[i] + node.paid }
                }
            } else {
                learn(index, others, table[me].reach, play, worth + me * wides, average, shelf.take())
            }
            var waiting = node.waiting
            while waiting != 0 {
                let seat = waiting.trailingZeroBitCount
                waiting &= waiting - 1
                let result = out + seat * wides
                if seat == me { for i in 0..<wides { result[i] = average[i] }; continue }
                for i in 0..<wides { result[i] = worth[seat * wides + i] }
                for k in 1..<max(moves, 1) { for i in 0..<wides { result[i] += worth[(k * count + seat) * wides + i] } }
            }
        }

        /// Adds this round to the regret and to the average strategy. In round one everyone plays at random, so every line
        /// is likely; later a line may only happen by slips. That first round would outweigh all the others for good, so the
        /// past never counts for more than if the line had always been as likely as it is now.
        private func learn(_ index: Int, _ others: Hands, _ own: UnsafePointer<Wide>, _ play: Hands, _ worth: Hands, _ average: Hands, _ kept: Hands) {
            let node = nodes[index], moves = Int(node.edgeCount)
            let regret = regret + Int(node.firstEdge) * wides, total = total + Int(node.firstEdge) * wides
            var sum = Wide.zero
            for i in 0..<wides { sum.addProduct(others[i], combos[i]) }
            let now = add(sum) / 1326, past = min(1, round * now / weight[index].x)
            // Losses fade fast, so a move that only looked bad at first gets another chance.
            let gainKept = gainKept * past, lossKept = 0.5 * past
            weight[index] = weight[index] * SIMD2(gainKept, lossKept) + now
            for i in 0..<wides {
                var sum = Wide(repeating: 1e-30)
                for k in 0..<moves { sum += total[k * wides + i] }
                kept[i] = pointwiseMin(round * own[i] / sum, Wide(repeating: 1)) * totalKept
            }
            for k in 0..<moves {
                let mine = worth + k * count * wides, play = play + k * wides, regret = regret + k * wides, total = total + k * wides
                for i in 0..<wides {
                    let old = regret[i]
                    regret[i] = pointwiseMax(old, .zero) * gainKept + pointwiseMin(old, .zero) * lossKept + (mine[i] - average[i])
                    total[i] = (total[i] * kept[i]).addingProduct(own[i], play[i])
                }
            }
        }

        /// Goes on along move `k` of `node`.
        private func follow(_ node: PreflopTree.Node, _ k: Int, _ table: UnsafeMutablePointer<Standing>, _ others: Hands,
                            _ reach: Hands, _ worth: Hands, _ shelf: inout Shelf) {
            let mark = shelf.used
            defer { shelf.used = mark }
            let edge = edges[Int(node.firstEdge) + k], reach = reach + k * wides, out = worth + k * count * wides
            let next = shelf.seats(count), range = shelf.take(), chance = shelf.take(), win = shelf.take(), all = shelf.take()
            next.update(from: table, count: count)
            var size = Wide.zero
            for i in 0..<wides { size.addProduct(reach[i], combos[i]) }
            // A move that was really made is a fact, so from here on it does not matter how unlikely it was. Five odd moves
            // in a row would otherwise be too rare for a Float. Earlier seats get the likelihood back with the results.
            let share = edge.isPlanned ? add(size) / 1326 : 1
            if edge.isPlanned { for i in 0..<wides { reach[i] /= share } }
            // A combo that makes up less than a hundred-thousandth of the range is left out.
            let least = add(size) / share * 1e-5
            for i in 0..<wides { range[i] = pointwiseMax(reach[i] - least, .zero) }
            spread(range, into: chance)
            // The last term only matters many slips deep, where the product would vanish.
            for i in 0..<wides { all[i] = others[i] * chance[i] + 1e-30 }
            next[Int(node.seat)] = Standing(reach: reach, range: range, chance: chance, win: win)
            if edge.isShown { multiply(range, into: win) }
            if edge.child >= 0 {
                visit(Int(edge.child), next, all, out, &shelf)
            } else {
                settle(leaves[Int(~edge.child)], next, all, wanted: node.waiting | 1 << node.seat, out, &shelf)
            }
            if edge.isPlanned {
                for seat in 0..<count where node.waiting >> seat & 1 == 1 && seat != node.seat {
                    for i in 0..<wides { out[seat * wides + i] *= share }
                }
            }
        }

        /// Regret matching. `play` is the strategy, `reach` how often each hand gets past this node with each move, slips included.
        private func choose(_ node: PreflopTree.Node, _ weight: Float, _ own: UnsafePointer<Wide>, _ play: Hands, _ reach: Hands) {
            let moves = Int(node.edgeCount), regret = regret + Int(node.firstEdge) * wides, total = total + Int(node.firstEdge) * wides
            // Losing half a big blind makes a slip sixteen times rarer, and losing two or more 625 times.
            let scale = 2 / (bigBlind * max(weight, 1e-30))
            for i in 0..<wides {
                var sum = Wide.zero, slips = Wide.zero
                for k in 0..<moves {
                    let old = regret[k * wides + i]
                    let value = (isFinal ? total[k * wides + i] : pointwiseMax(old, .zero)) + 1e-30
                    play[k * wides + i] = value
                    sum += value
                    let loss = 1 + pointwiseMin(pointwiseMax(old * -scale, .zero), Wide(repeating: 4)), square = loss * loss
                    let slip = Self.slip / (square * square)
                    reach[k * wides + i] = slip
                    slips += slip
                }
                let each = 1 / sum, rest = own[i] / (1 + slips)
                for k in 0..<moves {
                    play[k * wides + i] *= each
                    reach[k * wides + i] = (play[k * wides + i] + reach[k * wides + i]) * rest
                }
            }
        }

        /// Splits the money when the betting is over.
        private func settle(_ leaf: PreflopTree.Leaf, _ table: UnsafeMutablePointer<Standing>, _ all: Hands, wanted: UInt16, _ out: Hands, _ shelf: inout Shelf) {
            let stakes = stakes + Int(leaf.firstStake), players = Int(leaf.stakeCount)
            for s in 0..<players where wanted >> stakes[s].seat & 1 == 1 {
                let result = out + Int(stakes[s].seat) * wides
                for i in 0..<wides { result[i] = Wide(repeating: -stakes[s].paid) }
            }
            let shares = shelf.take(players)
            for p in Int(leaf.firstPot)..<Int(leaf.firstPot + leaf.potCount) {
                let pot = pots[p], rivals = pot.seats.nonzeroBitCount
                var scale: Float = 1
                if rivals > 2 {  // the multiway estimate has to add up to one pot
                    var sum: Float = 0
                    for s in 0..<players where pot.seats >> stakes[s].seat & 1 == 1 {
                        equity(Int(stakes[s].seat), pot.seats, table, into: shares + s * wides)
                        sum += mean(shares + s * wides, table[Int(stakes[s].seat)].range)
                    }
                    scale = 1 / sum
                }
                for s in 0..<players where (pot.seats & wanted) >> stakes[s].seat & 1 == 1 {
                    let seat = Int(stakes[s].seat), result = out + seat * wides, share = shares + s * wides
                    if rivals == 1 { for i in 0..<wides { result[i] += pot.amount }; continue }
                    if rivals == 2 { equity(seat, pot.seats, table, into: share) }
                    if pot.play == 0 { for i in 0..<wides { result[i] += share[i] * (scale * pot.amount) }; continue }

                    // See `FlopValue`.
                    let extra = pot.isReraised ? extraReraised : extra
                    let range = table[seat].range, average = mean(share, range) * scale
                    var sum = Wide.zero, weight = Wide.zero
                    for i in 0..<wides {
                        let d: Wide = share[i] * scale - average
                        let hand: Wide = ((pointwiseMax(d, .zero) * FlopValue.top + FlopValue.curve) * d + FlopValue.slope) * d + extra[i]
                        let w = range[i] * combos[i]
                        sum.addProduct(w, hand); weight += w
                    }
                    let spread = 2 / Float(rivals)
                    let shift = pot.power * (average - 1 / Float(rivals)) + FlopValue.position * stakes[s].place - add(sum) / add(weight) * spread
                    for i in 0..<wides {
                        let equity: Wide = share[i] * scale, d: Wide = equity - average
                        let hand: Wide = ((pointwiseMax(d, .zero) * FlopValue.top + FlopValue.curve) * d + FlopValue.slope) * d + extra[i]
                        let won: Wide = equity + (hand * spread + shift) * pot.play
                        result[i] += pointwiseMax(won, .zero) * pot.amount
                    }
                }
            }
            for s in 0..<players where wanted >> stakes[s].seat & 1 == 1 {
                let seat = Int(stakes[s].seat), result = out + seat * wides, chance = table[seat].chance
                for i in 0..<wides { result[i] *= all[i] / chance[i] }
            }
        }

        /// All-in equity of each hand of `seat` against the ranges of the other `seats`. Against one it is exact. Against
        /// several, each opponent is as strong as the odds of beating it alone, and the chance to win is one strength out of the sum.
        private func equity(_ seat: Int, _ seats: UInt16, _ table: UnsafeMutablePointer<Standing>, into share: Hands) {
            var rest = seats & ~(1 << seat)
            if rest.nonzeroBitCount == 1 {
                let other = table[rest.trailingZeroBitCount]
                for i in 0..<wides { share[i] = other.win[i] / other.chance[i] }
                return
            }
            for i in 0..<wides { share[i] = Wide(repeating: 1) }
            while rest != 0 {
                let other = table[rest.trailingZeroBitCount]
                rest &= rest - 1
                for i in 0..<wides { share[i] += (other.chance[i] - other.win[i]) / (other.win[i] + 1e-30) }
            }
            for i in 0..<wides { share[i] = 1 / share[i] }
        }
    }
}

extension Shelf {
    fileprivate mutating func seats(_ count: Int) -> UnsafeMutablePointer<Standing> {
        UnsafeMutableRawPointer(take()).bindMemory(to: Standing.self, capacity: count)
    }
}

// MARK: Sums over all 169 hands

private func store(_ values: [Float], in place: Hands) {
    for (i, value) in values.enumerated() { place[i >> 4][i & 15] = value }
}

/// The average of `values` over a range.
private func mean(_ values: UnsafePointer<Wide>, _ range: UnsafePointer<Wide>) -> Float {
    let combos = tables.combos
    var sum = Wide.zero, weight = Wide.zero
    for i in 0..<wides {
        let w = range[i] * combos[i]
        sum.addProduct(w, values[i])
        weight += w
    }
    return add(sum) / add(weight)
}

private func add(_ x: Wide) -> Float {
    let half = x.lowHalf + x.highHalf, quarter = half.lowHalf + half.highHalf, two = quarter.lowHalf + quarter.highHalf
    return two[0] + two[1]
}

/// How likely a range is next to each hand. Two hands clash only when they share a card, so this needs the weight of
/// each rank, not a 169 by 169 table.
private func spread(_ range: UnsafePointer<Wide>, into chance: Hands) {
    let from = UnsafeRawPointer(range), to = UnsafeMutableRawPointer(chance), perCard = tables.perCard
    var ranks = Wide.zero
    for row in 0..<13 {
        let x = from.loadUnaligned(fromByteOffset: row * 52, as: Wide.self) * perCard[row]
        ranks += x
        ranks[row] += add(x)
    }
    let everything = 2 * add(ranks)
    for row in 0..<13 {
        let own = from.loadUnaligned(fromByteOffset: row * 52, as: Wide.self)
        to.storeBytes(of: (own + (everything - ranks[row]) - ranks) * (1 / 1225), toByteOffset: row * 52, as: Wide.self)
    }
    // 169 hands end at lane 8 of the last group. The padding after it must stay harmless in divisions.
    let last = chance[wides - 1][8]
    chance[wides - 1].highHalf = SIMD8(repeating: 1)
    chance[wides - 1][8] = last
}

/// How much of a range each hand beats all-in.
private func multiply(_ range: UnsafePointer<Wide>, into win: Hands) {
    let numbers = UnsafeRawPointer(range).assumingMemoryBound(to: Float.self), beaten = tables.beaten
    // In two parts, so that the running totals stay in registers.
    var (a, b, c, d, e, f) = (Wide.zero, Wide.zero, Wide.zero, Wide.zero, Wide.zero, Wide.zero)
    for hand in 0..<169 where numbers[hand] > 0 {
        let x = numbers[hand], beaten = beaten + hand * wides
        a.addProduct(beaten[0], x); b.addProduct(beaten[1], x); c.addProduct(beaten[2], x)
        d.addProduct(beaten[3], x); e.addProduct(beaten[4], x); f.addProduct(beaten[5], x)
    }
    (win[0], win[1], win[2], win[3], win[4], win[5]) = (a, b, c, d, e, f)
    (a, b, c, d, e) = (Wide.zero, Wide.zero, Wide.zero, Wide.zero, Wide.zero)
    for hand in 0..<169 where numbers[hand] > 0 {
        let x = numbers[hand], beaten = beaten + hand * wides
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
    let perCard: Hands
    let extra: Hands
    let extraReraised: Hands
}

/// Made once and kept.
private let tables: Tables = {
    func make(_ count: Int) -> Hands {
        let memory = Hands.allocate(capacity: count)
        memory.initialize(repeating: .zero, count: count)
        return memory
    }
    let result = Tables(combos: make(wides), beaten: make(169 * wides), perCard: make(13), extra: make(wides), extraReraised: make(wides))
    store(HandClass.all.map { Float($0.combos.count) }, in: result.combos)
    store(FlopValue.extra(isReraised: false), in: result.extra)
    store(FlopValue.extra(isReraised: true), in: result.extraReraised)
    for b in 0..<169 {
        store((0..<169).map { ClassEquity.chance[$0 * 169 + b] * ClassEquity.share[$0 * 169 + b] }, in: result.beaten + b * wides)
    }
    for row in 0..<13 { for column in 0..<13 { result.perCard[row][column] = row == column ? 1.5 : row < column ? 1 : 3 } }
    return result
}()
