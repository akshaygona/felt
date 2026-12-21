import PokerKit
import SwiftUI

struct PlayScreen: View {
    var body: some View { Text("Play") }
}

#if os(macOS)
extension Snapshots {
    static var play: [Shot] { [Shot("play") { PlayScreen() }] }
}
#endif
