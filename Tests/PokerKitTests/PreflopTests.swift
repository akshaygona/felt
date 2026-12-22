import Testing
@testable import PokerKit

private func index(_ name: String) -> Int { HandClass.all.first { $0.description == name }!.index }

/// A solved table, read by starting hand. Blinds 50 and 100 unless said otherwise, the button in seat 0.
private struct Table {
    let start: HandState
    let solution: RoundSolution
    let path: [Move]

    init(start: HandState, path: [Move], effort: Effort = .full) {
        self.start = start
        self.path = path
        solution = Solver.solve(Spot(start: start, ranges: [HandRange](repeating: .full, count: start.seatCount), path: path), effort: effort)
    }

    init(stacks: [Int], button: Int = 0, ante: Int = 0, chip: Int = 50, path: [Move] = []) {
        self.init(start: HandState(stacks: stacks, button: button, smallBlind: 50, bigBlind: 100, ante: ante, chip: chip), path: path)
    }

    init(seats: Int, stack: Int = 100, path: [Move] = [], effort: Effort = .full) {
        self.init(start: HandState(stacks: [Int](repeating: stack * 100, count: seats), button: 0, smallBlind: 50, bigBlind: 100, chip: 50), path: path, effort: effort)
    }

    /// How often a hand makes each kind of move after `path`, from 0 to 1.
    func plays(_ hand: String, _ path: [Move], _ isWanted: (Move) -> Bool) throws -> Double {
        let node = try #require(solution.node(path)), combo = HandClass(index: index(hand)).combos[0]
        return zip(node.moves, node.frequency).reduce(0) { $0 + (isWanted($1.0) ? Double($1.1[combo]) : 0) }
    }

    /// The share of all 1,326 combos that make this kind of move, in percent.
    func percent(_ path: [Move], _ isWanted: (Move) -> Bool) throws -> Double {
        let node = try #require(solution.node(path))
        return zip(node.moves, node.frequency).reduce(0) { $0 + (isWanted($1.0) ? Double($1.1.reduce(0, +)) : 0) } / 13.26
    }

    func folds(_ hand: String, _ path: [Move]) throws -> Double { try plays(hand, path) { $0 == .fold } }

    /// Every line reachable from `path`, depth first, checking that the numbers can be used.
    func check(_ path: [Move], depth: Int) throws {
        guard let node = solution.node(path) else { return }
        var sums = [Float](repeating: 0, count: 1326)
        for (m, move) in node.moves.enumerated() {
            #expect(node.ev[m].allSatisfy { $0.isFinite }, "worth after \(path + [move])")
            #expect(node.frequency[m].allSatisfy { $0 >= 0 && $0 <= 1.0001 }, "how often after \(path + [move])")
            if move == .fold { #expect(node.ev[m].allSatisfy { $0 == 0 }, "folding is worth nothing after \(path)") }
            for c in 0..<1326 { sums[c] += node.frequency[m][c] }
        }
        #expect(sums.allSatisfy { abs($0 - 1) < 0.001 }, "the moves after \(path) add up to 1")
        guard depth > 0 else { return }
        for move in node.moves { try check(path + [move], depth: depth - 1) }
    }
}

private func isRaise(_ move: Move) -> Bool { if case .raise = move { true } else { false } }
private func folds(_ count: Int) -> [Move] { [Move](repeating: .fold, count: count) }

@Suite struct PreflopTests {
    @Test func equityTable() {
        func share(_ a: String, _ b: String) -> Float { ClassEquity.share[index(a) * 169 + index(b)] }
        #expect(abs(share("AA", "KK") - 0.819) < 0.003)
        #expect(abs(share("AKs", "QQ") - 0.46) < 0.005)
        #expect(abs(share("22", "AKo") - 0.527) < 0.005)
        #expect(abs(share("AA", "72o") - 0.882) < 0.005)
        for a in 0..<169 {
            for b in a..<169 { #expect(abs(ClassEquity.share[a * 169 + b] + ClassEquity.share[b * 169 + a] - 1) < 0.0001) }
            #expect(abs(ClassEquity.chance[a * 169..<a * 169 + 169].reduce(0, +) - 1) < 0.001)
        }
    }

    /// Published equilibrium for two players who may only jam or fold: HoldemResources.
    @Test(arguments: [(5, 71.5, 62.1), (8, 61.9, 45.0), (10, 58.3, 37.4), (15, 45.7, 28.5)])
    func headsUpJamOrFold(stack: Int, jam: Double, call: Double) throws {
        let table = Table(seats: 2, stack: stack)
        #expect(abs(try table.percent([], isRaise) - jam) < 2)
        #expect(abs(try table.percent([.raise(to: stack * 100)]) { $0 == .call } - call) < 2)
    }

    /// Facing a jam there is nothing left to play, so calling is worth exactly the equity against the jamming hands.
    @Test func callingAJamIsWorthItsEquity() throws {
        let table = Table(seats: 2, stack: 10), jam = Move.raise(to: 1000)
        let first = try #require(table.solution.node([])), reply = try #require(table.solution.node([jam]))
        let jams = first.frequency[try #require(first.moves.firstIndex(of: jam))], call = reply.ev[try #require(reply.moves.firstIndex(of: .call))]
        for hand in HandClass.all {
            var met: Float = 0, won: Float = 0
            for other in HandClass.all {
                let pair = hand.index * 169 + other.index, weight = jams[other.combos[0]] * ClassEquity.chance[pair]
                met += weight
                won += weight * ClassEquity.share[pair]
            }
            #expect(abs(call[hand.combos[0]] - (won / met * 2000 - 900)) < 3, "\(hand)")
        }
    }

    /// Practice grades by worth, so the move a chart shows most must not be clearly worse than another one.
    @Test func theUsualMoveIsWorthTheMost() throws {
        let table = Table(seats: 6)
        func check(_ path: [Move], reach: [Float]) throws {
            let node = try #require(table.solution.node(path))
            for hand in HandClass.all where reach[hand.combos[0]] > 0.01 {
                let combo = hand.combos[0], usual = node.moves.indices.max { node.frequency[$0][combo] < node.frequency[$1][combo] }!
                let missed = node.ev.map { $0[combo] }.max()! - node.ev[usual][combo]
                #expect(missed < 10, "\(hand) after \(path): \(node.moves[usual]) gives up \(missed) cents")
            }
        }
        let all = [Float](repeating: 1, count: 1326)
        for opener in 0..<5 {
            let first = folds(opener), node = try #require(table.solution.node(first)), open = try #require(node.moves.last)
            try check(first, reach: all)
            for seat in opener + 1..<6 {
                let path = first + [open] + folds(seat - opener - 1)
                try check(path, reach: all)
                let raise = try #require(table.solution.node(path)?.moves.last { isRaise($0) })
                try check(path + [raise] + folds(5 - seat), reach: #require(node.frequency.last))
            }
        }
    }

    @Test func nobodyCanAct() {
        let table = Table(stacks: [50, 100])
        #expect(table.start.actor == nil && table.solution.node([]) == nil)
        #expect(PreflopSolver.rounds(nodes: 0, .full) > 0 && PreflopSolver.rounds(nodes: 5_000_000, .quick) > 0)
    }

    /// The windows are the published solver ranges without rake, a little widened.
    @Test func openingRanges() throws {
        for (seats, windows) in [(6, [15...21, 18...26, 26...32, 39...48]), (9, [9...14, 10...16, 12...18, 15...21, 18...25, 25...32, 39...48])] {
            let table = Table(seats: seats)
            var last = 0.0
            for (seat, window) in windows.enumerated() {
                let open = try table.percent(folds(seat), isRaise)
                #expect(Double(window.lowerBound)...Double(window.upperBound) ~= open, "\(seats) seats, seat \(seat) opens \(open)%")
                #expect(open > last, "ranges widen towards the button")
                last = open
                for hand in ["AA", "KK", "QQ", "AKs", "AKo", "AQs"] { #expect(try table.folds(hand, folds(seat)) == 0, "\(hand), seat \(seat)") }
                #expect(try table.folds("72o", folds(seat)) == 1)
            }
            #expect(try table.percent(folds(seats - 2)) { $0 != .fold } > 50, "the small blind plays most hands against one player")
        }
    }

    /// In an early version an opener could not call re-raises that never came. A button that was called by the big blind then
    /// seemed to open 30% of hands and not 43%, and the rest of the hand was judged against the wrong cards.
    @Test(arguments: [(6, 0), (6, 3), (9, 0)]) func laterMovesDoNotChangeTheOpen(seats: Int, folded: Int) throws {
        let opens = try [[], [.fold], [.fold, .call], [.call, .call], [.fold, .raise(to: 1100)], [.fold, .raise(to: 1100), .call]].map { later in
            try Table(seats: seats, path: folds(folded) + [.raise(to: 250)] + later).percent(folds(folded), isRaise)
        }
        #expect(opens.max()! - opens.min()! < 1.5, "\(opens)")
    }

    @Test func answersToAnOpen() throws {
        let table = Table(seats: 6)
        for opener in 0..<4 {
            for seat in opener + 1..<6 {
                let path = folds(opener) + [.raise(to: 250)] + folds(seat - opener - 1)
                for hand in ["AA", "KK", "QQ", "AKs"] { #expect(try table.folds(hand, path) < 0.01, "\(hand) in seat \(seat) against seat \(opener)") }
                #expect(try table.folds("72o", path) > 0.99)
            }
        }
        // The big blind gets a price, so it plays more hands than anyone, and more against wider ranges.
        let defence = try (0..<4).map { try table.percent(folds($0) + [.raise(to: 250)] + folds(4 - $0)) { $0 != .fold } }
        #expect(try table.folds("22", folds(3) + [.raise(to: 250), .fold]) < 0.5, "deuces call the button")
        #expect(defence == defence.sorted() && defence[0] > 20 && defence[3] < 65, "\(defence)")
        // Against a 3-bet the opener gives up about half, keeps the best, and small pairs do not call off a quarter of the stack.
        let threeBet = folds(3) + [.raise(to: 250), .fold, .raise(to: 1150)]
        #expect(try table.folds("AA", threeBet) == 0)
        #expect(try table.folds("22", threeBet) > 0.5)
        for pair in ["22", "33", "44", "55"] { #expect(try table.plays(pair, folds(3) + [.raise(to: 250), .fold], isRaise) < 0.3, "\(pair) is no 3-bet") }
    }

    /// Short stacks open all-in too, and nobody can raise that. An early version let some seats only fold then.
    @Test(arguments: [2, 6, 9, 10], [10, 20, 40, 100, 200]) func acesNeverFoldToAnOpen(seats: Int, stack: Int) throws {
        let table = Table(seats: seats, stack: stack, effort: .quick)
        for opener in 0..<seats - 1 {
            for open in try #require(table.solution.node(folds(opener))).moves where isRaise(open) {
                for seat in opener + 1..<seats {
                    let path = folds(opener) + [open] + folds(seat - opener - 1), node = try #require(table.solution.node(path))
                    #expect(node.moves.contains(.call), "seat \(seat) against \(open) from seat \(opener)")
                    for hand in ["AA", "KK"] { #expect(try table.folds(hand, path) == 0, "\(hand) in seat \(seat) against \(open) from seat \(opener)") }
                }
            }
        }
    }

    /// K8s must not be an open where K9s is a fold. Wheel aces are the exception every solver makes.
    @Test(arguments: [6, 9]) func nothingDominatedIsPlayedAlone(seats: Int) throws {
        let table = Table(seats: seats), ranks = Array("23456789TJQKA")
        for seat in 0..<seats - 1 {
            for high in 2..<13 { for kind in ["s", "o"] {
                for low in 0..<high - 1 where !(high == 12 && low < 4) {
                    let worse = 1 - (try table.folds("\(ranks[high])\(ranks[low])\(kind)", folds(seat)))
                    let better = 1 - (try table.folds("\(ranks[high])\(ranks[low + 1])\(kind)", folds(seat)))
                    #expect(better > worse - 0.5, "seat \(seat): \(ranks[high])\(ranks[low])\(kind) \(worse), one better \(better)")
                }
            } }
        }
    }

    @Test func everyLineHasUsableNumbers() throws {
        try Table(seats: 3).check([], depth: 20)
        try Table(seats: 6).check([], depth: 5)
        try Table(seats: 2, stack: 10).check([], depth: 20)
    }

    @Test func oddTables() throws {
        // Unequal stacks and an ante. The shortest is all-in for its blind and ante.
        let uneven = Table(stacks: [70_00, 3_50, 250_00, 12_00, 100_00, 41_50], ante: 25)
        try uneven.check([], depth: 4)
        #expect(try uneven.folds("AA", []) == 0)
        try Table(stacks: [100_00, 100_00, 1_00, 100_00]).check([], depth: 6)

        // Two limpers, then a big raise: sizes nobody would choose must still be answered.
        let limpers: [Move] = [.call, .call], home = Table(seats: 8, path: limpers + [.raise(to: 900)])
        try home.check(limpers, depth: 3)
        #expect(try home.plays("AA", limpers, isRaise) > 0.9)
        #expect(try home.folds("72o", limpers) > 0.99)
        #expect(try home.folds("AA", limpers + [.raise(to: 900)]) == 0)

        // Ten big blinds to go: play far less than against a normal open.
        let big = Table(seats: 6, path: [.raise(to: 1000)]), normal = Table(seats: 6)
        try big.check([.raise(to: 1000)], depth: 3)
        let wild = try big.percent([.raise(to: 1000)]) { $0 != .fold }, usual = try normal.percent([.raise(to: 250)]) { $0 != .fold }
        #expect(wild < usual)
        #expect(try big.folds("AA", [.raise(to: 1000)]) == 0)
        #expect(try big.folds("A9o", [.raise(to: 1000)]) > 0.95)

        // Everybody all-in, and stacks smaller than the big blind.
        let jam: [Move] = [.raise(to: 10_00), .raise(to: 20_00), .call, .call], all = Table(stacks: [10_00, 20_00, 8_00, 15_00], path: jam)
        for count in 0..<jam.count { try all.check(Array(jam.prefix(count)), depth: 1) }
        try Table(stacks: [60, 90, 30, 100_00, 75], ante: 10).check([], depth: 5)

        // A squeeze after two callers, at a full table of ten.
        let squeeze: [Move] = [.raise(to: 300), .call, .call, .raise(to: 1600)]
        let ten = Table(seats: 10, path: squeeze)
        try ten.check(squeeze, depth: 3)
        #expect(try ten.folds("KK", squeeze) == 0)
        #expect(try ten.folds("T9o", squeeze) > 0.99)
    }

    /// An early version called or went all-in here at a loss of up to hundreds of dollars: in the first round everyone plays at
    /// random, and in lines this rare nothing that was learned later could outweigh it.
    @Test func rareLinesDoNotBurnMoney() throws {
        let a: [Move] = [.call, .call, .raise(to: 5064), .raise(to: 15413), .call]
        #expect(try Table(stacks: [100_00, 250_00, 100_00], button: 1, chip: 25, path: a).folds("94o", a) == 1)
        let b: [Move] = [.fold, .call, .raise(to: 10000), .fold, .call, .call, .call]
        #expect(try Table(stacks: [250_00, 40, 100_00, 100_00, 40, 100_00, 3_00, 25_00, 100_00, 3_00], chip: 1, path: b).folds("KJs", b) == 1)
        let c: [Move] = [.call, .call, .raise(to: 10000), .fold, .call, .call, .call, .call, .call, .call]
        #expect(try Table(stacks: [1000_00, 40, 100_00, 25_00, 40, 25_00, 1000_00, 25_00, 100_00, 100_00], button: 7, chip: 25, path: c).folds("J8s", c) == 1)
    }

    /// Nobody plays these lines on purpose, but somebody will, and the answer at the end still has to make sense.
    @Test func thirtyRandomLines() throws {
        var dice = SplitMix(state: 7), count = 0
        while count < 30 {
            let seats = Int.random(in: 2...10, using: &dice), sizes = [40, 3_00, 12_00, 25_00, 60_00, 100_00, 100_00, 250_00, 1000_00]
            let stacks = (0..<seats).map { _ in sizes.randomElement(using: &dice)! }, chip = [1, 25, 50].randomElement(using: &dice)!
            let start = HandState(stacks: stacks, button: Int.random(in: 0..<seats, using: &dice), smallBlind: 50, bigBlind: 100, chip: chip)
            var state = start, path: [Move] = []
            for _ in 0..<Int.random(in: 1...seats + 3, using: &dice) {
                guard let seat = state.actor else { break }
                var moves: [Move] = state.toCall(seat) == 0 ? [.check] : [.fold, .call, .call]
                if let range = state.raiseRange(seat) {
                    let pot = min(range.upperBound, max(range.lowerBound, state.pot + state.toMatch))
                    moves += [.raise(to: Int.random(in: range, using: &dice)), .raise(to: Int.random(in: range.lowerBound...pot, using: &dice)), .raise(to: pot)]
                }
                var next = state
                let move = moves.randomElement(using: &dice)!
                try next.play(move)
                guard next.actor != nil else { break }
                state = next
                path.append(move)
            }
            guard state.actor != nil else { continue }
            count += 1
            let line = "\(stacks), button \(start.button), \(path)", limit = max(10, 0.02 * Float(state.pot))
            let spot = Spot(start: start, ranges: [HandRange](repeating: .full, count: seats), path: path)
            #expect(PreflopTree(spot).nodes.count < 20_000, "\(line)")
            let table = Table(start: start, path: path, effort: .quick)
            try table.check(path, depth: 0)
            let node = try #require(table.solution.node(path), "\(line)")
            for hand in HandClass.all {
                let combo = hand.combos[0], usual = node.moves.indices.max { node.frequency[$0][combo] < node.frequency[$1][combo] }!
                let best = node.ev.map { $0[combo] }.max()!, worth = node.ev[usual][combo]
                #expect(best - worth < limit && worth > -limit, "\(hand): \(node.moves[usual]) is worth \(worth), the best \(best); \(line)")
            }
        }
    }

    /// Hardly any hand should limp here, but when it happened the likely ones are those that lose least, not any two cards.
    @Test func realCallsStillTellSomething() throws {
        let table = Table(seats: 6, path: [.call])
        let limp = { try table.plays($0, []) { $0 == .call } }
        #expect(try limp("77") > 3 * limp("72o"))
        // A call that really happened adds at most 8% to a hand, and nobody but the small blind ever plans to limp first in.
        #expect(try limp("77") < 0.1)
    }

    @Test func sameTableSameAnswer() throws {
        let one = try #require(Table(seats: 6).solution.node([])), two = try #require(Table(seats: 6).solution.node([]))
        #expect(one.frequency == two.frequency && one.ev == two.ev)
    }
}
