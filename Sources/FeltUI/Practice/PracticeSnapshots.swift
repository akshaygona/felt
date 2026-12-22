#if os(macOS)
import PokerKit
import SwiftUI

extension Snapshots {
    static var practice: [Shot] {
        let small = CGSize(width: 375, height: 667)
        // Mac text is a quarter smaller than on the phone, so a smaller canvas shows what a small phone really has to fit.
        let tight = CGSize(width: 310, height: 580)
        let flop = "6-100-f,f,f,r250,f,c,Kh7c2s,k,r200-7h6h"
        let river = "6-100-f,f,f,r250,f,c,Kh7c2s,k,r200,c,4d,k,k,9h,k,r600-7h6h"
        return [
            Shot("practice-home-new") { phone { PracticeHome(answers: [], settings: PracticeSettings()) { _ in } } },
            Shot("practice-home", size: CGSize(width: 393, height: 1500)) { phone { PracticeHome(answers: history, settings: PracticeSettings()) { _ in } } },
            Shot("practice-hands") { hands(nil) },
            Shot("practice-hands-flop") { hands(flop) },
            Shot("practice-hands-wrong") { hands(flop) { worst($0) } },
            Shot("practice-hands-right") { hands(flop) { $0.best.move } },
            Shot("practice-hands-end") { hands(river) { _ in .call } },
            Shot("practice-hands-nine") { hands(nil, players: 9) },
            Shot("practice-hands-wrong-small", size: small) { hands(flop, isSmall: true) { worst($0) } },
            Shot("practice-hands-wrong-tight", size: tight) { hands(flop, isSmall: true) { worst($0) } },
            Shot("practice-preflop") { preflop("6-100-f,f,f,r250,f-KhTd") },
            Shot("practice-preflop-right") { preflop("6-100-f,f,f,r250,f-KhTd") { $0.best.move } },
            Shot("practice-preflop-wrong") { preflop("6-100-f,f,f,r250,f-KhTd") { worst($0) } },
            Shot("practice-preflop-nine") { preflop("9-100-r250,f,f,f,f,r750,f,f-AsQs", players: 9) },
            Shot("practice-preflop-wrong-small", size: small) { preflop("6-100-f,f,f,r250,f-KhTd", isSmall: true) { worst($0) } },
            Shot("practice-preflop-wrong-tight", size: tight) { preflop("6-100-f,f,f,r250,f-KhTd", isSmall: true) { worst($0) } },
            Shot("practice-charts", wait: 1) { phone("Charts") { settled(ChartsScreen(topic: "BB vs BTN open", square: HandClass("KTo"))) } },
            Shot("practice-charts-small", wait: 1, size: small) { phone("Charts", isSmall: true) { settled(ChartsScreen(topic: "CO open vs BTN 3-bet")) } },
            Shot("practice-paint") { paint { drill, chart in fill(drill, chart, mistakes: true) } },
            Shot("practice-paint-marked") { paint { drill, chart in fill(drill, chart, mistakes: true); drill.check(at: PracticeTable(), store: store()) } },
            Shot("practice-paint-passed") { paint { drill, chart in fill(drill, chart, mistakes: false); drill.check(at: PracticeTable(), store: store()) } },
            Shot("practice-paint-tight", size: tight) { paint(isSmall: true) { drill, chart in fill(drill, chart, mistakes: true); drill.check(at: PracticeTable(), store: store()) } },
            Shot("practice-numbers") { numbers(.potOdds, 3) },
            Shot("practice-numbers-outs") { numbers(.outs, 4, picks: false) },
            Shot("practice-numbers-winner") { numbers(.winner, 5, picks: true) },
            Shot("practice-numbers-tight", size: tight) { numbers(.outs, 4, picks: false, isSmall: true) },
            Shot("practice-settings-hands", size: CGSize(width: 393, height: 520)) { HandSettings(settings: PracticeSettings()) },
            Shot("practice-settings-preflop", size: CGSize(width: 393, height: 640)) { PreflopSettings(settings: PracticeSettings()) },
        ]
    }

    /// A phone around a screen: the bars take the space they take on the device.
    private static func phone(_ title: String = "Practice", isSmall: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: isSmall ? 20 : 59)
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            content()
            Color.clear.frame(height: isSmall ? 0 : 34)
        }
    }

    private static func store(missing question: String? = nil, topic: String = "") -> Store {
        let store = Store(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        if let question { store.add(Answer(date: .now - 86_400, drill: .hands, topic: topic, question: question, loss: 1, correct: false)) }
        return store
    }

    private static func worst(_ advice: Advice) -> Move { advice.options.max { advice.loss($0.move) < advice.loss($1.move) }!.move }

    /// Screens read the table from the settings, so a shot uses its own.
    private static func settled(_ view: some View, players: Int = 6) -> some View {
        let defaults = UserDefaults(suiteName: "felt.snapshots.\(players)")!
        defaults.set(players, forKey: "practice.players")
        return view.defaultAppStorage(defaults)
    }

    /// A drill starts with a missed question or with a new one, depending on the seed.
    private static let (repeatSeed, newSeed) = (UInt64(3), UInt64(1))

    /// Lets the solver finish, however slow this machine is.
    private static func wait(for isReady: () -> Bool) {
        let end = Date.now + 300
        while !isReady(), .now < end { RunLoop.main.run(until: .now + 0.02) }
    }

    private static func hands(_ question: String?, players: Int = 6, isSmall: Bool = false, answer: ((Advice) -> Move)? = nil) -> some View {
        let drill = HandDrill(seed: question == nil ? newSeed : repeatSeed), store = store(missing: question)
        Task { await drill.start(HandDrill.Setup(table: PracticeTable(players: players)), store: store) }
        wait { drill.advice != nil }
        if let answer {
            drill.choose(answer(drill.advice!), flows: false)
            if question?.contains("r600") == true || drill.picked == .fold { wait { drill.ending != nil } }
        }
        return phone("Play hands", isSmall: isSmall) { settled(HandsScreen(drill: drill), players: players) }.environment(store)
    }

    private static func preflop(_ question: String, players: Int = 6, isSmall: Bool = false, answer: ((Advice) -> Move)? = nil) -> some View {
        let drill = PreflopDrill(seed: repeatSeed), store = store(missing: question), table = PracticeTable(players: players)
        Task { await drill.start(PreflopDrill.Setup(table: table, situations: Situation.all(players: players)), store: store) }
        wait { drill.question != nil }
        if let answer { drill.choose(answer(drill.question!.advice), flows: false) }
        return phone("Preflop", isSmall: isSmall) { settled(PreflopScreen(drill: drill), players: players) }.environment(store)
    }

    private static func paint(isSmall: Bool = false, _ work: @escaping (PaintDrill, RangeChart) -> Void) -> some View {
        let drill = PaintDrill(Situation.all(players: 6).first { $0.topic == "BB vs BTN open" }!)
        Task { await drill.load(at: PracticeTable()) }
        wait { drill.chart != nil }
        work(drill, drill.chart!)
        return phone("Paint the range", isSmall: isSmall) { settled(PaintScreen(drill: drill)) }.environment(store())
    }

    /// The right answer, with a few squares left out, added and mixed up.
    private static func fill(_ drill: PaintDrill, _ chart: RangeChart, mistakes: Bool) {
        for square in HandClass.all {
            guard let area = chart.area(square), area != .fold else {
                if mistakes, square.index % 23 == 5 { drill.brush = .call; drill.paint(square) }
                continue
            }
            if mistakes, square.index % 11 == 3 { continue }
            drill.brush = mistakes && square.index % 17 == 2 ? (area == .raise ? .call : .raise) : area
            drill.paint(square)
        }
        drill.brush = .raise
    }

    private static func numbers(_ kind: NumberQuestion.Kind, _ number: Int, picks right: Bool? = nil, isSmall: Bool = false) -> some View {
        let question = NumberQuestion(kind, number: number), drill = NumberDrill(question: question), store = store()
        if let right { drill.choose(right ? question.answer : (question.answer + 1) % question.choices.count, from: [kind], store: store, flows: false) }
        return phone("Numbers", isSmall: isSmall) { NumbersScreen(drill: drill) }.environment(store)
    }

    /// A few weeks of made-up practice.
    private static var history: [Answer] {
        (0..<430).map { i in
            let topic = ["BB vs BTN open", "Open from CO", "Flop, out of position, facing a bet", "BB vs SB open", "Turn, in position, no bet yet", "Pot odds"][i % 6]
            let isWrong = (i * 7 + i / 6) % (i < 220 ? 5 : 8) == 0
            return Answer(date: .now - Double(430 - i) * 2_400, drill: topic == "Pot odds" ? .numbers : topic.hasPrefix("Flop") || topic.hasPrefix("Turn") ? .hands : .preflop,
                          topic: topic, question: "6-100-\(i)-AKs", loss: isWrong && topic != "Pot odds" ? 0.2 + Double(i % 6) * 0.15 : 0, correct: !isWrong)
        }
    }
}
#endif
