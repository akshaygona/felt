/// The bets a player may choose from in one betting round, as shares of the pot.
package struct BetMenu: Sendable {
    package var bets: [Double]
    package var raises: [Double]
    /// All-in is offered when it is at most this many times the pot.
    package var allIn: Double
    /// Bets and raises allowed in the round, together.
    package var limit: Int
    /// Once this many have called a bet, the others fold. Keeps trees with a crowd in them small.
    package var crowd: Int
    /// Two sizes closer than this share of the larger one count as the same size.
    package var merge: Double

    package init(bets: [Double], raises: [Double] = [], allIn: Double = 0, limit: Int = .max, crowd: Int = .max, merge: Double = 0.15) {
        self.bets = bets
        self.raises = raises
        self.allIn = allIn
        self.limit = limit
        self.crowd = crowd
        self.merge = merge
    }

    /// Nobody bets: the hand is checked down.
    package static let none = BetMenu(bets: [])

    /// Fold first, then check or call, then raises from small to large. `path` holds the moves really made from here on, or nil
    /// when the real hand went another way: the move played next is always offered, and so is a raise where the path ends.
    func moves(_ state: HandState, raised: Int, path: ArraySlice<Move>?) -> [Move] {
        let seat = state.actor!, played = path?.first
        if path == nil, state.toMatch > 0, state.alive.count(where: { state.bets[$0] == state.toMatch }) > crowd { return [.fold] }
        var sizes: [Int] = []
        if let range = state.raiseRange(seat), raised < limit || path?.isEmpty == true {
            let chip = state.chip
            func up(_ amount: Int) -> Int { (amount + chip - 1) / chip * chip }
            // Betting more than anyone else has changes nothing.
            let rivals = state.alive.filter { $0 != seat }.map { state.bets[$0] + state.stacks[$0] }.max()!
            let most = min(range.upperBound, up(max(rivals, range.lowerBound)))
            let least = min(most, up(range.lowerBound))
            let pot = Double(state.pot + state.toCall(seat))
            if rivals > state.toMatch {
                sizes = (state.toMatch == 0 ? bets : raises).map { share in
                    let size = ((Double(state.toMatch) + share * pot) / Double(chip)).rounded() * Double(chip)
                    return min(max(Int(size), least), most)
                }
                if Double(most - state.toMatch) <= allIn * pot { sizes.append(most) }
            }
        }
        if case .raise(let to)? = played {
            sizes.removeAll { abs(Double($0 - to)) < merge * Double(max($0, to)) }
            sizes.append(to)
        }
        var kept: [Int] = []
        for size in Set(sizes).sorted(by: >) where kept.isEmpty || Double(size) < Double(kept.last!) * (1 - merge) || .raise(to: size) == played {
            kept.append(size)
        }
        return (state.toCall(seat) > 0 ? [.fold, .call] : [.check]) + kept.reversed().map { .raise(to: $0) }
    }
}

/// Every line of play that is considered, from the current betting round to the end of the hand. It does not depend on
/// which cards come: all runouts share one tree.
struct BetTree: Sendable {
    struct Node: Sendable {
        /// `end` needs no more decisions: everyone else folded, or the cards that are left are simply dealt.
        enum Kind { case act, deal, end }
        var kind = Kind.end
        /// act: whose turn it is, as an index into `seats`.
        var player = 0
        /// act: the first of `count` consecutive children. deal: the round that comes next, as an index into `rounds`.
        var child = 0
        var count = 0
        /// Who can still win, as indexes into `seats`.
        var alive: [Int] = []
        /// end: each pot and the players who can win it, and what each player paid since the tree began.
        var pots: [(amount: Float, players: [Int])] = []
        var paid: [Float] = []
    }

    struct Round: Sendable {
        /// Parents come before their children.
        var nodes: Range<Int>
        /// 0 is the round being solved.
        var depth: Int
        var street: Street
        /// The node after which each player's holdings last changed: `source[(node - first) * players + player]`,
        /// or -1 when that player has not acted yet in this round.
        var source: [Int]
    }

    /// The seats that were in the hand when the round began.
    let seats: [Int]
    private(set) var nodes: [Node] = []
    private(set) var rounds: [Round] = []
    /// The moves at each act node of the round being solved.
    private(set) var moves: [[Move]] = []
    /// What each player had already paid this round at each node of the round being solved.
    private(set) var spent: [[Int]] = []

    /// One menu per betting round, starting with the current one. The last menu also covers later rounds.
    init(_ start: HandState, path: [Move] = [], menus: [BetMenu]) {
        seats = start.alive
        add(start, depth: 0, path: path, menus: menus, before: start.paid)
    }

    @discardableResult
    private mutating func add(_ start: HandState, depth: Int, path: [Move], menus: [BetMenu], before: [Int]) -> Int {
        let menu = menus[min(depth, menus.count - 1)]
        let id = rounds.count, first = nodes.count, players = seats.count
        rounds.append(Round(nodes: first..<first, depth: depth, street: start.street, source: [Int](repeating: -1, count: players)))
        var queue = [(state: start, raised: 0, path: Optional(path[...]))]
        nodes.append(Node())
        var next = 0
        while next < queue.count {
            let (state, raised, path) = queue[next]
            let n = first + next
            if depth == 0 {
                moves.append([])
                spent.append(seats.map { state.paid[$0] - before[$0] })
            }
            switch state.phase {
            case .act(let seat):
                let options = menu.moves(state, raised: raised, path: path)
                if depth == 0 { moves[n] = options }
                let player = seats.firstIndex(of: seat)!
                nodes[n] = Node(kind: .act, player: player, child: first + queue.count, count: options.count, alive: state.alive.map { seats.firstIndex(of: $0)! })
                for move in options {
                    var after = state
                    try! after.play(move)
                    var isRaise = false
                    if case .raise = move { isRaise = true }
                    var source = Array(rounds[id].source[next * players ..< (next + 1) * players])
                    source[player] = first + queue.count
                    rounds[id].source += source
                    queue.append((after, raised + (isRaise ? 1 : 0), move == path?.first ? path?.dropFirst() : nil))
                    nodes.append(Node())
                }
            case .deal, .showdown, .over:
                // shortcut: with three or more players the rest is checked down, until phones can afford to model it.
                let isOpen = players == 2 && state.phase != .over && state.street < .river && state.alive.allSatisfy { state.stacks[$0] > 0 }
                    && menus[min(depth + 1, menus.count - 1)...].contains { !$0.bets.isEmpty }
                nodes[n] = Node(kind: isOpen ? .deal : .end, alive: state.alive.map { seats.firstIndex(of: $0)! },
                                pots: state.pots.map { pot in (Float(pot.amount), pot.seats.map { seats.firstIndex(of: $0)! }) },
                                paid: seats.map { Float(state.paid[$0] - before[$0]) })
            }
            next += 1
        }
        rounds[id].nodes = first..<nodes.count

        for (i, item) in queue.enumerated() where nodes[first + i].kind == .deal {
            guard case .deal(let count) = item.state.phase else { continue }
            var state = item.state
            // Any cards will do, because the betting does not depend on them.
            try! state.deal(Array(Card.deck.filter { !state.board.contains($0) }.prefix(count)))
            nodes[first + i].child = add(state, depth: depth + 1, path: [], menus: menus, before: before)
        }
        return id
    }
}
