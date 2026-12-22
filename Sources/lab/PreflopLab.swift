import Foundation
import PokerKit

/// Writes the Swift file with the exact all-in equity between the 169 starting hands, over every board.
func writeEquityTable(to path: String) throws {
    // Boards that differ only by a swap of suits play the same, so one of each kind is enough.
    let suits = (0..<256).map { [$0 & 3, $0 >> 2 & 3, $0 >> 4 & 3, $0 >> 6 & 3] }.filter { Set($0).count == 4 }
    var boards: [(cards: UInt64, copies: Int32)] = []
    let bits = Card.deck.map(\.bit)
    for a in 4..<52 { for b in 3..<a { for c in 2..<b { for d in 1..<c { for e in 0..<d {
        let board = bits[a] | bits[b] | bits[c] | bits[d] | bits[e]
        var images = Set<UInt64>()
        for order in suits {
            let image = (0..<4).reduce(UInt64(0)) { $0 | (board >> UInt64($1 * 16) & 0xFFFF) << UInt64(order[$1] * 16) }
            if image < board { images.removeAll(); break }
            images.insert(image)
        }
        if !images.isEmpty { boards.append((board, Int32(images.count))) }
    } } } } }

    let combos = Combo.all.map { (bits: $0.bits, high: $0.high.index, low: $0.low.index, square: $0.handClass.index) }
    let chunks = 64
    nonisolated(unsafe) var parts = [[Int32]](repeating: [], count: chunks)
    let lock = NSLock(), kinds = boards
    DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
        // Twice the wins plus the ties of row against column.
        var score = [Int32](repeating: 0, count: 169 * 169)
        for i in stride(from: chunk, to: kinds.count, by: chunks) {
            let (board, copies) = kinds[i]
            let hands = combos.filter { $0.bits & board == 0 }.map { (Strength($0.bits | board).value, $0) }.sorted { $0.0 < $1.0 }
            var seen = [Int32](repeating: 0, count: 169), seenWith = [Int32](repeating: 0, count: 52 * 169)
            func add(_ hand: (bits: UInt64, high: Int, low: Int, square: Int)) {
                let (row, high, low) = (hand.square * 169, hand.high * 169, hand.low * 169)
                for c in 0..<169 { score[row + c] &+= copies &* (seen[c] &- seenWith[high + c] &- seenWith[low + c]) }
            }
            var from = 0
            while from < hands.count {
                var to = from
                while to < hands.count, hands[to].0 == hands[from].0 { to += 1 }
                for h in from..<to { add(hands[h].1) }
                for h in from..<to {
                    let hand = hands[h].1
                    seen[hand.square] += 1; seenWith[hand.high * 169 + hand.square] += 1; seenWith[hand.low * 169 + hand.square] += 1
                }
                for h in from..<to { add(hands[h].1); score[hands[h].1.square * 170] += copies }  // it took itself off twice
                from = to
            }
        }
        lock.withLock { parts[chunk] = score }
    }

    var data = Data()
    for a in 0..<169 { for b in a..<169 {
        let ab = parts.reduce(0) { $0 + Double($1[a * 169 + b]) }, ba = parts.reduce(0) { $0 + Double($1[b * 169 + a]) }
        withUnsafeBytes(of: UInt16((ab / (ab + ba) * 60_000).rounded()).littleEndian) { data.append(contentsOf: $0) }
    } }
    let text = "/// Made by `lab equity <file>`: all-in equity of row against column over all 2,598,960 boards, row by row from the\n"
        + "/// diagonal on, as base64 of 16-bit numbers. See `ClassEquity`.\nlet equityText = \"\(data.base64EncodedString())\"\n"
    try text.write(toFile: path, atomically: true, encoding: .utf8)
    print("\(boards.count) kinds of board, \(boards.reduce(0) { $0 + Int($1.copies) }) boards, \(data.count) bytes")
}

/// Prints the study charts for a table where everyone has `stack` big blinds: every first-in range, the big blind's
/// defence against each, and the opener's reply to a 3-bet, with a table of all totals first.
func printCharts(seats: Int, stack: Int) {
    let start = HandState(stacks: [Int](repeating: stack * 100, count: seats), button: 0, smallBlind: 50, bigBlind: 100, chip: 50)
    let clock = ContinuousClock()
    let began = clock.now
    let solution = Solver.solve(Spot(start: start, ranges: [HandRange](repeating: .full, count: seats)))
    print("\(seats) seats, \(stack)bb, no ante, no rake. Solved in \(clock.now - began)")

    func state(_ path: [Move]) -> HandState {
        var state = start
        for move in path { try? state.play(move) }
        return state
    }
    func bbs(_ move: Move) -> String {
        guard case .raise(let to) = move else { return "\(move)" }
        return to == stack * 100 ? "all-in" : "\((Double(to) / 100).formatted())bb"
    }
    func percent(_ x: Double) -> String { String(format: "%5.1f", x * 100) }
    /// How often `range` plays each move here.
    func totals(_ node: NodeStrategy, _ range: [Float]) -> [Double] {
        let all = range.reduce(0, +)
        return node.frequency.map { Double(zip($0, range).reduce(Float(0)) { $0 + $1.0 * $1.1 } / all) }
    }
    func line(_ node: NodeStrategy, _ range: [Float]) -> String {
        zip(node.moves, totals(node, range)).map { "\(bbs($0)) \(percent($1).trimmingCharacters(in: .whitespaces))%" }.joined(separator: ", ")
    }
    func grid(_ title: String, _ node: NodeStrategy, _ range: [Float]) {
        print("\n\(title): \(line(node, range))")
        let shown = node.moves.indices.filter { node.moves[$0] != .fold }
        for row in -1..<13 {
            print(shown.map { m in
                (0..<13).map { column in
                    let square = HandClass(index: max(row, 0) * 13 + column)
                    if row < 0 { return column == 0 ? bbs(node.moves[m]).padding(toLength: 52, withPad: " ", startingAt: 0) : "" }
                    let combo = square.combos[0]
                    if range[combo] < 0.005 { return "   -" }
                    let value = Int((node.frequency[m][combo] * 100).rounded())
                    return String(repeating: " ", count: 4 - (value == 0 ? 1 : "\(value)".count)) + (value == 0 ? "." : "\(value)")
                }.joined()
            }.joined(separator: "   |") + (row < 0 ? "" : "   \(HandClass(index: row * 14).description.prefix(1))"))
        }
    }

    let full = HandRange.full.weights
    var folds: [Move] = [], opens: [(seat: Int, path: [Move], node: NodeStrategy, move: Int)] = []
    while let node = solution.node(folds), node.moves[0] == .fold {
        if let raise = node.moves.firstIndex(where: { if case .raise = $0 { true } else { false } }) {
            opens.append((node.seat, folds + [node.moves[raise]], node, raise))
        }
        folds.append(.fold)
        if state(folds).actor == nil { break }
    }
    print("\nFirst in")
    for open in opens { print("  \(start.position(open.seat).padding(toLength: 6, withPad: " ", startingAt: 0)) \(line(open.node, full))") }
    print("\nAgainst an open, everyone else folding")
    for open in opens {
        var path = open.path
        while let node = solution.node(path) {
            if node.seat == open.seat { break }
            print("  \(start.position(node.seat)) v \(start.position(open.seat)): \(line(node, full))")
            if let raise = node.moves.firstIndex(where: { if case .raise = $0 { true } else { false } }) {
                var reply = path + [node.moves[raise]]
                while let next = solution.node(reply), next.seat != open.seat { reply.append(.fold) }
                if let next = solution.node(reply) { print("      then \(start.position(open.seat)): \(line(next, open.node.frequency[open.move]))") }
            }
            path.append(.fold)
        }
    }
    for open in opens { grid("\(start.position(open.seat)) first in", open.node, full) }
    for open in opens {
        var path = open.path
        while let node = solution.node(path), start.position(node.seat) != "BB" { path.append(.fold) }
        guard let node = solution.node(path) else { continue }
        grid("BB against \(start.position(open.seat))", node, full)
        guard let raise = node.moves.firstIndex(where: { if case .raise = $0 { true } else { false } }),
              let reply = solution.node(path + [node.moves[raise]]) else { continue }
        grid("\(start.position(open.seat)) against the BB 3-bet", reply, open.node.frequency[open.move])
    }
}

/// Times preflop answers the way the app asks for them, and how fast a cancelled one stops. Best and middle of nine runs.
func measurePreflopSpeed() async {
    let clock = ContinuousClock()
    func milliseconds(_ time: Duration) -> Int { Int((time / .milliseconds(1)).rounded()) }
    print("milliseconds, best / middle    full                    quick")
    for seats in [2, 6, 9, 10] {
        let start = HandState(stacks: [Int](repeating: 100_00, count: seats), button: 0, smallBlind: 50, bigBlind: 100, chip: 50)
        for (name, path) in [("first to act", []), ("raise and call", [Move.raise(to: 250), .call])] where path.count < seats {
            let spot = Spot(start: start, ranges: [HandRange](repeating: .full, count: seats), path: path)
            let times = [Effort.full, .quick].map { effort in
                let runs = (0..<9).map { _ in clock.measure { _ = Solver.solve(spot, effort: effort) } }.sorted()
                return "\(milliseconds(runs[0])) / \(milliseconds(runs[4]))".padding(toLength: 24, withPad: " ", startingAt: 0)
            }
            print("\(seats) seats, \(name)".padding(toLength: 31, withPad: " ", startingAt: 0) + times.joined())
        }
        var stops: [Duration] = []
        for wait in [5, 20, 50, 100, 150] {
            let spot = Spot(start: start, ranges: [HandRange](repeating: .full, count: seats))
            let task = Task.detached { _ = Solver.solve(spot) }
            try? await Task.sleep(for: .milliseconds(wait))
            task.cancel()
            stops.append(await clock.measure { await task.value })
        }
        print("  slowest stop after cancelling: \(milliseconds(stops.max()!)) ms")
    }
}
