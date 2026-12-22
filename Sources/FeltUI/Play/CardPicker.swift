import PokerKit
import SwiftUI

/// Suit, then rank, for as many cards as are needed. Used for my cards, the board, and cards shown at the end.
struct CardPicker: View {
    let game: Game
    private static let suits: [Suit] = [.spades, .hearts, .diamonds, .clubs]
    private static let ranks = Array(Rank.allCases.reversed())

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.cardsTitle).font(.system(.title2, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    if game.session.hands.isEmpty, game.hand.cards.isEmpty {
                        Text("Tap a seat to move the dealer button.").font(.footnote).foregroundStyle(Color.dim).lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                let picks = game.picks  // a copy, because SwiftUI may build an old slot when there are fewer already
                ForEach(picks.indices, id: \.self) { index in
                    Button { game.redo(index) } label: {
                        CardView(card: picks[index], width: 36)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.brass, lineWidth: index == game.slot ? 2.5 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Picks this card again")
                }
            }
            .frame(minHeight: 52)
            if let suit = game.suit { ranks(suit) } else { suits }
        }
    }

    private var suits: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach([0, 2], id: \.self) { row in
                GridRow {
                    ForEach(Self.suits[row...row + 1], id: \.self) { suit in
                        Button { game.pick(suit) } label: {
                            Text(suit.symbol).font(.system(size: 60)).frame(maxHeight: .infinity)
                        }
                        .buttonStyle(CardKey(suit: suit))
                        .accessibilityLabel(suit.name.capitalized)
                    }
                }
            }
        }
    }

    private func ranks(_ suit: Suit) -> some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach([0, 5, 10], id: \.self) { row in
                GridRow {
                    ForEach(Self.ranks[row..<min(row + 5, 13)], id: \.self) { rank in
                        let card = Card(rank, suit)
                        Button { game.pick(rank) } label: {
                            Text(rank == .ten ? "10" : rank.letter).font(.system(size: 30, weight: .heavy, design: .rounded)).frame(maxHeight: .infinity)
                        }
                        .buttonStyle(CardKey(suit: suit))
                        .disabled(game.isUsed(card))
                        .accessibilityLabel(card.spoken)
                    }
                    if row == 10 {
                        Button { game.pick(nil) } label: {
                            Label("Suits", systemImage: "chevron.left").frame(maxHeight: .infinity)
                        }
                        .buttonStyle(BigButton())
                        .gridCellColumns(2)
                        .accessibilityLabel("Back to the suits")
                    }
                }
            }
        }
    }
}

/// A key in the colour of its suit.
private struct CardKey: ButtonStyle {
    let suit: Suit
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(suit.color, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.ink.opacity(0.16)))
            .opacity(isEnabled ? configuration.isPressed ? 0.7 : 1 : 0.2)
            .contentShape(.rect)
    }
}
