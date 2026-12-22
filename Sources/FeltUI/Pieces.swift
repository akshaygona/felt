import PokerKit
import SwiftUI

/// A playing card, or an empty slot when there is no card yet.
struct CardView: View {
    let card: Card?
    var width: CGFloat = 44

    var body: some View {
        ZStack {
            if let card {
                RoundedRectangle(cornerRadius: width * 0.16).fill(Color.paper)
                VStack(spacing: -width * 0.08) {
                    Text(card.rank == .ten ? "10" : card.rank.letter)
                        .font(.system(size: width * 0.56, weight: .heavy, design: .rounded))
                    Text(card.suit.symbol).font(.system(size: width * 0.5))
                }
                .foregroundStyle(card.suit.color)
            } else {
                RoundedRectangle(cornerRadius: width * 0.16)
                    .strokeBorder(Color.ink.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
        }
        .frame(width: width, height: width * 1.4)
        .accessibilityElement()
        .accessibilityLabel(card?.spoken ?? "Empty card")
    }
}

struct ChipView: View {
    let chip: Chip
    var size: CGFloat = 56

    var body: some View {
        ZStack {
            Circle().fill(chip.color.color)
            Circle().strokeBorder(chip.color.ink.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.13, dash: [size * 0.2, size * 0.2]))
            Circle().fill(chip.color.color).padding(size * 0.14)
            Circle().stroke(chip.color.ink.opacity(0.35), lineWidth: 1).padding(size * 0.17)
            Text(chip.value.money)
                .font(.system(size: size * 0.25, weight: .heavy, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .padding(size * 0.18)
                .foregroundStyle(chip.color.ink)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("\(chip.color.rawValue) chip, \(chip.value.money)")
    }
}

/// The 13×13 starting-hand grid. Each square is filled from left to right with the shares `fill` returns.
struct RangeGrid: View {
    var highlight: HandClass?
    /// Called for the square under the finger, once each time it changes.
    var onTouch: ((HandClass) -> Void)?
    /// What VoiceOver reads for a square. The colours say nothing to it.
    var spoken: ((HandClass) -> String)?
    let fill: (HandClass) -> [(color: Color, share: Double)]
    @State private var touched: HandClass?

    var body: some View {
        Canvas { context, size in
            let side = size.width / 13
            for square in HandClass.all {
                let frame = CGRect(x: CGFloat(square.column) * side, y: CGFloat(square.row) * side, width: side, height: side)
                    .insetBy(dx: 0.75, dy: 0.75)
                let shape = Path(roundedRect: frame, cornerRadius: side * 0.14)
                context.fill(shape, with: .color(.raised))
                var x = frame.minX
                context.drawLayer { layer in
                    layer.clip(to: shape)
                    for part in fill(square) where part.share > 0.004 {
                        let width = frame.width * part.share
                        layer.fill(Path(CGRect(x: x, y: frame.minY, width: width, height: frame.height)), with: .color(part.color))
                        x += width
                    }
                }
                context.draw(Text(square.description).font(.system(size: side * 0.36, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white), at: CGPoint(x: frame.midX, y: frame.midY))
                if square == highlight {
                    context.stroke(Path(roundedRect: frame, cornerRadius: side * 0.14), with: .color(.white), lineWidth: 2.5)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay {
            if let onTouch {
                GeometryReader { proxy in
                    Color.clear.contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        let side = proxy.size.width / 13
                        let (row, column) = (Int(drag.location.y / side), Int(drag.location.x / side))
                        guard (0..<13).contains(row), (0..<13).contains(column) else { return }
                        let square = HandClass(index: row * 13 + column)
                        guard square != touched else { return }
                        // A fast finger jumps over squares, so touch everything on the way.
                        let from = touched ?? square, steps = max(abs(row - from.row), abs(column - from.column), 1)
                        for step in 1...steps {
                            onTouch(HandClass(index: (from.row + (row - from.row) * step / steps) * 13 + from.column + (column - from.column) * step / steps))
                        }
                        touched = square
                    }.onEnded { _ in touched = nil })
                }
            }
        }
        .accessibilityLabel("Starting hand grid")
        .accessibilityChildren {
            if let spoken {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(0..<13, id: \.self) { row in
                        GridRow {
                            ForEach(HandClass.all[(row * 13)..<(row * 13 + 13)]) { square in
                                Button(square.description) { onTouch?(square) }.accessibilityValue(spoken(square))
                            }
                        }
                    }
                }
            }
        }
    }
}

extension RangeGrid {
    /// What `node` does with every hand in `range`.
    init(node: NodeStrategy, range: HandRange, highlight: HandClass? = nil, onTouch: ((HandClass) -> Void)? = nil,
         spoken: ((HandClass) -> String)? = nil) {
        self.init(highlight: highlight, onTouch: onTouch, spoken: spoken) { square in
            zip(node.moves.indices, node.mix(square, range: range)).reversed().map { (node.color($0), $1) }
        }
    }

    /// Which hands `range` holds.
    init(range: HandRange, color: Color = .brass, highlight: HandClass? = nil) {
        let grid = range.grid
        self.init(highlight: highlight) { [(color, Double(grid[$0.index]))] }
    }
}

/// How often one hand makes each move, and what each move is worth.
struct MoveBars: View {
    let node: NodeStrategy
    let combo: Combo
    let state: HandState
    /// The move the player picked, if any.
    var picked: Move?
    @Environment(\.amount) private var amount

    var body: some View {
        VStack(spacing: 10) {
            ForEach(Array(node.moves.enumerated().reversed()), id: \.offset) { m, move in
                let share = Double(node.frequency[m][combo.index])
                VStack(spacing: 5) {
                    HStack {
                        Text(state.describe(move, amount: amount)).font(.system(.subheadline, design: .rounded, weight: .semibold))
                        if move == picked { Image(systemName: "hand.point.left.fill").foregroundStyle(Color.brass).accessibilityLabel("Your move") }
                        Spacer()
                        let value = Int(node.ev[m][combo.index].rounded())
                        Text((value > 0 ? "+" : "") + amount(value)).figure(.subheadline, weight: .medium).foregroundStyle(Color.dim)
                        Text(share, format: .percent.precision(.fractionLength(0))).figure(.subheadline).frame(width: 52, alignment: .trailing)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(Color.raised)
                        Capsule().fill(node.color(m)).frame(width: max(share > 0.004 ? 6 : 0, proxy.size.width * share))
                    }
                    .frame(height: 7)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(Color.ink)
    }
}

extension Int {
    /// "+$4.50", "-$3".
    var signedMoney: String { self > 0 ? "+" + money : money }
}

private struct AmountKey: EnvironmentKey {
    static let defaultValue: @Sendable (Int) -> String = { $0.money }
}

extension EnvironmentValues {
    /// How amounts are written: in dollars, unless a screen counts in big blinds.
    var amount: @Sendable (Int) -> String {
        get { self[AmountKey.self] }
        set { self[AmountKey.self] = newValue }
    }
}
