import PokerKit
import SwiftUI

/// Whose turn it is, and everything they usually do as one tap.
struct ActionPanel: View {
    let state: HandState
    let name: String
    /// A one-time tip under the buttons.
    var tip: String?
    var closeTip: () -> Void = {}
    let play: (Move) -> Void
    let other: () -> Void

    var body: some View {
        let seat = state.actor ?? 0
        let sizes = state.raiseSizes
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(name).font(.system(.largeTitle, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.5)
                Text(state.position(seat)).font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(Color.brass).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                Text("\(state.stacks[seat].money) left").figure(.callout, weight: .medium).foregroundStyle(Color.dim).lineLimit(1).fixedSize()
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                key(.fold, color: .fold)
                key(state.toCall(seat) > 0 ? .call : .check, color: .call)
            }
            if !sizes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(state.toMatch == 0 ? "Bet" : "Raise to").caption()
                    let cells = sizes.map(Optional.some) + [nil]
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(Array(stride(from: 0, to: cells.count, by: 3)), id: \.self) { row in
                            GridRow {
                                ForEach(cells[row..<min(row + 3, cells.count)], id: \.self) { size in
                                    if let size { key(size) } else {
                                        Button(action: other) { Text("Other amount").frame(maxHeight: 84) }.buttonStyle(BigButton())
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if let tip {
                Button(action: closeTip) {
                    HStack(spacing: 8) {
                        Text(tip).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "xmark")
                    }
                    .font(.footnote).foregroundStyle(Color.dim).padding(.vertical, 6).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Hides this tip")
            }
        }
    }

    private func key(_ move: Move, color: Color) -> some View {
        Button { play(move) } label: {
            Text(state.describe(move)).font(.system(.title2, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6).frame(maxHeight: 96)
        }
        .buttonStyle(BigButton(color: color))
    }

    private func key(_ size: RaiseSize) -> some View {
        Button { play(.raise(to: size.total)) } label: {
            VStack(spacing: 1) {
                Text(size.total.money).figure(.title3).lineLimit(1).minimumScaleFactor(0.6)
                Text(size.label).font(.footnote.weight(.medium)).foregroundStyle(Color.dim).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxHeight: 84)
        }
        .buttonStyle(BigButton())
        .accessibilityLabel("\(state.describe(.raise(to: size.total))), \(size.label)")
    }
}

/// Any amount: tap chips to add them up, or type it.
struct ChipTray: View {
    let state: HandState
    /// Nil when it is my turn.
    let name: String?
    let chips: [Chip]
    let play: (Move) -> Void
    let close: () -> Void
    @State private var amount = 0

    var body: some View {
        let seat = state.actor ?? 0
        let range = state.raiseRange(seat) ?? 0...0
        VStack(spacing: 14) {
            HStack {
                Text(name.map { $0 + (state.toMatch == 0 ? " bets" : " raises to") } ?? (state.toMatch == 0 ? "You bet" : "You raise to")).font(.system(.title2, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(Color.dim).accessibilityLabel("Close")
            }
            HStack(spacing: 12) {
                MoneyField(label: "Amount", cents: $amount, style: .largeTitle).padding(.horizontal, 14).frame(minHeight: 60)
                    .background(Color.raised, in: .rect(cornerRadius: 16))
                Button("Clear") { amount = 0 }.buttonStyle(BigButton()).frame(width: 96).disabled(amount == 0)
            }
            let inPlay = chips.filter { $0.value > 0 }
            if !inPlay.isEmpty {
                HStack(spacing: 0) {
                    ForEach(inPlay) { chip in
                        Button { amount += chip.value } label: { ChipView(chip: chip, size: 60) }.buttonStyle(.plain).frame(maxWidth: .infinity)
                            .accessibilityHint("Adds this chip")
                    }
                }
            }
            Text(note(range)).font(.footnote).foregroundStyle(Color.dim).frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            Button(amount > state.toMatch ? state.describe(.raise(to: amount)) : state.toMatch == 0 ? "Bet" : "Raise") { play(.raise(to: amount)) }
                .buttonStyle(BigButton(color: .bet))
                .disabled(amount <= state.toMatch || amount > range.upperBound)
        }
    }

    private func note(_ range: ClosedRange<Int>) -> String {
        if amount > range.upperBound { return "\(name ?? "You") can go up to \(range.upperBound.money)." }
        if amount > state.toMatch, amount < range.lowerBound { return "The smallest legal amount is \(range.lowerBound.money). You can still record this." }
        return "Tap chips to add them up, or type the amount."
    }
}

/// Who won, one pot at a time. Entering the shown cards settles it too.
struct ShowdownPanel: View {
    let game: Game
    /// The seats sharing the pot, while more than two could.
    @State private var sharing: Set<Int>?

    var body: some View {
        let pot = game.openPot
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Who won?").font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("\(pot.name ?? "Pot") \(pot.amount.money)").figure(.title3, weight: .semibold).foregroundStyle(Color.brass)
                if !game.isSkipping { Text("Tap the winner, or the empty cards to enter what was shown.").font(.footnote).foregroundStyle(Color.dim).padding(.top, 2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                VStack(spacing: 8) { ForEach(pot.seats, id: \.self) { row($0) } }
            }
            .scrollBounceBehavior(.basedOnSize)
            if let sharing {
                Button("Split between \(sharing.count)") { game.award(sharing.sorted()); self.sharing = nil }
                    .buttonStyle(BigButton(color: .brass, ink: .page)).disabled(sharing.count < 2)
            } else {
                Button("Split pot") { if pot.seats.count == 2 { game.award(pot.seats) } else { sharing = [] } }.buttonStyle(BigButton())
            }
        }
        .onChange(of: game.awarded) { sharing = nil }
    }

    private func row(_ seat: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                if sharing == nil { game.award([seat]) } else if sharing!.remove(seat) == nil { sharing!.insert(seat) }
            } label: {
                HStack {
                    Text(game.hand.seats[seat].name).lineLimit(1).minimumScaleFactor(0.6)
                    Text(game.state.position(seat)).foregroundStyle(seat == game.hand.hero ? Color.brass : Color.dim)
                    Spacer()
                    if let sharing { Image(systemName: sharing.contains(seat) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.brass) }
                }
                .font(.system(.title3, design: .rounded, weight: .bold))
                .padding(.horizontal, 6)
            }
            .buttonStyle(BigButton())
            let cards = game.hand.cards[seat]
            if seat == game.hand.hero {
                HStack(spacing: 3) { ForEach(cards ?? []) { CardView(card: $0, width: 34) } }.frame(width: 84)
            } else if !game.isSkipping {
                Button { game.show(seat) } label: {
                    HStack(spacing: 3) { ForEach(0..<2, id: \.self) { CardView(card: cards?[$0], width: 34) } }.frame(width: 84, height: 54).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Enter the cards \(game.hand.seats[seat].name) shows")
            }
        }
    }
}
