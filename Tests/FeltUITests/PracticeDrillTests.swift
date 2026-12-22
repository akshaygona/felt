import Foundation
import PokerKit
import Testing
@testable import FeltUI

/// These run with the app's own solver, so they hold whatever it recommends.
@MainActor @Suite(.serialized) struct PracticeDrillTests {
    private let store = Store(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))

    private func wait(_ what: Comment, for isDone: () -> Bool) async throws {
        let end = Date.now + 120
        while !isDone(), .now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isDone(), what)
    }

    private func costliest(_ advice: Advice) -> Move { advice.options.max { advice.loss($0.move) < advice.loss($1.move) }!.move }

    @Test func everyDecisionIsGradedAndSavedAndHandsKeepComing() async throws {
        let drill = HandDrill(seed: 5)
        await drill.start(HandDrill.Setup(table: PracticeTable(players: 3, depth: 40)), store: store)
        var finished = 0
        while finished < 3 {
            let hand = try #require(drill.deal).hand, advice = try #require(drill.advice), before = drill.loss, count = store.answers.count
            #expect(hand.state.actor == hand.hero)
            let move = advice.options[count % advice.options.count].move
            drill.choose(move, flows: false)
            drill.choose(advice.best.move, flows: false)  // a second tap changes nothing
            #expect(drill.picked == move)
            #expect(store.answers.count == count + 1)
            let answer = try #require(store.answers.last)
            #expect(answer.drill == .hands && answer.topic == hand.topic && answer.question == hand.question)
            #expect(answer.correct == advice.verdict(move).isRight)
            #expect(abs(answer.loss - advice.loss(move) / 100) < 1e-9)
            #expect(abs(drill.loss - before - answer.loss) < 1e-9)
            await drill.goOn()
            if drill.ending != nil {
                #expect(drill.picked == move, "The last answer stays on screen with the result")
                await drill.goOn()
                #expect(drill.loss == 0 && drill.ending == nil)
                finished += 1
            }
            #expect(drill.picked == nil)
        }
    }

    @Test func rightAnswersMoveOnAndWrongOnesWait() async throws {
        let hands = HandDrill(seed: 2)
        await hands.start(HandDrill.Setup(focus: .preflop), store: store)
        let advice = try #require(hands.advice), move = costliest(advice), first = hands.deal?.hand
        hands.choose(move, flows: true)
        if advice.verdict(move).isRight {
            try await wait("moves on") { hands.picked == nil || hands.ending != nil }
        } else {
            try await Task.sleep(for: .seconds(2.5))
            #expect(hands.picked == move && hands.deal?.hand == first)
        }

        let preflop = PreflopDrill(seed: 2)
        await preflop.start(PreflopDrill.Setup(situations: Situation.all(players: 6)), store: store)
        for pick in [costliest, { $0.best.move }] {
            let question = try #require(preflop.question), move = pick(question.advice), asked = preflop.asked
            preflop.choose(move)
            #expect(preflop.asked == asked + 1)
            if question.advice.verdict(move).isRight {
                try await wait("moves on") { preflop.picked == nil }
            } else {
                try await Task.sleep(for: .seconds(2))
                #expect(preflop.picked == move && preflop.question?.hand == question.hand)
                await preflop.next()
            }
            #expect(preflop.question?.hand != question.hand)
        }

        let question = NumberQuestion(.potOdds, number: 3), numbers = NumberDrill(seed: 1, question: question)
        numbers.choose((question.answer + 1) % 4, from: [.potOdds], store: store)
        try await Task.sleep(for: .seconds(2))
        #expect(numbers.picked != nil && numbers.question?.id == question.id)
        #expect(store.answers.last?.correct == false && store.answers.last?.loss == 0)
        await numbers.next(from: [.potOdds], answers: store.answers)
        numbers.choose(try #require(numbers.question).answer, from: [.potOdds], store: store)
        #expect(store.answers.last?.correct == true)
        try await wait("moves on") { numbers.picked == nil }
        #expect(numbers.right == 1 && numbers.asked == 2)
    }

    @Test func aQuizNeverContradictsItsChart() async throws {
        let table = PracticeTable(players: 5), all = Situation.all(players: 5), situations = all.filter { $0.kind != .limpers }
        // A missed hand can be the first thing asked at a new table. It starts in the middle, but counts on the same chart.
        var missed = table.hand(hero: 2)
        missed.cards[2] = [Card("As")!, Card("5s")!]
        for move in [Move.fold, .fold, .raise(to: 250), .fold] { try missed.play(move) }
        let first = try #require(await Coach.advice(for: missed)).node
        var charts: [String: RangeChart] = [:]
        for situation in situations { charts[situation.topic] = await situation.chart(at: table, strategy: Coach.strategy) }
        #expect(try #require(charts[missed.topic]).node.frequency == first.frequency)
        // The solver never plans this limp, so it is solved apart. That must not change what the others say.
        let limp = try #require(all.first { $0.kind == .limpers })
        _ = try #require(await limp.chart(at: table, strategy: Coach.strategy))
        let drill = PreflopDrill(seed: 9)
        await drill.start(PreflopDrill.Setup(table: table, situations: situations), store: store)
        for _ in 0..<12 {
            let question = try #require(drill.question), chart = try #require(charts[question.hand.topic], "\(question.hand.topic)")
            let combo = Combo(question.hand.heroCards[0], question.hand.heroCards[1]).index
            #expect(chart.node.moves == question.advice.node.moves)
            #expect(chart.node.frequency.map { $0[combo] } == question.advice.node.frequency.map { $0[combo] })
            #expect(chart.node.ev.map { $0[combo] } == question.advice.node.ev.map { $0[combo] })
            await drill.next()
        }
    }

    @Test func everyChartCanBeRead() async throws {
        for situation in Situation.all(players: 6) {
            let chart = try #require(await situation.chart(at: PracticeTable(), strategy: Coach.strategy), "\(situation.topic)")
            for square in HandClass.all where chart.area(square) != nil {
                let ev = chart.ev(square), isFinite = ev.allSatisfy(\.isFinite)
                #expect(isFinite, "\(situation.topic) \(square) \(ev)")
                #expect(!chart.why(square).isEmpty)
            }
        }
    }

    @Test func newSettingsReplaceAHandThatIsStillBeingDealt() async throws {
        let drill = HandDrill(seed: 1)
        let slow = Task { await drill.start(HandDrill.Setup(table: PracticeTable(players: 9)), store: store) }
        await Task.yield()
        await drill.start(HandDrill.Setup(table: PracticeTable(players: 2, depth: 20)), store: store)
        await slow.value
        #expect(drill.deal?.hand.seats.count == 2)
        await drill.start(HandDrill.Setup(table: PracticeTable(players: 2, depth: 20), topic: "No such spot"), store: store)
        #expect(drill.hasFailed && drill.deal == nil && !drill.isWaiting)
    }

    @Test func paintingIsMarkedOnceAgainstTheChart() async throws {
        let table = PracticeTable(), drill = PaintDrill(try #require(Situation.all(players: 6).first { $0.topic == "BB vs BTN open" }))
        await drill.load(at: table)
        let chart = try #require(drill.chart)
        drill.brush = .call
        drill.paint(HandClass("72o")!)
        drill.brush = .fold
        drill.paint(HandClass("72o")!)
        #expect(drill.painted.isEmpty, "Erased")
        for square in HandClass.all { if let area = chart.area(square) { drill.brush = area; drill.paint(square) } }
        drill.check(at: table, store: store)
        drill.check(at: table, store: store)
        #expect(drill.marks?.score == 1)
        #expect(store.answers.map(\.correct) == [true], "Checked twice, saved once")
        #expect(store.answers.first?.topic == "BB vs BTN open" && store.answers.first?.drill == .paint)

        drill.again()
        #expect(drill.painted.isEmpty && drill.marks == nil)
        drill.another(at: table, answers: store.answers)
        #expect(drill.situation.topic != "BB vs BTN open" && drill.chart == nil)
    }

    @Test func aLeakOpensTheDrillThatTrainsIt() {
        func wrong(_ drill: Answer.Drill, _ topic: String, _ question: String) -> Answer { Answer(drill: drill, topic: topic, question: question, loss: 1, correct: false) }
        let answers = (0..<10).flatMap { _ in [wrong(.hands, "BB vs BTN open", "6-100-f,f,f,r250,f-KhTd"), wrong(.hands, "Flop, in position, facing a bet", "6-100-f-7h6h"),
                                               wrong(.paint, "Open from CO", "6-100-paint-Open from CO"), wrong(.numbers, "Pot odds", "potOdds-1")] }
        let drills: Set<Drill> = [.preflop("BB vs BTN open"), .hands("Flop, in position, facing a bet"), .paint("Open from CO"), .numbers("Pot odds")]
        #expect(Set(Leak.all(in: answers).map(Drill.init)) == drills)
    }
}
