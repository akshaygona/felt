import PokerKit
import SwiftUI

/// Painting one range from memory, then marking it.
@MainActor @Observable final class PaintDrill {
    var situation: Situation { didSet { if situation != oldValue { again(); chart = nil } } }
    var brush = Area.raise
    private(set) var chart: RangeChart?
    private(set) var isMissing = false
    private(set) var painted: [HandClass: Area] = [:]
    /// Set once the painting has been checked.
    private(set) var marks: Marks?

    init(_ situation: Situation) { self.situation = situation }

    func load(at table: PracticeTable) async {
        let situation = situation
        let next = await situation.chart(at: table, strategy: Coach.strategy)
        if !Task.isCancelled, situation == self.situation { (chart, isMissing) = (next, next == nil) }
    }

    func paint(_ square: HandClass) {
        // Hands I would not have here are not part of the question.
        guard marks == nil, chart?.area(square) != nil else { return }
        painted[square] = brush == .fold ? nil : brush
    }

    func check(at table: PracticeTable, store: Store) {
        guard marks == nil, let result = chart?.mark(painted) else { return }
        marks = result
        // It counts as right at 90%, so there is no price to a square on the border.
        store.add(Answer(drill: .paint, topic: situation.topic, question: "\(table.prefix)paint-\(situation.topic)", loss: 0, correct: result.hasPassed))
    }

    func again() { (painted, marks) = ([:], nil) }

    /// A range I got wrong lately is more likely than one I know.
    func another(at table: PracticeTable, answers: [Answer]) {
        let choices = Situation.all(players: table.players).filter { $0 != situation }
        situation = Memory(answers.filter { $0.drill == .paint }).pick(from: choices, seed: .random(in: 0 ... .max)) ?? situation
    }
}

struct PaintScreen: View {
    @State var drill: PaintDrill
    @State private var showsAnswer = false
    @State private var showsPicker = false
    @Environment(Store.self) private var store
    private var settings = PracticeSettings()
    /// Opens the preflop drill for a topic.
    let practise: (String) -> Void

    init(topic: String? = nil, drill: PaintDrill? = nil, practise: @escaping (String) -> Void = { _ in }) {
        let all = Situation.all(players: PracticeSettings().players)
        _drill = State(initialValue: drill ?? PaintDrill(all.first { $0.topic == topic } ?? all[0]))
        self.practise = practise
    }

    var body: some View {
        VStack(spacing: 12) {
            Button { showsPicker = true } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(drill.situation.topic).font(.system(.title3, design: .rounded, weight: .bold))
                        Text("\(settings.players) players, \(settings.depth)bb").font(.subheadline).foregroundStyle(Color.dim)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Color.dim)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.panel, in: .rect(cornerRadius: 14))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Choose another range")
            if let chart = drill.chart {
                grid(chart).layoutPriority(1)
                if let marks = drill.marks { marked(marks) } else { tools(chart) }
            } else {
                Waiting(text: "Working out this table.", isMissing: drill.isMissing)
            }
        }
        .onChange(of: settings.table) { drill.again() }  // marks belong to the old table
        .padding(.horizontal, 16).padding(.bottom, 12)
        .drill("Paint the range")
        .sheet(isPresented: $showsPicker) {
            SettingsSheet(title: "Which range?") {
                TableMenus(settings: settings)
                SituationPicker(players: settings.players, situation: $drill.situation)
            }
        }
        .onChange(of: settings.players) { drill.situation = $1.situation(like: drill.situation) }
        .task(id: "\(settings.table.prefix)\(drill.situation.topic)") { await drill.load(at: settings.table) }
        .sensoryFeedback(.selection, trigger: drill.painted)
        .sensoryFeedback(trigger: drill.marks) { _, marks in marks.map { $0.hasPassed ? .success : .error } }
        .animation(.snappy, value: drill.marks)
    }

    @ViewBuilder private func grid(_ chart: RangeChart) -> some View {
        if showsAnswer, drill.marks != nil {
            RangeGrid(onTouch: { _ in }, spoken: { word(chart.area($0)) }) { square in chart.area(square).map { color($0) } ?? [(.page, 1)] }
        } else {
            RangeGrid(onTouch: drill.paint, spoken: { word(drill.painted[$0]) }) { square in
                guard let right = chart.area(square) else { return [(.page, 1)] }
                guard let marks = drill.marks else { return drill.painted[square].map { color($0) } ?? [] }
                let answer = color(right), mine = drill.painted[square].map { color($0) } ?? []
                if marks.missed.contains(square) || marks.extra.contains(square) { return (answer.isEmpty ? mine : answer).map { ($0.color.opacity(0.35), 1) } }
                return marks.swapped.contains(square) ? (mine + answer).map { ($0.color, 0.5) } : mine
            }
            .overlay { if let marks = drill.marks { MarkOverlay(marks: marks).allowsHitTesting(false).accessibilityHidden(true) } }
        }
    }

    private func color(_ area: Area) -> [(color: Color, share: Double)] { area == .fold ? [] : [(area == .raise ? .bet : .call, 1)] }
    private func word(_ area: Area?) -> String { area == .raise ? "Raise" : area == .call ? "Call" : "Fold" }

    private func tools(_ chart: RangeChart) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                brush(.raise, "Raise", .bet)
                brush(.call, chart.node.moves.contains(.check) ? "Check" : "Call", .call)
                brush(.fold, "Erase", .raised)
            }
            Spacer(minLength: 0)
            Button(drill.painted.isEmpty ? "Paint every hand you play" : "Check") { showsAnswer = false; drill.check(at: settings.table, store: store) }
                .buttonStyle(BigButton(color: .brass, ink: .page)).disabled(drill.painted.isEmpty)
        }
    }

    private func brush(_ area: Area, _ name: String, _ color: Color) -> some View {
        let isOn = drill.brush == area
        return Button(name) { drill.brush = area }
            .buttonStyle(BigButton(color: isOn ? color : .panel, ink: isOn ? .white : .dim))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isOn ? Color.ink : color.opacity(0.7), lineWidth: 2))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func marked(_ marks: Marks) -> some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Text(marks.score, format: .percent.precision(.fractionLength(0))).figure(.largeTitle).foregroundStyle(marks.hasPassed ? Color.good : .brass)
                VStack(alignment: .leading, spacing: 2) {
                    Text(marks.hasPassed ? "You know this range" : "90% is a pass").font(.system(.headline, design: .rounded))
                    let faults = Group {
                        fault(marks.missed.count, "missed", "square")
                        fault(marks.extra.count, "too many", "xmark")
                        fault(marks.swapped.count, "mixed up", "square.lefthalf.filled")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { faults }
                        VStack(alignment: .leading, spacing: 2) { faults }
                    }
                    .font(.subheadline).foregroundStyle(Color.dim)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            Picker("Show", selection: $showsAnswer) {
                Text("Mine").tag(false)
                Text("Right answer").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button("Another range") { drill.another(at: settings.table, answers: store.answers) }.buttonStyle(BigButton())
                if marks.hasPassed {
                    Button("Drill the edge") { practise(drill.situation.topic) }.buttonStyle(BigButton(color: .brass, ink: .page))
                } else {
                    Button("Try again") { drill.again() }.buttonStyle(BigButton(color: .brass, ink: .page))
                }
            }
        }
    }

    /// A count next to the mark it has in the grid.
    @ViewBuilder private func fault(_ count: Int, _ name: String, _ symbol: String) -> some View {
        if count > 0 {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.caption.weight(.heavy)).foregroundStyle(Color.brass).accessibilityHidden(true)
                Text("\(count) \(name)")
            }
        }
    }
}

/// A ring around what I left out or got wrong, a cross through what I should have left alone.
private struct MarkOverlay: View {
    let marks: Marks

    var body: some View {
        Canvas { context, size in
            let side = size.width / 13
            func frame(_ square: HandClass) -> CGRect {
                CGRect(x: CGFloat(square.column) * side, y: CGFloat(square.row) * side, width: side, height: side).insetBy(dx: 2, dy: 2)
            }
            for square in marks.missed.union(marks.swapped) {
                context.stroke(Path(roundedRect: frame(square), cornerRadius: side * 0.12), with: .color(.brass), lineWidth: 2)
            }
            for square in marks.extra {
                let box = frame(square).insetBy(dx: 2, dy: 2)
                var cross = Path()
                cross.move(to: CGPoint(x: box.minX, y: box.minY)); cross.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                cross.move(to: CGPoint(x: box.maxX, y: box.minY)); cross.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                context.stroke(cross, with: .color(.brass), lineWidth: 2)
            }
        }
    }
}
