import PokerKit
import SwiftUI

extension Int {
    /// Cents from dollars as people type them: "12", "0.25", "12.5", "$1,250.50". Nil when it is not an amount.
    init?(dollars text: String) {
        let amount = /\$?([0-9]{1,3}(?:,[0-9]{3}){1,2}|[0-9]{0,7})(?:[.,]([0-9]{0,2}))?/
        guard let match = text.filter({ !$0.isWhitespace }).wholeMatch(of: amount) else { return nil }
        let whole = match.1.filter { $0 != "," }, cents = match.2 ?? ""
        if whole.isEmpty, cents.isEmpty { return nil }
        self = (Int(whole) ?? 0) * 100 + (Int((cents + "00").prefix(2)) ?? 0)
    }

    /// What to put in a text field for this many cents: "12.50".
    var typed: String { String(money.dropFirst()) }
}

/// A form row to type an amount in.
struct DollarRow: View {
    let title: String
    @Binding var text: String
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                HStack(spacing: 3) {
                    Text("$").foregroundStyle(Color.dim).accessibilityHidden(true)
                    TextField(title, text: $text, prompt: Text("0")).labelsHidden()
                        .figure(.title3)
                        .fixedSize()
                        .decimalPad()
                        .focused($isTyping)
                }
            }
            if !text.isEmpty, Int(dollars: text) == nil {
                Text("Type an amount like 12 or 12.50").font(.footnote).foregroundStyle(Color.brass)
            }
        }
        // An empty field is only as wide as its zero, so the whole row takes the tap.
        .contentShape(.rect)
        .onTapGesture { isTyping = true }
    }
}

extension View {
    func decimalPad() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
