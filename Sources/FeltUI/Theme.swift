import PokerKit
import SwiftUI

extension Color {
    init(_ hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Behind everything.
    static let page = Color(0x0B1512)
    /// Cards, rows and trays that sit on the page.
    static let panel = Color(0x16241F)
    /// Controls that sit on a panel.
    static let raised = Color(0x23362F)
    /// The cloth of the table.
    static let baize = Color(0x14513D)
    static let ink = Color(0xF4F0E6)
    static let dim = Color(0xA3B0A8)
    /// You, the dealer button, and whatever needs attention.
    static let brass = Color(0xE3B75F)
    static let paper = Color(0xFBF8F0)

    // Solver colours, the same everywhere: fold blue, check and call green, raises red.
    static let fold = Color(0x4A7BD0)
    static let call = Color(0x3FAE78)
    static let bet = Color(0xDD5148)
    static let shove = Color(0x9C2A2E)

    static let good = Color.call
    static let bad = Color.bet
}

extension Suit {
    /// Four-colour deck, readable on `Color.paper` and as a tile with white on top.
    var color: Color {
        switch self {
        case .spades: Color(0x23282B)
        case .hearts: Color(0xCC2F2C)
        case .diamonds: Color(0x1F6BC9)
        case .clubs: Color(0x1F8350)
        }
    }
}

extension ChipColor {
    var color: Color {
        switch self {
        case .white: Color(0xECE9DF)
        case .red: Color(0xC5332E)
        case .blue: Color(0x2659B5)
        case .green: Color(0x1E7D4E)
        case .black: Color(0x1D2022)
        }
    }

    var ink: Color { self == .white ? Color(0x23282B) : .white }
}

extension NodeStrategy {
    /// The colour of `moves[index]`. Bigger raises are darker.
    func color(_ index: Int) -> Color {
        switch moves[index] {
        case .fold: return .fold
        case .check, .call: return .call
        case .raise:
            let raises = moves.indices.filter { if case .raise = moves[$0] { true } else { false } }
            guard raises.count > 1, let place = raises.firstIndex(of: index) else { return .bet }
            return [Color(0xE8796F), .bet, Color(0xBF3A38), .shove][raises.count == 2 ? place * 2 + 1 : min(place, 3)]
        }
    }
}

/// The big, thumb-sized buttons. One colour each, never smaller than 54 points high.
struct BigButton: ButtonStyle {
    var color = Color.raised
    var ink = Color.white
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded, weight: .bold))
            .multilineTextAlignment(.center)
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(color, in: .rect(cornerRadius: 16))
            .opacity(isEnabled ? configuration.isPressed ? 0.7 : 1 : 0.35)
            .contentShape(.rect)
    }
}

extension View {
    /// A padded block on the page.
    func panel() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: .rect(cornerRadius: 20))
    }

    /// Small caps-free label above a group.
    func caption() -> some View {
        font(.subheadline.weight(.semibold)).foregroundStyle(Color.dim)
    }

    /// Money and percentages: rounded, with digits that do not jump around.
    func figure(_ style: Font.TextStyle = .body, weight: Font.Weight = .bold) -> some View {
        font(.system(style, design: .rounded, weight: weight).monospacedDigit())
    }
}
