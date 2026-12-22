import PokerKit
import SwiftUI

/// Poker arithmetic without end.
@MainActor @Observable final class NumberDrill {
    private(set) var question: NumberQuestion?
    /// The choice I made, until the next question.
    private(set) var picked: Int?
    private(set) var asked = 0
    private(set) var right = 0
    private var seed: UInt64?
    private var flow: Task<Void, Never>?

    /// `seed` makes the questions the same every time, for tests.
    init(seed: UInt64? = nil, question: NumberQuestion? = nil) { (self.seed, self.question) = (seed, question) }

    func next(from kinds: [NumberQuestion.Kind], answers: [Answer]) async {
        let seed = seed ?? .random(in: 0 ... .max)
        self.seed = self.seed.map { $0 + 1 }
        let next = await Task.detached { NumberQuestion.next(from: kinds, memory: Memory(answers.filter { $0.drill == .numbers }), seed: seed) }.value
        if !Task.isCancelled { (question, picked) = (next, nil) }
    }

    func choose(_ choice: Int, from kinds: [NumberQuestion.Kind], store: Store, flows: Bool = true) {
        guard picked == nil, let question else { return }
        picked = choice
        let isRight = choice == question.answer
        asked += 1
        right += isRight ? 1 : 0
        store.add(Answer(drill: .numbers, topic: question.kind.name, question: question.id, loss: 0, correct: isRight))
        guard isRight, flows else { return }
        flow = Task {
            try? await Task.sleep(for: .seconds(1.3))
            if !Task.isCancelled { await next(from: kinds, answers: store.answers) }
        }
    }

    func stop() { flow?.cancel() }
}

struct NumbersScreen: View {
    /// The leak to train, or nil for all kinds.
    @State var topic: String?
    @State var drill: NumberDrill
    @Environment(Store.self) private var store
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver

    init(topic: String? = nil, drill: NumberDrill? = nil) {
        _topic = State(initialValue: topic)
        _drill = State(initialValue: drill ?? NumberDrill())
    }

    private var kinds: [NumberQuestion.Kind] { NumberQuestion.Kind.allCases.filter { topic == nil || $0.name == topic } }

    var body: some View {
        VStack(spacing: 12) {
            if let topic { TopicChip(topic: topic) { self.topic = nil } }
            if let question = drill.question { ask(question) } else { Waiting(text: "") }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .drill("Numbers")
        .task(id: topic) { if drill.question == nil || !kinds.contains(drill.question!.kind) { await drill.next(from: kinds, answers: store.answers) } }
        .onDisappear { drill.stop() }
        .sensoryFeedback(trigger: drill.picked) { _, choice in choice.map { $0 == drill.question?.answer ? .selection : .error } }
        .animation(.snappy, value: drill.picked)
    }

    private func ask(_ question: NumberQuestion) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text(question.kind.name)
                Spacer()
                if drill.asked > 0 { Text("\(drill.right) of \(drill.asked) right") }
            }
            .caption()
            ViewThatFits(in: .vertical) {
                body(of: question)
                ScrollView { body(of: question) }
            }
            .frame(maxHeight: .infinity)
            let columns = question.choices.count == 3 ? 1 : 2
            LazyVGrid(columns: .init(repeating: GridItem(spacing: 10), count: columns), spacing: 10) {
                ForEach(question.choices.indices, id: \.self) { i in
                    Button { drill.choose(i, from: kinds, store: store, flows: !hasVoiceOver) } label: { Text(question.choices[i]).figure(columns == 1 ? .headline : .title2) }
                        .buttonStyle(BigButton(color: color(i, question), ink: drill.picked == nil || i == question.answer || i == drill.picked ? .white : .dim))
                        .accessibilityAddTraits(drill.picked != nil && i == question.answer ? .isSelected : [])
                        .accessibilityIdentifier("choice \(i)")
                }
            }
            if let picked = drill.picked, picked != question.answer || hasVoiceOver {
                Button("Next") { Task { await drill.next(from: kinds, answers: store.answers) } }.buttonStyle(BigButton(color: .brass, ink: .page))
            }
        }
    }

    private func color(_ choice: Int, _ question: NumberQuestion) -> Color {
        guard let picked = drill.picked else { return .raised }
        return choice == question.answer ? .good : choice == picked ? .bad : .panel
    }

    private func body(of question: NumberQuestion) -> some View {
        VStack(spacing: 22) {
            if !question.hands.isEmpty {
                VStack(spacing: 14) {
                    HStack(spacing: 28) {
                        ForEach(Array(question.hands.enumerated()), id: \.offset) { i, cards in
                            VStack(spacing: 8) {
                                HStack(spacing: 6) { ForEach(cards) { CardView(card: $0, width: 54) } }
                                Text(question.hands.count == 1 ? "You" : i == 0 ? "First" : "Second").caption()
                            }
                        }
                    }
                    if !question.board.isEmpty { HStack(spacing: 6) { ForEach(question.board) { CardView(card: $0, width: 44) } } }
                }
            }
            Text(question.text).font(.system(.title2, design: .rounded, weight: .bold))
            if drill.picked != nil {
                Text(question.rule).font(.system(.body, design: .rounded, weight: .medium)).foregroundStyle(Color.brass).transition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}
