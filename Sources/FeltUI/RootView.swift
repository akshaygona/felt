import SwiftUI

public struct RootView: View {
    @State private var store: Store
    @State private var tab = "Play"

    public init(store: Store? = nil) { _store = State(initialValue: store ?? Store()) }

    public var body: some View {
        TabView(selection: $tab) {
            PlayScreen().tabItem { Label("Play", systemImage: "suit.spade.fill") }.tag("Play")
            PracticeScreen().tabItem { Label("Practice", systemImage: "target") }.tag("Practice")
            JourneyScreen(practise: { tab = "Practice" }).tabItem { Label("Journey", systemImage: "chart.line.uptrend.xyaxis") }.tag("Journey")
        }
        .environment(store)
        .tint(.brass)
        .preferredColorScheme(.dark)
        .reportsProblems(of: store)
    }
}

extension View {
    /// Says so when something could not be saved or read. A screen that covers the tabs needs its own.
    func reportsProblems(of store: Store) -> some View {
        alert("Saving problem", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(store.problem ?? "")
        }
    }
}
