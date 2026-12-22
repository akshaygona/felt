import PokerKit
import SwiftUI

/// The Play tab: carry on, start again, or set up another table.
struct PlayScreen: View {
    @Environment(Store.self) private var store
    @AppStorage("adviceTiming") private var timing = AdviceTiming.atOnce
    @State private var game: Game?
    @State private var editing: TableSetup?
    @State private var standard = TableSetup.standard()

    var body: some View {
        let running = store.sessions.filter { $0.end == nil && $0.current != nil && $0.setup != nil }
        let last = running.isEmpty ? store.sessions.first { $0.setup != nil }?.setup : nil
        let presets = store.presets.filter { $0 != last }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(running) { session in
                        TableCard(label: "Continue", title: session.title, detail: [
                            session.stakes, session.hands.count == 1 ? "1 hand" : "\(session.hands.count) hands",
                            "you have \(session.chips(session.setup!.hero).money)",
                        ], isMain: true) { game = Game(session, store: store, timing: timing) }
                    }
                    if let last { card(last, label: "Play again", isMain: true) }
                    if running.isEmpty, last == nil, presets.isEmpty { card(standard, label: "Quick start", isMain: true) }
                    if !presets.isEmpty {
                        Text("Your tables").caption().padding(.top, 10)
                        ForEach(presets) { card($0) }
                    }
                    Button { editing = .standard() } label: { Label("New table", systemImage: "plus") }.buttonStyle(BigButton(color: .panel)).padding(.top, 10)
                }
                .padding(16)
            }
            .background(Color.page)
            .foregroundStyle(Color.ink)
            .navigationTitle("Play")
            .navigationDestination(item: $editing) { setup in SetupScreen(setup: setup, start: start) }
        }
        .cover(item: $game) { GameScreen(game: $0).reportsProblems(of: store).preferredColorScheme(.dark) }
    }

    private func card(_ setup: TableSetup, label: String? = nil, isMain: Bool = false) -> some View {
        TableCard(label: label, title: setup.name, detail: [setup.stakes, "\(setup.players.count) players", setup.players.first.map { "\($0.stack.money) each" } ?? ""],
                  isMain: isMain, edit: { editing = setup }) { start(setup) }
    }

    private func start(_ setup: TableSetup) {
        game = Game(start: setup, store: store, timing: timing)
        editing = nil
    }
}

/// A table that starts with one tap.
private struct TableCard: View {
    var label: String?
    let title: String
    let detail: [String]
    let isMain: Bool
    var edit: (() -> Void)?
    let start: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: start) {
                HStack(spacing: 14) {
                    Image(systemName: "play.fill").font(.title2).foregroundStyle(isMain ? Color.page : .brass)
                    VStack(alignment: .leading, spacing: 3) {
                        if let label { Text(label).font(.subheadline.weight(.semibold)).opacity(0.75) }
                        Text(title).font(.system(isMain ? .title : .title3, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                        Text(detail.joined(separator: ", ")).figure(.subheadline, weight: .medium).opacity(0.75)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 18).padding(.vertical, isMain ? 20 : 14)
                .contentShape(.rect)
            }
            .accessibilityElement(children: .combine)
            if let edit {
                Button(action: edit) { Image(systemName: "slider.horizontal.3").font(.title3.weight(.semibold)).frame(width: 60).frame(maxHeight: .infinity).contentShape(.rect) }
                    .accessibilityLabel("Change \(title)")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(isMain ? Color.page : .ink)
        .background(isMain ? Color.brass : .panel, in: .rect(cornerRadius: 22))
    }
}

extension TableSetup {
    var stakes: String { "\(smallBlind.money)/\(bigBlind.money)" + (ante > 0 ? " ante \(ante.money)" : "") }
}

extension Session {
    var stakes: String { "\(smallBlind.money)/\(bigBlind.money)" }
}

#if os(macOS)
extension Game {
    /// Plays "f" fold, "k" check, "c" call, "r300" raise to $3, or picks cards such as "As Kd". For snapshots and tests.
    func run(_ script: String) {
        for step in script.split(separator: ",") {
            switch step.first! {
            case "f": play(.fold)
            case "k": play(.check)
            case "c": play(.call)
            case "r": play(.raise(to: Int(step.dropFirst())!))
            default: for card in step.split(separator: " ").compactMap({ Card($0) }) { pick(card.suit); pick(card.rank) }
            }
        }
    }
}

extension Snapshots {
    private static func store() -> Store { Store(folder: .temporaryDirectory.appending(path: UUID().uuidString)) }

    private static func table(_ count: Int = 6, stacks: [Int] = []) -> TableSetup {
        let names = ["You", "Sam", "Mia", "Leo", "Ana", "Raj", "Zoe", "Ben", "Kim", "Max"]
        let players = (0..<count).map { Player(name: names[$0], stack: $0 < stacks.count ? stacks[$0] : 100_00) }
        var setup = TableSetup(name: "Friday night", chips: TableSetup.standard().chips, smallBlind: 50, bigBlind: 1_00, players: players, hero: players[0].id)
        setup.button = players[1].id
        return setup
    }

    private static func game(_ script: String, _ setup: TableSetup? = nil, timing: AdviceTiming = .atOnce) -> Game {
        let game = Game(start: setup ?? table(), store: store(), timing: timing)!
        game.run(script)
        return game
    }

    /// On a phone, with the safe areas a bare snapshot does not have.
    private static func shot(_ name: String, wait: Double = 0.4, small: Bool = false, _ view: @escaping () -> some View) -> Shot {
        Shot("play-" + name, wait: wait, size: small ? CGSize(width: 375, height: 667) : CGSize(width: 393, height: 852)) {
            view().safeAreaPadding(EdgeInsets(top: small ? 20 : 59, leading: 0, bottom: small ? 0 : 34, trailing: 0)).environment(store())
        }
    }

    // I am in the cutoff: Ana and Raj act before me, then Sam on the button, Mia and Leo in the blinds.
    private static let flop = "As Ks,f,f,r300,f,c,c"
    private static let headsUp = "Ad Kd,f,f,r300,f,f,c,Kh 7d 2s,r450"
    private static let showdown = flop + ",Ah 7c 2s,k,k,r600,c,f,9d,k,r1400,c,9s,k,k"

    static var play: [Shot] {
        [
            shot("home-first") { PlayScreen() },
            shot("home") {
                let store = store()
                store.save(table())
                var big = table(9)
                (big.name, big.smallBlind, big.bigBlind) = ("Club night", 1_00, 2_00)
                store.save(big)
                let game = Game(start: table(), store: store, timing: .off)!
                for _ in 0..<3 { game.run("As Kd,f,f,f,f,f"); game.next() }
                return PlayScreen().environment(store)
            },
            shot("home-again") {
                let store = store()
                Game(start: table(), store: store, timing: .off)!.end(title: "Friday night", notes: "", moneyIn: 100_00, moneyOut: 134_50)
                return PlayScreen().environment(store)
            },
            Shot("play-setup", size: CGSize(width: 393, height: 1180)) { SetupScreen(setup: table()) { _ in }.environment(store()) },
            shot("setup-problem", small: true) {
                var setup = table(3)
                (setup.smallBlind, setup.chips[4].value) = (25, 0)
                return SetupScreen(setup: setup) { _ in }
            },
            shot("cards-suit") { GameScreen(game: game("")) },
            shot("cards-rank") { let game = game("As"); game.pick(.diamonds); return GameScreen(game: game) },
            shot("cards-flop") { let game = game(flop + ",Ah 7c"); game.pick(.hearts); return GameScreen(game: game) },
            shot("other-preflop") { GameScreen(game: game("As Ks,r300")) },
            shot("other-postflop") { GameScreen(game: game(flop + ",Ah 7c 2s")) },
            shot("other-folded") { GameScreen(game: game("7s 2d,f,r300,f,f")) },
            shot("tray") { GameScreen(game: game("As Ks,r300"), isTrayOpen: true) },
            shot("mine-thinking", wait: 0) { GameScreen(game: game("As Ks,f,r300")) },
            shot("mine-preflop", wait: 3) { GameScreen(game: game("As Ks,f,r300")) },
            shot("mine-flop", wait: 3) { GameScreen(game: game(headsUp)) },
            shot("mine-estimate", wait: 3) { GameScreen(game: game(flop + ",Ah 7c 2s,k,k")) },
            shot("mine-record-only") { GameScreen(game: game("As Ks,f,r300", timing: .off)) },
            shot("answer", wait: 3) { GameScreen(game: game("As Ks,f,r300,c", timing: .afterChoice)) },
            shot("ranges", wait: 3) { RangesShot(game: game(headsUp)) },
            shot("ranges-opponent", wait: 3) { RangesShot(game: game(headsUp), isOpponent: true) },
            shot("showdown") { GameScreen(game: game(showdown)) },
            shot("showdown-side") {
                GameScreen(game: game("As Ks,f,r8000,c,f,c,f,2c 7d 9h,Jc,3s", table(stacks: [100_00, 100_00, 40_00, 100_00, 100_00, 80_00])))
            },
            shot("over", wait: 3) { let game = game(showdown); game.award([0]); return GameScreen(game: game) },
            shot("over-busted", wait: 2) { let game = game("As Ks,f,f,r10000,f,c,c,2c 7d 9h,Jc,3s"); game.award([0]); return GameScreen(game: game) },
            shot("grade", wait: 3) { GradeShot(game: game("As Ks,f,r300,c,f,f,f,Kh 7d 2s,r450,f")) },
            shot("players") { PlayersSheet(game: game("As Ks,f")) },
            shot("end") { let game = game(showdown); game.award([0]); return EndSheet(game: game) },
            shot("ten", wait: 3) { GameScreen(game: game("As Ks,f,r300,c,f,c,f", table(10))) },
            shot("small-ten", small: true) { GameScreen(game: game("As Ks,f,r300,c,f,c", table(10))) },
            shot("small-mine", wait: 3, small: true) { GameScreen(game: game(headsUp)) },
            shot("small-rank", small: true) { let game = game("As"); game.pick(.spades); return GameScreen(game: game) },
            shot("small-over", wait: 3, small: true) { let game = game(showdown); game.award([0]); return GameScreen(game: game) },
        ]
    }
}

/// The sheets open once their advice is there, which a snapshot cannot tap for.
private struct RangesShot: View {
    let game: Game
    var isOpponent = false

    var body: some View {
        if let advice = game.advice, let asked = game.asked {
            RangesSheet(advice: advice, state: asked, hand: game.hand, seat: isOpponent ? asked.alive.first { $0 != game.hand.hero } : nil)
        }
    }
}

private struct GradeShot: View {
    let game: Game
    var body: some View { if let grade = game.grades?.last { GradeSheet(grade: grade, hand: game.hand) } }
}
#endif
