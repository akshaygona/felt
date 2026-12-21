import PokerKit
import SwiftUI

struct JourneyScreen: View {
    var body: some View { Text("Journey") }
}

#if os(macOS)
extension Snapshots {
    static var journey: [Shot] { [Shot("journey") { JourneyScreen() }] }
}
#endif
