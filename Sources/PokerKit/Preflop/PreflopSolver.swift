enum PreflopSolver {
    // Placeholder until the preflop worker delivers: every legal move equally often.
    static func solve(_ spot: Spot, effort: Effort) -> RoundSolution { placeholder(spot) }
}

func placeholder(_ spot: Spot) -> RoundSolution {
    RoundSolution(isEstimate: spot.start.alive.count > 2) { path in
        var state = spot.start
        for move in path { guard (try? state.play(move)) != nil else { return nil } }
        guard let seat = state.actor else { return nil }
        var moves: [Move] = state.toCall(seat) > 0 ? [.fold, .call] : [.check]
        if let range = state.raiseRange(seat) {
            let half = state.toMatch + (state.pot + state.toCall(seat)) / 2
            let size = min(max(half, range.lowerBound), range.upperBound)
            moves.append(.raise(to: size))
            if size < range.upperBound { moves.append(.raise(to: range.upperBound)) }
        }
        let even = [Float](repeating: 1 / Float(moves.count), count: Combo.count)
        let ev = moves.indices.map { m in Combo.all.map { Float($0.high.index * m) } }
        return NodeStrategy(seat: seat, moves: moves, frequency: moves.map { _ in even }, ev: ev)
    }
}
