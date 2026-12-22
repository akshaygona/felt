import PokerKit
import SwiftUI

/// The table seen from above, with the hero at the bottom and play moving clockwise.
struct TableView: View {
    let state: HandState
    let names: [String]
    let hero: Int
    /// Hole cards to show face up, by seat.
    var cards: [Int: [Card]] = [:]
    /// Money won or lost, once the hand is over.
    var net: [Int]?
    var onSeat: ((Int) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = CGSize(width: size.width / 2 - 42, height: size.height / 2 - 40)
            Ellipse()
                .fill(Color.baize.gradient)
                .overlay(Ellipse().strokeBorder(Color.black.opacity(0.35), lineWidth: 8))
                .padding(.horizontal, 30)
                .padding(.vertical, 30)
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(0..<5, id: \.self) { i in
                        CardView(card: i < state.board.count ? state.board[i] : nil, width: 34)
                    }
                }
                Text("Pot \(state.pot.money)").figure(.headline).foregroundStyle(Color.ink)
            }
            .position(center)
            ForEach(0..<state.seatCount, id: \.self) { seat in
                let angle = Double.pi / 2 + 2 * Double.pi * Double((seat - hero + state.seatCount) % state.seatCount) / Double(state.seatCount)
                let direction = CGPoint(x: cos(angle), y: sin(angle))
                if state.bets[seat] > 0 {
                    // The hero's cards make that seat taller, so its bet moves in to stay in sight.
                    let reach = min(radius.height * 0.66, seat == hero ? radius.height - 64 : .infinity)
                    Text(state.bets[seat].money).figure(.footnote)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.black.opacity(0.45), in: .capsule)
                        .position(x: center.x + direction.x * radius.width * 0.56, y: center.y + direction.y * reach)
                }
                SeatView(state: state, seat: seat, name: names[seat], isHero: seat == hero, cards: cards[seat] ?? [], net: net?[seat])
                    .onTapGesture { onSeat?(seat) }
                    .position(x: center.x + direction.x * radius.width, y: center.y + direction.y * radius.height)
            }
        }
        .foregroundStyle(Color.ink)
    }
}

private struct SeatView: View {
    let state: HandState
    let seat: Int
    let name: String
    let isHero: Bool
    let cards: [Card]
    let net: Int?

    var body: some View {
        let isActing = state.actor == seat
        VStack(spacing: 1) {
            if !cards.isEmpty, !state.folded[seat] {
                HStack(spacing: 3) { ForEach(cards) { CardView(card: $0, width: isHero ? 30 : 22) } }
                    .padding(.bottom, 2)
            }
            HStack(spacing: 4) {
                Text(state.position(seat)).font(.caption2.weight(.bold)).foregroundStyle(isHero ? Color.brass : Color.dim)
                if seat == state.button {
                    Text("D").font(.system(size: 9, weight: .black)).foregroundStyle(Color.page)
                        .frame(width: 14, height: 14).background(Color.brass, in: .circle)
                }
            }
            Text(name).font(.caption.weight(.semibold)).lineLimit(1)
            if let net {
                Text(net.signedMoney).figure(.caption).foregroundStyle(net > 0 ? Color.good : net < 0 ? Color.bad : Color.dim)
            } else {
                Text(state.folded[seat] ? "Folded" : state.stacks[seat] == 0 ? "All-in" : state.stacks[seat].money).figure(.caption, weight: .medium)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .frame(width: 78)
        .background(Color.panel, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isActing ? Color.brass : Color.ink.opacity(0.08), lineWidth: isActing ? 2.5 : 1))
        .opacity(state.folded[seat] ? 0.45 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActing ? .isSelected : [])
    }
}
