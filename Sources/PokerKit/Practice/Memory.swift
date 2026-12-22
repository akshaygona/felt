import Foundation

/// What the stored answers say about each question: which ones were missed, and when to ask them again.
public struct Memory: Sendable {
    private struct Record {
        /// Where the latest answer to it stands in the list, and when it was given.
        var place = 0
        var date = Date.distantPast
        /// Right answers in a row.
        var rights = 0
        var wasMissed = false
    }

    /// Days to wait after 1, 2, 3 and 4 right answers in a row. After one more, a missed question counts as learned.
    private static let gaps = [1.0, 3, 8, 22]

    private var records: [String: Record] = [:]
    private var topics: [String: [Bool]] = [:]
    private let count: Int
    private let now: Date

    public init(_ answers: [Answer] = [], now: Date = .now) {
        count = answers.count
        self.now = now
        for (place, answer) in answers.enumerated() {
            var record = records[answer.question] ?? Record()
            record.place = place
            record.date = answer.date
            record.rights = answer.correct ? record.rights + 1 : 0
            record.wasMissed = record.wasMissed || !answer.correct
            records[answer.question] = record
            topics[answer.topic, default: []].append(answer.correct)
        }
    }

    /// Missed questions whose time has come, the longest waiting first.
    public var due: [String] {
        records.filter { isDue($0.value) }.sorted { $0.value.place < $1.value.place }.map(\.key)
    }

    private func isDue(_ record: Record) -> Bool {
        guard record.wasMissed, record.rights <= Self.gaps.count else { return false }
        let days = now.timeIntervalSince(record.date) / 86_400
        // After a miss: four questions later, or in the next session.
        if record.rights == 0 { return count - record.place > 4 || days > 0.1 }
        // A little early, so that the same time tomorrow counts as a day.
        return days > Self.gaps[record.rights - 1] - 0.2
    }

    /// How much a question deserves to be asked next to one never seen, which gets 1. Missed ones wait for their turn in `due`.
    func weight(_ question: String) -> Double {
        guard let record = records[question] else { return 1 }
        let isWaiting = record.wasMissed && record.rights <= Self.gaps.count
        if isWaiting || count - record.place < 40 { return 0 }
        return 1 / Double(1 + record.rights)
    }

    /// The same for a topic, by how often its last 20 answers were wrong: from 1 to 4.
    func weight(topic: String) -> Double {
        guard let recent = topics[topic]?.suffix(20) else { return 1 }
        return 1 + 3 * Double(recent.count(where: { !$0 })) / Double(recent.count)
    }
}

/// How practice is going: the last 200 decisions next to the 200 before.
public struct PracticeForm: Hashable, Sendable {
    public struct Stretch: Hashable, Sendable {
        /// Big blinds given up per 100 decisions.
        public let loss: Double
        /// Share of right answers, 0 to 1.
        public let accuracy: Double

        fileprivate init?(_ answers: some Collection<Answer>, atLeast least: Int = 1) {
            guard answers.count >= least else { return nil }
            loss = answers.averageLoss * 100
            accuracy = answers.accuracy
        }
    }

    /// Nil until the first decision.
    public let recent: Stretch?
    /// Nil while there is too little to compare with.
    public let before: Stretch?
    /// Answers given today, in every drill.
    public let today: Int

    public init(_ answers: [Answer], now: Date = .now, calendar: Calendar = .current) {
        // Painting and numbers have no price, so they would only flatter the average.
        let decisions = answers.filter { $0.drill == .hands || $0.drill == .preflop }
        recent = Stretch(decisions.suffix(200))
        before = Stretch(decisions.dropLast(200).suffix(200), atLeast: 50)
        today = answers.count(where: { calendar.isDate($0.date, inSameDayAs: now) })
    }
}

/// A topic that costs money, judged by its last 30 answers, so practising it makes it disappear.
public struct Leak: Hashable, Identifiable, Sendable {
    public let topic: String
    /// The drill that trains it.
    public let drill: Answer.Drill
    /// The table it was last seen at. Nil for numbers.
    public let table: PracticeTable?
    public let count: Int
    /// Big blinds given up in total.
    public let loss: Double
    public let accuracy: Double
    public var id: String { drill.rawValue + topic }

    /// The most expensive first. Topics without a price come after that, the least known first.
    public static func all(in answers: [Answer]) -> [Leak] {
        struct Key: Hashable { let topic: String; let drill: Answer.Drill }
        let groups = Dictionary(grouping: answers) { answer in
            Key(topic: answer.topic, drill: answer.drill == .hands && Situation.topics.contains(answer.topic) ? .preflop : answer.drill)
        }
        return groups.compactMap { key, all in
            let recent = all.suffix(30)
            guard recent.contains(where: { !$0.correct }) else { return nil }
            return Leak(topic: key.topic, drill: key.drill, table: PracticeTable(question: recent.last!.question), count: recent.count,
                        loss: recent.reduce(0) { $0 + $1.loss }, accuracy: recent.accuracy)
        }
        .sorted { ($0.loss, 1 - $0.accuracy, $1.topic) > ($1.loss, 1 - $1.accuracy, $0.topic) }
    }
}

extension Memory {
    /// A situation to paint: weak ones are more likely.
    public func pick(from situations: [Situation], seed: UInt64) -> Situation? {
        var random = SplitMix(state: seed)
        return situations.map { weight(topic: $0.topic) }.pick(using: &random).map { situations[$0] }
    }
}
