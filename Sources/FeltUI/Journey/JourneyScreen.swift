import Charts
import PokerKit
import SwiftUI

/// The story so far, in money and in skill.
struct JourneyScreen: View {
    /// Opens the Practice tab.
    var practise: () -> Void = {}
    /// Only pictures set this, so that they always look the same.
    var today: Date?
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var period = Period.all
    @State private var isAdding = false

    var body: some View {
        let _ = phase  // Coming back to the app draws this again, so "This month" is never an old month.
        let now = today ?? .now
        let range = period.range(now: now)
        let sessions = store.sessions.filter { range.contains($0.start) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if !store.sessions.isEmpty || !store.answers.isEmpty {
                        Picker("Period", selection: $period) { ForEach(Period.allCases, id: \.self) { Text($0.rawValue) } }
                            .pickerStyle(.segmented).labelsHidden()
                    }
                    if store.sessions.isEmpty {
                        EmptyPart(icon: "chart.line.uptrend.xyaxis", title: "Your results go here",
                                  text: "What you won or lost, what you make per hour, and how it adds up over time.",
                                  button: "Add a session") { isAdding = true }
                    } else {
                        MoneyPart(sessions: sessions, period: period)
                    }
                    if store.answers.isEmpty {
                        EmptyPart(icon: "target", title: "Your skill goes here",
                                  text: "What your mistakes cost and how often you are right, week by week.",
                                  button: "Start practising", action: practise)
                    } else {
                        SkillPart(weeks: store.answers.filter { range.contains($0.date) }.grouped(by: .weekOfYear, \.date),
                                  streak: streak(store.answers.map(\.date), now: now), period: period)
                    }
                    if !store.sessions.isEmpty { SessionList(sessions: sessions, period: period) }
                    if !store.sessions.isEmpty || !store.answers.isEmpty { DataPart(sessions: store.sessions) }
                }
                .padding(16)
            }
            .background(Color.page)
            .foregroundStyle(Color.ink)
            .navigationTitle("Journey")
            .toolbar { Button("Add a session", systemImage: "plus") { isAdding = true } }
            .sheet(isPresented: $isAdding) { SessionForm(after: store.sessions.first) }
        }
    }
}

private extension Period {
    /// "No sessions this month", "No sessions yet".
    func none(_ what: String) -> String { "No \(what) \(self == .all ? "yet" : rawValue.lowercased())" }
}

/// What will be here, and the one button that gets it started.
private struct EmptyPart: View {
    let icon: String
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon).font(.title).foregroundStyle(Color.brass).accessibilityHidden(true)
            Text(title).heading()
            Text(text).font(.body).foregroundStyle(Color.dim)
            Button(button, action: action).buttonStyle(BigButton(color: .brass, ink: .page)).padding(.top, 8)
        }
        .panel()
    }
}

private struct MoneyPart: View {
    let sessions: [Session]
    let period: Period
    @State private var touched: Int?

    var body: some View {
        let line = runningTotal(sessions)
        let totals = Totals(sessions)
        let point = touched.flatMap { line.indices.contains($0 - 1) ? line[$0 - 1] : nil }
        let stakes = byStakes(sessions)
        let caption: String = point.map { "\($0.session.net!.signedMoney) on \($0.session.start.day), \($0.session.title)" }
            ?? (line.isEmpty ? period.none("finished sessions") : totals.count.counted("session"))
        let start = TrendLine.Point(id: 0, value: 0, name: "Start", spoken: "$0")
        let points: [TrendLine.Point] = line.enumerated().map { i, point in
            TrendLine.Point(id: i + 1, value: Double(point.total) / 100, name: "\(point.session.start.day), \(point.session.title)",
                            spoken: "\(point.session.net!.spokenResult), \(point.total.spokenResult) in total")
        }
        let digits = totals.hours < 100 ? 0...1 : 0...0
        let pace: [Stat] = totals.perHour.map {
            [Stat(value: totals.hours.formatted(.number.precision(.fractionLength(digits))), label: "Hours"),
             Stat(value: $0.signedMoney, label: "Per hour", color: $0.tone)]
        } ?? []
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                BigResult(cents: point?.total ?? (touched == 0 ? 0 : totals.net))
                Text(caption).font(.subheadline).foregroundStyle(Color.dim).lineLimit(1)
            }
            if !line.isEmpty {
                TrendLine(title: "Running total by session", points: [start] + points, touched: $touched, isResult: true,
                          ends: [line.count == 1 ? "" : line[0].session.start.day, line.last!.session.start.day], label: { Int(($0 * 100).rounded()).money })
                    .frame(height: 190)
                StatRow(stats: [Stat(value: totals.moneyIn.money, label: "Money in"), Stat(value: totals.moneyOut.money, label: "Money out")] + pace)
            }
            if stakes.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Per hour by stakes").caption()
                    StakesChart(rows: stakes)
                }
            }
        }
    }
}

/// Dollars per hour at each stake, smallest stake first.
private struct StakesChart: View {
    let rows: [(stakes: String, totals: Totals)]
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = 46

    var body: some View {
        let rates = rows.map { $0.totals.perHour! }
        // Room for the figures at the ends of the bars.
        let left: CGFloat = rates.min()! < 0 ? 72 : 0, right: CGFloat = rates.max()! > 0 ? 72 : 0
        Chart {
            ForEach(rows.indices, id: \.self) { i in
                BarMark(x: .value("Per hour", Double(rates[i]) / 100), y: .value("Stakes", rows[i].stakes), height: .fixed(14))
                    .foregroundStyle(rates[i].tone)
                    .cornerRadius(4)
                    .annotation(position: rates[i] < 0 ? .leading : .trailing, spacing: 6) {
                        Text(rates[i].signedMoney).figure(.subheadline).foregroundStyle(Color.ink)
                    }
                    .accessibilityLabel(rows[i].stakes)
                    .accessibilityValue("\(rates[i].spokenResult) per hour, \(hours(i)) played")
            }
            RuleMark(x: .value("Zero", 0)).lineStyle(StrokeStyle(lineWidth: 1)).foregroundStyle(Color.ink.opacity(0.35)).accessibilityHidden(true)
        }
        .chartXAxis(.hidden)
        .chartXScale(range: .plotDimension(startPadding: left, endPadding: right))
        .chartYAxis {
            AxisMarks(preset: .extended, position: .leading) { mark in
                AxisValueLabel(horizontalSpacing: 12) {
                    if let i = rows.firstIndex(where: { $0.stakes == mark.as(String.self) }) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(rows[i].stakes).figure(.subheadline, weight: .semibold).foregroundStyle(Color.ink)
                            Text(hours(i)).font(.caption).foregroundStyle(Color.dim)
                        }
                    }
                }
            }
        }
        .frame(height: CGFloat(rows.count) * rowHeight)
    }

    private func hours(_ row: Int) -> String { Int(rows[row].totals.hours.rounded()).counted("hour") }
}

private struct SkillPart: View {
    let weeks: [(start: Date, items: [Answer])]
    let streak: Int
    let period: Period
    @State private var touched: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skill").heading()
            VStack(alignment: .leading, spacing: 22) {
                if weeks.isEmpty {
                    Text(period.none("practice")).font(.body).foregroundStyle(Color.dim)
                } else {
                    trend("Big blinds lost per decision", \.averageLoss) { $0.formatted(.number.precision(.fractionLength(2))) }
                    trend("Right decisions", \.accuracy, includesZero: false, ends: [weeks[0].start.day, weeks[weeks.count - 1].start.day]) {
                        $0.formatted(.percent.precision(.fractionLength(0)))
                    }
                }
                StatRow(stats: [Stat(value: weeks.reduce(0) { $0 + $1.items.count }.formatted(), label: "Decisions practised"),
                                Stat(value: "\(streak)", label: "Days in a row")])
            }
            .panel()
        }
    }

    /// The figure is the week marked on the line: the one under the finger, or else the latest.
    private func trend(_ title: String, _ measure: @escaping ([Answer]) -> Double, includesZero: Bool = true, ends: [String] = [],
                       _ text: @escaping (Double) -> String) -> some View {
        // Weeks since the first one, so weeks without practice leave a gap of the right width.
        let first = weeks[0].start, week: TimeInterval = 7 * 86_400
        let places: [Int] = weeks.map { Int(($0.start.timeIntervalSince(first) / week).rounded()) }
        let marked = weeks[places.firstIndex { $0 == touched } ?? weeks.count - 1]
        let points: [TrendLine.Point] = zip(places, weeks).map { place, week in
            TrendLine.Point(id: place, value: measure(week.items), name: "Week of \(week.start.day)", spoken: text(measure(week.items)))
        }
        return VStack(alignment: .leading, spacing: 8) {
            Stat(value: text(measure(marked.items)), label: "\(title), week of \(marked.start.formatted(.dateTime.month(.abbreviated).day()))")
            if weeks.count > 1 {
                TrendLine(title: "\(title) by week", points: points, touched: $touched, includesZero: includesZero, ends: ends, label: text)
                    .frame(height: ends.isEmpty ? 84 : 104)
            }
        }
    }
}

private struct SessionList: View {
    let sessions: [Session]
    let period: Period

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text("Sessions").heading()
            if sessions.isEmpty { Text(period.none("sessions")).font(.body).foregroundStyle(Color.dim).padding(.top, 8) }
            ForEach(sessions.grouped(by: .month, \.start).reversed(), id: \.start) { month in
                let totals = Totals(month.items)
                HStack {
                    Text(month.start, format: .dateTime.month(.wide).year())
                    Spacer()
                    if totals.count > 1 { Text(totals.net.signedMoney).monospacedDigit().accessibilityLabel(totals.net.spokenResult) }
                }
                .caption()
                .padding(.top, 20).padding(.bottom, 4)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                ForEach(month.items.reversed()) { session in
                    NavigationLink { SessionPage(id: session.id) } label: { SessionRow(session: session) }.buttonStyle(.plain)
                }
            }
        }
    }
}

private struct SessionRow: View {
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(session.title).font(.headline)
                Spacer()
                if let net = session.net {
                    Text(net.signedMoney).figure(.headline).foregroundStyle(net.tone).accessibilityLabel(net.spokenResult)
                } else {
                    Text(session.isRunning ? "Running" : "No result yet").font(.headline).foregroundStyle(Color.brass)
                }
            }
            Text(([session.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())] + session.facts).joined(separator: " · "))
                .font(.subheadline).foregroundStyle(Color.dim)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .overlay(alignment: .top) { Color.ink.opacity(0.1).frame(height: 1) }
    }
}

extension Session {
    /// Stakes, length and recorded hands, as far as they are known.
    var facts: [String] {
        [stakes, length.map { Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .narrow)) },
         hands.isEmpty ? nil : hands.count.counted("hand")].compactMap { $0 }
    }
}

private struct DataPart: View {
    let sessions: [Session]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your data").heading()
            if !sessions.isEmpty {
                ShareLink(item: SessionsFile(sessions: sessions), preview: SharePreview("Felt sessions")) {
                    Label("Export sessions as CSV", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(BigButton())
            }
            Text("Everything is kept in the Files app under On My iPhone, Felt. A copy of that folder is a full backup.")
                .font(.footnote).foregroundStyle(Color.dim)
        }
    }
}

#if os(macOS)
extension Snapshots {
    static var journey: [Shot] {
        let small = CGSize(width: 375, height: 667)
        func shot(_ name: String, wait: Double = 0.5, size: CGSize = CGSize(width: 393, height: 852), store: Store = Samples.year, _ view: @escaping () -> some View) -> Shot {
            Shot("journey-" + name, wait: wait, size: size) { view().font(.body).environment(store) }
        }
        return [
            shot("empty", store: Samples.empty) { JourneyScreen(today: Samples.today) },
            shot("one", store: Samples.one) { JourneyScreen(today: Samples.today) },
            shot("year") { JourneyScreen(today: Samples.today) },
            shot("year-small", size: small) { JourneyScreen(today: Samples.today) },
            shot("year-whole", size: CGSize(width: 393, height: 2300)) { JourneyScreen(today: Samples.today) },
            shot("session", size: CGSize(width: 393, height: 1200)) { NavigationStack { SessionPage(id: Samples.recorded.id) } },
            shot("session-typed") { NavigationStack { SessionPage(id: Samples.typed.id) } },
            shot("session-running") { NavigationStack { SessionPage(id: Samples.year.sessions[0].id) } },
            shot("add") { SessionForm(after: Samples.typed) },
            shot("edit") { SessionForm(session: Samples.typed) },
            // Grading a hand takes a while, and these pictures are about the grades.
            shot("hand", wait: 20) { HandPage(hand: Samples.hand, number: 23, step: 10) },
            shot("hand-small", wait: 20, size: small) { HandPage(hand: Samples.hand, number: 23, step: 10) },
            shot("hand-whole", wait: 20, size: CGSize(width: 393, height: 2300)) { HandPage(hand: Samples.hand, number: 23, step: 18, open: 13) },
            shot("hand-ten") { HandPage(hand: Samples.ten, number: 7, step: 12) },
        ]
    }
}
#endif
