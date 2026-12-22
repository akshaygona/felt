import Foundation

/// The table every drill plays at: equal stacks, blinds of $0.50 and $1, and the button in seat 0. Only the hero's
/// seat changes, so one preflop solution serves every hand.
public struct PracticeTable: Hashable, Sendable {
    public static let depths = [20, 40, 100, 200]
    public var players: Int
    /// Everyone's stack, in big blinds.
    public var depth: Int

    public init(players: Int = 6, depth: Int = 100) {
        self.players = players
        self.depth = depth
    }

    /// The table a stored question was asked at. Nil for questions that need no table.
    init?(question: String) {
        let parts = question.split(separator: "-")
        guard parts.count > 2, let players = Int(parts[0]), (2...9).contains(players), let depth = Int(parts[1]), depth > 0 else { return nil }
        self.init(players: players, depth: depth)
    }

    /// How every question at this table begins.
    public var prefix: String { "\(players)-\(depth)-" }

    /// A new hand, before anyone acted.
    public func hand(hero: Int = 0) -> Hand {
        Hand(seats: HandState.positions(players).map { Seat(name: $0, stack: depth * 100) }, button: 0, hero: hero,
             smallBlind: 50, bigBlind: 100, chip: 50)
    }
}

extension Int {
    /// Cents at the practice table, where a big blind is a dollar: "2.5bb", "-0.04bb".
    public var bb: String {
        (Double(self) / 100).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) + "bb"
    }
}

/// A decision as text, so that a missed one can be asked again. "6-100-f,f,r250,f,f-K9o" is six players with 100 big
/// blinds, two folds, a raise to $2.50, two folds, and me with K9o. Before the flop suits do not matter, so every K9o
/// is the same question. After it the exact cards are kept: "6-100-f,f,r250,f,c,Kh7c2s,k-AsQs".
extension Hand {
    public var question: String {
        let combo = Combo(heroCards[0], heroCards[1])
        return question(state.street == .preflop ? combo.handClass.description : combo.description)
    }

    func question(_ cards: String) -> String {
        PracticeTable(players: seats.count, depth: seats[0].stack / bigBlind).prefix + line + "-" + cards
    }

    /// Sets a question up again, in any suits it stands for. The hero is whoever has to act.
    init?(question: String, using random: inout SplitMix) {
        let parts = question.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4, let table = PracticeTable(question: question) else { return nil }
        let combos = HandClass(parts[3])?.combos.map { Combo.all[$0] } ?? Combo(parts[3]).map { [$0] } ?? []
        var hand = table.hand()
        guard let combo = combos.randomElement(using: &random), (try? hand.replay(parts[2])) != nil, let seat = hand.state.actor else { return nil }
        self = table.hand(hero: seat)
        cards[seat] = combo.cards
        guard (try? replay(parts[2])) != nil else { return nil }
    }

    /// What happened so far: "f,f,r250,f,c,Kh7c2s,k".
    var line: String {
        events.map { event in
            switch event {
            case .move(.fold): "f"
            case .move(.check): "k"
            case .move(.call): "c"
            case .move(.raise(let total)): "r\(total)"
            case .deal(let cards): cards.map(\.description).joined()
            }
        }.joined(separator: ",")
    }

    mutating func replay(_ line: some StringProtocol) throws {
        for step in line.split(separator: ",") {
            switch step.first {
            case "f": try play(.fold)
            case "k": try play(.check)
            case "c": try play(.call)
            case "r":
                guard let total = Int(step.dropFirst()) else { throw RuleError.illegalMove }
                try play(.raise(to: total))
            default:
                let text = Array(step)
                try deal(stride(from: 0, to: text.count - 1, by: 2).compactMap { Card(String(text[$0...($0 + 1)])) })
            }
        }
    }
}

extension Hand {
    /// What the decision now is about. Leaks are grouped by these words, so they must never change:
    /// "Open from CO", "BB vs BTN open", "Flop, in position, facing a bet".
    public var topic: String {
        let now = state
        guard let seat = now.actor else { return "" }
        var table = opening
        var raisers: [Int] = [], limpers: [Int] = [], callers = 0
        for event in events {
            switch event {
            case .move(let move):
                guard let seat = table.actor else { break }
                if case .raise = move { raisers.append(seat); callers = 0 }
                if move == .call, table.street == .preflop { if raisers.isEmpty { limpers.append(seat) } else { callers += 1 } }
                try? table.play(move)
            case .deal(let cards):
                try? table.deal(cards)
                raisers = []
            }
        }
        guard now.street == .preflop else {
            func order(_ seat: Int) -> Int { (seat - button - 1 + seats.count) % seats.count }
            let isLast = now.alive.allSatisfy { order($0) <= order(seat) }
            let facing = raisers.isEmpty ? "no bet yet" : raisers.count == 1 ? "facing a bet" : "facing a raise"
            return "\(now.street.name), \(isLast ? "in" : "out of") position, \(facing)"
        }

        let me = now.position(seat)
        switch raisers.count {
        case 0:
            if limpers.isEmpty { return "Open from \(me)" }
            if limpers.count == 1, (limpers[0] + 1) % seats.count == seat { return "\(me) vs \(now.position(limpers[0])) limp" }
            return "\(me) vs \(limpers.count) limper\(limpers.count == 1 ? "" : "s")"
        case 1:
            let raiser = now.position(raisers[0])
            if limpers.contains(seat) { return "\(me) limp vs \(raiser) raise" }
            if !limpers.isEmpty { return "\(me) vs raise over limpers" }
            return "\(me) vs \(raiser) open" + (callers > 0 ? " and call" : "")
        case 2 where raisers[0] == seat: return "\(me) open vs \(now.position(raisers[1])) 3-bet"
        case 3 where raisers[1] == seat: return "\(me) 3-bet vs \(now.position(raisers[2])) 4-bet"
        default: return "\(me) vs \(raisers.count + 1)-bet"
        }
    }

    /// What happened after the first `start` events, in a few words: "HJ opens to 2.5bb, BB calls. Flop: BB checks."
    /// Folds before the flop are left out, because the table shows them.
    public func story(from start: Int = 0) -> String {
        var table = opening
        var raises = 0, limpers = 0
        var streets: [(name: String, told: [String])] = [("", [])]
        for (i, event) in events.enumerated() {
            switch event {
            case .deal(let cards):
                try? table.deal(cards)
                raises = 0
                if i >= start { streets.append((table.street.name, [])) }
            case .move(let move):
                guard let seat = table.actor else { break }
                let isPreflop = table.street == .preflop
                let s = seat == hero ? "" : "s"
                var words: String?
                switch move {
                case .fold: words = isPreflop ? nil : "fold\(s)"
                case .check: words = "check\(s)"
                case .call:
                    words = isPreflop && raises == 0 ? "limp\(s)" : "call\(s)"
                    if raises == 0 { limpers += 1 }
                case .raise(let total):
                    if total >= table.bets[seat] + table.stacks[seat] {
                        words = "go\(s.isEmpty ? "" : "es") all-in for \(total.bb)"
                    } else if isPreflop {
                        words = (raises > 0 ? "\(raises + 2)-bet\(s)" : limpers > 0 ? "raise\(s)" : "open\(s)") + " to \(total.bb)"
                    } else {
                        words = raises > 0 ? "raise\(s) to \(total.bb)" : "bet\(s) \(total.bb)"
                    }
                    raises += 1
                }
                if i >= start, let words { streets[streets.count - 1].told.append((seat == hero ? "you " : table.position(seat) + " ") + words) }
                try? table.play(move)
            }
        }
        if streets.count == 1, streets[0].told.isEmpty { return start == 0 && events.isEmpty ? "You act first." : "Everyone folds to you." }
        if streets.last!.told.isEmpty, table.actor == hero { streets[streets.count - 1].told = ["you act first"] }
        return streets.filter { !$0.told.isEmpty }.map { name, told in
            let text = told.joined(separator: ", ") + "."
            return name.isEmpty ? text.prefix(1).uppercased() + text.dropFirst() : "\(name): \(text)"
        }.joined(separator: " ")
    }
}
