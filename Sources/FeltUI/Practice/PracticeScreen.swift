import PokerKit
import SwiftUI

/// The drills, each with the topic it should stick to, if any.
enum Drill: Hashable {
    case hands(String?), preflop(String?), charts, paint(String?), numbers(String?)

    /// The drill that trains a leak.
    init(_ leak: Leak) {
        switch leak.drill {
        case .hands: self = .hands(leak.topic)
        case .preflop: self = .preflop(leak.topic)
        case .paint: self = .paint(leak.topic)
        case .numbers: self = .numbers(leak.topic)
        }
    }
}

struct PracticeScreen: View {
    @State private var path: [Drill] = []
    @Environment(Store.self) private var store
    private var settings = PracticeSettings()

    var body: some View {
        NavigationStack(path: $path) {
            PracticeHome(answers: store.answers, settings: settings) { path = [$0] }
                .navigationTitle("Practice")
                .navigationDestination(for: Drill.self) { drill in
                    switch drill {
                    case .hands(let topic): HandsScreen(topic: topic)
                    case .preflop(let topic): PreflopScreen(topic: topic)
                    case .charts: ChartsScreen()
                    case .paint(let topic): PaintScreen(topic: topic) { path.append(.preflop($0)) }
                    case .numbers(let topic): NumbersScreen(topic: topic)
                    }
                }
        }
        // Solve the first round while I am still choosing a drill.
        .task(id: settings.table) { _ = await Coach.strategy(settings.table.hand()) }
    }
}

struct PracticeHome: View {
    private struct Summary: Sendable { let form: PracticeForm; let leaks: [Leak] }

    let answers: [Answer]
    let settings: PracticeSettings
    let open: (Drill) -> Void
    @State private var summary: Summary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if answers.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Play one hand and your form shows up here.").font(.system(.title3, design: .rounded, weight: .semibold))
                        Button("Play a hand") { open(.hands(nil)) }.buttonStyle(BigButton(color: .brass, ink: .page))
                    }
                    .panel()
                } else if let summary {
                    FormPanel(form: summary.form)
                } else {
                    Color.clear.frame(height: 120).panel()
                }
                row("Play hands", "\(settings.players) players, \(settings.depth)bb, \(settings.focus.name.lowercased())", "suit.spade.fill", .hands(nil))
                row("Preflop", "Quick questions, one after another", "bolt.fill", .preflop(nil))
                row("Charts", "What to do with every hand", "square.grid.3x3.fill", .charts)
                row("Paint the range", "Draw it from memory", "paintbrush.pointed.fill", .paint(nil))
                row("Numbers", "Odds, outs and combos", "percent", .numbers(nil))
                if let leaks = summary?.leaks, !leaks.isEmpty {
                    Text("Leaks").font(.title2.bold()).padding(.top, 16).accessibilityAddTraits(.isHeader)
                    Text("What costs you most, worst first.").font(.subheadline).foregroundStyle(Color.dim)
                    ForEach(leaks.prefix(6)) { leak($0) }
                }
            }
            .padding(16)
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .task(id: answers.count) {
            let answers = answers
            summary = await Task.detached { Summary(form: PracticeForm(answers), leaks: Leak.all(in: answers)) }.value
        }
    }

    private func row(_ title: String, _ detail: String, _ symbol: String, _ drill: Drill) -> some View {
        Button { open(drill) } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Color.brass)
                    .frame(width: 48, height: 48).background(Color.raised, in: .rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(.headline, design: .rounded, weight: .bold))
                    Text(detail).font(.subheadline).foregroundStyle(Color.dim)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Color.dim).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func leak(_ leak: Leak) -> some View {
        let right = "\(leak.accuracy.formatted(.percent.precision(.fractionLength(0)))) right in \(leak.count)", lost = Int((leak.loss * 10).rounded()) * 10
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(leak.topic).font(.system(.headline, design: .rounded, weight: .bold))
                Text(leak.loss < 0.01 ? right : "\(lost.bb) lost, \(right)").font(.subheadline).foregroundStyle(Color.dim)
            }
            Spacer(minLength: 0)
            Button {
                if let table = leak.table { (settings.players, settings.depth) = (table.players, table.depth) }
                open(Drill(leak))
            } label: {
                Text("Practise this").font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(Color.brass)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(Color.raised, in: .capsule).contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Practise \(leak.topic)")
        }
        .panel()
    }
}

/// Money first: a share of right answers flatters whoever gets many easy questions.
private struct FormPanel: View {
    let form: PracticeForm

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let recent = form.recent {
                HStack(alignment: .top, spacing: 12) {
                    let before = form.before
                    stat(cents(recent.loss).bb, "lost per 100 decisions", before.map { cents($0.loss) - cents(recent.loss) }) { $0.bb }
                    stat(percent(recent.accuracy), "right", before.map { Int((recent.accuracy * 100).rounded()) - Int(($0.accuracy * 100).rounded()) }) { "\($0) points" }
                }
                Divider().overlay(Color.ink.opacity(0.1))
            }
            HStack {
                Text(form.today == 1 ? "1 answer today" : "\(form.today) answers today").font(.system(.subheadline, design: .rounded, weight: .semibold))
                Spacer()
                if form.recent != nil { Text(form.before == nil ? "Last 200 decisions" : "Compared with the 200 before").font(.footnote).foregroundStyle(Color.dim) }
            }
        }
        .panel()
    }

    private func cents(_ loss: Double) -> Int { Int((loss * 10).rounded()) * 10 }
    private func percent(_ share: Double) -> String { share.formatted(.percent.precision(.fractionLength(0))) }

    /// `gain` is how much better this is than before.
    private func stat(_ value: String, _ label: String, _ gain: Int?, format: (Int) -> String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).figure(.largeTitle).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.subheadline).foregroundStyle(Color.dim)
            if let gain {
                Label(gain == 0 ? "The same" : "\(format(abs(gain))) \(gain > 0 ? "better" : "worse")",
                      systemImage: gain == 0 ? "equal" : gain > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .foregroundStyle(gain == 0 ? Color.dim : gain > 0 ? .good : .bad)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
