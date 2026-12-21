import PokerKit
import SwiftUI

struct PracticeScreen: View {
    var body: some View { Text("Practice") }
}

#if os(macOS)
extension Snapshots {
    static var practice: [Shot] { [Shot("practice") { PracticeScreen() }] }
}
#endif
