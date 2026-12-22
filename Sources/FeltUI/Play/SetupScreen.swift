import PokerKit
import SwiftUI

/// Chips, blinds and players, on one scrolling screen. The ways out are pinned below it.
struct SetupScreen: View {
    @State private var setup: TableSetup
    let start: (TableSetup) -> Void
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("adviceTiming") private var timing = AdviceTiming.atOnce

    init(setup: TableSetup, start: @escaping (TableSetup) -> Void) {
        _setup = State(initialValue: setup)
        self.start = start
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                section("Chips", "Tap a chip to change its value. 0 leaves it out.") {
                    HStack(spacing: 8) { ForEach($setup.chips) { ChipField(chip: $0) } }
                }
                HStack(spacing: 10) {
                    amount("Small blind", $setup.smallBlind)
                    amount("Big blind", $setup.bigBlind)
                    amount("Ante", $setup.ante)
                }
                .panel()
                section("Players", "Clockwise, starting with you. D has the dealer button first.") {
                    PlayerRows(players: $setup.players, hero: setup.hero, button: $setup.button) { player in
                        Button { setup.players.removeAll { $0.id == player.id } } label: {
                            Image(systemName: "minus.circle.fill").font(.title3).frame(width: 32, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.dim).accessibilityLabel("Remove \(player.name)")
                    }
                    HStack(spacing: 8) {
                        Button("Add player") { setup.players.addNext(stack: setup.players[0].stack) }.disabled(setup.players.count >= 10)
                        Button("Same buy-in for everyone") { for i in setup.players.indices { setup.players[i].stack = setup.players[0].stack } }
                            .disabled(setup.players.allSatisfy { $0.stack == setup.players[0].stack })
                    }
                    .buttonStyle(BigButton())
                }
                section("Show the best move", AdviceTiming.note) {
                    HStack(spacing: 8) {
                        ForEach(AdviceTiming.allCases) { choice in
                            Button(choice.name) { timing = choice }
                                .buttonStyle(BigButton(color: choice == timing ? .brass : .raised, ink: choice == timing ? .page : .ink))
                                .accessibilityAddTraits(choice == timing ? .isSelected : [])
                        }
                    }
                }
                section("Name") { TextField("Home game", text: $setup.name).textFieldStyle(.plain).field() }
                if store.presets.contains(where: { $0.id == setup.id }) {
                    Button("Delete preset") { store.delete(setup); dismiss() }.buttonStyle(BigButton(color: .panel, ink: .bad))
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { pinned }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .navigationTitle(store.presets.contains { $0.id == setup.id } ? "Edit table" : "New table")
        .toolbarTitleDisplayMode(.inline)
    }

    private var pinned: some View {
        let isSaved = store.presets.contains(setup)
        return VStack(spacing: 10) {
            if let problem = setup.problem {
                Label(problem, systemImage: "exclamationmark.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Color.brass)
            }
            HStack(spacing: 10) {
                Button(isSaved ? "Saved" : "Save preset") { setup = named; store.save(setup) }.buttonStyle(BigButton()).disabled(isSaved || setup.problem != nil)
                Button("Start game") { start(named) }.buttonStyle(BigButton(color: .brass, ink: .page)).disabled(setup.problem != nil)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background { Color.panel.ignoresSafeArea(edges: .bottom) }
    }

    private var named: TableSetup {
        var named = setup
        if named.name.trimmingCharacters(in: .whitespaces).isEmpty { named.name = "Home game" }
        return named
    }

    private func section(_ title: String, _ note: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.headline, design: .rounded))
                if let note { Text(note).font(.footnote).foregroundStyle(Color.dim) }
            }
            content()
        }
        .panel()
    }

    private func amount(_ name: String, _ cents: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.system(.subheadline, design: .rounded, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            MoneyField(label: name, cents: cents).field()
        }
    }
}

private struct ChipField: View {
    @Binding var chip: Chip
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            ChipView(chip: chip, size: 56).opacity(chip.value == 0 ? 0.3 : 1).onTapGesture { isFocused = true }.accessibilityHidden(true)
            MoneyField(label: "\(chip.color.rawValue.capitalized) chip", cents: $chip.value).multilineTextAlignment(.center).focused($isFocused)
                .padding(.horizontal, 4).frame(minHeight: 38).background(Color.raised, in: .rect(cornerRadius: 10))
        }
        .frame(maxWidth: .infinity)
    }
}

/// Everyone clockwise from me, with a name and chips. The handle drags a player to another seat.
struct PlayerRows<Controls: View>: View {
    @Binding var players: [Player]
    let hero: UUID
    /// Who has the dealer button first, where that can be chosen.
    var button: Binding<UUID?>?
    var away: Set<UUID> = []
    /// What can be done with everybody but me, or with everybody during a game.
    @ViewBuilder let controls: (Player) -> Controls
    @ScaledMetric private var height = 48

    var body: some View {
        VStack(spacing: 8) {
            ForEach($players) { $player in
                let isMe = player.id == hero
                HStack(spacing: 6) {
                    if let button {
                        let isDealer = player.id == button.wrappedValue ?? hero
                        Button { button.wrappedValue = player.id } label: {
                            Text("D").font(.system(size: 14, weight: .black, design: .rounded)).foregroundStyle(isDealer ? Color.page : .dim)
                                .frame(width: 28, height: 28).background(isDealer ? Color.brass : .clear, in: .circle)
                                .overlay(Circle().strokeBorder(Color.dim.opacity(isDealer ? 0 : 0.5)))
                                .frame(width: 30, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(player.name) has the dealer button first").accessibilityAddTraits(isDealer ? .isSelected : [])
                    }
                    TextField("Name", text: $player.name).textFieldStyle(.plain).font(.system(.body, design: .rounded, weight: .semibold)).field()
                    Group {
                        if away.contains(player.id) { Text("Sitting out").font(.subheadline).foregroundStyle(Color.dim).frame(maxWidth: .infinity) } else {
                            MoneyField(label: "\(player.name), chips", cents: $player.stack).field()
                        }
                    }
                    .frame(width: 96)
                    if isMe, button != nil { Color.clear.frame(width: 32) } else { controls(player) }
                    if isMe {
                        Image(systemName: "person.fill").foregroundStyle(Color.brass).frame(width: 30).accessibilityLabel("You")
                    } else {
                        Image(systemName: "line.3.horizontal").font(.headline).foregroundStyle(Color.dim).frame(width: 30, height: 44).contentShape(.rect)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("players")).onChanged { move(player.id, to: Int($0.location.y / (height + 8))) })
                            .accessibilityLabel("Seat of \(player.name)")
                            .accessibilityAdjustableAction { direction in
                                let place = players.firstIndex { $0.id == player.id } ?? 0
                                move(player.id, to: direction == .increment ? place + 1 : place - 1)
                            }
                    }
                }
                .opacity(away.contains(player.id) ? 0.6 : 1)
                .frame(height: height)
            }
        }
        .coordinateSpace(.named("players"))
    }

    /// My row stays first.
    private func move(_ id: UUID, to place: Int) {
        let place = min(max(place, 1), players.count - 1)
        guard let from = players.firstIndex(where: { $0.id == id }), from != place else { return }
        withAnimation(.easeOut(duration: 0.15)) { players.move(fromOffsets: [from], toOffset: place > from ? place + 1 : place) }
    }
}

/// A typed dollar amount. Tapping it moves the old number out of the way, and leaving it empty keeps that number.
struct MoneyField: View {
    let label: String
    @Binding var cents: Int
    var style = Font.TextStyle.body
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(label, text: $text, prompt: Text(cents.money).foregroundStyle(Color.dim))
            .textFieldStyle(.plain)
            .decimalPad()
            .focused($isFocused)
            .figure(style)
            .minimumScaleFactor(0.6)
            .foregroundStyle(isFocused && !text.isEmpty && Int(dollars: text) == nil ? Color.bad : Color.ink)
            .onChange(of: isFocused) { text = isFocused ? "" : cents.money }
            .onChange(of: text) { if isFocused, let typed = Int(dollars: text) { cents = typed } }
            .onChange(of: cents, initial: true) { if !isFocused || Int(dollars: text) != cents { text = cents.money } }
            .accessibilityLabel(label)
    }
}

extension Array where Element == Player {
    mutating func addNext(stack: Int) { append(Player(name: "Player \(count + 1)", stack: stack)) }
}

extension View {
    /// The box around something that can be typed.
    func field() -> some View {
        padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44).background(Color.raised, in: .rect(cornerRadius: 12))
    }

    func decimalPad() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }

    /// Covers the tab bar too, so a running game has the whole phone. macOS only builds this for tests.
    func cover<Item: Identifiable>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}
