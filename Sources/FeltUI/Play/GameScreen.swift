import PokerKit
import SwiftUI

/// Hand after hand: the table on top, and below it always exactly the next thing to do.
struct GameScreen: View {
    private enum Sheet: Identifiable {
        case players, end
        case ranges(Advice, HandState)
        case grade(GradedMove)

        var id: String {
            switch self {
            case .players: "players"
            case .end: "end"
            case .ranges: "ranges"
            case .grade(let grade): "grade \(grade.id)"
            }
        }
    }

    let game: Game
    @AppStorage("adviceTiming") private var timing = AdviceTiming.atOnce
    @AppStorage("knowsSkip") private var knowsSkip = false
    @State private var sheet: Sheet?
    @State var isTrayOpen = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { proxy in
            // The same split for every step, so nothing jumps. With the keyboard up there is no room for the table.
            let panelHeight = min(max(proxy.size.height * 0.58, 350), proxy.size.height - 44)
            VStack(spacing: 0) {
                bar.frame(height: 44)
                if proxy.size.height - panelHeight > 200 {
                    // The hands, the bets and the light on whoever acts all fade to their new state.
                    TableView(state: game.state, names: game.hand.seats.map(\.name), hero: game.hand.hero, cards: game.hand.cards,
                              net: game.step == .over ? game.hand.net : nil) { seat in
                        if game.tap(seat) { knowsSkip = true }
                    }
                    .animation(.easeOut(duration: 0.2), value: game.taps)
                } else {
                    Spacer(minLength: 0)
                }
                panel.frame(height: panelHeight)
            }
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.impact, trigger: game.taps)
        .onChange(of: game.taps) { isTrayOpen = false }
        .onChange(of: timing) { game.timing = timing }
        .sheet(item: $sheet, onDismiss: { if game.isClosed { dismiss() } }) { sheet in
            Group {
                switch sheet {
                case .players: PlayersSheet(game: game)
                case .end: EndSheet(game: game)
                case .ranges(let advice, let state): RangesSheet(advice: advice, state: state, hand: game.hand)
                case .grade(let grade): GradeSheet(grade: grade, hand: game.hand)
                }
            }
            .preferredColorScheme(.dark)
        }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: { icon("chevron.down") }.accessibilityLabel("Leave the table")
            Text("Hand \(game.session.hands.count + 1)").font(.system(.headline, design: .rounded))
            Spacer()
            Button { game.undo() } label: { icon("arrow.uturn.backward") }.disabled(!game.canUndo).opacity(game.canUndo ? 1 : 0.3).accessibilityLabel("Undo")
            Menu {
                Button("Players", systemImage: "person.2.fill") { sheet = .players }
                Section(AdviceTiming.note) {
                    Picker("Best move", systemImage: "lightbulb.fill", selection: $timing) { ForEach(AdviceTiming.allCases) { Text($0.name) } }.pickerStyle(.menu)
                }
                Button("End game", systemImage: "flag.checkered") { sheet = .end }
            } label: {
                icon("ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("Menu")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 20, weight: .semibold)).frame(width: 50, height: 44).contentShape(.rect)
    }

    private var panel: some View {
        VStack(spacing: 10) {
            // A new panel fades in and takes taps at once. The old one is gone immediately, so it cannot catch any.
            ZStack(alignment: .top) { content.id(kind).transition(.asymmetric(insertion: .opacity, removal: .identity)) }
                .animation(.easeOut(duration: 0.15), value: kind)
                .frame(maxHeight: .infinity, alignment: .top)
            if game.hasFolded, !game.isSkipping, !isTrayOpen, [.cards, .act(game.state.actor ?? 0)].contains(game.step) {
                Button("Skip to the winner") { game.skipToWinner() }.buttonStyle(BigButton(ink: .brass))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .background { UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28).fill(Color.panel).ignoresSafeArea(edges: .bottom) }
    }

    private var isAdvising: Bool { game.step == .act(game.hand.hero) && game.timing == .atOnce }

    /// Changes with the kind of panel, not with every player.
    private var kind: Int {
        switch game.step {
        case .cards: 0
        case .act: isTrayOpen ? 1 : isAdvising ? 2 : 3
        case .answer: 4
        case .showdown: 5
        case .over: 6
        }
    }

    @ViewBuilder private var content: some View {
        let hand = game.hand
        switch game.step {
        case .cards:
            CardPicker(game: game)
        case .act(let seat):
            let isMine = seat == hand.hero
            let name = isMine ? "Your turn" : hand.seats[seat].name
            if isTrayOpen {
                ChipTray(state: game.state, name: isMine ? nil : name, chips: game.setup.chips, play: game.play) { isTrayOpen = false }
            } else if isAdvising {
                AdvicePanel(state: game.state, advice: game.advice, chips: game.setup.chips, play: game.play, other: { isTrayOpen = true }, showRanges: showRanges)
            } else {
                ActionPanel(state: game.state, name: name, tip: knowsSkip || isMine || game.hasFolded ? nil : "Tap a seat to skip to it. Everyone before it folds or checks.",
                            closeTip: { knowsSkip = true }, play: game.play) { isTrayOpen = true }
            }
        case .answer:
            VStack(spacing: 10) {
                ScrollView {
                    if let advice = game.advice, let asked = game.asked, let move = game.chosen {
                        Verdicted(advice: advice, state: asked, combo: Combo(hand.heroCards[0], hand.heroCards[1]), move: move, showRanges: showRanges)
                    } else {
                        ProgressView("Finding the best move").padding(40)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                Button("Continue") { game.proceed() }.buttonStyle(BigButton(color: .brass, ink: .page))
            }
        case .showdown:
            ShowdownPanel(game: game)
        case .over:
            OverPanel(game: game, open: { sheet = .grade($0) }, openPlayers: { sheet = .players })
        }
    }

    private func showRanges() {
        if let advice = game.advice, let asked = game.asked { sheet = .ranges(advice, asked) }
    }
}

/// The finished hand: my result, how well I played it, and the next hand.
private struct OverPanel: View {
    let game: Game
    let open: (GradedMove) -> Void
    let openPlayers: () -> Void

    var body: some View {
        let mine = game.hand.net?[game.hand.hero] ?? 0
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(mine == 0 ? "Even" : mine.signedMoney).font(.system(size: 44, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(mine > 0 ? Color.good : mine < 0 ? Color.bad : Color.ink).lineLimit(1).minimumScaleFactor(0.5)
                Spacer()
                Text("\(game.myStack.money) now").figure(.callout, weight: .medium).foregroundStyle(Color.dim)
            }
            .accessibilityElement(children: .combine)
            ScrollView {
                VStack(spacing: 8) {
                    if let grades = game.grades {
                        if grades.isEmpty { Text("Nothing for you to decide this time.").foregroundStyle(Color.dim).frame(maxWidth: .infinity, alignment: .leading) }
                        ForEach(grades) { grade in Button { open(grade) } label: { row(grade) }.buttonStyle(.plain) }
                    } else {
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Checking your play").foregroundStyle(Color.dim); Spacer() }.padding(.vertical, 12)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            ForEach(game.busted) { player in
                let isMe = player.id == game.setup.hero
                HStack(spacing: 8) {
                    Text(isMe ? "You are out of chips" : "\(player.name) is out of chips").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Rebuy \(player.stack.money)") { game.rebuy(player.id) }.buttonStyle(BigButton()).fixedSize(horizontal: true, vertical: false)
                    if !isMe { Button("Remove") { game.remove(player.id) }.buttonStyle(BigButton()).fixedSize(horizontal: true, vertical: false) }
                }
            }
            if game.busted.isEmpty, !game.canGoOn {
                Button("Add a player to go on", action: openPlayers).buttonStyle(BigButton(color: .brass, ink: .page))
            } else {
                Button { game.next() } label: { Text("Next hand").font(.system(.title2, design: .rounded, weight: .bold)).frame(minHeight: 64) }
                    .buttonStyle(BigButton(color: .brass, ink: .page))
                    .disabled(!game.busted.isEmpty)
            }
        }
    }

    private func row(_ grade: GradedMove) -> some View {
        let state = game.hand.state(after: grade.id), verdict = grade.advice.verdict(grade.move)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(state.describe(grade.move)).font(.system(.headline, design: .rounded))
                Text(state.street.name).font(.footnote).foregroundStyle(Color.dim)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1) {
                Text(verdict.name).font(.system(.headline, design: .rounded)).foregroundStyle(verdict.color)
                if let given = grade.loss.given { Text("Gives up \(given)").figure(.footnote, weight: .medium).foregroundStyle(Color.dim) }
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Color.dim).accessibilityHidden(true)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 14).frame(minHeight: 56)
        .background(Color.raised, in: .rect(cornerRadius: 14))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The advice for one graded decision.
struct GradeSheet: View {
    let grade: GradedMove
    let hand: Hand
    @State private var isShowingRanges = false

    var body: some View {
        let state = hand.state(after: grade.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 4) {
                    ForEach(hand.heroCards) { CardView(card: $0, width: 36) }
                    Spacer()
                    ForEach(state.board) { CardView(card: $0, width: 36) }
                }
                Text("\(state.street.name), \(state.position(hand.hero)), pot \(state.pot.money)").caption()
                Verdicted(advice: grade.advice, state: state, combo: Combo(hand.heroCards[0], hand.heroCards[1]), move: grade.move) { isShowingRanges = true }
            }
            .padding(20)
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .sheet(isPresented: $isShowingRanges) { RangesSheet(advice: grade.advice, state: state, hand: hand).preferredColorScheme(.dark) }
    }
}
