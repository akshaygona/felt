import Foundation
import PokerKit

/// What the session form holds while it is open. Amounts stay text until they are saved.
struct SessionDraft: Equatable {
    var title = ""
    var start: Date
    /// Seconds. 0 means the length is not known.
    var length: TimeInterval = 0
    var smallBlind = "0.50"
    var bigBlind = "1"
    var moneyIn = ""
    var moneyOut = ""
    var notes = ""

    /// A new session. It starts like the last one, at the same place and stakes, on the latest evening.
    init(after last: Session?, now: Date = .now, calendar: Calendar = .current) {
        start = calendar.nextDate(after: now, matching: DateComponents(hour: 19), matchingPolicy: .nextTime, direction: .backward) ?? now
        guard let last else { return }
        title = last.title
        smallBlind = last.smallBlind.typed
        bigBlind = last.bigBlind.typed
    }

    init(_ session: Session) {
        title = session.title
        start = session.start
        length = max(0, session.end?.timeIntervalSince(session.start) ?? 0)
        smallBlind = session.smallBlind.typed
        bigBlind = session.bigBlind.typed
        moneyIn = session.moneyIn.typed
        moneyOut = session.moneyOut?.typed ?? ""
        notes = session.notes
    }

    /// Won or lost, as soon as both amounts are there.
    var net: Int? {
        guard let moneyIn = Int(dollars: moneyIn), let moneyOut = Int(dollars: moneyOut) else { return nil }
        return moneyOut - moneyIn
    }

    mutating func add(rebuy: String) {
        guard let amount = Int(dollars: rebuy) else { return }
        moneyIn = ((Int(dollars: moneyIn) ?? 0) + amount).typed
    }

    /// `old` with these values, or a new session when it is nil. Nil while an amount is missing.
    /// Whatever the form does not show stays as it is, above all the recorded hands.
    func applied(to old: Session?) -> Session? {
        guard let smallBlind = Int(dollars: smallBlind), let bigBlind = Int(dollars: bigBlind), bigBlind > 0,
              let moneyIn = Int(dollars: moneyIn) else { return nil }
        var session = old ?? Session(title: "", smallBlind: smallBlind, bigBlind: bigBlind, moneyIn: moneyIn)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        session.title = title.isEmpty ? "Poker game" : title
        session.start = start
        session.moneyIn = moneyIn
        session.notes = notes
        // A game that is still running gets its stakes, end and money out from the Play tab.
        if old?.isRunning == true { return session }
        guard let moneyOut = Int(dollars: moneyOut) else { return nil }
        session.smallBlind = smallBlind
        session.bigBlind = bigBlind
        session.moneyOut = moneyOut
        session.end = start + length
        return session
    }
}
