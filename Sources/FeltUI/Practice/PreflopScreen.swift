import PokerKit
import SwiftUI

/// Preflop questions, one after another.
@MainActor @Observable final class PreflopDrill {
    struct Setup: Hashable, Sendable {
        var table = PracticeTable()
        var situations: [Situation] = []
    }

    struct Question: Sendable {
        let hand: Hand
        let advice: Advice
        let isRepeat: Bool
    }

    private(set) var question: Question?
    /// My answer, until the next question.
    private(set) var picked: Move?
    /// This sitting.
    private(set) var asked = 0
    private(set) var right = 0
    private(set) var hasFailed = false

    private var setup: Setup?
    private var store: Store?
    private var seed: UInt64?
    private var upcoming: Task<Question?, Never>?
    private var flow: Task<Void, Never>?

    /// `seed` makes the questions the same every time, for tests.
    init(seed: UInt64? = nil) { self.seed = seed }

    func start(_ setup: Setup, store: Store) async {
        guard setup != self.setup else { return }
        stop()
        (self.setup, self.store) = (setup, store)
        (question, picked) = (nil, nil)
        await next()
    }

    func stop() {
        flow?.cancel()
        upcoming?.cancel()
        (flow, upcoming) = (nil, nil)
    }

    /// Grades my answer. A right one moves on by itself, a wrong one waits until I have seen why.
    func choose(_ move: Move, flows: Bool = true) {
        guard picked == nil, let question, let store else { return }
        picked = move
        let advice = question.advice, isRight = advice.verdict(move).isRight
        asked += 1
        right += isRight ? 1 : 0
        store.add(Answer(drill: .preflop, topic: question.hand.topic, question: question.hand.question,
                         loss: advice.loss(move) / Double(advice.bigBlind), correct: isRight))
        upcoming = prepare()
        guard isRight, flows else { return }
        flow = Task {
            try? await Task.sleep(for: .seconds(0.9))
            if !Task.isCancelled { await next() }
        }
    }

    func next() async {
        let task = upcoming ?? prepare()
        (upcoming, hasFailed) = (task, false)
        let next = await task.value
        guard upcoming == task else { return }  // the settings changed meanwhile
        upcoming = nil
        (question, picked, hasFailed) = (next, nil, next == nil)
        if next == nil { setup = nil }
    }

    private func prepare() -> Task<Question?, Never> {
        let setup = setup ?? Setup(), answers = store?.answers ?? [], seed = seed ?? .random(in: 0 ... .max)
        self.seed = self.seed.map { $0 + 1 }
        return Task.detached(priority: .userInitiated) {
            guard let next = await Situation.next(from: setup.situations, at: setup.table, memory: Memory(answers), seed: seed, strategy: Coach.strategy)
            else { return nil }
            return await Coach.advice(for: next.hand).map { Question(hand: next.hand, advice: $0, isRepeat: next.isRepeat) }
        }
    }
}

struct PreflopScreen: View {
    /// The leak to train, or nil for everything I switched on.
    @State var topic: String?
    @State var drill: PreflopDrill
    @State private var square: HandClass?
    @State private var showsSettings = false
    @Environment(Store.self) private var store
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    private var settings = PracticeSettings()

    init(topic: String? = nil, drill: PreflopDrill? = nil) {
        _topic = State(initialValue: topic)
        _drill = State(initialValue: drill ?? PreflopDrill())
    }

    private var situations: [Situation] {
        let all = Situation.all(players: settings.players)
        if let topic { return all.filter { $0.topic == topic } }
        let on = all.filter { !settings.skipped.contains($0.kind.rawValue) }
        return on.isEmpty ? all : on
    }

    var body: some View {
        let setup = PreflopDrill.Setup(table: settings.table, situations: situations)
        VStack(spacing: 12) {
            if let topic { TopicChip(topic: topic) { self.topic = nil } }
            if let question = drill.question {
                if let move = drill.picked, !question.advice.verdict(move).isRight { lesson(question, move) } else { ask(question) }
            } else if drill.hasFailed {
                VStack(spacing: 16) {
                    Text("The solver has no such spot at this table.").font(.headline).multilineTextAlignment(.center)
                    Button("Practise everything") {
                        topic = nil
                        Task { await drill.start(PreflopDrill.Setup(table: settings.table, situations: situations), store: store) }
                    }
                    .buttonStyle(BigButton(color: .brass, ink: .page))
                }
                .frame(maxHeight: .infinity)
            } else {
                Waiting(text: "Working out the ranges for \(settings.players) players with \(settings.depth) big blinds. This takes a moment the first time.")
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .drill("Preflop")
        .toolbar { Button("Settings", systemImage: "slider.horizontal.3") { showsSettings = true } }
        .sheet(isPresented: $showsSettings) { PreflopSettings(settings: settings) }
        .task(id: setup) { await drill.start(setup, store: store) }
        .onDisappear { drill.stop() }
        .sensoryFeedback(trigger: drill.picked) { _, move in move.flatMap { drill.question?.advice.verdict($0).haptic } }
        .animation(.snappy, value: drill.picked)
    }

    private func ask(_ question: PreflopDrill.Question) -> some View {
        let hand = question.hand, state = hand.state
        return VStack(spacing: 0) {
            LineUp(hand: hand)
            Spacer()
            VStack(spacing: 18) {
                if question.isRepeat { Text("You missed this one before").font(.footnote.weight(.semibold)).foregroundStyle(Color.brass) }
                VStack(spacing: 6) {
                    Text(hand.story()).font(.system(.title2, design: .rounded, weight: .bold))
                    Text("You are \(state.position(hand.hero)).").font(.system(.title3, design: .rounded, weight: .semibold)).foregroundStyle(Color.brass)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) { ForEach(hand.heroCards) { CardView(card: $0, width: 96) } }
            }
            Spacer()
            if let move = drill.picked {
                VStack(spacing: 6) {
                    Label(question.advice.verdict(move).name, systemImage: "checkmark.circle.fill")
                        .font(.system(.title3, design: .rounded, weight: .bold)).foregroundStyle(Color.good)
                    Text(hand.why(question.advice)[0]).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(Color.dim)
                }
                .frame(minHeight: 116)
                .transition(.opacity)
            } else {
                VStack(spacing: 12) {
                    Text(drill.asked == 0 ? " " : "\(drill.right) of \(drill.asked) right").figure(.footnote, weight: .semibold).foregroundStyle(Color.dim)
                    MoveButtons(node: question.advice.node, state: state) { drill.choose($0, flows: !hasVoiceOver) }
                }
            }
            // Only shown when nothing moves on by itself.
            if drill.picked != nil, hasVoiceOver { Button("Next") { Task { await drill.next() } }.buttonStyle(BigButton(color: .brass, ink: .page)) }
        }
    }

    /// After a wrong answer: what was right, why, and where my hand sits in the whole range.
    private func lesson(_ question: PreflopDrill.Question, _ move: Move) -> some View {
        let hand = question.hand, mine = Combo(hand.heroCards[0], hand.heroCards[1]).handClass
        return VStack(spacing: 12) {
            ScrollView {
                VStack(spacing: 14) {
                    HStack(spacing: 14) {
                        HStack(spacing: 5) { ForEach(hand.heroCards) { CardView(card: $0, width: 42) } }
                        VerdictLine(advice: question.advice, move: move, state: hand.state)
                    }
                    Reasons(lines: Array(hand.why(question.advice).prefix(1)))
                    ChartPanel(chart: RangeChart(hand: hand, node: question.advice.node, range: question.advice.ranges[hand.hero]),
                               square: Binding(get: { square ?? mine }, set: { square = $0 }))
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            Button("Next") { square = nil; Task { await drill.next() } }.buttonStyle(BigButton(color: .brass, ink: .page))
        }
    }
}

/// Who did what before me, in the order they act.
struct LineUp: View {
    let hand: Hand

    var body: some View {
        let state = hand.state, count = state.seatCount
        let first = count == 2 ? state.button : (state.button + 3) % count
        HStack(spacing: 4) {
            ForEach((0..<count).map { (first + $0) % count }, id: \.self) { seat in
                let isMe = seat == hand.hero, hasRaised = state.bets[seat] > state.bigBlind
                VStack(spacing: 3) {
                    Text(state.position(seat)).font(.system(.caption2, design: .rounded, weight: .bold)).foregroundStyle(isMe ? Color.brass : .dim)
                    Text(state.folded[seat] ? "Fold" : state.bets[seat] == 0 ? (isMe ? "You" : " ") : String(state.bets[seat].bb.dropLast(2)))
                        .figure(.subheadline)
                }
                .lineLimit(1).minimumScaleFactor(0.55)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(hasRaised && !isMe ? Color.bet.opacity(0.35) : .panel, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isMe ? Color.brass : .clear, lineWidth: 2))
                .opacity(state.folded[seat] ? 0.45 : 1)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct PreflopSettings: View {
    let settings: PracticeSettings

    var body: some View {
        SettingsSheet(title: "Preflop") {
            TablePicker(settings: settings)
            VStack(alignment: .leading, spacing: 14) {
                Text("Ask me about").caption()
                ForEach(Situation.Kind.allCases, id: \.self) { kind in
                    Toggle(kind.name, isOn: Binding(
                        get: { !settings.skipped.contains(kind.rawValue) },
                        set: { settings.skipped = $0 ? settings.skipped.replacingOccurrences(of: kind.rawValue + " ", with: "") : settings.skipped + kind.rawValue + " " }))
                }
            }
        }
    }
}
