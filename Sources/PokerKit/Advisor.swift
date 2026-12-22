import Dispatch

/// The best move for the hero at one decision, and why.
public struct Advice: Sendable {
    public struct Option: Hashable, Identifiable, Sendable {
        public let move: Move
        /// How often perfect play picks this move with exactly this hand.
        public let frequency: Double
        /// Average result in cents from here on. Folding is 0.
        public let ev: Double
        public var id: Move { move }
    }

    /// Fold first, then check or call, then raises from small to large.
    public let options: [Option]
    /// The hero's share of the pot at showdown against what the others can hold.
    public let equity: Double
    /// The share a call needs to break even, when there is something to call.
    public let price: Double?
    /// Cents in the middle when the hero acts.
    public let pot: Int
    public let bigBlind: Int
    /// Short facts behind the answer, most useful first.
    public let reasons: [String]
    /// What the hero should do with every hand here, not only this one.
    public let node: NodeStrategy
    /// What each seat can hold now, judged by everything it did. By seat.
    public let ranges: [HandRange]
    /// Three or more players are still in, so this is a strong estimate and not a solved answer.
    public let isEstimate: Bool
    /// False while the solver is still improving the answer.
    public let isFinal: Bool

    /// The most frequent move, or the one that was on screen already while perfect play still makes it one time in ten: moves
    /// it mixes are equally good, and the answer should not change under a finger.
    public let best: Option

    /// Cents given up by choosing `move` instead of the best one. Never negative: moves that perfect play mixes are
    /// worth the same, apart from solver noise.
    public func loss(_ move: Move) -> Double {
        options.first { $0.move == move }.map { max(0, best.ev - $0.ev) } ?? 0
    }

    /// Losses are measured against the pot, but never against less than five big blinds: before the flop the pot is
    /// so small that a trivial slip would look like a disaster. A move perfect play picks one time in ten is right.
    public func verdict(_ move: Move) -> Verdict {
        if move == best.move { return .best }
        let share = loss(move) / Double(max(pot, 5 * bigBlind))
        if share < 0.01 || options.contains(where: { $0.move == move && $0.frequency >= 0.1 }) { return .good }
        return share < 0.03 ? .inaccuracy : share < 0.08 ? .mistake : .blunder
    }
}

/// How good a move was, by how much of the pot it gives up on average.
public enum Verdict: Int, CaseIterable, Comparable, Sendable {
    case best, good, inaccuracy, mistake, blunder

    public var name: String { ["Best move", "Also good", "Inaccuracy", "Mistake", "Blunder"][rawValue] }
    /// Best and good both count as right.
    public var isRight: Bool { self <= .good }
    public static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
}

/// One decision the hero made in a finished hand.
public struct GradedMove: Identifiable, Sendable {
    /// Position in `Hand.events`.
    public let id: Int
    public let move: Move
    public let advice: Advice
    /// Cents given up.
    public let loss: Double
}

/// Runs one solve at a time on a thread of its own. A solve keeps its thread busy for seconds, and Swift's shared pool has only
/// one thread per core, so a few solves in there would bring everything else to a stop.
private actor Bench {
    private let queue = DispatchSerialQueue(label: "solver", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Nil when the task was cancelled before its turn came.
    func run(_ solve: @Sendable () -> RoundSolution) -> RoundSolution? { Task.isCancelled ? nil : solve() }
}

/// Follows a hand street by street, keeps track of what everyone can hold, and answers what to do.
///
/// Every betting round is solved once, in the background. It keeps improving while the hand goes on, and whoever asks gets
/// the best answer so far, so recording a hand quickly never means starting over.
public actor Advisor {
    typealias Solve = @Sendable (Spot, Effort, @escaping (RoundSolution) -> Void) -> RoundSolution

    /// A betting round that is solved, or on its way. Only touched on the actor.
    private final class Round: @unchecked Sendable {
        let spot: Spot
        /// The best answer so far.
        var solution: RoundSolution?
        /// Goes up with every better answer.
        var version = 0
        var isFinal = false
        /// The next street began before the answer was finished.
        var isCut = false
        /// How many callers need this round right now.
        var users = 0
        var work: Task<Void, Never>?

        init(_ spot: Spot) { self.spot = spot }

        func covers(_ path: [Move]) -> Bool {
            if path == spot.path { return true }
            guard let solution, path.indices.allSatisfy({ solution.node(Array(path.prefix($0)))?.moves.contains(path[$0]) == true }) else { return false }
            // The solver leaves out what cannot matter after the moves really made, so a line it knows may still end too early.
            var state = spot.start
            for move in path { try? state.play(move) }
            return state.actor == nil || solution.node(path) != nil
        }
    }

    /// Nobody plays exactly like the solver, so a hand it would never play this way keeps a small chance.
    private static let doubt: Float = 0.005

    private let effort: Effort
    private let amount: @Sendable (Int) -> String
    private let solve: Solve
    private let bench = Bench()
    private var rounds: [Street: Round] = [:]
    /// Callers that sleep until something in `rounds` changes.
    private var sleepers: [Int: CheckedContinuation<Void, Never>] = [:]
    private var tickets = 0

    /// `amount` writes the money in the reasons, in dollars unless told otherwise.
    public init(effort: Effort = .full, amount: @escaping @Sendable (Int) -> String = { $0.money }) {
        self.init(effort: effort, amount: amount) { Solver.solve($0, effort: $1, progress: $2) }
    }

    init(effort: Effort, amount: @escaping @Sendable (Int) -> String = { $0.money }, solve: @escaping Solve) {
        self.effort = effort
        self.amount = amount
        self.solve = solve
    }

    deinit { for round in rounds.values { round.work?.cancel() } }

    /// The best move for the hero, first quickly and then refined. Finishes at once when it is not the hero's turn.
    public nonisolated func advice(for hand: Hand) -> AsyncStream<Advice> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await self.advise(hand) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The strategy for whoever acts next. Practice opponents play from it, and calling it early means the
    /// answer is ready by the time it is needed. Nil when the task was cancelled.
    @discardableResult
    public func strategy(for hand: Hand) async -> NodeStrategy? {
        guard let spot = await follow(hand) else { return nil }
        return await solution(spot)?.node(spot.path)
    }

    /// Grades every decision the hero made.
    public func review(_ hand: Hand) async -> [GradedMove] {
        guard let hero = hand.cards[hand.hero], hero.count == 2 else { return [] }
        var graded: [GradedMove] = []
        var ranges = [HandRange](repeating: .full, count: hand.seats.count)
        var event = 0
        for round in Self.rounds(of: hand) {
            // Nothing is left to grade once the hero has folded or nobody can bet.
            guard !round.start.folded[hand.hero], round.start.stacks[hand.hero] > 0, round.start.actor != nil else { return graded }
            guard let solution = await solution(Spot(start: round.start, ranges: ranges, path: round.path)) else { return graded }
            var state = round.start
            for (i, move) in round.path.enumerated() {
                let path = Array(round.path.prefix(i))
                guard let node = solution.node(path) else { return graded }
                if node.seat == hand.hero {
                    let advice = Self.advice(hand: hand, state: state, node: node, solution: solution, path: path, ranges: ranges, isFinal: true, amount: amount)
                    graded.append(GradedMove(id: event, move: move, advice: advice, loss: advice.loss(move)))
                }
                Self.narrow(&ranges, by: move, at: node)
                try? state.play(move)
                event += 1
            }
            event += 1  // the board cards that ended the round
        }
        return graded
    }

    private func advise(_ hand: Hand, report: @Sendable (Advice) -> Void) async {
        let state = hand.state
        guard state.actor == hand.hero, hand.heroCards.count == 2, let spot = await follow(hand), let round = await join(spot, isLive: true) else { return }
        defer { leave(round) }
        var shown = 0, best: Move?
        while !Task.isCancelled {
            guard round.version > shown, let solution = round.solution else { await change(); continue }
            shown = round.version
            var ranges = spot.ranges
            for (i, move) in spot.path.enumerated() {
                if let node = solution.node(Array(spot.path.prefix(i))) { Self.narrow(&ranges, by: move, at: node) }
            }
            if let node = solution.node(spot.path) {
                let advice = Self.advice(hand: hand, state: state, node: node, solution: solution, path: spot.path, ranges: ranges, isFinal: round.isFinal, amount: amount, shown: best)
                best = advice.best.move
                report(advice)
            }
            if round.isFinal { return }
        }
    }

    /// Goes through the finished betting rounds and returns the one being played, with what everyone can hold as it began.
    /// Nil when the task was cancelled.
    private func follow(_ hand: Hand) async -> Spot? {
        let all = Self.rounds(of: hand)
        var ranges = [HandRange](repeating: .full, count: hand.seats.count)
        for (start, path) in all.dropLast() {
            guard let round = await join(Spot(start: start, ranges: ranges, path: path)) else { return nil }
            defer { leave(round) }
            // The hand has moved on. What is known by now has to do, unless someone else still waits for the rest.
            while round.solution == nil || (!round.isFinal && round.users > 1) {
                await change()
                if Task.isCancelled { return nil }
            }
            if !round.isFinal {
                (round.isFinal, round.isCut) = (true, true)
                round.work?.cancel()
            }
            for (i, move) in path.enumerated() {
                guard let node = round.solution?.node(Array(path.prefix(i))) else { return nil }
                Self.narrow(&ranges, by: move, at: node)
            }
        }
        return all.last.map { Spot(start: $0.start, ranges: ranges, path: $0.path) }
    }

    /// The finished answer for a round. Nil when the task was cancelled.
    private func solution(_ spot: Spot) async -> RoundSolution? {
        guard let round = await join(spot) else { return nil }
        defer { leave(round) }
        while !round.isFinal {
            await change()
            if Task.isCancelled { return nil }
        }
        return round.solution
    }

    /// The round `spot` describes: the one that is there already if it covers these moves, or a new one. `isLive` means the
    /// hero is about to act on it, which a round that was cut short is not good enough for. Nil when the task was cancelled.
    /// `leave` it when done.
    private func join(_ spot: Spot, isLive: Bool = false) async -> Round? {
        while let old = rounds[spot.start.street], !Task.isCancelled {
            let isSame = old.spot.start == spot.start && old.spot.ranges == spot.ranges
            if isSame, old.covers(spot.path), !(isLive && old.isCut) {
                old.users += 1
                return old
            }
            // Its first answer will tell whether it covers these moves. And a spot that someone still waits for comes first.
            guard old.solution == nil && isSame && spot.path.starts(with: old.spot.path) || old.users > 0 && !old.isFinal else { break }
            await change()
        }
        if Task.isCancelled { return nil }
        let round = Round(spot), effort = effort, solve = solve, bench = bench
        rounds.updateValue(round, forKey: spot.start.street)?.work?.cancel()
        round.users = 1
        makeWay()
        let answers = AsyncStream<(RoundSolution, isFinal: Bool)>(bufferingPolicy: .bufferingNewest(1)) { stream in
            let task = Task.detached(priority: .userInitiated) {
                if let last = await bench.run({ solve(spot, effort) { stream.yield(($0, false)) } }) { stream.yield((last, true)) }
                stream.finish()
            }
            stream.onTermination = { _ in task.cancel() }
        }
        round.work = Task { [weak self] in
            for await (better, isFinal) in answers { await self?.improve(round, better, isFinal: isFinal) }
        }
        return round
    }

    private func improve(_ round: Round, _ better: RoundSolution, isFinal: Bool) {
        guard !round.isFinal else { return }
        (round.solution, round.isFinal) = (better, isFinal)
        round.version += 1
        wake()
    }

    private func leave(_ round: Round) {
        round.users -= 1
        makeWay()
        wake()
    }

    /// A round that nobody needs keeps improving, but only while nobody is waiting for another one.
    private func makeWay() {
        guard rounds.values.contains(where: { $0.users > 0 && !$0.isFinal }) else { return }
        for (street, round) in rounds where round.users == 0 && !round.isFinal {
            round.work?.cancel()
            rounds[street] = nil
        }
    }

    /// Sleeps until something in `rounds` changes or the task is cancelled.
    private func change() async {
        tickets += 1
        let ticket = tickets
        await withTaskCancellationHandler {
            await withCheckedContinuation { sleeper in
                if Task.isCancelled { sleeper.resume() } else { sleepers[ticket] = sleeper }
            }
        } onCancel: {
            Task { await self.wake(ticket) }
        }
    }

    private func wake(_ ticket: Int) { sleepers.removeValue(forKey: ticket)?.resume() }

    private func wake() {
        let all = sleepers.values
        sleepers = [:]
        for sleeper in all { sleeper.resume() }
    }

    private static func rounds(of hand: Hand) -> [(start: HandState, path: [Move])] {
        var state = hand.opening
        var rounds: [(start: HandState, path: [Move])] = [(state, [])]
        for event in hand.events {
            switch event {
            case .move(let move):
                try? state.play(move)
                rounds[rounds.count - 1].path.append(move)
            case .deal(let cards):
                try? state.deal(cards)
                rounds.append((state, []))
            }
        }
        return rounds
    }

    private static func narrow(_ ranges: inout [HandRange], by move: Move, at node: NodeStrategy) {
        guard let m = node.moves.firstIndex(of: move) else { return }
        for c in 0..<Combo.count { ranges[node.seat].weights[c] *= node.frequency[m][c] + doubt }
    }

    private static func advice(hand: Hand, state: HandState, node: NodeStrategy, solution: RoundSolution, path: [Move],
                               ranges: [HandRange], isFinal: Bool, amount: (Int) -> String, shown: Move? = nil) -> Advice {
        let hero = Combo(hand.heroCards[0], hand.heroCards[1])
        let options = node.moves.indices.map { m in
            Advice.Option(move: node.moves[m], frequency: Double(node.frequency[m][hero.index]), ev: Double(node.ev[m][hero.index]))
        }
        let others = state.alive.filter { $0 != hand.hero }
        let share = equity(of: hero, against: others.map { ranges[$0] }, board: state.board)
        let toCall = state.toCall(hand.hero)
        let price = toCall > 0 ? Double(toCall) / Double(state.pot + toCall) : nil
        let best = options.first { $0.move == shown && $0.frequency >= 0.1 } ?? options.max { $0.frequency < $1.frequency }!
        let runnerUp = options.filter { $0.move != best.move }.max { $0.frequency < $1.frequency }

        var reasons = [Reading(hero, board: state.board).text + "."]
        let who = others.count == 1 ? "\(state.position(others[0])) can hold" : "the other \(others.count) can hold"
        if let price {
            reasons.append("A call needs \(percent(price)) to break even. You have about \(percent(share)) against what \(who).")
            if best.move == .fold, share > price {
                reasons.append("The price looks fine, but bets on later streets make this hand lose money.")
            } else if best.move == .call, share < price {
                reasons.append("You are a little short on price, but you win extra when you improve.")
            }
        } else {
            reasons.append("You have about \(percent(share)) against what \(who).")
        }
        if case .raise(let total) = best.move, others.count == 1, let reply = solution.node(path + [best.move]), let fold = reply.moves.firstIndex(of: .fold) {
            let range = ranges[others[0]].without(hero.cards + state.board)
            let folds = zip(range.weights, reply.frequency[fold]).reduce(0) { $0 + Double($1.0 * $1.1) } / max(Double(range.combos), 1e-6)
            let risk = total - state.bets[hand.hero]
            reasons.append("They should fold about \(percent(folds)). As a pure bluff it needs \(percent(Double(risk) / Double(risk + state.pot))).")
        }
        if let runnerUp, runnerUp.frequency > 0.2 {
            reasons.append("It is close: perfect play mixes this with \(state.describe(runnerUp.move, amount: amount).lowercasedFirst) \(percent(runnerUp.frequency)) of the time.")
        }
        return Advice(options: options, equity: share, price: price, pot: state.pot, bigBlind: state.bigBlind, reasons: reasons, node: node, ranges: ranges,
                      isEstimate: solution.isEstimate, isFinal: isFinal, best: best)
    }

    private static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
