import PokerKit
import SwiftUI

/// My turn. The answer is one big button; under it every option with how often it is right, and then why.
struct AdvicePanel: View {
    let state: HandState
    /// Nil until the first answer arrives.
    let advice: Advice?
    let chips: [Chip]
    let play: (Move) -> Void
    let other: () -> Void
    let showRanges: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var huge = 42

    var body: some View {
        VStack(spacing: 8) {
            answer
            OptionsCaption(advice: advice)
            options
            ScrollView {
                if let advice { Why(advice: advice, showRanges: showRanges).padding(.top, 6) }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var answer: some View {
        Button { if let advice { play(advice.best.move) } } label: {
            HStack(spacing: 8) {
                if let advice {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.describe(advice.best.move)).font(.system(size: huge, weight: .heavy, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.45)
                        let cost = state.cost(advice.best.move)
                        if cost > 0 { ChipStack(amount: cost, all: cost == state.actor.map { state.stacks[$0] }, chips: chips) }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill").font(.title).opacity(0.85).accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Finding the best move").foregroundStyle(Color.dim)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 104)
        }
        .buttonStyle(BigButton(color: advice.map { $0.color(of: $0.best.move) } ?? .raised))
        .accessibilityHint(advice == nil ? "" : "The best move. Tap to record it")
        .accessibilityIdentifier(advice?.isFinal == true ? "answer" : "answer pending")
    }

    /// Fold, check or call, and "Other amount" never move, so a tap made before the answer arrives still lands.
    private var options: some View {
        let seat = state.actor ?? 0
        var moves: [Move?] = state.toCall(seat) > 0 ? [.fold, .call] : [.check]
        if state.raiseRange(seat) != nil { moves.append(nil) }
        moves += (advice?.options ?? []).map(\.move).filter { if case .raise = $0 { true } else { false } }
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(Array(stride(from: 0, to: moves.count, by: 3)), id: \.self) { row in
                GridRow {
                    ForEach(moves[row..<min(row + 3, moves.count)], id: \.self) { move in
                        if let move { option(move) } else { Button("Other amount", action: other).buttonStyle(OptionKey()) }
                    }
                }
            }
        }
    }

    private func option(_ move: Move) -> some View {
        let share = advice?.options.first { $0.move == move }?.frequency
        return Button { play(move) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(state.describe(move))
                HStack(spacing: 6) {
                    GeometryReader { proxy in
                        Capsule().fill(Color.page.opacity(0.6))
                        if let share, share > 0.004 { Capsule().fill(advice!.color(of: move)).frame(width: max(5, proxy.size.width * share)) }
                    }
                    .frame(height: 6)
                    Text(share ?? 0, format: .percent.precision(.fractionLength(0))).figure(.footnote).opacity(share == nil ? 0 : 1).fixedSize()
                }
            }
        }
        .buttonStyle(OptionKey())
    }
}

/// What the percentages below it are, and whether they are solved or estimated.
private struct OptionsCaption: View {
    let advice: Advice?

    var body: some View {
        HStack(spacing: 6) {
            if advice?.isEstimate == true {
                Text("Estimate. ").foregroundStyle(Color.brass) + Text("With three or more players nobody knows exactly.")
            } else {
                Text("How often perfect play does each")
            }
            Spacer(minLength: 0)
            if advice?.isFinal == false { ProgressView().controlSize(.mini).accessibilityLabel("Still improving") }
        }
        .font(.footnote.weight(.medium)).foregroundStyle(Color.dim).lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// A smaller key for the options under the answer.
private struct OptionKey: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .background(Color.raised, in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect)
    }
}

/// My share of the pot, the price of a call, and the reasons in words.
struct Why: View {
    let advice: Advice
    let showRanges: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 24) {
                stat("Equity", advice.equity)
                if let price = advice.price { stat("Price", price) }
                Spacer(minLength: 0)
                Button(action: showRanges) {
                    Label("Ranges", systemImage: "square.grid.3x3.fill").font(.system(.subheadline, design: .rounded, weight: .bold))
                        .padding(.horizontal, 14).frame(minHeight: 44).background(Color.raised, in: .capsule)
                }
                .buttonStyle(.plain)
            }
            ForEach(Array(advice.reasons.enumerated()), id: \.offset) { place, reason in
                Text(reason).font(.subheadline).foregroundStyle(place == 0 ? Color.ink : Color.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ name: String, _ share: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(Color.dim)
            Text(share, format: .percent.precision(.fractionLength(0))).figure(.title2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What I did next to what was best. Shown right after my move, or for a decision in a finished hand.
struct Verdicted: View {
    let advice: Advice
    let state: HandState
    let combo: Combo
    let move: Move
    let showRanges: () -> Void

    var body: some View {
        let verdict = advice.verdict(move)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                if advice.options.contains(where: { $0.move == move }) {
                    Text(verdict.name).font(.system(.largeTitle, design: .rounded, weight: .heavy)).foregroundStyle(verdict.color)
                } else {
                    Text("Checking your size").font(.system(.largeTitle, design: .rounded, weight: .heavy)).foregroundStyle(Color.dim)
                }
                Spacer()
                if let given = advice.loss(move).given { Text("Gives up \(given)").figure(.callout, weight: .semibold).foregroundStyle(Color.dim) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            HStack(spacing: 8) {
                tile(verdict == .best ? "You chose, and it is best" : "You chose", move)
                if verdict != .best { tile("Best", advice.best.move) }
            }
            OptionsCaption(advice: advice)
            MoveBars(node: advice.node, combo: combo, state: state, picked: move)
            Why(advice: advice, showRanges: showRanges)
        }
    }
}

extension Verdicted {
    private func tile(_ label: String, _ move: Move) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.semibold)).opacity(0.85)
            Text(state.describe(move)).font(.system(.title2, design: .rounded, weight: .heavy))
        }
        .lineLimit(1).minimumScaleFactor(0.5)
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(advice.color(of: move), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// The chips to pick up for an amount, largest first: "2 red, 2 white".
struct ChipStack: View {
    let amount: Int
    /// The whole stack goes in, so there is nothing to count.
    let all: Bool
    let chips: [Chip]

    var body: some View {
        let stack = Chip.stack(amount, from: chips)
        let rest = stack.chips.isEmpty || stack.rest == 0 ? nil : stack.rest.money
        if all {
            Text("All your chips").font(.system(.headline, design: .rounded))
        } else {
            ViewThatFits(in: .horizontal) {
                row(stack.chips, rest) { "\($0.count) \($0.chip.color.rawValue)" }
                row(stack.chips, rest) { "×\($0.count)" }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((stack.chips.map { "\($0.count) \($0.chip.color.rawValue)" } + [rest].compactMap { $0 }).joined(separator: ", "))
        }
    }

    private func row(_ stack: [(chip: Chip, count: Int)], _ rest: String?, words: @escaping ((chip: Chip, count: Int)) -> String) -> some View {
        HStack(spacing: 12) {
            ForEach(Array(stack.enumerated()), id: \.offset) { _, part in
                HStack(spacing: 5) { ChipView(chip: part.chip, size: 30); Text(words(part)) }
            }
            if let rest { Text("and \(rest)") }
        }
        .font(.system(.headline, design: .rounded)).lineLimit(1).fixedSize()
    }
}

/// What I should do with every hand here, and what each opponent can hold.
struct RangesSheet: View {
    let advice: Advice
    let state: HandState
    let hand: Hand
    /// The seat on screen.
    @State private var seat: Int
    @State private var touched: HandClass

    init(advice: Advice, state: HandState, hand: Hand, seat: Int? = nil) {
        self.advice = advice
        self.state = state
        self.hand = hand
        _seat = State(initialValue: seat ?? hand.hero)
        _touched = State(initialValue: Combo(hand.heroCards[0], hand.heroCards[1]).handClass)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Ranges").font(.system(.title, design: .rounded, weight: .bold))
                ScrollView(.horizontal) { HStack(spacing: 8) { ForEach([hand.hero] + state.alive.filter { $0 != hand.hero }, id: \.self, content: tab) } }
                    .scrollIndicators(.hidden)
                if seat == hand.hero { mine } else { theirs }
            }
            .padding(20)
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
    }

    private func tab(_ player: Int) -> some View {
        let isOn = player == seat
        let name = player == hand.hero ? "You" : hand.seats[player].name
        return Button("\(name) \(state.position(player))") { seat = player }
            .font(.system(.subheadline, design: .rounded, weight: .bold)).buttonStyle(.plain)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .foregroundStyle(isOn ? Color.page : .ink)
            .background(isOn ? Color.brass : .raised, in: .capsule)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private var mine: some View {
        let range = advice.ranges[hand.hero], mix = advice.node.mix(touched, range: range)
        Text("What to do here with every hand. Touch one to see it.").font(.subheadline).foregroundStyle(Color.dim)
        RangeGrid(node: advice.node, range: range, highlight: touched) { touched = $0 }
        Text(touched.description).font(.system(.title2, design: .rounded, weight: .bold))
        if mix.allSatisfy({ $0 == 0 }) {
            Text("You would not have this hand here.").foregroundStyle(Color.dim)
        } else {
            Shares(parts: advice.node.moves.indices.reversed().map { (state.describe(advice.node.moves[$0]), advice.node.color($0), mix[$0]) })
        }
    }

    @ViewBuilder private var theirs: some View {
        let range = advice.ranges[seat].without(hand.heroCards + state.board)
        let most = range.weights.max() ?? 0
        Text("What \(hand.seats[seat].name) can hold after everything they did.").font(.subheadline).foregroundStyle(Color.dim)
        // Every street makes all hands less likely, so the most likely one sets the scale.
        RangeGrid(range: HandRange(weights: range.weights.map { most > 0 ? $0 / most : 0 }))
        if !state.board.isEmpty {
            let split = Reading.split(range, board: state.board)
            Shares(parts: zip(Reading.Group.allCases, [Color.bet, .brass, .call, .fold, .dim]).map { ($0.name, $1, split[$0] ?? 0) })
        }
    }
}

/// One bar cut into named shares, with a legend.
private struct Shares: View {
    let parts: [(name: String, color: Color, share: Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in part.color.frame(width: proxy.size.width * part.share) }
                }
            }
            .frame(height: 14).background(Color.raised).clipShape(.capsule).accessibilityHidden(true)
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                HStack(spacing: 8) {
                    Circle().fill(part.color).frame(width: 10, height: 10)
                    Text(part.name)
                    Spacer()
                    Text(part.share, format: .percent.precision(.fractionLength(0))).figure(.subheadline)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

extension Advice {
    func color(of move: Move) -> Color { node.moves.firstIndex(of: move).map(node.color) ?? .bet }
}

extension Verdict {
    var color: Color { isRight ? .good : self == .inaccuracy ? .brass : .bad }
}

extension Double {
    /// Cents given up, as money, or nil when it is less than one.
    var given: String? { self < 0.5 ? nil : Int(rounded()).money }
}

extension HandState {
    /// The chips `move` takes out of the stack of whoever acts now.
    func cost(_ move: Move) -> Int {
        guard let seat = actor else { return 0 }
        switch move {
        case .fold, .check: return 0
        case .call: return toCall(seat)
        case .raise(let total): return total - bets[seat]
        }
    }
}
