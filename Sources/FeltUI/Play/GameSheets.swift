import PokerKit
import SwiftUI

/// Everyone at the table, between hands or in the middle of one. Nothing changes until "Done".
struct PlayersSheet: View {
    let game: Game
    /// Each `stack` is what the player has now.
    @State private var players: [Player]
    @State private var away: Set<UUID>
    /// What I bought on this sheet.
    @State private var bought = 0
    @State private var buyer: Player?
    @State private var amount = ""
    @Environment(\.dismiss) private var dismiss

    init(game: Game) {
        self.game = game
        _players = State(initialValue: game.setup.players.map { Player(id: $0.id, name: $0.name, stack: game.session.chips($0.id)) })
        _away = State(initialValue: game.session.away ?? [])
    }

    var body: some View {
        let hero = game.setup.hero
        let ready = players.filter { $0.stack > 0 && !away.contains($0.id) }
        let problem = ready.count < 2 || !ready.contains { $0.id == hero } ? "You and one more player need chips." : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Players").font(.system(.title, design: .rounded, weight: .bold))
                    Text(game.hand.events.isEmpty || game.step == .over ? "Clockwise, starting with you." : "Changes count from the next hand.")
                        .font(.subheadline).foregroundStyle(Color.dim)
                }
                PlayerRows(players: $players, hero: hero, away: away) { player in
                    Menu {
                        Button("Rebuy", systemImage: "plus.circle") {
                            let buyIn = game.setup.players.first { $0.id == player.id }?.stack ?? players[0].stack
                            amount = String(buyIn.money.dropFirst())
                            buyer = player
                        }
                        if player.id != hero {
                            Button(away.contains(player.id) ? "Sit back in" : "Sit out", systemImage: "chair.lounge") { away.formSymmetricDifference([player.id]) }
                            Button("Remove", systemImage: "trash", role: .destructive) { players.removeAll { $0.id == player.id } }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.headline).foregroundStyle(Color.ink).frame(width: 36, height: 44).contentShape(.rect)
                    }
                    .menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("More for \(player.name)")
                }
                Button("Add player") { players.addNext(stack: game.setup.players[0].stack) }.buttonStyle(BigButton()).disabled(players.count >= 10)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if let problem { Text(problem).font(.subheadline.weight(.semibold)).foregroundStyle(Color.brass) }
                Button("Done") { game.change(players, away: away, bought: bought); dismiss() }
                    .buttonStyle(BigButton(color: .brass, ink: .page)).disabled(problem != nil)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background { Color.panel.ignoresSafeArea(edges: .bottom) }
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .alert("Rebuy", isPresented: Binding(get: { buyer != nil }, set: { if !$0 { buyer = nil } }), presenting: buyer) { player in
            TextField("Amount", text: $amount).decimalPad()
            Button("Add") {
                guard let cents = Int(dollars: amount), let place = players.firstIndex(where: { $0.id == player.id }) else { return }
                players[place].stack += cents
                if player.id == hero { bought += cents }
            }
            .disabled(Int(dollars: amount) == nil)
            Button("Cancel", role: .cancel) {}
        } message: { player in
            Text(player.id == hero ? "Added to your chips and to your money in." : "Added to what \(player.name) has.")
        }
    }
}

/// Money in, money out and a few words, and the game is filed.
struct EndSheet: View {
    let game: Game
    @State private var title: String
    @State private var notes: String
    @State private var moneyIn: Int
    @State private var moneyOut: Int
    @Environment(\.dismiss) private var dismiss

    init(game: Game) {
        self.game = game
        _title = State(initialValue: game.session.title)
        _notes = State(initialValue: game.session.notes)
        _moneyIn = State(initialValue: game.session.moneyIn)
        _moneyOut = State(initialValue: game.myStack)
    }

    var body: some View {
        let net = moneyOut - moneyIn
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("End game").font(.system(.title, design: .rounded, weight: .bold))
                    Text(net == 0 ? "Even" : net.signedMoney).font(.system(size: 44, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(net > 0 ? Color.good : net < 0 ? Color.bad : Color.ink).lineLimit(1).minimumScaleFactor(0.5)
                }
                HStack(spacing: 12) {
                    labelled("Money in") { MoneyField(label: "Money in", cents: $moneyIn, style: .title3).field() }
                    labelled("Money out") { MoneyField(label: "Money out", cents: $moneyOut, style: .title3).field() }
                }
                labelled("Title") { TextField("Home game", text: $title).textFieldStyle(.plain).field() }
                labelled("Notes") {
                    TextField("Anything to remember", text: $notes, axis: .vertical).textFieldStyle(.plain).lineLimit(3...8).padding(.vertical, 12).field()
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                if game.isEmpty { Button("Discard") { game.discard(); dismiss() }.buttonStyle(BigButton(ink: .bad)) }
                Button("Save game") { game.end(title: title, notes: notes, moneyIn: moneyIn, moneyOut: moneyOut); dismiss() }
                    .buttonStyle(BigButton(color: .brass, ink: .page))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background { Color.panel.ignoresSafeArea(edges: .bottom) }
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
    }

    private func labelled(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(name).caption(); content() }
    }
}
