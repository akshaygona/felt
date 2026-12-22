import PokerKit
import SwiftUI

/// The one source behind every drill. Charts, quizzes, painting and hands all ask it, so they can never disagree.
enum Coach {
    private static let planned = Advisor(effort: .quick) { $0.bb }
    private static let limped = Advisor(effort: .quick) { $0.bb }
    static let strategy: StrategySource = { await advisor(for: $0).strategy(for: $0) }

    /// The solver plans no limps, except from the small blind, so it solves the table again when somebody limps.
    /// Kept apart, or that answer would take the place of the one the charts are read from.
    private static func advisor(for hand: Hand) async -> Advisor {
        let folds = hand.events.prefix { $0 == .move(.fold) }.count
        if hand.events.dropFirst(folds).first == .move(.call) && folds < hand.seats.count - 2 { return limped }
        // The whole table first. Solved from the middle of a hand, the same chart comes out a little different.
        await planned.strategy(for: PracticeTable(players: hand.seats.count, depth: hand.seats[0].stack / hand.bigBlind).hand())
        return planned
    }

    /// The finished advice for the hero's decision. Nil when the work was cancelled.
    static func advice(for hand: Hand) async -> Advice? {
        var last: Advice?
        for await advice in await advisor(for: hand).advice(for: hand) { last = advice }
        return last?.isFinal == true ? last : nil
    }
}

/// What I chose, kept between launches. Every drill plays at the same table.
struct PracticeSettings: DynamicProperty {
    @AppStorage("practice.players") var players = 6
    @AppStorage("practice.depth") var depth = 100
    @AppStorage("practice.focus") var focus = Focus.whole
    /// Move on by itself after a right answer.
    @AppStorage("practice.flows") var flows = true
    /// The kinds of preflop situation that are switched off.
    @AppStorage("practice.skipped") var skipped = ""

    var table: PracticeTable { PracticeTable(players: players, depth: depth) }
}

/// Seats and stacks, for every settings sheet.
struct TablePicker: View {
    let settings: PracticeSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Players").caption()
            Picker("Players", selection: settings.$players) { ForEach(2...9, id: \.self) { Text("\($0)") } }
            Text("Stacks in big blinds").caption().padding(.top, 8)
            Picker("Stacks in big blinds", selection: settings.$depth) { ForEach(PracticeTable.depths, id: \.self) { Text("\($0)") } }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// A half-height sheet with a title and a way out.
struct SettingsSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(title).font(.title2.bold())
                    content
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            Button("Done") { dismiss() }.buttonStyle(BigButton(color: .brass, ink: .page)).padding([.horizontal, .bottom], 20)
        }
        .foregroundStyle(Color.ink)
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.panel)
    }
}

extension View {
    /// A drill fills the screen: small title, no tab bar, amounts in big blinds.
    func drill(_ title: String) -> some View {
        #if os(iOS)
        practice().navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        #else
        practice().navigationTitle(title)
        #endif
    }

    private func practice() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.page.ignoresSafeArea())
            .foregroundStyle(Color.ink)
            .environment(\.amount) { $0.bb }
    }
}

extension Verdict {
    var symbol: String { isRight ? "checkmark.circle.fill" : self == .inaccuracy ? "exclamationmark.circle.fill" : "xmark.circle.fill" }
    /// Right answers are a light tap, wrong ones cannot be missed.
    var haptic: SensoryFeedback { isRight ? .selection : .error }
}

/// What my answer was worth: "Best move", or "Mistake" and what was better.
struct VerdictLine: View {
    let advice: Advice
    let move: Move
    let state: HandState

    var body: some View {
        let verdict = advice.verdict(move), loss = Int(advice.loss(move).rounded())
        let best = state.describe(advice.best.move) { $0.bb }
        VStack(alignment: .leading, spacing: 3) {
            Label(verdict.name, systemImage: verdict.symbol)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(verdict.color)
            Text(verdict == .best ? "Nothing given up." : loss == 0 ? "Worth the same as \(best.lowercased())." : "\(best) was better by \(loss.bb).")
                .font(.subheadline).foregroundStyle(Color.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The solver's own moves as answers. Fold is on the left and bigger is to the right; many raises get their own row.
struct MoveButtons: View {
    let node: NodeStrategy
    let state: HandState
    let choose: (Move) -> Void

    var body: some View {
        let raises = node.moves.indices.filter { Area(node.moves[$0]) == .raise }
        let others = node.moves.indices.filter { Area(node.moves[$0]) != .raise }
        VStack(spacing: 8) {
            if node.moves.count > 3 { row(raises); row(others) } else { row(others + raises) }
        }
    }

    private func row(_ moves: [Int]) -> some View {
        HStack(spacing: 8) {
            ForEach(moves, id: \.self) { m in
                Button(state.describe(node.moves[m]) { $0.bb }) { choose(node.moves[m]) }.buttonStyle(BigButton(color: node.color(m)))
            }
        }
    }
}

/// Short facts under each other.
struct Reasons: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(Color.brass).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown while a drill trains one topic only. Tap to train everything again.
struct TopicChip: View {
    let topic: String
    let clear: () -> Void

    var body: some View {
        Button(action: clear) {
            HStack(spacing: 8) {
                Text(topic).lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: "xmark").font(.caption.bold())
            }
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .padding(.horizontal, 14).frame(minHeight: 36)
            .foregroundStyle(Color.brass)
            .overlay(Capsule().strokeBorder(Color.brass.opacity(0.6)))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Only \(topic). Practise everything again.")
    }
}

struct Waiting: View {
    let text: String
    /// Some spots do not exist at some tables: short stacks go all-in where deep ones raise.
    var isMissing = false

    var body: some View {
        VStack(spacing: 14) {
            if !isMissing { ProgressView() }
            Text(isMissing ? "This spot does not come up with these seats and stacks." : text).font(.subheadline).foregroundStyle(Color.dim).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Hand {
    /// Why the best move is best. Before the flop the solver's own numbers for this hand say more than the pot odds.
    func why(_ advice: Advice) -> [String] {
        guard state.street == .preflop else { return advice.reasons + (advice.isEstimate ? ["Three or more players are in, so this is a good estimate."] : []) }
        let chart = RangeChart(hand: self, node: advice.node, range: advice.ranges[hero])
        let line = chart.why(Combo(heroCards[0], heroCards[1]).handClass)
        return [line] + (topic.hasPrefix("Open from") ? [] : advice.reasons.dropFirst().prefix(2))
    }
}
