import PokerKit
import SwiftUI

/// A whole range: the grid, how often each move is made, and the exact numbers of the hand I touch.
struct ChartPanel: View {
    let chart: RangeChart
    @Binding var square: HandClass?
    @Environment(\.amount) private var amount

    var body: some View {
        let totals = chart.totals
        let mix = square.map { chart.node.mix($0, range: chart.range) }, ev = square.map(chart.ev)
        VStack(spacing: 14) {
            RangeGrid(node: chart.node, range: chart.range, highlight: square, onTouch: { square = $0 }, spoken: spoken)
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 9) {
                GridRow {
                    Text(square == nil ? "Touch a hand for its numbers" : "").gridColumnAlignment(.leading)
                    Text("All")
                    Text(square?.description ?? "").foregroundStyle(Color.ink)
                    Text(square == nil ? "" : "Worth")
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(Color.dim)
                ForEach(chart.node.moves.indices.reversed(), id: \.self) { m in
                    GridRow {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 4).fill(chart.node.color(m)).frame(width: 14, height: 14)
                            Text(chart.hand.state.describe(chart.node.moves[m], amount: amount)).font(.system(.subheadline, design: .rounded, weight: .semibold))
                            Spacer(minLength: 0)
                        }
                        Text(totals[m], format: .percent.precision(.fractionLength(0)))
                        Text(mix.map { $0[m].formatted(.percent.precision(.fractionLength(0))) } ?? "")
                        Text(ev.map { ($0[m] > 0 ? "+" : "") + amount(Int($0[m].rounded())) } ?? "").foregroundStyle(Color.dim)
                    }
                    .figure(.subheadline)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func spoken(_ square: HandClass) -> String {
        let mix = chart.node.mix(square, range: chart.range)
        return zip(chart.node.moves, mix).filter { $0.1 > 0.004 }
            .map { "\(chart.hand.state.describe($0, amount: amount)) \($1.formatted(.percent.precision(.fractionLength(0))))" }.joined(separator: ", ")
    }
}

/// The range behind a decision, over the drill.
struct ChartSheet: View {
    let chart: RangeChart
    @State var square: HandClass?

    var body: some View {
        SettingsSheet(title: chart.hand.topic) { ChartPanel(chart: chart, square: $square) }
            .environment(\.amount) { $0.bb }
            .presentationDetents([.large])
    }
}

/// Where I sit and what I face.
struct SituationPicker: View {
    let players: Int
    @Binding var situation: Situation

    var body: some View {
        let all = Situation.all(players: players)
        let positions = all.map(\.position).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        VStack(spacing: 8) {
            Pills(items: positions, selected: situation.position) { position in
                let mine = all.filter { $0.position == position }
                situation = mine.first { $0.kind == situation.kind } ?? mine[0]
            }
            let titles = all.filter { $0.position == situation.position }.map(\.title)
            Pills(items: titles.filter { $0 == "First in" } + titles.filter { $0 != "First in" }, selected: situation.title) { title in
                situation = all.first { $0.position == situation.position && $0.title == title } ?? situation
            }
        }
    }
}

/// A row of choices that scrolls sideways when it is too long.
struct Pills: View {
    let items: [String]
    let selected: String
    let choose: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        Button { choose(item) } label: {
                            Text(item).font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 40)
                                .foregroundStyle(item == selected ? Color.page : .ink)
                                .background(item == selected ? Color.brass : .raised, in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(item == selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
        }
        .padding(.horizontal, -16)
    }
}

/// Table size and stacks as two small menus.
struct TableMenus: View {
    let settings: PracticeSettings

    var body: some View {
        HStack(spacing: 8) {
            Menu { Picker("Players", selection: settings.$players) { ForEach(2...9, id: \.self) { Text("\($0) players") } } } label: { label("\(settings.players) players") }
            Menu { Picker("Stacks", selection: settings.$depth) { ForEach(PracticeTable.depths, id: \.self) { Text("\($0) big blinds") } } } label: { label("\(settings.depth)bb") }
            Spacer()
        }
        .menuStyle(.button).buttonStyle(.plain)
    }

    private func label(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text)
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Color.dim)
        }
        .font(.system(.subheadline, design: .rounded, weight: .semibold))
        .padding(.horizontal, 14).frame(minHeight: 40)
        .background(Color.panel, in: .capsule)
        .contentShape(.capsule)
    }
}

/// What to do with every hand, before the flop.
struct ChartsScreen: View {
    @State private var situation = Situation.all(players: 6)[0]
    @State private var chart: RangeChart?
    @State private var isMissing = false
    @State private var square: HandClass?
    private var settings = PracticeSettings()

    init(topic: String? = nil, square: HandClass? = nil) {
        _square = State(initialValue: square)
        guard let topic, let start = Situation.all(players: 6).first(where: { $0.topic == topic }) else { return }
        _situation = State(initialValue: start)
    }

    private struct Request: Hashable { let table: PracticeTable; let situation: Situation }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                TableMenus(settings: settings)
                SituationPicker(players: settings.players, situation: $situation)
                if let chart {
                    ChartPanel(chart: chart, square: $square).padding(.top, 4)
                    if let square { Reasons(lines: [chart.why(square)]) }
                } else {
                    Waiting(text: "Working out this table.", isMissing: isMissing).frame(height: 340)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .drill("Charts")
        .onChange(of: settings.players) { situation = $1.situation(like: situation) }
        .task(id: Request(table: settings.table, situation: situation)) {
            let next = await situation.chart(at: settings.table, strategy: Coach.strategy)
            if !Task.isCancelled { (chart, isMissing) = (next, next == nil) }
        }
    }
}

extension Int {
    /// The same spot at a table with this many players, or the closest thing it has.
    func situation(like old: Situation) -> Situation {
        let all = Situation.all(players: self)
        return all.first { $0.topic == old.topic } ?? all.first { $0.kind == old.kind } ?? all[0]
    }
}
