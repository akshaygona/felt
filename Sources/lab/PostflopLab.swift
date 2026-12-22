import Darwin
import Foundation
import os
import PokerKit

private let wide = HandRange("22+,A2s+,K5s+,Q8s+,J8s+,T8s+,97s+,86s+,75s+,64s+,54s,A8o+,KTo+,QTo+,JTo")!
private let tight = HandRange("77+,A9s+,KTs+,QJs,AJo+,KQo")!
private let threeBet = HandRange("99+,ATs+,KQs,A5s,A4s,AJo+,KQo")!
private let call = HandRange("22+,ATs+,KTs+,QTs+,J9s+,T8s+,97s+,87s,76s,65s,AJo+,KQo")!

/// Everyone calls one raise to `open` before the flop, and any earlier rounds are checked through.
private func spot(stack: Int, open: Int, _ board: [Card], _ ranges: [HandRange]) -> Spot {
    var start = HandState(stacks: ranges.map { _ in stack }, button: 0, smallBlind: 50, bigBlind: 100, chip: 50)
    try! start.play(.raise(to: open))
    while start.actor != nil { try! start.play(.call) }
    try! start.deal(Array(board.prefix(3)))
    for card in board.dropFirst(3) {
        while start.actor != nil { try! start.play(.check) }
        try! start.deal([card])
    }
    return Spot(start: start, ranges: ranges)
}

/// `lab bench`: time, work, memory and what a perfect opponent could still win, for one spot of every kind.
func benchPostflop() {
    let spots: [(name: String, spot: Spot)] = [
        ("River, 2 players", "Kh 9d 4s 2c Jd", 100_00, 3_00, [wide, call]),
        ("Turn, 2 players", "Kh 9d 4s 2c", 100_00, 3_00, [wide, call]),
        ("Flop, 2 players", "Kh 9d 4s", 100_00, 3_00, [wide, call]),
        ("Flop, 3-bet pot", "As 7h 2d", 100_00, 10_00, [threeBet, call]),
        ("Flop, any two cards", "7h 6h 5c", 100_00, 3_00, [.full, .full]),
        ("Flop, 3 players", "Kh 9d 4s", 100_00, 3_00, [wide, call, tight]),
        ("Flop, 4 players", "Kh 9d 4s", 100_00, 3_00, [wide, call, tight, wide]),
        ("Flop, 6 players", "Kh 9d 4s", 100_00, 3_00, [wide, call, tight, wide, call, tight]),
        ("Flop, 9 players", "Kh 9d 4s", 100_00, 3_00, [HandRange](repeating: wide, count: 9)),
    ].map { ($0.0, lab.spot(stack: $0.2, open: $0.3, $0.1.split(separator: " ").map { Card($0)! }, $0.4)) }
    print("                       quick      MB |  first   final      MB  iterations  gap, % of pot")
    for (name, spot) in spots {
        func measure(_ effort: Effort) -> (first: Double, final: Double, megabytes: Double) {
            let clock = Date()
            var first: Double?, final = 0.0
            let peak = peakMemory {
                _ = Solver.solve(spot, effort: effort) { _ in first = first ?? Date().timeIntervalSince(clock) }
                final = Date().timeIntervalSince(clock)
            }
            return (first ?? final, final, peak)
        }
        let quick = measure(.quick), full = measure(.full)
        var plan = PostflopPlan(spot.start, .full)
        plan.measure = true
        let report = PostflopSolver.run(spot, plan)
        print(name.padding(toLength: 21, withPad: " ", startingAt: 0)
            + String(format: "%5.2f s  %6.0f | %5.2f s %5.2f s  %6.0f  %10d  %13.2f", quick.final, quick.megabytes, full.first, full.final, full.megabytes,
                     report.iterations, 100 * report.gap!))
    }
    judgeFirstAnswers()
}

/// Twenty random flops: what the favourite move of the first answer gives up when the final answer is the judge, averaged over
/// every hand in the range at the first four decisions. The final answer's own favourites show how much of that is noise.
private func judgeFirstAnswers() {
    var seed: UInt64 = 1
    func pick<T>(_ list: [T]) -> T {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return list[Int(seed >> 33) % list.count]
    }
    var early = 0.0, late = 0.0, waited = 0.0, worst = 0.0
    for _ in 0..<20 {
        var board: Set<Card> = []
        while board.count < 3 { board.insert(pick(Card.deck)) }
        let (stack, open, ranges) = pick([(100_00, 3_00, [wide, call]), (100_00, 10_00, [threeBet, call]), (50_00, 3_00, [wide, tight]), (200_00, 3_00, [wide, wide])])
        let spot = lab.spot(stack: stack, open: open, Array(board), ranges), clock = Date()
        var first: RoundSolution?
        let final = Solver.solve(spot) { solution in
            if first == nil { (first, waited) = (solution, waited + Date().timeIntervalSince(clock) / 20) }
        }
        let bet = final.node([])!.moves[1], reply = final.node([.check])!.moves[1]
        var losses = (early: 0.0, late: 0.0)
        for path in [[], [.check], [bet], [.check, reply]] {
            let judge = final.node(path)!, weights = spot.ranges[judge.seat].weights
            func loss(_ node: NodeStrategy) -> Double {
                var sum = 0.0, total = 0.0
                for c in 0..<Combo.count where weights[c] > 0 && Combo.all[c].bits & spot.start.board.reduce(0, { $0 | $1.bit }) == 0 {
                    let favourite = node.moves.indices.max { node.frequency[$0][c] < node.frequency[$1][c] }!
                    sum += Double(weights[c] * (judge.ev.map { $0[c] }.max()! - judge.ev[favourite][c]))
                    total += Double(weights[c])
                }
                return 100 * sum / total / Double(spot.start.pot)
            }
            losses.early += loss(first!.node(path)!) / 4
            losses.late += loss(judge) / 4
        }
        early += losses.early / 20
        late += losses.late / 20
        worst = max(worst, losses.early)
    }
    print(String(format: "\nFirst answers on 20 random flops, after %.2f s on average: the favourite move gives up %.2f%% of the pot (worst flop %.2f%%). "
        + "The final answer's own favourites: %.2f%%.", waited, early, worst, late))
}

/// The most megabytes this process held while `work` ran, looking every 2 ms.
private func peakMemory(during work: () -> Void) -> Double {
    let most = OSAllocatedUnfairLock(initialState: UInt64(0))
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
    timer.schedule(deadline: .now(), repeating: .milliseconds(2))
    timer.setEventHandler {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        let now = usage.ri_phys_footprint
        most.withLock { $0 = max($0, now) }
    }
    timer.resume()
    work()
    timer.cancel()
    return Double(most.withLock { $0 }) / 1e6
}
