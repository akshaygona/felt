import PokerKit
import SwiftUI

/// One recorded hand: watch it again, see every decision graded, and share it.
struct HandPage: View {
    let hand: Hand
    let number: Int
    /// How many events are on the table. One more than there are shows the result.
    @State var step = 0
    /// The decision whose advice is unfolded, by place in `Hand.events`.
    @State var open: Int?
    @State private var isPlaying = false
    @State private var grades: [Int: GradedMove] = [:]
    @State private var isGrading = true
    @State private var advisor = Advisor()

    var body: some View {
        let log = hand.log(), ending = hand.ending()
        let last = hand.events.count + (ending.isEmpty ? 0 : 1)
        let isOver = step > hand.events.count
        let lines = log + ending
        let current = isOver ? lines.count - 1 : step
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(spacing: 12) {
                        TableView(state: hand.state(after: step), names: hand.seats.map(\.name), hero: hand.hero,
                                  cards: isOver ? hand.cards : [hand.hero: hand.heroCards], net: isOver ? hand.net : nil)
                            .frame(height: hand.seats.count > 6 ? 430 : 360)
                            .id("table")
                        VStack(spacing: 4) {
                            Text(isOver ? ending.last! : log[step]).font(.headline).multilineTextAlignment(.center)
                            if let grade = grades[step - 1] { VerdictLabel(grade: grade) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        ProgressView(value: Double(step), total: Double(max(last, 1))).tint(.brass).accessibilityHidden(true)
                        controls(last: last)
                    }
                    decisions { show($0, scroll) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("What happened").heading().padding(.bottom, 8)
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            let isRound = i <= hand.events.count && hand.isDeal(i)
                            Button { show(min(i, last), scroll) } label: {
                                Text(line).font(isRound ? .headline : .body)
                                    .foregroundStyle(isRound || line.hasPrefix("You ") || i > hand.events.count ? Color.ink : .dim)
                                    .padding(.horizontal, 12).padding(.vertical, 9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(i == current ? Color.raised : .clear, in: .rect(cornerRadius: 10))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows this moment on the table")
                            .accessibilityAddTraits(i == current ? .isSelected : [])
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .navigationTitle("Hand \(number)")
        .toolbarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: hand.text) }
        .task(id: isPlaying) {
            while isPlaying, step < last {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                step += 1
            }
            isPlaying = false
        }
        .task { await grade() }
    }

    private func show(_ place: Int, _ scroll: ScrollViewProxy) {
        isPlaying = false
        step = place
        withAnimation { scroll.scrollTo("table", anchor: .top) }
    }

    private func controls(last: Int) -> some View {
        HStack(spacing: 10) {
            Button { isPlaying = false; step -= 1 } label: { Image(systemName: "backward.frame.fill") }
                .buttonStyle(BigButton()).disabled(step == 0).accessibilityLabel("Back one step")
            Button {
                if step == last { step = 0 }
                isPlaying.toggle()
            } label: { Image(systemName: isPlaying ? "pause.fill" : "play.fill") }
                .buttonStyle(BigButton(color: .brass, ink: .page)).accessibilityLabel(isPlaying ? "Pause" : "Play the hand")
            Button { isPlaying = false; step += 1 } label: { Image(systemName: "forward.frame.fill") }
                .buttonStyle(BigButton()).disabled(step == last).accessibilityLabel("Forward one step")
        }
    }

    private func decisions(show: @escaping (Int) -> Void) -> some View {
        let decisions = hand.decisions
        return VStack(alignment: .leading, spacing: 12) {
            Text("My decisions").heading()
            if hand.heroCards.count != 2 {
                Text("Your cards were not recorded, so there is nothing to grade.").font(.body).foregroundStyle(Color.dim)
            } else if decisions.isEmpty {
                Text("You had no decision in this hand.").font(.body).foregroundStyle(Color.dim)
            } else {
                if !isGrading {
                    let right = grades.values.count { $0.advice.verdict($0.move).isRight }
                    let lost: Double = grades.values.reduce(0) { $0 + $1.loss }
                    let cost = lost >= 0.5 ? ", \(Int(lost.rounded()).money) given up" : ""
                    Text("\(right) of \(decisions.count) right\(cost)")
                        .font(.subheadline).foregroundStyle(Color.dim)
                }
                ForEach(decisions, id: \.id) { decision in
                    VStack(alignment: .leading, spacing: 16) {
                        Button {
                            withAnimation { open = open == decision.id ? nil : decision.id }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(decision.state.describe(decision.move)).font(.headline)
                                    if let grade = grades[decision.id] { VerdictLabel(grade: grade) } else {
                                        Text(isGrading ? "Checking" : "Could not be graded").font(.subheadline).foregroundStyle(Color.dim)
                                    }
                                }
                                Spacer(minLength: 0)
                                Text(decision.state.street.name).font(.subheadline).foregroundStyle(Color.dim)
                                if grades[decision.id] != nil {
                                    Image(systemName: open == decision.id ? "chevron.up" : "chevron.down").foregroundStyle(Color.dim).accessibilityHidden(true)
                                } else if isGrading {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(grades[decision.id] == nil)
                        .accessibilityHint(open == decision.id ? "Hides the advice" : "Shows the advice")
                        if open == decision.id, let grade = grades[decision.id] { advice(grade, at: decision.state, show: show) }
                    }
                    .panel()
                }
            }
        }
    }

    private func advice(_ grade: GradedMove, at state: HandState, show: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            MoveBars(node: grade.advice.node, combo: Combo(hand.heroCards[0], hand.heroCards[1]), state: state, picked: grade.move)
            ForEach(grade.advice.reasons, id: \.self) { Text($0).font(.subheadline) }
            if grade.advice.isEstimate {
                Text("Three or more players were in, so this is an estimate.").font(.footnote).foregroundStyle(Color.dim)
            }
            Button { show(grade.id) } label: {
                Text("Show on the table").font(.subheadline.weight(.semibold)).foregroundStyle(Color.brass).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    /// Grades one more betting round at a time, so the first answers show while later streets are still being solved.
    /// The advisor keeps the rounds it has solved, so this costs no more than grading everything at once.
    private func grade() async {
        guard isGrading else { return }
        let decisions = hand.decisions
        for end in hand.roundEnds where grades.count < decisions.count {
            for grade in await advisor.review(hand.first(end)) { grades[grade.id] = grade }
            if Task.isCancelled { return }
        }
        isGrading = false
    }
}

/// "Mistake, gave up $1.10", with a sign of its own for every verdict.
private struct VerdictLabel: View {
    let grade: GradedMove

    var body: some View {
        let verdict = grade.advice.verdict(grade.move)
        let cost = Int(grade.loss.rounded())
        HStack(spacing: 6) {
            Image(systemName: ["checkmark.circle.fill", "checkmark.circle", "minus.circle.fill", "exclamationmark.triangle.fill", "xmark.octagon.fill"][verdict.rawValue])
                .foregroundStyle(verdict.isRight ? Color.good : verdict == .inaccuracy ? .brass : .bad).accessibilityHidden(true)
            Text(verdict.name + (cost > 0 ? ", gave up \(cost.money)" : ""))
        }
        .font(.subheadline.weight(.medium))
    }
}
