import Darwin
import Foundation
import os
import PokerKit

/// `lab bench`: time, work, memory and what a perfect opponent could still win, for one spot of every kind.
func benchPostflop() {
    let wide = "22+,A2s+,K5s+,Q8s+,J8s+,T8s+,97s+,86s+,75s+,64s+,54s,A8o+,KTo+,QTo+,JTo", tight = "77+,A9s+,KTs+,QJs,AJo+,KQo"
    let threeBet = "99+,ATs+,KQs,A5s,A4s,AJo+,KQo", call = "22+,ATs+,KTs+,QTs+,J9s+,T8s+,97s+,87s,76s,65s,AJo+,KQo"
    let spots: [(name: String, stack: Int, open: Int, board: String, ranges: [String])] = [
        ("River, 2 players", 100_00, 3_00, "Kh 9d 4s 2c Jd", [wide, call]),
        ("Turn, 2 players", 100_00, 3_00, "Kh 9d 4s 2c", [wide, call]),
        ("Flop, 2 players", 100_00, 3_00, "Kh 9d 4s", [wide, call]),
        ("Flop, one suit", 100_00, 3_00, "Qh Jh 9h", [wide, call]),
        ("Flop, 3-bet pot", 100_00, 10_00, "As 7h 2d", [threeBet, call]),
        ("Flop, 300 blinds deep", 300_00, 3_00, "7h 6h 5c", [wide, wide]),
        ("Flop, 3 players", 100_00, 3_00, "Kh 9d 4s", [wide, call, tight]),
        ("Turn, 3 players", 100_00, 3_00, "Kh 9d 4s 2c", [wide, call, tight]),
        ("Flop, 4 players", 100_00, 3_00, "Kh 9d 4s", [wide, call, tight, wide]),
        ("Flop, 6 players", 100_00, 3_00, "Kh 9d 4s", [wide, call, tight, wide, call, tight]),
        ("Flop, 10 players", 100_00, 3_00, "Kh 9d 4s", [String](repeating: wide, count: 10)),
    ]
    print("                       quick |   first   final  iterations  gap, % of pot  peak MB")
    for spot in spots {
        // Everyone calls one raise before the flop, and any earlier rounds are checked through.
        var start = HandState(stacks: spot.ranges.map { _ in spot.stack }, button: 0, smallBlind: 50, bigBlind: 100, chip: 50)
        try! start.play(.raise(to: spot.open))
        while start.actor != nil { try! start.play(.call) }
        let cards = spot.board.split(separator: " ").map { Card($0)! }
        try! start.deal(Array(cards.prefix(3)))
        for card in cards.dropFirst(3) {
            while start.actor != nil { try! start.play(.check) }
            try! start.deal([card])
        }
        let question = Spot(start: start, ranges: spot.ranges.map { HandRange($0)! })
        func time(_ work: () -> Void) -> Double {
            let clock = Date()
            work()
            return Date().timeIntervalSince(clock)
        }
        let quick = time { _ = Solver.solve(question, effort: .quick) }
        let clock = Date()
        var first: Double?, full = 0.0
        let peak = peakMemory { full = time { _ = Solver.solve(question) { _ in first = first ?? Date().timeIntervalSince(clock) } } }
        var plan = PostflopPlan(start, .full)
        plan.measure = true
        let report = PostflopSolver.run(question, plan)
        print(spot.name.padding(toLength: 22, withPad: " ", startingAt: 0)
            + String(format: "%5.2f s | %5.2f s %5.2f s  %10d  %13.2f  %7.0f", quick, first ?? full, full, report.iterations, 100 * report.gap!, peak))
    }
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
