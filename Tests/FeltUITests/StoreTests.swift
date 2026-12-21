import Foundation
import PokerKit
import Testing
@testable import FeltUI

@MainActor @Suite struct StoreTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func everythingSurvivesARestart() throws {
        let store = Store(folder: folder)
        let setup = TableSetup.standard()
        store.save(setup)
        var session = Session(title: "Kitchen table", smallBlind: 50, bigBlind: 100, moneyIn: 100_00, setup: setup)
        var hand = Hand(seats: setup.players.map { Seat(id: $0.id, name: $0.name, stack: $0.stack) }, button: 0, hero: 0, smallBlind: 50, bigBlind: 100)
        hand.cards[0] = [Card("As")!, Card("Kd")!]
        try hand.play(.raise(to: 3_00))
        session.current = hand
        store.save(session)
        let answer = Answer(drill: .preflop, topic: "BTN open", question: "A5s", loss: 0, correct: true)
        store.add(answer)
        store.add(answer)

        let again = Store(folder: folder)
        #expect(again.presets == [setup])
        #expect(again.sessions == [session])
        #expect(again.answers == [answer, answer])
        again.delete(session)
        #expect(Store(folder: folder).sessions.isEmpty)
    }

    @Test func anUnreadableFileIsKeptNotOverwritten() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.appending(path: "presets.json"))
        let store = Store(folder: folder)
        #expect(store.problem != nil)
        store.save(TableSetup.standard())
        #expect(try String(contentsOf: folder.appending(path: "presets.json.unreadable"), encoding: .utf8) == "not json")
    }
}
