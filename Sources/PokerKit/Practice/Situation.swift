/// A preflop decision to study, described by what everyone did before it. The sizes come from the solver.
public struct Situation: Hashable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case open, versusOpen, versus3Bet, blinds, limpers

        public var name: String {
            ["Opening", "Facing an open", "Facing a 3-bet", "Blind against blind", "Facing limpers"][Self.allCases.firstIndex(of: self)!]
        }
    }

    enum Step: Sendable { case fold, call, raise }

    public let kind: Kind
    let steps: [Step]
    /// Mine: "BB".
    public let position: String
    /// "BB vs BTN open". No two situations at a table share one.
    public let topic: String
    public var id: String { topic }

    /// What I face, once my position is known: "First in", "vs BTN open".
    public var title: String { topic.firstRange(of: "vs ").map { String(topic[$0.lowerBound...]) } ?? "First in" }

    private init(kind: Kind, steps: [Step], players: Int) {
        var hand = PracticeTable(players: players).hand()
        for step in steps { try? hand.play(step == .fold ? .fold : step == .call ? .call : .raise(to: hand.state.toMatch * 3)) }
        self.kind = kind
        self.steps = steps
        position = hand.state.actor.map(hand.state.position) ?? ""
        topic = hand.topic
    }

    /// Every situation at a table of this size.
    public static func all(players: Int) -> [Situation] {
        func folds(_ count: Int) -> [Step] { .init(repeating: .fold, count: count) }
        var all: [(Kind, [Step])] = []
        // Seats are counted in the order they act before the flop, so the last two are the blinds.
        for opener in 0..<(players - 2) {
            all.append((.open, folds(opener)))
            for other in (opener + 1)..<players {
                let open = folds(opener) + [.raise] + folds(other - opener - 1)
                all.append((.versusOpen, open))
                all.append((.versus3Bet, open + [.raise] + folds(players - 1 - other)))
            }
        }
        let toBlinds = folds(players - 2)
        all += [(.blinds, toBlinds), (.blinds, toBlinds + [.raise]), (.blinds, toBlinds + [.call]), (.blinds, toBlinds + [.raise, .raise])]
        if players > 2 {
            for limpers in 1...2 {
                for me in limpers..<players { all.append((.limpers, .init(repeating: .call, count: limpers) + folds(me - limpers))) }
            }
        }
        return all.map { Situation(kind: $0, steps: $1, players: players) }
    }

    /// The topics of every table size: what the preflop drill can train.
    static let topics = Set((2...9).flatMap { all(players: $0).map(\.topic) })

    /// The play up to this decision in the solver's own sizes. Nil when it never raises there, or when cancelled.
    func line(at table: PracticeTable, strategy: StrategySource) async -> Line? {
        var line = Line(table)
        for step in steps {
            var node: NodeStrategy?, move = step == .fold ? Move.fold : .call
            if step == .raise {
                guard let here = await strategy(line.hand) else { return nil }
                // The size it uses most.
                let raises = here.moves.indices.filter { Area(here.moves[$0]) == .raise }, often = here.frequency.map { $0.reduce(0, +) }
                guard let m = raises.max(by: { often[$0] < often[$1] }) else { return nil }
                (node, move) = (here, here.moves[m])
            }
            guard (try? line.play(move, at: node)) != nil else { return nil }
        }
        return line
    }

    public func chart(at table: PracticeTable, strategy: StrategySource) async -> RangeChart? {
        guard let line = await line(at: table, strategy: strategy), let node = await strategy(line.hand) else { return nil }
        return RangeChart(hand: line.hand, node: node, range: line.ranges[node.seat])
    }

    /// The next question for the preflop drill: one that was missed and is due, or a hand worth asking in one of `situations`.
    /// The hand stops at the hero's decision.
    public static func next(from situations: [Situation], at table: PracticeTable, memory: Memory, seed: UInt64,
                            strategy: StrategySource) async -> (hand: Hand, isRepeat: Bool)? {
        var random = SplitMix(state: seed)
        if Bool.random(using: &random) {
            for question in memory.due where question.hasPrefix(table.prefix) {
                if let hand = Hand(question: question, using: &random), situations.contains(where: { $0.topic == hand.topic }) { return (hand, true) }
            }
        }
        let kinds = Kind.allCases.filter { kind in situations.contains { $0.kind == kind } }
        for _ in 0..<20 {
            guard !Task.isCancelled, let kind = kinds.randomElement(using: &random) else { return nil }
            let choices = situations.filter { $0.kind == kind }
            guard let i = choices.map({ memory.weight(topic: $0.topic) }).pick(using: &random),
                  let line = await choices[i].line(at: table, strategy: strategy), let node = await strategy(line.hand),
                  let combo = line.cards(at: node, memory: memory, using: &random), let hand = line.hand(holding: combo) else { continue }
            return (hand, false)
        }
        return nil
    }
}

/// One decision seen from above: what every hand its player can hold does there.
public struct RangeChart: Sendable {
    public let hand: Hand
    public let node: NodeStrategy
    public let range: HandRange

    public init(hand: Hand, node: NodeStrategy, range: HandRange) {
        self.hand = hand
        self.node = node
        self.range = range
    }

    /// How often the whole range makes each move.
    public var totals: [Double] {
        let all = Double(max(range.combos, .leastNormalMagnitude))
        return node.frequency.map { frequency in zip(range.weights, frequency).reduce(0) { $0 + Double($1.0 * $1.1) } / all }
    }

    /// What each move earns this square, in cents.
    public func ev(_ square: HandClass) -> [Double] {
        let weights = square.combos.map { Double(max(range.weights[$0], 1e-6)) }, total = weights.reduce(0, +)
        return node.ev.map { ev in
            var sum = 0.0
            for (combo, weight) in zip(square.combos, weights) { sum += Double(ev[combo]) * weight }
            return sum / total
        }
    }

    /// The area this square plays most, leaving out mixes. Nil when the range does not hold it.
    public func area(_ square: HandClass) -> Area? {
        var shares = [Double](repeating: 0, count: Area.allCases.count)
        for (move, share) in zip(node.moves, node.mix(square, range: range)) { shares[Area(move).rawValue] += share }
        let most = shares.max()!
        return most > 0 ? Area(rawValue: shares.firstIndex(of: most)!) : nil
    }

    /// Whether a hand next to this one in the grid is played differently.
    func isBorder(_ square: HandClass) -> Bool {
        let mine = area(square)
        return [(0, 1), (0, -1), (1, 0), (-1, 0)].contains { down, right in
            let row = square.row + down, column = square.column + right
            guard 0..<13 ~= row, 0..<13 ~= column, let other = area(HandClass(index: row * 13 + column)) else { return false }
            return other != mine
        }
    }

    /// One line on why a preflop hand is played the way it is, from the solver's numbers:
    /// "K9s wins about 0.1bb as an open here; K8s loses money."
    public func why(_ square: HandClass) -> String {
        guard let area = area(square) else { return "\(square) never gets here." }
        var values = [Double](repeating: -.infinity, count: Area.allCases.count)
        for (move, ev) in zip(node.moves, ev(square)) { values[Area(move).rawValue] = max(values[Area(move).rawValue], ev) }
        let others = [Area.call, .raise].filter { $0 != area }.sorted { values[$0.rawValue] > values[$1.rawValue] }
        let idea = area == .fold ? others[0] : area, value = values[idea.rawValue]
        guard value.isFinite else { return "There is only one move here." }
        // For an open the question is whether to play at all. Everywhere else it is also how.
        let isOpen = area == .raise && hand.topic.hasPrefix("Open from")
        if area != .fold, !isOpen, let other = others.first, values[other.rawValue] > 0 {
            // The solver plays the better move, so a rival that seems worth more is noise.
            let rival = values[other.rawValue], worth = rival < value ? Int(rival.rounded()).bb : "about the same"
            return "\(square) wins about \(Int(value.rounded()).bb) as \(name(idea)) here and \(worth) as \(name(other))."
        }
        let result = abs(value) < 2 ? "about breaks even" : "\(value > 0 ? "wins" : "loses") about \(Self.short(abs(value)))"
        // The nearest hand of the same family where the answer changes.
        let family = HandClass.all.filter { $0.isPair == square.isPair && $0.isSuited == square.isSuited && (square.isPair || $0.high == square.high) }
        let border = area == .fold
            ? family.filter { $0.low > square.low && [.call, .raise].contains(self.area($0)) }.min { $0.low < $1.low }
            : family.filter { $0.low < square.low && self.area($0) == .fold }.max { $0.low < $1.low }
        return "\(square) \(result) as \(name(idea)) here" + (border.map { "; \($0) \(area == .fold ? "makes" : "loses") money." } ?? ".")
    }

    private func name(_ area: Area) -> String {
        if area == .call { return node.moves.contains(.check) ? "a check" : hand.topic.hasPrefix("Open from") ? "a limp" : "a call" }
        let raises = hand.events.count(where: { if case .move(.raise) = $0 { true } else { false } })
        return raises == 0 ? hand.topic.hasPrefix("Open from") ? "an open" : "a raise" : "a \(raises + 2)-bet"
    }

    /// "0.04bb", "0.3bb", "1.2bb".
    private static func short(_ cents: Double) -> String { Int(cents < 10 ? cents.rounded() : (cents / 10).rounded() * 10).bb }

    /// Marks a range painted from memory. Squares that are not painted count as folds.
    public func mark(_ painted: [HandClass: Area]) -> Marks {
        var marks = Marks()
        var right = 0, all = 0
        for square in HandClass.all {
            let answer = area(square).flatMap { $0 == .fold ? nil : $0 }
            guard answer != nil || painted[square] != nil else { continue }
            all += square.combos.count
            if answer == painted[square] { right += square.combos.count }
            else if answer == nil { marks.extra.insert(square) }
            else if painted[square] == nil { marks.missed.insert(square) }
            else { marks.swapped.insert(square) }
        }
        marks.score = all == 0 ? 1 : Double(right) / Double(all)
        return marks
    }
}

/// What is wrong with a painted range.
public struct Marks: Hashable, Sendable {
    /// Share of the hands that are played or painted, 0 to 1. Folds left alone earn nothing, or an empty grid would score well.
    public var score = 0.0
    public var missed: Set<HandClass> = []
    public var extra: Set<HandClass> = []
    /// Painted as a raise and it is a call, or the other way round.
    public var swapped: Set<HandClass> = []
    public var hasPassed: Bool { score >= 0.9 }
}
