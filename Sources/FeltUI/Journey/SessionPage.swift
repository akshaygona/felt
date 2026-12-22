import PokerKit
import SwiftUI

/// One session: what it brought, how the stack moved, and every recorded hand.
struct SessionPage: View {
    let id: UUID
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Session?

    var body: some View {
        let session = store.sessions.first { $0.id == id }
        ScrollView {
            if let session {
                VStack(alignment: .leading, spacing: 28) {
                    summary(session)
                    if !session.hands.isEmpty { StackPart(hands: session.hands) }
                    if !session.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Notes").caption()
                            Text(session.notes).font(.body).textSelection(.enabled)
                        }
                        .panel()
                    }
                    if !session.hands.isEmpty { HandList(hands: session.hands) }
                }
                .padding(16)
            }
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .navigationTitle(session?.title ?? "")
        .toolbarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = session } }
        // Deleting happens in the form, so this page leaves once the form is gone.
        .sheet(item: $editing, onDismiss: { if !store.sessions.contains(where: { $0.id == id }) { dismiss() } }) { SessionForm(session: $0) }
    }

    private func summary(_ session: Session) -> some View {
        let stats: [Stat?] = [Stat(value: session.moneyIn.money, label: "Money in"),
                              session.moneyOut.map { Stat(value: $0.money, label: "Money out") },
                              Totals([session]).perHour.map { Stat(value: $0.signedMoney, label: "Per hour", color: $0.tone) }]
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                if let net = session.net { BigResult(cents: net) } else {
                    Text(session.isRunning ? "Running" : "No result yet").font(.largeTitle.bold()).foregroundStyle(Color.brass)
                }
                Text(session.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()) + ", " + times(session))
                Text(session.facts.joined(separator: " · "))
            }
            .font(.subheadline).foregroundStyle(Color.dim)
            StatRow(stats: stats.compactMap { $0 })
            if session.net == nil, !session.isRunning {
                Button("Add the money out") { editing = session }.buttonStyle(BigButton(color: .brass, ink: .page))
            }
        }
    }

    private func times(_ session: Session) -> String {
        let start = session.start.formatted(date: .omitted, time: .shortened)
        guard session.length != nil, let end = session.end else { return start }
        return "\(start) to \(end.formatted(date: .omitted, time: .shortened))"
    }
}

/// The hero's stack before the first hand and after every hand. A rebuy shows as a jump.
private struct StackPart: View {
    let hands: [Hand]
    @State private var touched: Int?

    var body: some View {
        let last = hands[hands.count - 1]
        let final: [Int] = last.net.map { [last.seats[last.hero].stack + $0[last.hero]] } ?? []
        let stacks: [Int] = hands.map { $0.seats[$0.hero].stack } + final
        let place = touched.flatMap { stacks.indices.contains($0) ? $0 : nil } ?? stacks.count - 1
        VStack(alignment: .leading, spacing: 8) {
            Stat(value: stacks[place].money, label: place == 0 ? "My stack at the start" : "My stack after hand \(place)")
            TrendLine(title: "My stack, hand by hand", points: stacks.enumerated().map { .init(id: $0, value: Double($1) / 100, name: $0 == 0 ? "Start" : "After hand \($0)", spoken: $1.money) },
                      touched: $touched, ends: ["Start", "Hand \(hands.count)"], label: { Int(($0 * 100).rounded()).money })
                .frame(height: 130)
        }
    }
}

private struct HandList: View {
    let hands: [Hand]
    @State private var bySize = false

    var body: some View {
        let rows = hands.enumerated().map { HandRow(number: $0 + 1, hand: $1) }
        LazyVStack(alignment: .leading, spacing: 0) {
            Text("Hands").heading()
            Picker("Sort hands", selection: $bySize) {
                Text("In order").tag(false)
                Text("Biggest pots").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.vertical, 12)
            ForEach(bySize ? rows.sorted { $0.pot > $1.pot } : rows, id: \.number) { row in
                NavigationLink { HandPage(hand: row.hand, number: row.number) } label: { row }.buttonStyle(.plain)
            }
        }
    }
}

private struct HandRow: View {
    let number: Int
    let hand: Hand
    let state: HandState
    let net: Int?
    var pot: Int { state.pot - state.uncalled }

    init(number: Int, hand: Hand) {
        self.number = number
        self.hand = hand
        state = hand.state
        net = hand.net?[hand.hero]
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { CardView(card: $0 < hand.heroCards.count ? hand.heroCards[$0] : nil, width: 34) }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("\(number) · \(state.position(hand.hero))").figure(.subheadline, weight: .semibold)
                    .accessibilityLabel("Hand \(number), \(state.position(hand.hero))")
                if state.board.isEmpty {
                    Text("No flop").font(.footnote).foregroundStyle(Color.dim)
                } else {
                    HStack(spacing: 2) { ForEach(state.board) { CardView(card: $0, width: 20) } }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                if let net {
                    Text(net.signedMoney).figure(.headline).foregroundStyle(net.tone).accessibilityLabel(net.spokenResult)
                } else {
                    Text("No winner set").font(.footnote).foregroundStyle(Color.brass)
                }
                Text("Pot \(pot.money)").figure(.footnote, weight: .medium).foregroundStyle(Color.dim)
            }
        }
        .padding(.vertical, 10)
        .contentShape(.rect)
        .overlay(alignment: .top) { Color.ink.opacity(0.1).frame(height: 1) }
    }
}
