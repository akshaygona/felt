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
    @Environment(\.amount) private var amount

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = CGSize(width: size.width / 2 - 43, height: size.height / 2 - 34)
            Capsule(style: .circular)
                .fill(Color.baize.gradient)
                .overlay(Capsule(style: .circular).strokeBorder(Color.black.opacity(0.35), lineWidth: 8))
                .padding(.horizontal, 30)
                .padding(.vertical, 26)
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { i in
                        CardView(card: i < state.board.count ? state.board[i] : nil, width: 32).accessibilityHidden(i >= state.board.count)
                    }
                }
                Text("Pot \(amount(state.pot))").figure(.headline).foregroundStyle(Color.ink)
            }
            .position(center)
            ForEach(0..<state.seatCount, id: \.self) { seat in
                let shown = cards[seat] ?? []
                let half = SeatView.width(cards: shown.count) / 2
                let direction = direction(of: seat)
                let x: CGFloat = min(max(center.x + direction.x * radius.width, half + 4), size.width - half - 4)
                let y: CGFloat = center.y + direction.y * radius.height
                SeatView(state: state, seat: seat, name: names[seat], isHero: seat == hero, cards: shown, net: net?[seat])
                    .onTapGesture { onSeat?(seat) }
                    .accessibilityAddTraits(onSeat == nil ? [] : .isButton)
                    .position(x: x, y: y)
            }
        }
        .foregroundStyle(Color.ink)
    }

    /// Everyone sits evenly around the table, with some extra room beside the hero's wider seat. Nine and ten players
    /// only fit in rows: three down each side and the rest along the top.
    private func direction(of seat: Int) -> CGPoint {
        let count = state.seatCount, place = (seat - hero + count) % count
        if count > 8, place > 0 {
            let side = [0.95, 0.3, -0.35], top = count == 9 ? [-0.31, 0.31] : [-0.61, 0, 0.61]
            let seats = side.map { CGPoint(x: -1, y: $0) } + top.map { CGPoint(x: $0, y: -1) } + side.reversed().map { CGPoint(x: 1, y: $0) }
            return seats[min(place, seats.count) - 1]
        }
        let gap = max(360 / Double(count), 47)
        let step = (360 - 2 * gap) / Double(max(1, count - 2))
        let angle = (90 + (place == 0 ? 0 : gap + Double(place - 1) * step)) * .pi / 180
        return CGPoint(x: cos(angle), y: sin(angle))
    }
}

/// Name and stack, with the position and this round's bet on the top edge.
private struct SeatView: View {
    let state: HandState
    let seat: Int
    let name: String
    let isHero: Bool
    let cards: [Card]
    let net: Int?
    @Environment(\.amount) private var amount

    static func width(cards: Int) -> CGFloat { cards == 0 ? 78 : 124 }

    var body: some View {
        let isActing = state.actor == seat
        let isDealer = seat == state.button
        HStack(spacing: 6) {
            if !cards.isEmpty {
                HStack(spacing: 2) { ForEach(cards) { CardView(card: $0, width: 24) } }
            }
            VStack(spacing: 0) {
                if !name.isEmpty { Text(name).font(.system(size: 12, weight: .semibold)) }
                if let net {
                    Text(signed(net)).font(number).foregroundStyle(net > 0 ? Color.good : net < 0 ? Color.bad : Color.dim)
                } else {
                    Text(state.folded[seat] ? "Folded" : state.stacks[seat] == 0 ? "All-in" : amount(state.stacks[seat]))
                        .font(number).foregroundStyle(Color.dim)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .frame(width: Self.width(cards: cards.count), height: 44)
        .background(Color.panel, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isActing ? Color.brass : Color.ink.opacity(isHero ? 0.3 : 0.12), lineWidth: isActing ? 2.5 : 1))
        .overlay(alignment: .top) {
            HStack(spacing: 3) {
                badge(state.position(seat), ink: isDealer ? .page : isHero ? .brass : .dim, color: isDealer ? .brass : .page)
                if state.bets[seat] > 0, net == nil { badge(amount(state.bets[seat]), ink: .page, color: .ink) }
            }
            .fixedSize()
            .offset(y: -11)
        }
        .opacity(state.folded[seat] ? 0.45 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name.isEmpty ? "" : name + ", ")\(state.position(seat))\(isDealer ? ", dealer" : "")")
        .accessibilityValue(spoken)
        .accessibilityAddTraits(isActing ? .isSelected : [])
    }

    private var number: Font { .system(size: 12, weight: .semibold, design: .rounded).monospacedDigit() }

    private var spoken: String {
        if let net { return signed(net) }
        if state.folded[seat] { return "Folded" }
        let bet = state.bets[seat] > 0 ? ", bet \(amount(state.bets[seat]))" : ""
        return (state.stacks[seat] == 0 ? "All-in" : "\(amount(state.stacks[seat])) left") + bet
    }

    /// "$0" would look like a player without chips.
    private func signed(_ net: Int) -> String { net == 0 ? "Even" : (net > 0 ? "+" : "") + amount(net) }

    private func badge(_ text: String, ink: Color, color: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .heavy, design: .rounded).monospacedDigit())
            .fixedSize()
            .foregroundStyle(ink)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background(color, in: .capsule)
            .overlay(Capsule().strokeBorder(Color.ink.opacity(0.12)))
    }
}
