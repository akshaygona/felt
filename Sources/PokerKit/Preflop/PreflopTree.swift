/// Every line of preflop betting the solver looks at, as flat arrays. The rules come from `HandState`; this file
/// only decides which moves are worth considering and which sizes are used.
struct PreflopTree {
    struct Node {
        let seat: Int32
        let firstEdge: Int32
        let edgeCount: Int32
        /// What the actor has already put in, in cents. Folding costs exactly this.
        let paid: Float
        /// Seats still in that acted earlier on this line, one bit each.
        let waiting: UInt16
        /// Nodes in this subtree.
        var size: Int32 = 1
    }

    struct Edge {
        let move: Move
        /// A node, or `~leaf`.
        var child: Int32 = 0
        /// Some flop or showdown is reached with the range this move leaves.
        var isShown = false
        /// The move that was really made here.
        var isPlanned = false
        /// A real limp by the first player in. No chart plans one, so it only happens as a slip.
        var isOdd = false
    }

    /// The end of the betting. Money is split over the pots, and each pot over the seats that can win it.
    struct Leaf {
        let firstPot: Int32
        let potCount: Int32
        let firstStake: Int32
        let stakeCount: Int32
    }

    struct Pot {
        let amount: Float
        let seats: UInt16
        /// `FlopValue.weight`, or 0 when one of its seats is all-in and only equity counts.
        let play: Float
        /// `FlopValue.power`
        let power: Float
        let isReraised: Bool
    }

    struct Stake {
        let seat: Int32
        let paid: Float
        /// -1 acts first after the flop, 1 last.
        let place: Float
    }

    private(set) var nodes: [Node] = []
    private(set) var edges: [Edge] = []
    private(set) var leaves: [Leaf] = []
    private(set) var pots: [Pot] = []
    private(set) var stakes: [Stake] = []
    private(set) var depth = 0
    private let path: [Move]
    private let seatCount: Int
    /// The first player in really just called. Such a table has by far the most lines.
    private let isLimped: Bool

    /// What happened so far on one line.
    private struct Line {
        /// Moves made, while they are exactly the ones in `path`. Nil after leaving it.
        var step: Int? = 0
        var raises = 0
        var raiser = 0
        /// Seats that called the last bet.
        var callers: [Int] = []
        /// Seats that chose to put money in, one bit each.
        var inside: UInt16 = 0
        /// Seats that came in by just calling, not counting the ones in `path`.
        var joined = 0
        var acted: UInt16 = 0
        /// The last edge of every seat, or -1.
        var last: [Int32]
        var depth = 0
    }

    init(_ spot: Spot) {
        path = spot.path
        seatCount = spot.start.seatCount
        isLimped = path.first { $0 != .fold } == .call
        _ = grow(spot.start, Line(last: [Int32](repeating: -1, count: seatCount)))
    }

    private mutating func grow(_ state: HandState, _ line: Line) -> Int32 {
        depth = max(depth, line.depth)
        guard let seat = state.actor else { return ~finish(state, line) }
        let bit = UInt16(1) << seat
        let moves = options(state, seat, line)
        let index = nodes.count, first = edges.count
        let alive = state.alive.reduce(UInt16(0)) { $0 | 1 << $1 }
        nodes.append(Node(seat: Int32(seat), firstEdge: Int32(first), edgeCount: Int32(moves.count),
                          paid: Float(state.paid[seat]), waiting: line.acted & alive))
        let planned = line.step.flatMap { $0 < path.count ? path[$0] : nil }
        let isFirstIn = line.raises == 0 && line.callers.isEmpty
        edges += moves.map { Edge(move: $0, isPlanned: $0 == planned, isOdd: $0 == .call && isFirstIn && !maySmallBlindLimp(state, seat) && moves.count > 2) }
        for (k, move) in moves.enumerated() {
            // When the first player in did not fold, nothing that follows from folding matters to anyone.
            if move == .fold, let planned, planned != .fold, line.acted & alive == 0 {
                edges[first + k].child = ~Int32(leaves.count)
                leaves.append(Leaf(firstPot: 0, potCount: 0, firstStake: 0, stakeCount: 0))
                continue
            }
            var next = state, after = line
            guard (try? next.play(move)) != nil else { preconditionFailure("illegal preflop move") }
            after.depth += 1
            after.acted |= bit
            after.last[seat] = Int32(first + k)
            after.step = line.step.flatMap { $0 >= path.count || path[$0] == move ? $0 + 1 : nil }
            switch move {
            case .call:
                if line.inside & bit == 0, (line.step ?? .max) >= path.count { after.joined += 1 }
                after.inside |= bit
                after.callers.append(seat)
            case .raise:
                after.inside |= bit
                after.raises += 1
                after.raiser = seat
                after.callers = []
            case .fold, .check: break
            }
            edges[first + k].child = grow(next, after)
        }
        nodes[index].size = Int32(nodes.count - index)
        return Int32(index)
    }

    /// The moves worth considering, fold first and then from small to large.
    private func options(_ state: HandState, _ seat: Int, _ line: Line) -> [Move] {
        let planned = line.step.flatMap { $0 < path.count ? path[$0] : nil }
        let bb = state.bigBlind
        let isSmallBlind = seat == (seatCount == 2 ? state.button : (state.button + 1) % seatCount)
        // The most that can go in: a stack nobody can match does not count.
        let mine = state.bets[seat] + state.stacks[seat]
        let deep = min(mine, state.alive.filter { $0 != seat }.map { state.bets[$0] + state.stacks[$0] }.max() ?? 0)
        let isFirstIn = line.raises == 0 && line.callers.isEmpty, isNew = line.inside & 1 << seat == 0
        let range = state.raiseRange(seat)
        // The seat that decides right now, and everyone who really put money in, has all its moves.
        let isReal = line.step == path.count || (planned != nil && planned != .fold)
        // Big pots that hardly ever happen would be most of the tree. All-in or fold is close enough there: with two raises
        // in with four players, and with three raises in with three. What really happened must not matter here: an opener who
        // could not call a re-raise that never came would look as if he opened fewer hands.
        let crowd = state.alive.count { line.inside & 1 << $0 != 0 }
        let isRare = !isReal && line.raises > 1 && (crowd > 3 || (crowd > 2 && line.raises > 2))

        var moves: [Move] = []
        if state.toCall(seat) == 0 {
            if planned == .fold { moves.append(.fold) }
            moves.append(.check)
        } else {
            moves.append(.fold)
            // Every seat that may call multiplies the tree. So any seat can be the first to call an open and the last three
            // before the big blind can follow a limper, but nobody new comes after that, except to end the betting. After a
            // real limp nobody new comes in on the lines that did not happen either.
            let isLate = (seat - state.button + 1 + seatCount) % seatCount < 3
            let isOpen = line.raises == 0 ? line.joined < 1 && isLate : line.raises == 1 && crowd == 1
            let hasRoom = !isNew || (isOpen && !(isLimped && line.step == nil)) || endsBetting(state)
            let mayCall = isFirstIn ? maySmallBlindLimp(state, seat) : isReal || (!isRare && hasRoom)
            // Who cannot raise has to be able to call, or aces would fold to an all-in.
            // shortcut: in a re-raised pot only the first new caller can, enough until somebody asks what the second should do.
            let isStuck = range == nil && (!isNew || line.raises == 1 || line.callers.isEmpty)
            if planned == .call || mayCall || isStuck { moves.append(.call) }
        }

        guard let range else { return moves }
        if case .raise = planned {
            moves.append(planned!)
            return moves
        }
        let size = usualRaise(state, seat, line, deep: deep, isSmallBlind: isSmallBlind)
        // A raise that puts in a third of the stack commits it, so it may as well be all of it. The same goes for a new
        // player over two raises.
        let isBig = Double(size) > 0.35 * Double(deep) || size >= range.upperBound || (line.raises == 0 && deep <= 15 * bb)
        let isCommitted = isBig || isRare || (!isReal && isNew && line.raises == 2)
        if !isCommitted { moves.append(.raise(to: size)) }
        if isCommitted || (line.raises == 0 && deep <= 25 * bb) || (line.raises == 1 && deep <= 30 * bb) {
            moves.append(.raise(to: range.upperBound))
        }
        return moves
    }

    private func maySmallBlindLimp(_ state: HandState, _ seat: Int) -> Bool {
        seat == (seatCount == 2 ? state.button : (state.button + 1) % seatCount) && state.bets[seat] + state.stacks[seat] > 15 * state.bigBlind
    }

    private func endsBetting(_ state: HandState) -> Bool {
        var next = state
        try? next.play(.call)
        return next.actor == nil
    }

    /// The size good players use here, as a multiple of the smallest chip.
    private func usualRaise(_ state: HandState, _ seat: Int, _ line: Line, deep: Int, isSmallBlind: Bool) -> Int {
        let bb = Double(state.bigBlind), isShort = deep <= 25 * state.bigBlind
        let callers = Double(line.callers.count)
        var size: Double
        if line.raises == 0 {
            if line.callers.isEmpty {
                size = bb * (isShort ? 2 : isSmallBlind && seatCount > 2 ? 3 : 2.5)
            } else {
                // Over limpers: more when they will act after us on every later street.
                let isLast = line.callers.allSatisfy { order($0, state) < order(seat, state) }
                size = bb * ((isShort ? 2 : isLast ? 3 : 5) + callers)
            }
            size = max(size, bb + 0.4 * Double(state.pot + state.toCall(seat)))  // big antes need big opens
        } else {
            let isLast = order(line.raiser, state) < order(seat, state)
            size = Double(state.toMatch) * ((line.raises == 1 ? (isLast ? 3 : 4.6) : (isLast ? 2.2 : 2.5)) + callers)
        }
        let least = state.raiseRange(seat)?.lowerBound ?? 0, chip = state.chip
        return max(Int((size / Double(chip)).rounded()) * chip, (least + chip - 1) / chip * chip)
    }

    /// Who acts later after the flop has the higher number.
    private func order(_ seat: Int, _ state: HandState) -> Int { (seat - state.button - 1 + seatCount) % seatCount }

    private mutating func finish(_ state: HandState, _ line: Line) -> Int32 {
        let alive = state.alive
        if alive.count > 1 { for seat in alive where line.last[seat] >= 0 { edges[Int(line.last[seat])].isShown = true } }
        // Seats that can still bet, first to act first.
        let live = alive.filter { state.stacks[$0] > 0 }.sorted { order($0, state) < order($1, state) }
        let behind = live.map { state.stacks[$0] }.sorted().dropLast().last ?? 0
        let play = FlopValue.weight(stackToPot: Float(behind) / Float(state.pot))
        let result = Leaf(firstPot: Int32(pots.count), potCount: Int32(state.pots.count), firstStake: Int32(stakes.count), stakeCount: Int32(alive.count))
        for pot in state.pots {
            pots.append(Pot(amount: Float(pot.amount), seats: pot.seats.reduce(0) { $0 | 1 << $1 },
                            play: pot.seats.count > 1 && pot.seats.allSatisfy(live.contains) ? play : 0, power: FlopValue.power(raises: line.raises), isReraised: line.raises > 1))
        }
        for seat in alive {
            let place = live.firstIndex(of: seat).map { live.count > 1 ? 2 * Float($0) / Float(live.count - 1) - 1 : 0 }
            stakes.append(Stake(seat: Int32(seat), paid: Float(state.paid[seat]), place: place ?? 0))
        }
        leaves.append(result)
        return Int32(leaves.count - 1)
    }
}
