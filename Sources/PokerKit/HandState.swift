public enum Street: Int, Codable, CaseIterable, Comparable, Sendable {
    case preflop, flop, turn, river

    public var name: String { ["Preflop", "Flop", "Turn", "River"][rawValue] }
    public static func < (a: Street, b: Street) -> Bool { a.rawValue < b.rawValue }
}

/// What a player does when it is their turn. A bet is a raise from zero.
public enum Move: Codable, Hashable, Sendable {
    case fold, check, call
    /// The player's total for this betting round becomes `to`, in cents.
    case raise(to: Int)
}

public enum RuleError: Error, Equatable {
    case illegalMove, wrongCards, notNow
}

/// The table at one moment of a no-limit hold'em hand, and the rules that move it forward.
/// Seats are indexes in clockwise order and money is whole cents. The solvers build their
/// game trees with this same type, so the rules live in one place.
public struct HandState: Hashable, Sendable {
    public enum Phase: Hashable, Sendable {
        /// This seat has to act.
        case act(Int)
        /// This many board cards come next.
        case deal(Int)
        /// Betting is finished and two or more players are left.
        case showdown
        /// Everyone else folded.
        case over
    }

    public struct Pot: Codable, Hashable, Sendable {
        public var amount: Int
        /// The seats that can win it.
        public var seats: [Int]
    }

    public let button: Int
    public let smallBlind: Int
    public let bigBlind: Int
    /// The smallest chip in play. The solvers only suggest bets that are multiples of it.
    public let chip: Int
    public private(set) var street = Street.preflop
    public private(set) var board: [Card] = []
    /// Money each seat still has behind.
    public private(set) var stacks: [Int]
    /// Money each seat has put in during this betting round.
    public private(set) var bets: [Int]
    /// Money each seat has put in during the whole hand.
    public private(set) var paid: [Int]
    public private(set) var folded: [Bool]
    public private(set) var phase = Phase.over
    /// The bet everyone has to match this round.
    public private(set) var toMatch: Int
    /// Size of the last full raise; the next one must be at least as big.
    private var raiseStep: Int
    private var pending: [Bool]
    private var mayRaise: [Bool]

    public init(stacks: [Int], button: Int, smallBlind: Int, bigBlind: Int, ante: Int = 0, chip: Int = 1) {
        precondition(stacks.count >= 2 && stacks.indices.contains(button) && bigBlind > 0 && chip > 0)
        let count = stacks.count
        self.button = button
        self.smallBlind = smallBlind
        self.bigBlind = bigBlind
        self.chip = chip
        self.stacks = stacks
        bets = [Int](repeating: 0, count: count)
        paid = bets
        folded = stacks.map { $0 <= 0 }
        toMatch = bigBlind
        raiseStep = bigBlind
        mayRaise = [Bool](repeating: true, count: count)
        pending = mayRaise

        for seat in 0..<count {
            let amount = min(ante, self.stacks[seat])
            self.stacks[seat] -= amount
            paid[seat] += amount
        }
        // Heads-up, the button posts the small blind.
        let small = count == 2 ? button : (button + 1) % count
        let big = (small + 1) % count
        put(min(smallBlind, self.stacks[small]), from: small)
        put(min(bigBlind, self.stacks[big]), from: big)
        pending = self.stacks.indices.map { !folded[$0] && self.stacks[$0] > 0 }
        advance(after: big)
    }

    public var seatCount: Int { stacks.count }
    public var pot: Int { paid.reduce(0, +) }
    /// Seats that have not folded.
    public var alive: [Int] { stacks.indices.filter { !folded[$0] } }
    public var actor: Int? { if case .act(let seat) = phase { seat } else { nil } }

    /// What it costs `seat` to stay in, never more than it has.
    public func toCall(_ seat: Int) -> Int { min(stacks[seat], max(0, toMatch - bets[seat])) }

    /// The raise-to totals `seat` may choose from, or nil when it may only call or fold.
    /// The lower end is the minimum raise, or all-in when the stack is shorter than that.
    public func raiseRange(_ seat: Int) -> ClosedRange<Int>? {
        let most = bets[seat] + stacks[seat]
        let someoneCanAnswer = alive.contains { $0 != seat && stacks[$0] > 0 }
        // Several short all-ins can add up to a full raise, which lets a player who already acted raise again.
        guard mayRaise[seat] || toMatch - bets[seat] >= raiseStep, most > toMatch, someoneCanAnswer else { return nil }
        return min(most, toMatch + raiseStep)...most
    }

    /// Applies a move by the seat whose turn it is. A raise below the legal minimum is accepted, because
    /// this also records what really happened at a table.
    public mutating func play(_ move: Move) throws {
        guard let seat = actor else { throw RuleError.notNow }
        switch move {
        case .fold:
            folded[seat] = true
        case .check:
            guard toCall(seat) == 0 else { throw RuleError.illegalMove }
        case .call:
            guard toCall(seat) > 0 else { throw RuleError.illegalMove }
            put(toCall(seat), from: seat)
        case .raise(let total):
            guard let range = raiseRange(seat), total > toMatch, total <= range.upperBound else { throw RuleError.illegalMove }
            let step = total - toMatch
            put(total - bets[seat], from: seat)
            toMatch = total
            // An all-in for less than a full raise does not let players who already acted raise again.
            let reopens = step >= raiseStep || stacks[seat] > 0
            if reopens { raiseStep = max(step, bigBlind) }
            for other in stacks.indices where other != seat && !folded[other] && stacks[other] > 0 {
                pending[other] = true
                if reopens { mayRaise[other] = true }
            }
        }
        pending[seat] = false
        mayRaise[seat] = false
        advance(after: seat)
    }

    /// Puts the next board cards out: three for the flop, then one, then one.
    public mutating func deal(_ cards: [Card]) throws {
        guard case .deal(let count) = phase else { throw RuleError.notNow }
        guard cards.count == count, Set(board + cards).count == board.count + count else { throw RuleError.wrongCards }
        board += cards
        street = Street(rawValue: street.rawValue + 1)!
        bets = [Int](repeating: 0, count: seatCount)
        toMatch = 0
        raiseStep = bigBlind
        pending = stacks.indices.map { !folded[$0] && stacks[$0] > 0 }
        mayRaise = [Bool](repeating: true, count: seatCount)
        advance(after: button)
    }

    /// The main pot first, then the side pots.
    public var pots: [Pot] {
        var result: [Pot] = []
        var floor = 0
        for level in Set(alive.map { paid[$0] }).sorted() where level > floor {
            let amount = paid.reduce(0) { $0 + min($1, level) - min($1, floor) }
            result.append(Pot(amount: amount, seats: alive.filter { paid[$0] >= level }))
            floor = level
        }
        // Money folded above the last level, which only happens when the biggest bettor folded.
        let rest = pot - result.reduce(0) { $0 + $1.amount }
        if rest > 0, !result.isEmpty { result[result.count - 1].amount += rest }
        return result
    }

    /// Net result of the hand for every seat, given the seats that win each of `pots`.
    /// Odd cents go to the first winner left of the button.
    public func net(winners: [[Int]]) -> [Int] {
        var net = paid.map { -$0 }
        for (pot, seats) in zip(pots, winners) where !seats.isEmpty {
            let ordered = seats.sorted { distance($0) < distance($1) }
            for (i, seat) in ordered.enumerated() {
                net[seat] += pot.amount / seats.count + (i < pot.amount % seats.count ? 1 : 0)
            }
        }
        return net
    }

    /// The seats that win each pot when every remaining hand is known, or nil if one is missing.
    public func winners(cards: [Int: [Card]]) -> [[Int]]? {
        if alive.count == 1 { return pots.map { _ in alive } }
        guard board.count == 5, alive.allSatisfy({ cards[$0]?.count == 2 }) else { return nil }
        let strength = Dictionary(uniqueKeysWithValues: alive.map { ($0, Strength(board + cards[$0]!)) })
        return pots.map { pot in
            let best = pot.seats.map { strength[$0]! }.max()
            return pot.seats.filter { strength[$0] == best }
        }
    }

    /// Seats after the button: 1 is the small blind (0 is the button itself).
    private func distance(_ seat: Int) -> Int { (seat - button - 1 + seatCount) % seatCount }

    /// "BTN", "SB", "BB", "UTG", "HJ", "CO"…
    public func position(_ seat: Int) -> String { Self.positions(seatCount)[(seat - button + seatCount) % seatCount] }

    /// Position names clockwise from the button.
    public static func positions(_ count: Int) -> [String] {
        if count == 2 { return ["BTN", "BB"] }
        let late = ["LJ", "HJ", "CO"].suffix(max(0, count - 3))
        let early = (0..<max(0, count - 6)).map { $0 == 0 ? "UTG" : "UTG+\($0)" }
        var middle = early + late
        if early.isEmpty, middle.count > 1 { middle[0] = "UTG" }
        return ["BTN", "SB", "BB"] + middle
    }

    private mutating func put(_ amount: Int, from seat: Int) {
        stacks[seat] -= amount
        bets[seat] += amount
        paid[seat] += amount
    }

    /// Finds who acts next, or ends the betting round.
    private mutating func advance(after seat: Int) {
        guard alive.count > 1 else { phase = .over; return }
        let withChips = alive.filter { stacks[$0] > 0 }
        // A lone player with chips who has matched everyone else's bet has nobody left to bet against.
        if withChips.count == 1, alive.allSatisfy({ bets[$0] <= bets[withChips[0]] }) { pending[withChips[0]] = false }
        for step in 1...seatCount {
            let next = (seat + step) % seatCount
            if pending[next], !folded[next], stacks[next] > 0 { phase = .act(next); return }
        }
        phase = street == .river ? .showdown : .deal(street == .preflop ? 3 : 1)
    }
}
