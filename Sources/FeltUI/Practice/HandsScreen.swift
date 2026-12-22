import PokerKit
import SwiftUI

/// One practice hand after another. What comes after the best answer is worked out while I still think.
@MainActor @Observable final class HandDrill {
    struct Setup: Hashable, Sendable {
        var table = PracticeTable()
        var focus = Focus.whole
        var topic: String?
    }

    /// A hand stopped at my turn, with the advice for it, or a finished one.
    struct Step: Sendable {
        let deal: PracticeHand
        let advice: Advice?
    }

    private(set) var deal: PracticeHand?
    private(set) var advice: Advice?
    /// My answer, until the next decision.
    private(set) var picked: Move?
    /// The finished hand, when my answer ended it.
    private(set) var ending: PracticeHand?
    /// Big blinds given up in this hand.
    private(set) var loss = 0.0
    /// How many events of the hand the last question already told.
    private(set) var told = 0
    private(set) var isWaiting = false
    private(set) var hasFailed = false

    private var setup: Setup?
    private var store: Store?
    private var seed: UInt64?
    private var ahead: (move: Move, step: Task<Step?, Never>)?
    private var upcoming: Task<Step?, Never>?
    private var flow: Task<Void, Never>?

    /// `seed` makes the hands the same every time, for tests.
    init(seed: UInt64? = nil) { self.seed = seed }

    func start(_ setup: Setup, store: Store) async {
        guard setup != self.setup else { return }
        stop()
        (self.setup, self.store) = (setup, store)
        (deal, advice, picked, ending) = (nil, nil, nil, nil)
        await nextHand()
    }

    func stop() {
        flow?.cancel()
        ahead?.step.cancel()
        upcoming?.cancel()
        (flow, ahead, upcoming, isWaiting) = (nil, nil, nil, false)
    }

    /// Grades my move at once. With `flows`, a right answer moves on by itself.
    func choose(_ move: Move, flows: Bool) {
        guard picked == nil, let deal, let advice, let store else { return }
        picked = move
        let cost = advice.loss(move) / Double(advice.bigBlind), isRight = advice.verdict(move).isRight
        loss += cost
        store.add(Answer(drill: .hands, topic: deal.hand.topic, question: deal.hand.question, loss: cost, correct: isRight))
        if ahead?.move != move { look(ahead: move, in: deal) }
        guard let step = ahead?.step else { return }
        flow = Task {
            // An answer that ends the hand needs no solving, so the result is there right away.
            if let end = await step.value?.deal, end.isOver, !Task.isCancelled {
                ending = end
                upcoming = prepare()
            }
            guard flows, isRight, ending?.hand.winners == nil else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { await goOn() }
        }
    }

    /// Lets me read in peace.
    func pause() { flow?.cancel() }

    func goOn() async {
        guard picked != nil, !isWaiting else { return }
        pause()
        if ending != nil { return await nextHand() }
        guard let step = ahead?.step else { return }
        isWaiting = true
        let next = await step.value
        guard ahead?.step == step else { return }
        isWaiting = false
        guard let next else { return await nextHand() }
        if next.deal.isOver { return (ending, upcoming) = (next.deal, upcoming ?? prepare()) }
        told = (deal?.hand.events.count ?? 0) + 1
        show(next)
    }

    private func nextHand() async {
        let task = upcoming ?? prepare()
        (upcoming, isWaiting, hasFailed) = (task, true, false)
        let step = await task.value
        guard upcoming == task else { return }  // the settings changed meanwhile
        (upcoming, isWaiting) = (nil, false)
        (loss, told) = (0, 0)
        guard let step else {
            (deal, advice, picked, ending, setup, hasFailed) = (nil, nil, nil, nil, nil, true)
            return
        }
        show(step)
    }

    private func show(_ step: Step) {
        (deal, advice, picked, ending) = (step.deal, step.advice, nil, nil)
        if let best = step.advice?.best.move { look(ahead: best, in: step.deal) }
    }

    private func look(ahead move: Move, in deal: PracticeHand) {
        ahead?.step.cancel()
        ahead = (move, Task.detached(priority: .userInitiated) {
            var next = deal
            guard await next.play(move, strategy: Coach.strategy) else { return nil }
            if next.isOver { return Step(deal: next, advice: nil) }
            return await Coach.advice(for: next.hand).map { Step(deal: next, advice: $0) }
        })
    }

    private func prepare() -> Task<Step?, Never> {
        let setup = setup ?? Setup(), answers = store?.answers ?? [], seed = seed ?? .random(in: 0 ... .max)
        self.seed = self.seed.map { $0 + 1 }
        return Task.detached(priority: .userInitiated) {
            guard let deal = await PracticeHand.next(at: setup.table, focus: setup.focus, topic: setup.topic, memory: Memory(answers), seed: seed, strategy: Coach.strategy)
            else { return nil }
            return await Coach.advice(for: deal.hand).map { Step(deal: deal, advice: $0) }
        }
    }
}

struct HandsScreen: View {
    /// The leak to train, or nil for everything.
    @State var topic: String?
    @State var drill = HandDrill()
    @State private var showsChart = false
    @State private var showsSettings = false
    @Environment(Store.self) private var store
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    private var settings = PracticeSettings()

    init(topic: String? = nil, drill: HandDrill? = nil) {
        _topic = State(initialValue: topic)
        _drill = State(initialValue: drill ?? HandDrill())
    }

    var body: some View {
        let setup = HandDrill.Setup(table: settings.table, focus: settings.focus, topic: topic)
        VStack(spacing: 12) {
            if let topic { TopicChip(topic: topic) { self.topic = nil } }
            if let deal = drill.deal, let advice = drill.advice {
                hand(deal, advice)
            } else if drill.hasFailed {
                VStack(spacing: 16) {
                    Text("This spot hardly ever comes up at this table.").font(.headline).multilineTextAlignment(.center)
                    Button("Play any hand") {
                        topic = nil
                        Task { await drill.start(HandDrill.Setup(table: settings.table, focus: settings.focus), store: store) }
                    }
                    .buttonStyle(BigButton(color: .brass, ink: .page))
                }
                .frame(maxHeight: .infinity)
            } else {
                Waiting(text: "Working out the ranges for \(settings.players) players with \(settings.depth) big blinds. This takes a moment the first time.")
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .drill("Play hands")
        .toolbar { Button("Settings", systemImage: "slider.horizontal.3") { drill.pause(); showsSettings = true } }
        .sheet(isPresented: $showsSettings) { HandSettings(settings: settings) }
        .sheet(isPresented: $showsChart) {
            if let deal = drill.deal, let advice = drill.advice {
                ChartSheet(chart: RangeChart(hand: deal.hand, node: advice.node, range: advice.ranges[deal.hand.hero]),
                           square: Combo(deal.hand.heroCards[0], deal.hand.heroCards[1]).handClass)
            }
        }
        .task(id: setup) { await drill.start(setup, store: store) }
        .onDisappear { drill.stop() }
        .sensoryFeedback(trigger: drill.picked) { _, move in move.flatMap { drill.advice?.verdict($0).haptic } }
        .animation(.snappy, value: drill.picked)
        .animation(.snappy, value: drill.ending == nil)
    }

    @ViewBuilder private func hand(_ deal: PracticeHand, _ advice: Advice) -> some View {
        let hand = deal.hand
        if let move = drill.picked {
            ScrollView {
                VStack(spacing: 16) {
                    if hand.state.street == .preflop { LineUp(hand: hand) } else { board(drill.ending?.hand.state ?? hand.state) }
                    HStack(spacing: 14) {
                        cards(hand)
                        VerdictLine(advice: advice, move: move, state: hand.state)
                    }
                    if let end = drill.ending { result(end) }
                    MoveBars(node: advice.node, combo: Combo(hand.heroCards[0], hand.heroCards[1]), state: hand.state, picked: move)
                    Reasons(lines: hand.why(advice))
                }
                .contentShape(.rect)
                .onTapGesture { drill.pause() }  // still reading
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            HStack(spacing: 10) {
                Button { drill.pause(); showsChart = true } label: { Image(systemName: "square.grid.3x3.fill") }
                    .buttonStyle(BigButton()).frame(width: 64)
                    .accessibilityLabel("Show the whole range")
                Button { Task { await drill.goOn() } } label: {
                    if drill.isWaiting { ProgressView().tint(Color.page) } else { Text(drill.ending == nil ? "Continue" : "Next hand") }
                }
                .buttonStyle(BigButton(color: .brass, ink: .page))
            }
        } else {
            TableView(state: hand.state, names: hand.seats.indices.map { $0 == hand.hero ? "You" : "" }, hero: hand.hero)
                .frame(maxHeight: 440)
            HStack(spacing: 14) {
                cards(hand)
                VStack(alignment: .leading, spacing: 4) {
                    if deal.isRepeat, drill.told == 0 { Text("You missed this one before").font(.footnote.weight(.semibold)).foregroundStyle(Color.brass) }
                    Text(hand.story(from: drill.told)).font(.system(.headline, design: .rounded))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            MoveButtons(node: advice.node, state: hand.state) { drill.choose($0, flows: settings.flows && !hasVoiceOver) }
        }
    }

    private func cards(_ hand: Hand) -> some View {
        HStack(spacing: 6) { ForEach(hand.heroCards) { CardView(card: $0, width: 52) } }
    }

    /// What is left of the table once I have answered.
    private func board(_ state: HandState) -> some View {
        HStack(spacing: 5) {
            ForEach(state.board) { CardView(card: $0, width: 40) }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                Text("Pot").font(.footnote.weight(.semibold)).foregroundStyle(Color.ink.opacity(0.7))
                Text(state.pot.bb).figure(.title3).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .padding(12)
        .background(Color.baize.gradient, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }

    /// The hands that were shown, how it ended for me, and what my decisions cost. The cards decide the first two,
    /// only I decide the last.
    private func result(_ end: PracticeHand) -> some View {
        let hand = end.hand, net = end.result
        let cost = Int((drill.loss * 100).rounded())
        return VStack(spacing: 10) {
            if hand.winners != nil {
                ForEach(hand.state.alive, id: \.self) { seat in
                    HStack(spacing: 10) {
                        Text(seat == hand.hero ? "You" : hand.state.position(seat)).frame(minWidth: 40, alignment: .leading)
                        HStack(spacing: 3) { ForEach(hand.cards[seat] ?? []) { CardView(card: $0, width: 26) } }
                        Text(Strength(hand.state.board + (hand.cards[seat] ?? [])).description).font(.footnote).foregroundStyle(Color.dim)
                        Spacer(minLength: 0)
                        if let won = hand.net?[seat] { Text((won > 0 ? "+" : "") + won.bb).foregroundStyle(won > 0 ? Color.good : won < 0 ? .bad : .dim) }
                    }
                    .accessibilityElement(children: .combine)
                }
                Divider().overlay(Color.ink.opacity(0.1))
            }
            HStack(alignment: .firstTextBaseline) {
                Text(net.map { $0 == 0 ? "You break even" : $0 > 0 ? "You win \($0.bb)" : "You lose \((-$0).bb)" } ?? "On to the flop")
                Spacer(minLength: 12)
                Text(cost == 0 ? "Nothing given up" : "\(cost.bb) given up in this hand").multilineTextAlignment(.trailing).foregroundStyle(cost == 0 ? Color.good : .brass)
            }
            .accessibilityElement(children: .combine)
        }
        .font(.system(.subheadline, design: .rounded, weight: .semibold))
        .padding(12)
        .background(Color.panel, in: .rect(cornerRadius: 16))
    }
}

struct HandSettings: View {
    let settings: PracticeSettings

    var body: some View {
        SettingsSheet(title: "Play hands") {
            TablePicker(settings: settings)
            VStack(alignment: .leading, spacing: 8) {
                Text("Practise").caption()
                Picker("Practise", selection: settings.$focus) { ForEach(Focus.allCases, id: \.self) { Text($0.name) } }
                    .pickerStyle(.segmented).labelsHidden()
            }
            Toggle("Move on by itself after a right answer", isOn: settings.$flows)
        }
    }
}
