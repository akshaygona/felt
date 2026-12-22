import PokerKit
import SwiftUI

extension Int {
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
