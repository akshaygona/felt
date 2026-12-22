import Dispatch
import Foundation

/// Finds an equilibrium of one betting tree by counterfactual regret minimisation over whole ranges: the players take turns
/// learning how much better every move would have done, for all their hands at once, against how the others play now.
/// The average of the strategies they play along the way is what converges.
final class Equilibrium {
    /// How one sweep over the tree is done.
    struct Pass {
        /// The player whose values are worked out.
        var player: Int
        /// Play from the regrets and update them. Otherwise everyone plays the average strategy.
        var learn = false
        /// The player answers perfectly instead of following its own strategy.
        var best = false
        /// What old regrets are multiplied by, above and below zero, and what this sweep weighs in the average strategy.
        var above: Float = 1
        var below: Float = 1
        var weight: Float = 0
    }

    /// The cards one task deals.
    struct Pick {
        /// Index into `next`, when betting goes on after the next card.
        var card = 0
        /// Full boards as seen from the current round, for hands that are all-in or checked down.
        var ends: [Deal] = []
        /// Full boards as seen from `next[card]`.
        var rivers: [Deal] = []
    }

    let tree: BetTree
    let layouts: [Layout]
    let players: Int
    let street: Street
    /// By player and combo. Each adds up to 1.
    let ranges: [[Float]]
    let root: Deal
    /// The deal after every card that can come next.
    private(set) var next: [Deal] = []
    /// Cards that are not on the board.
    let unseen: [Int]
    /// Hands per vector of eight that share a river strategy when the flop is solved.
    let buckets: Int

    private let board: UInt64
    /// Every full board that can follow a flop, sorted by strength, by the pair of cards that completes it.
    private var orders: [[UInt16]] = []
    private let arena = Arena()
    /// By depth: regrets and strategy sums, in blocks of `blockSize` vectors, one block for each card in `next`.
    private(set) var regrets: [Row] = []
    private(set) var sums: [Row] = []
    private(set) var blockSize: [Int] = []
    /// By depth and player: table rows are as wide as the longest list of hands the player has there.
    private let widths: [[Int]]
    let frame: Frame
    private var walkers: [Walker] = []
    private var results: Row
    private var resultCount = 0

    var bytes: Int { arena.bytes }
    func tableWidth(_ depth: Int, _ player: Int) -> Int { widths[min(depth, widths.count - 1)][player] }

    init(start: HandState, ranges given: [HandRange], path: [Move], menus: [BetMenu], buckets: Int = 64) {
        let tree = BetTree(start, path: path, menus: menus)
        let board = start.board.reduce(UInt64(0)) { $0 | $1.bit }
        self.tree = tree
        self.board = board
        self.buckets = buckets
        street = start.street
        players = tree.seats.count
        unseen = (0..<52).filter { Card(index: $0).bit & board == 0 }
        ranges = tree.seats.map { Self.clean(given[$0].weights, board: board, exact: start.street == .river) }
        root = Deal(start.street == .river ? Combos.byStrength(board) : Combos.free(board), isFull: start.street == .river, ranges: ranges)

        let width = root.hands.map(\.full).max()!
        frame = Frame(arena, slots: tree.rounds[0].nodes.count + players, width: width, isMany: players > 2)
        results = frame.value

        let hasLaterBets = tree.nodes[tree.rounds[0].nodes].contains { $0.kind == .deal }
        let ranges = ranges, root = root, unseen = unseen
        if street == .turn || (street == .flop && hasLaterBets) {
            next = Self.parallel(unseen.count) { i in
                let board = board | Card(index: unseen[i]).bit
                return start.street == .turn
                    ? Deal(Combos.byStrength(board), isFull: true, ranges: ranges, parent: root)
                    : Deal(Combos.free(board), isFull: false, ranges: ranges, parent: root)
            }
        }
        if street == .flop {
            let pairs = (1..<unseen.count).flatMap { b in (0..<b).map { (unseen[$0], unseen[b]) } }
            orders = Self.parallel(pairs.count) { i in
                Combos.byStrength(board | Card(index: pairs[i].0).bit | Card(index: pairs[i].1).bit)
            }
        }

        var widths = [root.hands.map(\.width)]
        if let first = next.first {
            widths.append(next.reduce(first.hands.map(\.width)) { zip($0, $1.hands).map { max($0, $1.width) } })
        }
        widths.append([Int](repeating: buckets / 8, count: players))
        blockSize = [Int](repeating: 0, count: 3)
        var layouts: [Layout] = []
        for round in tree.rounds {
            layouts.append(Layout(tree, round, widths: widths[min(round.depth, widths.count - 1)], used: &blockSize[round.depth]))
        }
        self.layouts = layouts
        self.widths = widths
        for depth in 0..<3 {
            let size = blockSize[depth] * (depth == 0 ? 1 : next.count)
            regrets.append(arena.take(Eight.self, size))
            sums.append(arena.take(Eight.self, size))
        }

        let later = layouts.filter { $0.depth > 0 }
        let most = max(1, ProcessInfo.processInfo.activeProcessorCount)
        for _ in 0..<(street == .river ? 1 : most) {
            let nodes = (players > 2 ? layouts : later).map(\.nodes).max() ?? 0
            walkers.append(Walker(self, arena, slots: nodes + players, width: width))
        }
        for p in 0..<players {
            let row = UnsafeMutableRawPointer(frame.reach + p * width).assumingMemoryBound(to: Float.self)
            for k in 0..<root.hands[p].count { row[k] = ranges[p][Int(root.hands[p].from[k])] }
        }
    }

    /// Zero for combos that hit the board, and a total of 1. An empty range becomes any two cards.
    /// Away from the river, hands that hardly ever happen are thinned out: a few of them stand in for all, with the same total weight.
    private static func clean(_ weights: [Float], board: UInt64, exact: Bool) -> [Float] {
        var clean = weights.indices.map { Combos.bits[$0] & board == 0 && weights[$0] > 0 ? weights[$0] : 0 }
        let most = clean.max()!
        guard most > 0, most.isFinite else { return Self.clean([Float](repeating: 1, count: Combo.count), board: board, exact: true) }
        if !exact {
            let small = most / 20
            var saved = small / 2
            for c in clean.indices where clean[c] > 0 && clean[c] < small {
                saved += clean[c]
                clean[c] = saved >= small ? small : 0
                if saved >= small { saved -= small }
            }
        }
        let total = clean.reduce(0, +)
        return clean.map { $0 / total }
    }

    /// Fills a list on all cores.
    private static func parallel<T>(_ count: Int, _ make: (Int) -> T) -> [T] {
        var list = [T?](repeating: nil, count: count)
        list.withUnsafeMutableBufferPointer { list in
            let list = list
            DispatchQueue.concurrentPerform(iterations: count) { list[$0] = make($0) }
        }
        return list.map { $0! }
    }

    // MARK: Dealing

    private func order(_ a: Int, _ b: Int) -> [UInt16] {
        let i = unseen.firstIndex(of: min(a, b))!, j = unseen.firstIndex(of: max(a, b))!
        return orders[j * (j - 1) / 2 + i]
    }

    /// Prepares the boards for one task. `card` indexes `unseen`, and `rivers` are the cards that may follow a turn.
    func picks(_ cards: [(card: Int, rivers: [Int])]) -> [Pick] {
        if street == .river { return [] }
        if street == .turn { return cards.map { Pick(card: $0.card, ends: [next[$0.card]]) } }
        let hasEnds = layouts[0].open.contains { $0.contains { $0.round < 0 } }
        return parallel(cards.count) { i, walker in
            let (card, rivers) = cards[i]
            var pick = Pick(card: card)
            if hasEnds { pick.ends = rivers.map { Deal(self.order(self.unseen[card], $0), isFull: true, ranges: self.ranges, parent: self.root) } }
            if !self.next.isEmpty {
                pick.rivers = rivers.map { Deal(self.order(self.unseen[card], $0), isFull: true, ranges: self.ranges, parent: self.next[card]) }
                if self.players == 2 { for river in pick.rivers { walker.share(river) } }
            }
            return pick
        }
    }

    /// Runs `body` for every task on all cores. Results do not depend on which core does what.
    private func parallel<T>(_ count: Int, _ body: (Int, Walker) -> T) -> [T] {
        var list = [T?](repeating: nil, count: count)
        let lock = NSLock()
        var started = 0
        list.withUnsafeMutableBufferPointer { list in
            let list = list
            DispatchQueue.concurrentPerform(iterations: min(count, walkers.count)) { worker in
                while true {
                    lock.lock()
                    let task = started
                    started += 1
                    lock.unlock()
                    if task >= count { return }
                    list[task] = body(task, walkers[worker])
                }
            }
        }
        return list.map { $0! }
    }

    // MARK: Sweeping

    /// The chance of a card, summed over the cards that `alive` players with two cards each leave open. `dealt` cards are on the board.
    static func cards(dealt: Int, alive: Int) -> Float {
        let left = Float(50 - dealt)
        return left * Float(pow(Double(1 - 2 / left), Double(alive - 1)))
    }

    /// Works out what every node of the current round is worth to one player, and leaves it in `frame.value`.
    func sweep(_ pass: Pass, _ picks: [Pick]) {
        let layout = layouts[0], open = layout.open[pass.player], width = frame.width, walker = walkers[0]
        walker.down(layout, frame, root, block: 0, pass)
        walker.ends(layout, frame, root, pass)
        if !open.isEmpty, !root.isFull {
            let size = open.count * width
            if resultCount < picks.count * size {
                resultCount = picks.count * size
                results = arena.take(Eight.self, resultCount)
            }
            let results = results
            _ = parallel(picks.count) { i, walker in
                let rows = results + i * size
                rows.update(repeating: .zero, count: size)
                walker.open(layout, self.frame, picks[i], pass, into: rows)
            }
            let dealt = 52 - unseen.count
            for (i, leaf) in open.enumerated() {
                var scale = Float(unseen.count) / (Float(picks.count) * Self.cards(dealt: dealt, alive: leaf.alive))
                if leaf.round < 0, street == .flop {
                    scale *= Float(unseen.count - 1) / (Float(picks[0].ends.count) * Self.cards(dealt: 4, alive: leaf.alive))
                }
                let row = frame.value + leaf.slot * width
                for v in 0..<root.hands[pass.player].full {
                    var total = Eight.zero
                    for task in 0..<picks.count { total += results[task * size + i * width + v] }
                    row[v] = total * scale
                }
                walker.times(row, leaf.folded, frame, root.hands[pass.player].full)
            }
        }
        walker.up(layout, frame, root.hands[pass.player], block: 0, pass)
    }

    /// The average value of the current round for one player, when it plays its strategy or, with `best`, answers perfectly.
    /// Relative to the start of the round, so the values of two players add up to the pot.
    func worth(_ player: Int, best: Bool, _ picks: [Pick]) -> Double {
        sweep(Pass(player: player, best: best), picks)
        let hands = root.hands[player]
        let met = rivalWeight(player, node: players)
        var value = 0.0, weight = 0.0
        let values = floats(frame.value + players * frame.width), own = floats(frame.reach + player * frame.width)
        for k in 0..<hands.count {
            value += Double(own[k]) * Double(values[k])
            weight += Double(own[k]) * Double(met[k])
        }
        return value / weight
    }

    /// How much rival weight each hand of a player can meet at a node of the current round, after a sweep for that player.
    func rivalWeight(_ player: Int, node slot: Int) -> UnsafeMutablePointer<Float> {
        walkers[0].meetings(layouts[0], frame, root, player, slot)
    }
}

func floats(_ row: Row) -> UnsafeMutablePointer<Float> { UnsafeMutableRawPointer(row).assumingMemoryBound(to: Float.self) }

/// Working space for one betting round: a row of values for every node, after one row for every player.
struct Frame {
    let width: Int
    /// The weight each hand of the player who moved last still has, and what the player that is learning gets with each hand.
    let reach: Row
    let value: Row
    /// Three or more players: the rival weight each hand can meet, and on a full board also what it beats and does not lose to.
    let met: Row
    let won: Row
    let notLost: Row
    let all: Row

    init(_ arena: Arena, slots: Int, width: Int, isMany: Bool) {
        self.width = width
        func rows(_ needed: Bool = true) -> Row { arena.take(Eight.self, needed ? slots * width : 1) }
        reach = rows()
        value = rows()
        met = rows(isMany)
        won = rows(isMany)
        notLost = rows(isMany)
        all = rows(isMany)
    }
}

/// A betting round the way the sweeps read it. A slot is a row of a `Frame`: `player` stands for what that player held when the
/// round began, and `players + i` for the i-th node of the round.
struct Layout {
    struct Act {
        var slot = 0, player = 0, child = 0, count = 0
        /// Where the player's reach before this move is, and where its strategy starts in a block.
        var source = 0, table = 0
        /// The player whose sweep adds this strategy to the average, so that it is counted once per iteration.
        var listener = 0
    }

    /// Two players: the showdown and the fold that follow the same rival move, for the player that is learning.
    struct Look {
        var source = 0
        var show = -1, fold = -1
        var half: Float = 0, paid: Float = 0, lost: Float = 0
        /// The learner's own last move before each end, for strategies that are shared.
        var showOwn = 0, foldOwn = 0
        var open = -1
    }

    /// Three or more players: an end that needs no showdown for the learner.
    struct Close {
        var slot = 0
        var amount: Float = 0
        var rivals: [Int] = []
    }

    /// Three or more players: a showdown with the learner in it.
    struct Show {
        var slot = 0
        var open = -1
        var paid: Float = 0
        var rivals: [Int] = []
        var folded: [Int] = []
        /// The rivals in each pot, as positions in `rivals`, and the rivals who cannot win it.
        var pots: [(amount: Float, inside: [Int], outside: [Int])] = []
    }

    /// A node that waits for a card: the next betting round, or -1 when the rest of the board is simply dealt.
    struct Open {
        var slot = 0
        var round = -1
        var alive = 0
        var rivals: [(player: Int, slot: Int)] = []
        var folded: [Int] = []
    }

    var depth: Int
    var nodes: Int
    var players: [Int]
    var acts: [Act] = []
    // By the player that is learning.
    var looks: [[Look]]
    var folds: [[Look]]
    var closes: [[Close]]
    var shows: [[Show]]
    var open: [[Open]]
    /// Three or more players, by learner and rival: the rival's slots that ends and folds need, and those that showdowns need.
    var met: [[[Int]]]
    var ranked: [[[Int]]]
    private var sources: [Int] = []

    /// The slot with what `player` still holds at a node.
    func source(_ slot: Int, _ player: Int) -> Int { sources[(slot - looks.count) * looks.count + player] }

    init(_ tree: BetTree, _ round: BetTree.Round, widths: [Int], used: inout Int) {
        let count = tree.seats.count, first = round.nodes.lowerBound
        depth = round.depth
        nodes = round.nodes.count
        players = tree.nodes[first].alive
        looks = .init(repeating: [], count: count)
        folds = looks
        closes = .init(repeating: [], count: count)
        shows = .init(repeating: [], count: count)
        open = .init(repeating: [], count: count)
        met = .init(repeating: .init(repeating: [], count: count), count: count)
        ranked = met
        let isRiver = round.street == .river
        sources = round.source.enumerated().map { $1 < 0 ? $0 % count : count + $1 - first }

        for (i, node) in tree.nodes[round.nodes].enumerated() {
            let slot = count + i
            func source(_ player: Int) -> Int { sources[i * count + player] }
            if node.kind == .act {
                let turn = players.firstIndex(of: node.player)!
                acts.append(Act(slot: slot, player: node.player, child: count + node.child - first, count: node.count,
                                source: source(node.player), table: used, listener: players[(turn + 1) % players.count]))
                used += node.count * widths[node.player]
                continue
            }
            for p in players {
                let rivals = players.filter { $0 != p }
                let isIn = node.alive.contains(p)
                let total = node.pots.reduce(0) { $0 + $1.amount }
                let isShow = isIn && node.alive.count > 1 && node.kind == .end
                if isIn, node.kind == .deal || (isShow && !isRiver) {
                    open[p].append(Open(slot: slot, round: node.kind == .deal ? node.child : -1, alive: node.alive.count,
                                        rivals: node.alive.filter { $0 != p }.map { ($0, source($0)) },
                                        folded: rivals.filter { !node.alive.contains($0) }.map(source)))
                }
                if count == 2 {
                    guard node.kind == .end || !isIn else { continue }
                    let last = source(1 - p)
                    let at = looks[p].firstIndex { $0.source == last } ?? looks[p].count
                    if at == looks[p].count { looks[p].append(Look(source: last)) }
                    if isShow {
                        looks[p][at].show = slot
                        looks[p][at].showOwn = source(p)
                        looks[p][at].open = isRiver ? -1 : open[p].count - 1
                        looks[p][at].half = node.pots.reduce(0) { $0 + ($1.players.count == 2 ? $1.amount / 2 : 0) }
                        looks[p][at].paid = node.pots.reduce(0) { $0 + ($1.players == [p] ? $1.amount : 0) } - node.paid[p]
                    } else {
                        looks[p][at].fold = slot
                        looks[p][at].foldOwn = source(p)
                        looks[p][at].lost = (isIn ? total : 0) - node.paid[p]
                    }
                } else if isShow {
                    let live = node.alive.filter { $0 != p }
                    let pots = node.pots.filter { $0.players.contains(p) }.map { pot in
                        (pot.amount, live.indices.filter { pot.players.contains(live[$0]) }, live.indices.filter { !pot.players.contains(live[$0]) })
                    }
                    shows[p].append(Show(slot: slot, open: isRiver ? -1 : open[p].count - 1, paid: node.paid[p], rivals: live.map(source),
                                         folded: rivals.filter { !node.alive.contains($0) }.map(source), pots: pots))
                } else if !isIn || node.alive.count == 1 {
                    closes[p].append(Close(slot: slot, amount: (isIn ? total : 0) - node.paid[p], rivals: rivals.map(source)))
                }
                if count > 2 {
                    for o in rivals {
                        let slot = source(o)
                        if isShow && node.alive.contains(o) {
                            if !ranked[p][o].contains(slot) { ranked[p][o].append(slot) }
                        } else if !(isIn && node.alive.contains(o) && node.kind == .deal), !met[p][o].contains(slot) {
                            met[p][o].append(slot)
                        }
                    }
                }
            }
        }
        // Batches of four that hold only folds are cheaper.
        for p in 0..<count {
            looks[p].sort { ($0.show >= 0 ? 0 : 1, $0.source) < ($1.show >= 0 ? 0 : 1, $1.source) }
            folds[p] = looks[p].filter { $0.fold >= 0 }
        }
    }
}
