import Foundation
import Observation
import PokerKit

/// When the best move is shown on my turn.
enum AdviceTiming: String, CaseIterable, Identifiable {
    case atOnce, afterChoice, off

    static let note = "Casinos do not allow advice at the table."
    var id: Self { self }
    var name: String {
        switch self {
        case .atOnce: "At once"
        case .afterChoice: "After I choose"
        case .off: "Off, record only"
        }
    }
}

/// A running game. Follows each hand tap by tap, asks the Advisor before its answer is needed, and saves after every
/// event, so a `Game` made from the stored session carries on exactly where this one was.
@MainActor @Observable
final class Game: Identifiable {
    /// The next thing to do.
    enum Step: Hashable {
        /// Pick the cards in `picks`: mine, the board's, or the ones a player shows.
        case cards
        /// This seat has to act.
        case act(Int)
        /// My move is in, and the best one is on screen next to it.
        case answer
        case showdown
        case over
    }

    let id: UUID
    private(set) var session: Session
    /// The best move at my latest decision. Nil until the first answer arrives.
    private(set) var advice: Advice?
    /// The table `advice` is about.
    private(set) var asked: HandState?
    /// My move, while the answer to it is on screen.
    private(set) var chosen: Move?
    /// My decisions in the finished hand, once they are graded.
    private(set) var grades: [GradedMove]?

    private(set) var suit: Suit?
    private(set) var picks: [Card?] = []
    /// The place in `picks` that the next card fills.
    private(set) var slot = 0
    /// The player whose shown cards are being picked.
    private(set) var showing: Int?
    /// I am out of the hand and only want to say who won it.
    private(set) var isSkipping = false
    /// The winners of the pots that are settled already.
    private(set) var awarded: [[Int]] = []
    /// Goes up with every tap that commits something, for haptics.
    private(set) var taps = 0
    /// The game was ended or discarded, so its screen can close.
    private(set) var isClosed = false

    var timing: AdviceTiming {
        didSet {
            guard timing != oldValue else { return }
            chosen = nil
            think()
        }
    }

    /// The session before each change of the players since the hand ended, so undo can take those back.
    private var fixes: [Session] = []
    private let store: Store
    private let advisor: Advisor
    private var work: Task<Void, Never>?

    /// Carries on with a saved game. Nil when it has no hand to go back to.
    init?(_ session: Session, store: Store, timing: AdviceTiming, advisor: Advisor = Advisor()) {
        guard session.current != nil, session.setup != nil else { return nil }
        id = session.id
        self.session = session
        self.store = store
        self.timing = timing
        self.advisor = advisor
        changed()
    }

    /// Starts a game and deals the first hand. Nil when `setup.problem` is not.
    convenience init?(start setup: TableSetup, store: Store, timing: AdviceTiming, advisor: Advisor = Advisor()) {
        var session = Session(title: setup.name, smallBlind: setup.smallBlind, bigBlind: setup.bigBlind,
                              moneyIn: setup.players.first { $0.id == setup.hero }?.stack ?? 0, setup: setup)
        session.current = Self.deal(session, button: setup.button ?? setup.hero)
        self.init(session, store: store, timing: timing, advisor: advisor)
    }

    var hand: Hand { session.current! }
    var state: HandState { hand.state }
    var setup: TableSetup { session.setup! }
    var myStack: Int { session.chips(setup.hero) }
    var hasFolded: Bool { state.folded[hand.hero] }

    var step: Step {
        if chosen != nil { return .answer }
        let phase = state.phase
        if hand.winners != nil || phase == .over { return .over }
        if showing != nil || hand.heroCards.count < 2 { return .cards }
        if isSkipping { return .showdown }
        switch phase {
        case .deal: return .cards
        case .act(let seat): return .act(seat)
        case .showdown: return .showdown
        case .over: return .over
        }
    }

    // MARK: Cards

    /// What the cards in `picks` are: "Your cards", "Flop", "Sam's cards".
    var cardsTitle: String {
        if let showing { return "\(hand.seats[showing].name)'s cards" }
        return hand.heroCards.count < 2 ? "Your cards" : Street(rawValue: state.street.rawValue + 1)?.name ?? ""
    }

    func isUsed(_ card: Card) -> Bool {
        hand.usedCards.contains(card) || picks.indices.contains { $0 != slot && picks[$0] == card }
    }

    /// Nil goes back to the four suits.
    func pick(_ suit: Suit?) { self.suit = suit }

    /// The last rank finishes the cards and moves on by itself.
    func pick(_ rank: Rank) {
        guard let suit, picks.indices.contains(slot), !isUsed(Card(rank, suit)) else { return }
        picks[slot] = Card(rank, suit)
        self.suit = nil
        taps += 1
        if let empty = picks.firstIndex(of: nil) { slot = empty; return }
        let cards = picks.compactMap { $0 }
        if let seat = showing {
            session.current!.cards[seat] = cards
            showing = nil
            session.current!.winners = state.winners(cards: hand.cards)
        } else if hand.heroCards.count < 2 {
            session.current!.cards[hand.hero] = cards
        } else {
            try? session.current!.deal(cards)
        }
        changed()
    }

    /// Picks one of the chosen cards again.
    func redo(_ index: Int) {
        suit = nil
        slot = index
    }

    /// Picks the cards a player shows at the end.
    func show(_ seat: Int) {
        picks = hand.cards[seat] ?? [nil, nil]
        session.current!.cards[seat] = nil
        showing = seat
        slot = 0
    }

    // MARK: Moves

    func play(_ move: Move) {
        let isMine = state.actor == hand.hero
        chosen = nil
        guard (try? session.current!.play(move)) != nil else { return }
        guard isMine, timing == .afterChoice else { return changed() }
        chosen = move
        taps += 1
        store.save(session)
        // The answer keeps coming in. Only a raise to a size it does not cover needs the round solved with that size in it.
        guard case .raise = move, advice?.options.contains(where: { $0.move == move }) != true else { return }
        work?.cancel()
        let hand = hand, advisor = advisor
        work = Task {
            let graded = await advisor.review(hand).last
            if !Task.isCancelled, let graded { advice = graded.advice }
        }
    }

    /// Leaves the answer that was shown after my move.
    func proceed() {
        chosen = nil
        changed()
    }

    /// A tap on the table. Until I have my cards it moves the dealer button, and later it plays everyone before that
    /// seat: they fold to a bet and check when there is none. It stops at my turn, which is mine to decide.
    @discardableResult
    func tap(_ seat: Int) -> Bool {
        if chosen != nil { proceed() }
        if hand.heroCards.isEmpty {
            let picked = (picks, slot, suit)
            session.current = Self.deal(session, button: hand.seats[seat].id) ?? hand
            changed()
            (picks, slot, suit) = picked
            return false
        }
        guard case .act = step else { return false }
        var next = state, moves: [Move] = [], passedMe = false
        while let actor = next.actor, actor != seat {
            let move: Move = next.toCall(actor) > 0 ? .fold : .check
            passedMe = passedMe || actor == hand.hero
            if !passedMe { moves.append(move) }
            guard (try? next.play(move)) != nil else { return false }
        }
        guard next.actor == seat || next.alive == [seat], !moves.isEmpty else { return false }
        for move in moves { try? session.current!.play(move) }
        changed()
        return true
    }

    // MARK: The end of a hand

    /// Leaves the rest of the hand out and goes straight to who won it.
    func skipToWinner() {
        if chosen != nil { proceed() }
        isSkipping = true
        suit = nil
        picks = []
    }

    /// The pot that needs a winner next, with a name when there is more than one to win.
    var openPot: (name: String?, amount: Int, seats: [Int]) {
        let pots = state.pots
        let contested = pots.count { $0.seats.count > 1 }
        if isSkipping || contested < 2 { return (nil, pots.filter { $0.seats.count > 1 }.reduce(0) { $0 + $1.amount }, state.alive) }
        let pot = pots[min(awarded.count, pots.count - 1)]
        return (awarded.isEmpty ? "Main pot" : contested > 2 ? "Side pot \(awarded.count)" : "Side pot", pot.amount, pot.seats)
    }

    /// Gives the open pot to these seats. Money that only one player can win goes back to them without asking.
    func award(_ seats: [Int]) {
        let pots = state.pots
        if isSkipping {
            awarded = pots.map { pot in pot.seats.contains(where: seats.contains) ? pot.seats.filter(seats.contains) : pot.seats }
        } else {
            awarded.append(seats)
            while awarded.count < pots.count, pots[awarded.count].seats.count == 1 { awarded.append(pots[awarded.count].seats) }
        }
        guard awarded.count == pots.count else { return taps += 1 }
        session.current!.winners = awarded
        changed()
    }

    /// Players who need chips, or have to leave, before the next hand.
    var busted: [Player] { setup.players.filter { session.chips($0.id) == 0 && !session.isAway($0.id) } }

    /// Me and at least one more player have chips for another hand.
    var canGoOn: Bool { Self.deal(filed, button: nextButton) != nil }

    /// Files the finished hand and deals the next one.
    func next() {
        guard step == .over, busted.isEmpty else { return }
        var after = filed
        after.current = Self.deal(after, button: nextButton)
        guard after.current != nil else { return }
        session = after
        isSkipping = false
        awarded = []
        changed()
    }

    /// The session with the current hand moved to the finished ones, and everyone's chips updated.
    private var filed: Session {
        var after = session
        for seat in hand.seats { after.stacks[seat.id]? = session.chips(seat.id) }
        after.hands.append(hand)
        after.current = nil
        return after
    }

    /// The next player after the last dealer who gets cards. Counts back along the old seats first, so it still works
    /// when the dealer has left.
    private var nextButton: UUID {
        let ids = setup.players.map(\.id), count = hand.seats.count
        let last = (0..<count).lazy.compactMap { ids.firstIndex(of: self.hand.seats[(self.hand.button - $0 + count) % count].id) }.first ?? 0
        return (1...ids.count).map { ids[(last + $0) % ids.count] }.first { session.chips($0) > 0 && !session.isAway($0) } ?? setup.hero
    }

    /// Everyone who has chips and is not sitting out. Nil when that leaves out me, or everybody else.
    private static func deal(_ session: Session, button: UUID) -> Hand? {
        guard let setup = session.setup else { return nil }
        let seats = setup.players.enumerated().compactMap { place, player -> Seat? in
            let stack = session.stacks[player.id] ?? 0
            guard stack > 0, !session.isAway(player.id) else { return nil }
            return Seat(id: player.id, name: player.name.isEmpty ? "Player \(place + 1)" : player.name, stack: stack)
        }
        guard seats.count > 1, let hero = seats.firstIndex(where: { $0.id == setup.hero }) else { return nil }
        return Hand(seats: seats, button: seats.firstIndex { $0.id == button } ?? hero, hero: hero, smallBlind: setup.smallBlind,
                    bigBlind: setup.bigBlind, ante: setup.ante, chip: setup.smallestChip)
    }

    // MARK: Undo

    var canUndo: Bool { suit != nil || !hand.cards.isEmpty || !session.hands.isEmpty || picks.contains { $0 != nil } }

    /// Takes back the last tap that did something, all the way into the hands before this one.
    func undo() {
        if suit != nil { return suit = nil }
        if let before = fixes.popLast() {
            session = before
            return store.save(session)
        }
        if picks.contains(nil), let last = picks.lastIndex(where: { $0 != nil }) {
            picks[last] = nil
            slot = last
            return
        }
        var again: [Card] = []
        chosen = nil
        if let seat = showing {
            if !picks.contains(nil) { session.current!.cards[seat] = picks.compactMap { $0 } }
            showing = nil
        } else if hand.winners == nil, !awarded.isEmpty || isSkipping {
            isSkipping = isSkipping && !awarded.isEmpty
            awarded = []
        } else if hand.winners != nil {
            session.current!.winners = nil
            awarded = []
        } else if let last = hand.events.last {
            session.current!.undo()
            session.current!.cards = hand.cards.filter { $0.key == hand.hero }
            if case .deal(let cards) = last { again = cards }
        } else if !hand.cards.isEmpty {
            again = hand.heroCards
            session.current!.cards = [:]
        } else if let last = session.hands.popLast() {
            for (seat, amount) in zip(last.seats, last.net ?? []) { session.stacks[seat.id]? -= amount }
            session.current = last
        }
        changed()
        // The cards come back too, so fixing one does not mean picking them all.
        if !again.isEmpty { (picks, slot) = (again, again.count - 1) }
    }

    // MARK: Players and money

    /// One tap for a player who is out of chips: the same buy-in again.
    func rebuy(_ id: UUID) {
        guard let buyIn = setup.players.first(where: { $0.id == id })?.stack else { return }
        fixes.append(session)
        session.stacks[id, default: 0] += buyIn
        if id == setup.hero { session.moneyIn += buyIn }
        store.save(session)
    }

    func remove(_ id: UUID) {
        fixes.append(session)
        session.setup!.players.removeAll { $0.id == id }
        session.stacks[id] = nil
        store.save(session)
    }

    /// Takes over the Players sheet, where each `stack` is what the player has now. A hand nobody has acted in is dealt
    /// again; otherwise the changes wait for the next one.
    func change(_ players: [Player], away: Set<UUID>, bought: Int = 0) {
        if step == .over { fixes.append(session) }
        for player in players { session.stacks[player.id, default: 0] += player.stack - session.chips(player.id) }
        session.stacks = session.stacks.filter { id, _ in players.contains { $0.id == id } }
        let buyIns = Dictionary(uniqueKeysWithValues: setup.players.map { ($0.id, $0.stack) })
        let dealer = hand.seats[hand.button].id
        session.setup!.players = players.map { Player(id: $0.id, name: $0.name, stack: buyIns[$0.id] ?? $0.stack) }
        session.away = away
        session.moneyIn += bought
        guard hand.events.isEmpty, hand.winners == nil else { return store.save(session) }
        let isDealerIn = players.contains { $0.id == dealer && $0.stack > 0 } && !away.contains(dealer)
        guard var again = Self.deal(session, button: isDealerIn ? dealer : nextButton) else { return store.save(session) }
        again.cards[again.hero] = hand.cards[hand.hero]
        session.current = again
        changed()
    }

    /// Nothing has been recorded, so the game can be thrown away.
    var isEmpty: Bool { session.hands.isEmpty && hand.events.isEmpty }

    func end(title: String, notes: String, moneyIn: Int, moneyOut: Int) {
        var done = hand.events.isEmpty ? session : filed
        done.current = nil
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { done.title = title }
        done.notes = notes
        done.moneyIn = moneyIn
        done.moneyOut = moneyOut
        done.end = .now
        work?.cancel()
        store.save(done)
        isClosed = true
    }

    func discard() {
        work?.cancel()
        store.delete(session)
        isClosed = true
    }

    // MARK: Saving and thinking

    private func changed() {
        var count = 0
        if showing != nil || hand.heroCards.count < 2 { count = 2 } else if case .deal(let cards) = state.phase { count = cards }
        picks = [Card?](repeating: nil, count: count)
        slot = 0
        suit = nil
        fixes = []
        taps += 1
        store.save(session)
        think()
    }

    /// Starts on whatever is needed next and drops what is not needed any more.
    private func think() {
        work?.cancel()
        (advice, asked, grades) = (nil, nil, nil)
        let hand = hand, state = state, advisor = advisor
        if step == .over {
            work = Task {
                let graded = await advisor.review(hand)
                if !Task.isCancelled { grades = graded }
            }
        } else if timing == .off || hasFolded {
            return
        } else if step == .act(hand.hero) {
            asked = state
            work = Task {
                for await better in advisor.advice(for: hand) where !Task.isCancelled { advice = better }
            }
        } else if state.actor != nil {
            work = Task { await advisor.strategy(for: hand) }
        }
    }
}

extension Session {
    func isAway(_ id: UUID) -> Bool { away?.contains(id) == true }

    /// What a player has now: the chips before this hand, less what is in the pot, plus what they won.
    func chips(_ id: UUID) -> Int {
        let before = stacks[id] ?? 0
        guard let current, let seat = current.seats.firstIndex(where: { $0.id == id }) else { return before }
        return max(0, before + (current.net?[seat] ?? -current.state.paid[seat]))
    }
}

/// A raise that takes one tap.
struct RaiseSize: Hashable {
    let label: String
    let total: Int
}

extension HandState {
    /// The usual raises for whoever acts now, small to large, rounded to the smallest chip and legal. All-in comes last.
    var raiseSizes: [RaiseSize] {
        guard let seat = actor, let range = raiseRange(seat) else { return [] }
        let least = (range.lowerBound + chip - 1) / chip * chip
        let bet = Double(toMatch), full = Double(pot + toCall(seat))
        let wanted: [(label: String, amount: Double)]
        if street == .preflop {
            wanted = [("2x", 2 * bet), ("2.5x", 2.5 * bet), ("3x", 3 * bet), ("4x", 4 * bet)]
        } else {
            wanted = [("1/3 pot", bet + full / 3), ("1/2 pot", bet + full / 2), ("3/4 pot", bet + full * 0.75), ("Pot", bet + full)]
        }
        var sizes: [RaiseSize] = []
        for (label, amount) in wanted {
            let total = max(least, Int((amount / Double(chip)).rounded()) * chip)
            // Two sizes can round to the same chips. The one that is exact keeps its name.
            if total == sizes.last?.total, Double(total) == amount { sizes.removeLast() }
            if total < range.upperBound, total != sizes.last?.total { sizes.append(RaiseSize(label: label, total: total)) }
        }
        return sizes + [RaiseSize(label: "All-in", total: range.upperBound)]
    }
}

extension TableSetup {
    /// What has to be fixed before a game can start, or nil.
    var problem: String? {
        if smallBlind <= 0 || bigBlind <= 0 { return "The blinds must be above zero." }
        if smallBlind > bigBlind { return "The small blind is bigger than the big blind." }
        if players.count < 2 { return "Add at least one more player." }
        if let place = players.firstIndex(where: { $0.stack <= 0 }) {
            return "\(players[place].name.isEmpty ? "Player \(place + 1)" : players[place].name) needs a buy-in."
        }
        if let odd = [smallBlind, bigBlind, ante].first(where: { $0 % smallestChip != 0 && Chip.stack($0, from: chips).rest != 0 }) {
            return "These chips cannot make \(odd.money)."
        }
        return nil
    }
}

extension Int {
    /// Reads typed money as cents: "12", "0.25", "12.5", "$1,200". Nil when it is not an amount.
    init?(dollars text: String) {
        let parts = text.replacing(Locale.current.decimalSeparator ?? ".", with: ".").filter { !"$, ".contains($0) }
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts[0].count <= 7, parts.contains(where: { !$0.isEmpty }),
              parts.joined().allSatisfy({ "0"..."9" ~= $0 }) else { return nil }
        let cents = parts.count == 2 ? parts[1] : ""
        guard cents.count <= 2 else { return nil }
        self = (Int(parts[0]) ?? 0) * 100 + (Int(cents) ?? 0) * (cents.count == 1 ? 10 : 1)
    }
}
