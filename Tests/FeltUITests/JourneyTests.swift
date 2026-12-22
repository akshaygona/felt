import Foundation
import PokerKit
import Testing
@testable import FeltUI

/// A calendar and a clock that do not depend on the Mac running the tests.
private struct Clock {
    var calendar = Calendar(identifier: .gregorian)

    init(_ zone: String = "America/New_York") { calendar.timeZone = TimeZone(identifier: zone)! }

    /// Reads "2026-03-06 20:00".
    func date(_ text: String) -> Date {
        let parts = text.split { "- :".contains($0) }.map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4],
                                                  second: parts.count > 5 ? parts[5] : 0))!
    }
}

@Suite struct ResultsTests {
    private let clock = Clock()

    private func session(_ start: String, hours: Double? = 4, stakes: (Int, Int) = (50, 1_00), in moneyIn: Int, out: Int?) -> Session {
        let start = clock.date(start)
        return Session(title: "Game", start: start, end: hours.map { start + $0 * 3600 }, smallBlind: stakes.0, bigBlind: stakes.1,
                       moneyIn: moneyIn, moneyOut: out)
    }

    @Test func totalsCountFinishedMoneyAndSensibleHours() {
        let totals = Totals([
            session("2026-03-06 20:00", hours: 5, in: 100_00, out: 250_00),    // ends after midnight
            session("2026-03-05 20:00", hours: 3, in: 100_00, out: 40_00),
            session("2026-03-04 20:00", hours: 0, in: 50_00, out: 950_00),     // no length: money counts, hours do not
            session("2026-03-01 20:00", hours: 60, in: 20_00, out: 10_00),     // nobody ended it
            session("2026-03-07 20:00", hours: nil, in: 500_00, out: nil),     // still running
            session("2026-02-07 20:00", hours: 2, in: 700_00, out: nil),       // ended without a result
        ])
        #expect(totals.count == 4)
        #expect(totals.moneyIn == 270_00 && totals.moneyOut == 1_250_00 && totals.net == 980_00)
        #expect(totals.hours == 8)
        #expect(totals.perHour == 11_25)
    }

    @Test func aLosingRateIsNegativeAndNoHoursMeansNoRate() {
        #expect(Totals([session("2026-03-06 20:00", hours: 3, in: 100_00, out: 0)]).perHour == -33_33)
        #expect(Totals([session("2026-03-06 20:00", hours: 0, in: 100_00, out: 0)]).perHour == nil)
        #expect(Totals([]).perHour == nil && Totals([]).net == 0)
    }

    @Test func theRunningTotalGoesFromOldToNew() {
        let line = runningTotal([
            session("2026-03-07 20:00", in: 100_00, out: 130_00),
            session("2026-03-06 20:00", in: 100_00, out: nil),
            session("2026-03-05 20:00", in: 100_00, out: 40_00),
            session("2026-01-05 20:00", in: 100_00, out: 110_00),
        ])
        #expect(line.map(\.total) == [10_00, -50_00, -20_00])
        #expect(line.map(\.session.start) == line.map(\.session.start).sorted())
    }

    @Test func stakesAreComparedFromSmallToLarge() {
        let rows = byStakes([
            session("2026-03-01 20:00", hours: 2, stakes: (1_00, 2_00), in: 200_00, out: 100_00),
            session("2026-03-02 20:00", hours: 4, in: 100_00, out: 180_00),
            session("2026-03-03 20:00", hours: 1, in: 100_00, out: 120_00),
            session("2026-03-04 20:00", hours: 0, stakes: (5_00, 10_00), in: 100_00, out: 900_00),  // no hours to divide by
        ])
        #expect(rows.map(\.stakes) == ["$0.50/$1", "$1/$2"])
        #expect(rows.map(\.totals.perHour) == [20_00, -50_00])
    }

    @Test func periodsStopAtTheirEdges() {
        let now = clock.date("2026-12-31 23:59")
        let month = Period.month.range(now: now, calendar: clock.calendar), year = Period.year.range(now: now, calendar: clock.calendar)
        #expect(month.contains(clock.date("2026-12-01 00:00")) && month.contains(clock.date("2026-12-31 23:59:59")))
        #expect(!month.contains(clock.date("2026-11-30 23:59:59")) && !month.contains(clock.date("2027-01-01 00:00")))
        #expect(year.contains(clock.date("2026-01-01 00:00")) && year.contains(clock.date("2026-12-31 23:59:59")))
        #expect(!year.contains(clock.date("2025-12-31 23:59:59")) && !year.contains(clock.date("2027-01-01 00:00")))
        let start = Period.month.range(now: clock.date("2027-01-01 00:00"), calendar: clock.calendar)
        #expect(start.contains(clock.date("2027-01-01 00:00")) && !start.contains(now))
        #expect(Period.all.range(now: now).contains(clock.date("1999-01-01 00:00")))
    }

    @Test(arguments: [
        ([], 0),
        (["2026-12-21 00:01"], 1),
        (["2026-12-20 23:59", "2026-12-21 00:01"], 2),                                          // two minutes, two days
        (["2026-12-19 12:00", "2026-12-20 09:00", "2026-12-20 21:00"], 2),                      // nothing yet today
        (["2026-12-19 12:00"], 0),                                                              // yesterday was missed
        (["2026-12-17 12:00", "2026-12-18 12:00", "2026-12-20 12:00", "2026-12-21 12:00"], 2),  // a gap before that
    ])
    func daysInARow(days: [String], count: Int) {
        #expect(streak(days.map(clock.date), now: clock.date("2026-12-21 18:00"), calendar: clock.calendar) == count)
    }

    /// New York turns its clocks at 2:00, and in Cairo a summer day can begin at 1:00.
    @Test(arguments: [("America/New_York", "2026-03", 6...11), ("America/New_York", "2026-11", 1...4), ("Africa/Cairo", "2026-04", 21...27)])
    func daysInARowSurviveClockChanges(zone: String, month: String, days: ClosedRange<Int>) {
        let clock = Clock(zone)
        let dates = days.map { clock.date("\(month)-\($0) 12:00") }
        #expect(streak(dates, now: dates.last!, calendar: clock.calendar) == days.count)
    }

    @Test func practiceIsGroupedByCalendarWeek() {
        func answer(_ date: String, loss: Double) -> Answer {
            Answer(date: clock.date(date), drill: .hands, topic: "", question: "", loss: loss, correct: loss == 0)
        }
        let weeks = [answer("2026-12-20 00:00", loss: 0), answer("2026-12-19 23:59", loss: 1), answer("2026-12-13 08:00", loss: 0)]  // Sunday, Saturday, Sunday
            .grouped(by: .weekOfYear, \.date, calendar: clock.calendar)
        #expect(weeks.map(\.start) == [clock.date("2026-12-13 00:00"), clock.date("2026-12-20 00:00")])
        #expect(weeks.map(\.items.accuracy) == [0.5, 1] && weeks.map(\.items.averageLoss) == [0.5, 0])
    }

    @Test func anEndTimeCanBeTheNextMorning() {
        let start = clock.date("2026-12-19 20:15")
        #expect(end(after: start, at: clock.date("2026-12-19 01:30"), calendar: clock.calendar) == clock.date("2026-12-20 01:30"))
        #expect(end(after: start, at: clock.date("2026-12-25 23:00"), calendar: clock.calendar) == clock.date("2026-12-19 23:00"))
        #expect(end(after: start, at: start, calendar: clock.calendar) == start)
    }

    @Test(arguments: [("12", 12_00), ("0.25", 25), ("12.50", 12_50), ("12.5", 12_50), (".5", 50), ("5.", 5_00), ("$1,250.05", 1_250_05), ("12,50", 12_50),
                      ("", nil), (".", nil), ("$", nil), ("-5", nil), ("12.505", nil), ("1.250", nil), ("twelve", nil), ("12a", nil), ("123456789", nil), ("99999999999999999999", nil), ("٣", nil)])
    func typedDollars(text: String, cents: Int?) {
        #expect(Int(dollars: text) == cents)
        if let cents { #expect(Int(dollars: cents.typed) == cents) }
    }

    @Test func theSpreadsheetQuotesWhatItMust() {
        var first = session("2026-12-19 21:00", hours: 4.5, in: 100_00, out: 99_50)  // already the 20th in London
        first.title = "Sam's, \"the den\""
        first.notes = "Tilted\r\nWent home"
        let running = session("2026-12-20 21:00", hours: nil, stakes: (1_00, 2_00), in: 200_00, out: nil)
        #expect(csv([running, first], timeZone: clock.calendar.timeZone) == """
            Date,Title,Stakes,Hours,Money in,Money out,Result,Notes\r
            2026-12-19,"Sam's, ""the den""\",0.50/1.00,4.50,100.00,99.50,-0.50,"Tilted\r
            Went home"\r
            2026-12-20,Game,1.00/2.00,,200.00,,,\r\n
            """)
    }
}

@MainActor @Suite struct SessionEditingTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func addingThenEditingThenDeleting() throws {
        let store = Store(folder: folder)
        var draft = SessionDraft(after: nil)
        draft.start = start
        draft.length = 3 * 3600
        draft.moneyIn = "100"
        #expect(draft.applied(to: nil) == nil)  // no money out yet
        draft.add(rebuy: "50.50")
        draft.add(rebuy: "nonsense")
        draft.moneyOut = "0"
        #expect(draft.net == -150_50)
        let new = try #require(draft.applied(to: nil))
        #expect(new.title == "Poker game" && new.length == 3 * 3600 && !new.isRunning)
        store.save(new)

        draft = SessionDraft(try #require(store.sessions.first))
        #expect(draft.moneyIn == "150.50" && draft.length == 3 * 3600)
        draft.title = "Kitchen table"
        draft.moneyOut = "200"
        store.save(try #require(draft.applied(to: store.sessions[0])))
        let again = Store(folder: folder)
        #expect(again.sessions.count == 1 && again.sessions[0].id == new.id)
        #expect(again.sessions[0].title == "Kitchen table" && again.sessions[0].net == 49_50)

        again.delete(again.sessions[0])
        #expect(Store(folder: folder).sessions.isEmpty)
    }

    /// The form can be open for a while, so it must never bring back an old copy of the hands.
    @Test func editingARunningGameKeepsItsHandsAndKeepsItRunning() throws {
        let setup = TableSetup.standard()
        var session = Session(title: "Home", start: start, smallBlind: 50, bigBlind: 1_00, moneyIn: 100_00, setup: setup)
        var draft = SessionDraft(session)
        let hand = Hand(seats: setup.players.map { Seat(id: $0.id, name: $0.name, stack: $0.stack) }, button: 0, hero: 0, smallBlind: 50, bigBlind: 1_00)
        session.hands = [hand]
        session.current = hand
        draft.title = "Sam's place"
        draft.bigBlind = "5"
        let edited = try #require(draft.applied(to: session))
        #expect(edited.hands == [hand] && edited.current == hand && edited.setup == setup)
        #expect(edited.isRunning && edited.title == "Sam's place" && edited.bigBlind == 1_00)
    }

    @Test func aNewSessionStartsLikeTheLastOne() {
        let clock = Clock()
        let last = Session(title: "Club", start: start, end: start, smallBlind: 25, bigBlind: 50, moneyIn: 20_00, moneyOut: 0)
        let draft = SessionDraft(after: last, now: clock.date("2026-12-21 09:00"), calendar: clock.calendar)
        #expect(draft.title == "Club" && draft.smallBlind == "0.25" && draft.bigBlind == "0.50" && draft.moneyIn.isEmpty)
        #expect(draft.start == clock.date("2026-12-20 19:00"))
    }
}

@Suite struct HandStoryTests {
    private func cards(_ text: String) -> [Card] { text.split(separator: " ").map { Card($0)! } }

    /// The hero sits in seat 0. `script` is "f", "k", "c", "r300", or board cards.
    private func hand(_ stacks: [Int], button: Int = 0, hole: [String], _ script: String) throws -> Hand {
        var hand = Hand(seats: stacks.map { Seat(name: "", stack: $0) }, button: button, hero: 0, smallBlind: 50, bigBlind: 1_00)
        for (seat, text) in hole.enumerated() where !text.isEmpty { hand.cards[seat] = cards(text) }
        for step in script.split(separator: ",") {
            switch step.first! {
            case "f": try hand.play(.fold)
            case "k": try hand.play(.check)
            case "c": try hand.play(.call)
            case "r": try hand.play(.raise(to: Int(step.dropFirst())!))
            default: try hand.deal(cards(String(step)))
            }
        }
        if hand.state.phase == .showdown { hand.winners = hand.state.winners(cards: hand.cards) }
        return hand
    }

    @Test func aHandWithSidePots() throws {
        let hand = try hand([100_00, 20_00, 50_00], hole: ["Ks Kh", "As Ah", "Qs Qh"], "r300,r2000,r5000,c,2c Td 9h,Jc,3s")
        #expect(hand.story() == ["SB posts $0.50, BB posts $1", "You raise to $3", "SB raises to $20, all-in", "BB raises to $50, all-in", "You call $47",
                                 "Flop 2♣ 10♦ 9♥, pot $120", "Turn J♣, pot $120", "River 3♠, pot $120"])
        #expect(hand.ending() == ["You show K♠ K♥, pair of kings", "SB shows A♠ A♥, pair of aces", "BB shows Q♠ Q♥, pair of queens",
                                  "SB wins the main pot of $60. You win the side pot of $60"])
        #expect(hand.text == """
            $0.50/$1 no-limit hold'em, \(hand.date.formatted(date: .abbreviated, time: .omitted))

            BTN $100 (me)
            SB $20
            BB $50

            My cards: K♠ K♥

            SB posts $0.50, BB posts $1
            I raise to $3
            SB raises to $20, all-in
            BB raises to $50, all-in
            I call $47

            Flop 2♣ 10♦ 9♥, pot $120

            Turn J♣, pot $120

            River 3♠, pot $120

            I show K♠ K♥, pair of kings
            SB shows A♠ A♥, pair of aces
            BB shows Q♠ Q♥, pair of queens
            SB wins the main pot of $60. I win the side pot of $60

            My result: +$10
            """)
    }

    @Test func aHandThatEndsBeforeTheFlop() throws {
        let hand = try hand([Int](repeating: 100_00, count: 6), hole: ["As Kd"], "f,f,f,r300,f,f")
        #expect(hand.story().dropFirst() == ["UTG folds", "HJ folds", "CO folds", "You raise to $3", "SB folds", "BB folds"])
        #expect(hand.ending(me: "I") == ["I take back $2 nobody called", "I win the pot of $2.50"])
        #expect(hand.text.hasSuffix("I win the pot of $2.50\n\nMy result: +$1.50"))
        #expect(hand.text.contains("\nUTG $100\nHJ $100\nCO $100\nBTN $100 (me)\nSB $100\nBB $100\n"))
    }

    @Test func aSplitPotAndMoneyNobodyCouldCall() throws {
        let hand = try hand([80_00, 30_00], button: 1, hole: ["As Kd", "Ac Kh"], "r300,r8000,c,2c 7d 9h,Jc,3s")
        #expect(hand.ending() == ["You take back $50 nobody called", "You show A♠ K♦, ace high", "BTN shows A♣ K♥, ace high", "You split the pot of $60 with BTN"])
        #expect(hand.net == [0, 0])
    }

    /// Everybody folding to a shove is a small pot, however many chips went in.
    @Test func aShoveNobodyCallsIsNotABigPot() throws {
        let state = try hand([100_00, 100_00, 100_00], hole: ["As Kd"], "r10000,f,f").state
        #expect(state.pot == 101_50 && state.pot - state.uncalled == 2_50)
    }

    @Test func anUnfinishedHandHasNoEnding() throws {
        var hand = try hand([100_00, 100_00], hole: ["As Kd"], "c,k,2c 7d 9h,k,k,Jc,k,k,3s,k,k")
        #expect(hand.ending().isEmpty && !hand.text.contains("result"))
        hand.winners = [[1]]
        #expect(hand.ending().last == "BB wins the pot of $2")
        #expect(hand.first(3).events.count == 3 && hand.first(3).winners == nil)
    }

    @Test func decisionsAreTheHeroesMoves() throws {
        let hand = try hand([100_00, 100_00, 100_00], hole: ["As Kd"], "r300,f,c,2c 7d 9h,k,r400,f")
        #expect(hand.decisions.map(\.id) == [0, 5] && hand.decisions.map(\.move) == [.raise(to: 3_00), .raise(to: 4_00)])
        #expect(hand.decisions[1].state.street == .flop && hand.isDeal(4) && !hand.isDeal(5))
    }

    /// The hand page has one more betting round graded at a time and must end up with every decision.
    @Test func roundsAddUpToTheWholeHand() throws {
        let hand = try hand([100_00, 100_00, 100_00], hole: ["As Kd"], "r300,f,c,2c 7d 9h,k,r400,f")
        #expect(hand.roundEnds == [3, 7])
        #expect(hand.roundEnds.map { hand.first($0).decisions.map(\.id) } == [[0], [0, 5]])
        #expect(hand.first(7) == hand && hand.decisions.map(\.id) == [0, 5])
    }

    /// Every hand the rules allow can be told: one line per event, and an ending exactly when there is a result.
    /// Half of them stop early with only the winner known, which is how the Play tab skips the rest of a hand.
    @Test func anyHandCanBeTold() throws {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            let count = Int.random(in: 2...9, using: &random)
            var deck = Card.deck.shuffled(using: &random)
            var hand = Hand(seats: (0..<count).map { _ in Seat(name: "", stack: Int.random(in: 1...200_00, using: &random)) },
                            button: Int.random(in: 0..<count, using: &random), hero: 0, smallBlind: 50, bigBlind: 1_00, ante: Bool.random(using: &random) ? 25 : 0)
            for seat in 0..<count { hand.cards[seat] = [deck.removeLast(), deck.removeLast()] }
            let length = Bool.random(using: &random) ? Int.max : Int.random(in: 0...12, using: &random)
            while hand.events.count < length {
                let state = hand.state
                if case .act(let seat) = state.phase {
                    let range = Int.random(in: 0..<3, using: &random) == 0 ? state.raiseRange(seat) : nil
                    let passive: Move = state.toCall(seat) == 0 ? .check : Int.random(in: 0..<3, using: &random) == 0 ? .fold : .call
                    try hand.play(range.map { .raise(to: Int.random(in: $0, using: &random)) } ?? passive)
                } else if case .deal(let n) = state.phase {
                    try hand.deal((0..<n).map { _ in deck.removeLast() })
                } else { break }
            }
            let lucky = hand.state.alive.randomElement(using: &random)!
            hand.winners = hand.state.winners(cards: hand.cards) ?? hand.state.pots.map { $0.seats.contains(lucky) ? [lucky] : $0.seats }
            let story = hand.story(), ending = hand.ending()
            #expect(story.count == hand.events.count + 1 && !story.contains(""))
            #expect(ending.isEmpty == (hand.net == nil) && ending.last?.contains("pot") != false)
            if let net = hand.net { #expect(hand.text.hasSuffix("My result: \(net[0].signedMoney)")) }
        }
    }
}
