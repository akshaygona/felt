import Foundation
import PokerKit

/// Which sessions and answers the Journey tab counts.
enum Period: String, CaseIterable {
    case month = "This month", year = "This year", all = "All time"

    func range(now: Date = .now, calendar: Calendar = .current) -> Range<Date> {
        guard self != .all, let interval = calendar.dateInterval(of: self == .month ? .month : .year, for: now) else {
            return Date.distantPast..<Date.distantFuture
        }
        // `DateInterval.contains` would also count the first moment of the next month.
        return interval.start..<interval.end
    }
}

extension Session {
    var isRunning: Bool { end == nil && moneyOut == nil }

    /// Seconds played, or nil when the times cannot be right: still running, no length given, or a game nobody ended for a day.
    var length: TimeInterval? {
        guard let seconds = end?.timeIntervalSince(start), (60...86_400).contains(seconds) else { return nil }
        return seconds
    }

    var stakes: String { "\(smallBlind.money)/\(bigBlind.money)" }
}

/// Money over many sessions. A session without a result does not count.
struct Totals {
    private(set) var count = 0
    private(set) var moneyIn = 0
    private(set) var moneyOut = 0
    private(set) var hours = 0.0
    private var timedNet = 0

    init(_ sessions: [Session]) {
        for session in sessions {
            guard let net = session.net else { continue }
            count += 1
            moneyIn += session.moneyIn
            moneyOut += session.moneyIn + net
            if let length = session.length {
                hours += length / 3600
                timedNet += net
            }
        }
    }

    var net: Int { moneyOut - moneyIn }
    /// Cents per hour, only from sessions whose length is known, so money without hours cannot inflate it.
    var perHour: Int? { hours > 0 ? Int((Double(timedNet) / hours).rounded()) : nil }
}

/// Finished sessions, oldest first, each with the total after it.
func runningTotal(_ sessions: [Session]) -> [(session: Session, total: Int)] {
    var total = 0
    return sessions.filter { $0.net != nil }.sorted { $0.start < $1.start }.map { session in
        total += session.net!
        return (session, total)
    }
}

/// The totals at each stake that has hours to divide by, smallest stake first.
func byStakes(_ sessions: [Session]) -> [(stakes: String, totals: Totals)] {
    Dictionary(grouping: sessions) { [$0.bigBlind, $0.smallBlind] }
        .sorted { $0.key.lexicographicallyPrecedes($1.key) }
        .map { ($0.value[0].stakes, Totals($0.value)) }
        .filter { $0.1.perHour != nil }
}

/// Days in a row with practice. Today counts as soon as it has an answer and breaks nothing before that.
func streak(_ dates: [Date], now: Date = .now, calendar: Calendar = .current) -> Int {
    let days = Set(dates.grouped(by: .day, { $0 }, calendar: calendar).map(\.start))
    // Twelve hours before a day starts is always the day before, also when the clocks change.
    func before(_ day: Date) -> Date { calendar.startOfDay(for: day - 12 * 3600) }
    var day = calendar.startOfDay(for: now)
    if !days.contains(day) { day = before(day) }
    var count = 0
    while days.contains(day) { count += 1; day = before(day) }
    return count
}

/// When a game that began at `start` ended, if the clock showed the time of `clock`. That can be after midnight.
func end(after start: Date, at clock: Date, calendar: Calendar = .current) -> Date {
    let time = calendar.dateComponents([.hour, .minute], from: clock)
    if time == calendar.dateComponents([.hour, .minute], from: start) { return start }
    return calendar.nextDate(after: start, matching: time, matchingPolicy: .nextTime) ?? start
}

extension Array {
    /// Splits into calendar days, weeks or months, oldest first. It asks the calendar once per group and not once per
    /// item, because years of practice are a lot of answers.
    func grouped(by unit: Calendar.Component, _ date: (Element) -> Date, calendar: Calendar = .current) -> [(start: Date, items: [Element])] {
        var groups: [(span: DateInterval, items: [Element])] = []
        for item in sorted(by: { date($0) < date($1) }) {
            let day = date(item)
            if let span = groups.last?.span, day < span.end {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append((calendar.dateInterval(of: unit, for: day)!, [item]))
            }
        }
        return groups.map { ($0.span.start, $0.items) }
    }
}
