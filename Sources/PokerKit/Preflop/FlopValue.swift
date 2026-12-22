import Foundation

/// What seeing the flop is worth. A seat wins its raw equity plus `extra` minus the average `extra` of the others,
/// as a share of the pot, so the shares always add up to one pot.
enum FlopValue {
    struct Kind: Hashable {
        /// 0 acts first after the flop.
        let place: Int
        let players: Int
        /// Money behind against the pot, in quarter steps of doubling, so that a few tables cover every tree.
        let depth: Int

        init(place: Int, players: Int, stackToPot: Float) {
            self.place = place
            self.players = players
            depth = Int((log2(max(stackToPot, 0.1)) * 4).rounded())
        }
    }

    /// By `HandClass.index`.
    static func extra(_ kind: Kind) -> [Float] {
        let late = kind.players == 1 ? 0 : Float(kind.place) / Float(kind.players - 1) - 0.5
        return HandClass.all.map { _ in late * 0.12 }
    }
}
