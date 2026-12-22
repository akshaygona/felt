import Foundation
import Testing
import PokerKit

/// Turns and flops take minutes without optimisation: `swift test -c release -Xswiftc -enable-testing` runs them too.
private let isOptimised = {
    var isDebug = false
    assert({ isDebug = true; return true }())
    return !isDebug
}()

/// One file in `Golden`. Its README says what the numbers mean.
private struct Golden: Decodable {
    struct Sizes: Decodable { var bet: [Double], raise: [Double], allin: Bool }
    struct Menu: Decodable { var flop: Sizes?, turn: Sizes?, river: Sizes? }
    struct Hand: Decodable { var w: Double, f: [Double], ev: [Double] }
    struct Node: Decodable { var path: [String], actions: [String], hands: [String: Hand] }
    var board: [String], pot: Int, stack: Int, oop: String, ip: String, menu: Menu, oopEV: Double, nodes: [Node]

    init(_ name: String) throws {
        let file = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Golden"))
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    /// One chip is two cents, so that half of an odd pot is a whole number.
    var spot: Spot { Spot(start: headsUp(pot: 2 * pot, stack: 2 * stack, chip: 2, board), ranges: [HandRange(oop)!, HandRange(ip)!]) }

    var menus: [BetMenu] {
        [menu.flop, menu.turn, menu.river].compactMap { $0 }
            .map { BetMenu(bets: $0.bet, raises: $0.raise, allIn: $0.allin ? .infinity : 0, merge: 0) }
    }

    func move(_ text: String) -> Move {
        let words = text.split(separator: " ")
        switch words[0] {
        case "fold": return .fold
        case "check": return .check
        case "call": return .call
        default: return .raise(to: 2 * Int(words[1])!)
        }
    }
}

/// Two players who put in `pot` before the flop and checked since. Seat 0 acts first.
private func headsUp(pot: Int, stack: Int, chip: Int = 1, _ board: [String]) -> HandState {
    var state = HandState(stacks: [stack + pot / 2, stack + pot / 2], button: 1, smallBlind: chip, bigBlind: 2 * chip, chip: chip)
    try! state.play(.raise(to: pot / 2))
    try! state.play(.call)
    deal(board, to: &state)
    return state
}

private func deal(_ board: [String], to state: inout HandState) {
    let cards = board.map { Card($0)! }
    for part in [cards.prefix(3), cards.dropFirst(3).prefix(1), cards.dropFirst(4)] where !part.isEmpty {
        while state.actor != nil { try! state.play(.check) }
        try! state.deal(Array(part))
    }
}

private func ranges(_ text: String...) -> [HandRange] { text.map { HandRange($0)! } }
private func index(_ hand: String) -> Int { Combo(hand)!.index }

@Suite(.serialized) struct PostflopTests {
    /// Nuts or air bets into hands that only beat the air. The right number of bluffs and calls follows from the size of the bet.
    @Test(arguments: [(bet: 100, bluffs: 0.5, calls: 0.5), (bet: 50, bluffs: 1.0 / 3, calls: 2.0 / 3)])
    func polarisedRiver(bet: Int, bluffs: Double, calls: Double) throws {
        let spot = Spot(start: headsUp(pot: 100, stack: bet, ["Ks", "8h", "5d", "3c", "2s"]), ranges: ranges("64s,QJs,QTs,JTs", "99"))
        let solution = PostflopSolver.run(spot, PostflopPlan(menus: [BetMenu(bets: [Double(bet) / 100])], iterations: 1000)).solution
        let root = try #require(solution.node([])), facing = try #require(solution.node([.raise(to: bet)]))
        func total(_ node: NodeStrategy, _ move: Int, _ range: String) -> Double {
            zip(node.frequency[move], HandRange(range)!.weights).reduce(0) { $0 + Double($1.0 * $1.1) }
        }
        #expect(root.moves == [.check, .raise(to: bet)] && facing.moves == [.fold, .call])
        #expect(total(root, 1, "64s") > 3.95)
        #expect(abs(total(root, 1, "QJs,QTs,JTs") / total(root, 1, "64s") - bluffs) < 0.02)
        #expect(abs(total(facing, 1, "99") / 6 - calls) < 0.02)
    }

    @Test(arguments: ["dry_wide", "fourflush_wide", "fourstraight_wide", "paired_wide", "polar_vs_catchers", "tight_vs_wide", "toy_polar",
                      "trips_short", "wide_vs_tight"])
    func river(_ name: String) throws { try compare("river_" + name, iterations: 1000, gap: 0.005, ev: 0.005, frequency: 0.03) }

    @Test(.enabled(if: isOptimised), arguments: ["dry_deep", "flush", "paired", "tight_short"])
    func turn(_ name: String) throws { try compare("turn_" + name, iterations: 250, gap: 0.01, ev: 0.01, frequency: 0.06) }

    @Test(.enabled(if: isOptimised), arguments: ["A72_rainbow_3bp", "765_twotone_srp", "KK5_twotone_srp", "QJ9_monotone_srp"])
    func flop(_ name: String) throws { try compare("flop_" + name, iterations: 300, gap: nil, ev: 0.02, frequency: 0.1) }

    /// All limits are shares of the pot, except `frequency`.
    private func compare(_ name: String, iterations: Int, gap: Double?, ev: Double, frequency: Double) throws {
        let golden = try Golden(name), pot = Double(golden.pot)
        let report = PostflopSolver.run(golden.spot, PostflopPlan(menus: golden.menus, iterations: iterations, measure: gap != nil))
        if let gap { #expect(try #require(report.gap) < gap) }
        #expect(abs(report.worth[0] / 2 - golden.oopEV) < ev * pot)
        #expect(abs(report.worth[0] + report.worth[1] - 2 * pot) < 0.005 * 2 * pot)
        for reference in golden.nodes {
            let node = try #require(report.solution.node(reference.path.map(golden.move)))
            #expect(node.moves == reference.actions.map(golden.move))
            var weight = 0.0, drift = 0.0, price = 0.0, change = node.moves.map { _ in 0.0 }
            for (name, hand) in reference.hands {
                let combo = index(name)
                weight += hand.w
                for m in node.moves.indices {
                    let more = hand.w * (Double(node.frequency[m][combo]) - hand.f[m])
                    change[m] += more
                    price -= more * hand.ev[m]
                    // What a hand would earn with a move it never makes is not settled in either solution.
                    if hand.f[m] > 0.02 { drift += hand.w * hand.f[m] * abs(Double(node.ev[m][combo]) / 2 - hand.ev[m]) }
                }
            }
            let most = change.map { abs($0) / weight }.max()!
            print(String(format: "  %@ %@: frequency off by %.3f, which costs %.2f%% of the pot; EV per hand off by %.2f%%", name,
                         reference.path.joined(separator: " "), most, 100 * price / weight / pot, 100 * drift / weight / pot))
            // Where moves are worth the same, how often to pick each is a matter of taste.
            #expect(most < frequency || price / weight < 0.002 * pot)
            if reference.path.isEmpty { #expect(drift / weight < 2 * ev * pot) }
        }
    }

    /// Without bets, every hand is worth its share of the pot, which `equity` finds by dealing cards at random. The solver takes the
    /// two rivals' hands to be independent of each other, which is off by up to 1.4% of the pot here.
    @Test(arguments: [["Jh", "8h", "4s"], ["Jh", "8h", "4s", "2c"]]) func checkedDownIsEquity(_ board: [String]) throws {
        var start = HandState(stacks: [5000, 5000, 5000], button: 0, smallBlind: 50, bigBlind: 100)
        for move in [Move.raise(to: 300), .call, .call] { try start.play(move) }
        deal(board, to: &start)
        let wide = "22+,A2s+,KTs+,QTs+,J9s+,T8s+,97s+,86s+,75s+,ATo+,KJo+", tight = "77+,A9s+,KTs+,QJs,AJo+,KQo"
        let spot = Spot(start: start, ranges: ranges(wide, wide, tight))
        let node = try #require(PostflopSolver.run(spot, PostflopPlan(menus: [.none], iterations: 200)).solution.node([]))
        #expect(node.seat == 1 && node.moves == [.check])
        for hand in ["JsJd", "AhKh", "7c6c", "Ts9s", "2d2s"] {
            let share = equity(of: Combo(hand)!, against: ranges(wide, tight), board: start.board, samples: 100_000)
            #expect(abs(Double(node.ev[0][index(hand)]) / Double(start.pot) - share) < 0.02)
        }
    }

    /// Seat 0 is all-in for less and holds the best hand; seat 1 beats seat 2 for the rest.
    @Test func sidePots() throws {
        var start = HandState(stacks: [1000, 6000, 6000], button: 0, smallBlind: 50, bigBlind: 100, chip: 50)
        for move in [Move.raise(to: 1000), .raise(to: 2000), .call] { try start.play(move) }
        deal(["Ad", "Kc", "7h", "2s", "3d"], to: &start)
        #expect(start.pots.map(\.amount) == [3000, 2000])
        let spot = Spot(start: start, ranges: ranges("AA", "KK", "QQ"))
        let quiet = PostflopSolver.run(spot, PostflopPlan(menus: [.none], iterations: 1)).worth
        #expect(zip(quiet, [3000, 2000, 0]).allSatisfy { abs($0 - $1) < 2 })
        let report = PostflopSolver.run(spot, PostflopPlan(start, .full))
        #expect(zip(report.worth, [3000, 2000, 0]).allSatisfy { abs($0 - $1) < 25 })
        #expect(report.solution.isEstimate)
        // Queens are beaten by everything, so they fold to any bet.
        let node = try #require(report.solution.node([.raise(to: 2500)]))
        #expect(node.seat == 2 && node.frequency[0][index("QsQh")] > 0.99)
    }

    /// Everyone calls a raise and sees the flop, with a different stack each.
    private func crowd(_ players: Int, path: [Move] = []) throws -> Spot {
        var start = HandState(stacks: (0..<players).map { 3000 + 2000 * $0 }, button: 0, smallBlind: 50, bigBlind: 100, chip: 50)
        try start.play(.raise(to: 300))
        for _ in 1..<players { try start.play(.call) }
        deal(["Kh", "9d", "4s"], to: &start)
        let range = HandRange("22+,A2s+,K5s+,Q8s+,J8s+,T8s+,97s+,86s+,75s+,64s+,54s,A8o+,KTo+,QTo+,JTo")!
        return Spot(start: start, ranges: [HandRange](repeating: range, count: players), path: path)
    }

    @Test(.enabled(if: isOptimised), arguments: [3, 6, 10]) func crowdedPots(_ players: Int) throws {
        let path: [Move] = [.check, .raise(to: 550), .call]
        let solution = try Solver.solve(crowd(players, path: path), effort: .quick)
        for length in 0...path.count {
            let node = try #require(solution.node(Array(path.prefix(length))))
            for combo in 0..<Combo.count {
                #expect(node.ev.allSatisfy { $0[combo].isFinite && abs($0[combo]) < 100_000 })
                let sum = node.frequency.reduce(0) { $0 + $1[combo] }
                #expect(abs(sum - 1) < 0.001 || sum == 0)
            }
            // Three nines never fold, and check-raise or bet for value at some point.
            if node.moves[0] == .fold { #expect(node.frequency[0][index("9h9c")] < 0.01) }
        }
    }

    @Test func handsOutsideTheRangePlayTheirBestMove() throws {
        let spot = Spot(start: headsUp(pot: 100, stack: 100, ["Ks", "8h", "5d", "3c", "2s"]), ranges: ranges("64s,QJs,QTs,JTs", "99"), path: [.raise(to: 100)])
        let node = try #require(Solver.solve(spot).node(spot.path))
        #expect(node.moves == [.fold, .call])
        // The nuts split the 300 with three straights and win it from two bluffs: (3 x 50 + 2 x 200) / 5. Seven-high beats nothing.
        #expect(node.frequency[1][index("6c4c")] == 1 && abs(node.ev[1][index("6c4c")] - 110) < 3)
        #expect(node.frequency[0][index("7h4c")] == 1 && abs(node.ev[1][index("7h4c")] + 100) < 1)
    }

    /// Bets that were really made are in the tree to the cent; the solver's own are whole chips.
    @Test func oddSizes() throws {
        let start = headsUp(pot: 700, stack: 5000, chip: 50, ["Kh", "9d", "4s", "2c", "Jd"])
        let path: [Move] = [.raise(to: 437), .raise(to: 1003)]
        let solution = Solver.solve(Spot(start: start, ranges: ranges("22+,ATs+,KTs+,QTs+,AJo+", "22+,ATs+,KTs+,QTs+,AJo+"), path: path), effort: .quick)
        for length in 0...2 {
            let node = try #require(solution.node(Array(path.prefix(length))))
            if length < 2 { #expect(node.moves.contains(path[length])) }
            let own = node.moves.filter { !path.contains($0) }
            #expect(own.contains { if case .raise = $0 { true } else { false } })
            for case .raise(let to) in own { #expect(to % 50 == 0) }
        }
        #expect(solution.node([.raise(to: 438)]) == nil)

        // The smallest raise over $1.11 is to $2.22, more than the bettor has left to call. It still has to be made of 25-cent chips.
        var short = HandState(stacks: [291, 900], button: 1, smallBlind: 25, bigBlind: 50, chip: 25)
        try short.play(.raise(to: 100))
        try short.play(.call)
        deal(["Kh", "9d", "4s", "2c", "Jd"], to: &short)
        let answer = Solver.solve(Spot(start: short, ranges: [.full, .full], path: [.raise(to: 111)]), effort: .quick).node([.raise(to: 111)])
        #expect(answer?.moves == [.fold, .call, .raise(to: 225)])
    }

    @Test(.enabled(if: isOptimised)) func sameQuestionSameAnswer() throws {
        let spot = Spot(start: headsUp(pot: 600, stack: 9700, chip: 50, ["Kh", "9d", "4s"]), ranges: ranges("22+,A2s+,KTs+,QTs+,AJo+", "55+,ATs+,KJs+,AJo+"))
        let plan = PostflopPlan(menus: PostflopPlan(spot.start, .quick).menus, iterations: 20)
        let first = try #require(PostflopSolver.run(spot, plan).solution.node([])), second = try #require(PostflopSolver.run(spot, plan).solution.node([]))
        #expect(first.frequency == second.frequency && first.ev == second.ev)
    }

    @Test(.enabled(if: isOptimised)) func itNeverPlaysWhatItCallsAMistake() throws {
        let start = headsUp(pot: 600, stack: 9700, chip: 50, ["Kh", "7c", "2s"])
        let solution = Solver.solve(Spot(start: start, ranges: ranges("22+,A2s+,K5s+,QTs+,J9s+,T8s+,97s+,87s,76s,ATo+,KTo+,QJo", "22+,A2s+,K9s+,QTs+,JTs,AJo+,KQo")), effort: .quick)
        for (path, pot) in [([], 600), ([.raise(to: 200)], 800)] as [([Move], Float)] {
            let node = try #require(solution.node(path))
            for combo in 0..<Combo.count {
                let best = node.ev.map { $0[combo] }.max()!
                #expect(node.moves.indices.allSatisfy { node.frequency[$0][combo] == 0 || node.ev[$0][combo] >= best - 0.0201 * pot })
            }
        }
    }

    /// While the boards are being sorted, while learning, and while an answer is worked out.
    @Test(.enabled(if: isOptimised), arguments: [5, 30, 170, 400, 1000], [2, 9]) func cancellingStopsTheWork(_ milliseconds: Int, _ players: Int) async throws {
        let spot = try crowd(players)
        let task = Task.detached { PostflopSolver.run(spot, PostflopPlan(menus: PostflopPlan(spot.start, .full).menus, iterations: 100_000)) { _ in } }
        try await Task.sleep(for: .milliseconds(milliseconds))
        let start = ContinuousClock.now
        task.cancel()
        let report = await task.value, waited = ContinuousClock.now - start
        print("  \(players) players, cancelled after \(milliseconds) ms, stopped after \(waited)")
        #expect(waited < .milliseconds(200) && report.solution.node([]) == nil)
    }

    @Test(.enabled(if: isOptimised)) func earlyAnswersAreUsable() throws {
        let spot = Spot(start: headsUp(pot: 600, stack: 9700, chip: 50, ["Kh", "9d", "4s"]), ranges: [.full, .full])
        var early: [NodeStrategy?] = []
        _ = Solver.solve(spot) { early.append($0.node([])) }
        #expect(early.count == 2)
        for node in early {
            let node = try #require(node)
            #expect(abs(node.frequency.reduce(0) { $0 + $1[index("AhKd")] } - 1) < 0.001 && node.ev.allSatisfy { $0[index("AhKd")] > 0 })
        }
    }
}
