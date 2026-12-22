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

    /// Files as version 1.0 wrote them. A version that cannot open them loses my history, so only ever add to this.
    @Test func filesFromVersionOneStillOpen() throws {
        let setup = #"""
            {"chips":[{"color":"white","value":50},{"color":"red","value":100},{"color":"blue","value":500},{"color":"green","value":2500},\#
            {"color":"black","value":10000}],"ante":0,"bigBlind":100,"name":"Home","players":[{"name":"You","stack":10000,"id":\#
            "00000000-0000-0000-0000-000000000001"},{"name":"Sam","stack":5000,"id":"00000000-0000-0000-0000-000000000002"}],"hero":\#
            "00000000-0000-0000-0000-000000000001","id":"00000000-0000-0000-0000-000000000003","button":\#
            "00000000-0000-0000-0000-000000000001","smallBlind":50}
            """#
        let hand = #"""
            {"hero":0,"date":800000000,"events":[{"move":{"_0":{"raise":{"to":300}}}},{"move":{"_0":{"call":{}}}},{"deal":{"_0":["Ah","7c",\#
            "2s"]}},{"move":{"_0":{"check":{}}}},{"move":{"_0":{"raise":{"to":400}}}},{"move":{"_0":{"fold":{}}}}],"ante":0,"seats":\#
            [{"name":"You","stack":10000,"id":"00000000-0000-0000-0000-000000000001"},{"name":"Sam","stack":5000,"id":\#
            "00000000-0000-0000-0000-000000000002"}],"smallBlind":50,"bigBlind":100,"id":"00000000-0000-0000-0000-000000000004",\#
            "button":0,"cards":{"0":["As","Kd"],"1":["Th","9c"]},"chip":50}
            """#
        let session = #"""
            {"moneyIn":10000,"hands":[\#(hand)],"id":"00000000-0000-0000-0000-000000000005","title":"Friday","notes":"Won one","away":\#
            ["00000000-0000-0000-0000-000000000002"],"stacks":["00000000-0000-0000-0000-000000000001",10000,\#
            "00000000-0000-0000-0000-000000000002",5000],"moneyOut":10300,"setup":\#(setup),"bigBlind":100,"end":800003600,\#
            "start":800000000,"smallBlind":50}
            """#
        let answer = #"{"question":"6-100-f,f,f-A5s","date":800000000,"topic":"Open from BTN","drill":"preflop","loss":0.25,"correct":false}"#
        try FileManager.default.createDirectory(at: folder.appending(path: "sessions"), withIntermediateDirectories: true)
        for (file, text) in ["presets.json": "[\(setup)]", "sessions/old.json": session, "practice.jsonl": answer + "\n"] {
            try Data(text.utf8).write(to: folder.appending(path: file))
        }
        let store = Store(folder: folder)
        #expect(store.problem == nil && store.presets.first?.chips.map(\.value) == [50, 1_00, 5_00, 25_00, 100_00])
        let old = try #require(store.sessions.first)
        #expect(old.net == 3_00 && old.setup == store.presets.first && old.hands.first?.net == [3_00, -3_00])
        #expect(old.hands.first?.cards == [0: [Card("As")!, Card("Kd")!], 1: [Card("Th")!, Card("9c")!]])
        #expect(store.answers.first?.topic == "Open from BTN" && store.answers.first?.loss == 0.25)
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
