import Foundation
import PokerKit

extension HandState {
    /// The part of the last bet that nobody matched. It goes straight back, so it was never really in the pot.
    var uncalled: Int {
        let top = paid.sorted().suffix(2)
        return top.last! - top.first!
    }
}

extension Hand {
    /// What happened in plain words: the blinds, then one line for each of `events`.
    /// `me` is the hero: "You" on screen, "I" in a text to share.
    func log(me: String = "You") -> [String] {
        var state = opening
        let small = seats.count == 2 ? button : (button + 1) % seats.count
        let blinds = [small, (small + 1) % seats.count].filter { state.bets[$0] > 0 }
            .map { say($0, "post", state.bets[$0].money, me: me) }
        let antes: [String] = ante > 0 ? ["Everyone antes \(ante.money)"] : []
        var lines = [(antes + blinds).joined(separator: ", ")]
        for event in events {
            switch event {
            case .move(let move):
                lines.append(words(for: move, in: state, me: me))
                try? state.play(move)
            case .deal(let cards):
                try? state.deal(cards)
                lines.append("\(state.street.name) \(cards.spelled), pot \((state.pot - state.uncalled).money)")
            }
        }
        return lines
    }

    /// How it ended: money nobody called, hands shown, and in the last line who won. Empty while that is not known.
    func ending(me: String = "You") -> [String] {
        guard net != nil else { return [] }
        let state = state
        var lines: [String] = []
        if state.uncalled > 0, let seat = state.paid.firstIndex(of: state.paid.max()!) {
            lines.append(say(seat, "take", "back \(state.uncalled.money) nobody called", me: me))
        }
        if state.phase == .showdown {
            for seat in state.alive {
                guard let hole = cards[seat], hole.count == 2 else { continue }
                lines.append(say(seat, "show", "\(hole.spelled), \(Strength(state.board + hole).description.lowercased())", me: me))
            }
        }
        var pots = state.pots
        pots[pots.count - 1].amount -= state.uncalled
        let won = zip(pots, winners ?? pots.map { _ in state.alive }).filter { $0.0.amount > 0 && !$0.1.isEmpty }
        lines.append(won.enumerated().map { i, part in
            let (pot, seats) = part
            let name = won.count == 1 ? "the pot" : i == 0 ? "the main pot" : won.count == 2 ? "the side pot" : "side pot \(i)"
            let first = seats.contains(hero) ? hero : seats[0]
            let others = seats.filter { $0 != first }.map(state.position).joined(separator: " and ")
            return others.isEmpty ? say(first, "win", "\(name) of \(pot.amount.money)", me: me)
                : say(first, "split", "\(name) of \(pot.amount.money) with \(others)", me: me)
        }.joined(separator: ". "))
        return lines
    }

    /// The whole hand as text that anybody can read, for sharing. It names positions, not people.
    var text: String {
        let state = state
        let firstToAct = (button + (seats.count == 2 ? 2 : 3)) % seats.count
        var lines = ["\(smallBlind.money)/\(bigBlind.money) no-limit hold'em, \(date.formatted(date: .abbreviated, time: .omitted))", ""]
        for step in seats.indices {
            let seat = (firstToAct + step) % seats.count
            guard seats[seat].stack > 0 else { continue }
            lines.append("\(state.position(seat)) \(seats[seat].stack.money)" + (seat == hero ? " (me)" : ""))
        }
        if heroCards.count == 2 { lines += ["", "My cards: \(heroCards.spelled)"] }
        for (i, line) in log(me: "I").enumerated() {
            if isDeal(i) { lines.append("") }
            lines.append(line)
        }
        let ending = ending(me: "I")
        if !ending.isEmpty { lines += [""] + ending }
        if let net { lines += ["", "My result: \(net[hero].signedMoney)"] }
        return lines.joined(separator: "\n")
    }

    /// Whether line `index` of the log starts a new betting round.
    func isDeal(_ index: Int) -> Bool {
        guard index > 0 else { return true }
        return if case .deal = events[index - 1] { true } else { false }
    }

    /// How many events there are at the end of each betting round.
    var roundEnds: [Int] { events.indices.filter { isDeal($0 + 1) } + [events.count] }

    /// The hero's moves, by place in `events`, each with the table just before it.
    var decisions: [(id: Int, state: HandState, move: Move)] {
        events.indices.compactMap { i in
            guard case .move(let move) = events[i], case let state = state(after: i), state.actor == hero else { return nil }
            return (i, state, move)
        }
    }

    /// The hand as it stood after `count` events.
    func first(_ count: Int) -> Hand {
        var hand = self
        while hand.events.count > count { hand.undo() }
        return hand
    }

    private func words(for move: Move, in state: HandState, me: String) -> String {
        guard let seat = state.actor else { return "" }
        switch move {
        case .fold: return say(seat, "fold", me: me)
        case .check: return say(seat, "check", me: me)
        case .call:
            let amount = state.toCall(seat)
            return say(seat, "call", amount.money + (amount == state.stacks[seat] ? ", all-in" : ""), me: me)
        case .raise(let total):
            let amount = total.money + (total - state.bets[seat] == state.stacks[seat] ? ", all-in" : "")
            return state.toMatch == 0 ? say(seat, "bet", amount, me: me) : say(seat, "raise", "to \(amount)", me: me)
        }
    }

    /// "CO raises to $3", or "You raise to $3" when it is the hero.
    private func say(_ seat: Int, _ verb: String, _ rest: String = "", me: String) -> String {
        (seat == hero ? "\(me) \(verb)" : "\(opening.position(seat)) \(verb)s") + (rest.isEmpty ? "" : " " + rest)
    }
}

extension [Card] {
    /// "A♠ 10♦".
    var spelled: String { map { ($0.rank == .ten ? "10" : $0.rank.letter) + $0.suit.symbol }.joined(separator: " ") }
}
