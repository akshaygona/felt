import Foundation
import PokerKit

/// Plays ordinary hands at the speed a person taps, asking exactly like the Play tab does, and prints how long each
/// answer takes: `lab pace [seconds between taps]`.
func measurePace(tap: Double) async throws {
    // Script: f fold, k check, c call, r300 raise to $3, or board cards. The hero is seat 0 and the blinds are $0.50/$1.
    let hands: [(name: String, hole: String, players: Int, button: Int, script: String)] = [
        ("Button open, called by the big blind", "As Kd", 6, 0, "f,f,f,r250,f,c,Kh 7c 2s,k,r350,c,9d,k,r900,c,3h,k,k"),
        ("Big blind against a button raise", "9s 8s", 6, 4, "f,f,f,r250,f,c,Ts 7h 2s,k,r400,c,Kd,k,k,3c,r600,c"),
        ("Three players see the flop", "Jh Jd", 6, 3, "r300,c,f,f,f,c,Tc 6d 3s,k,r600,c,c,2h,k,r1800,f,c,Qs,k,k"),
        ("Three-bet pot out of position", "Qs Qh", 6, 5, "f,f,f,r250,r1150,f,c,Jc 8d 4s,r800,c,2c,r2200,c,9h,k,k"),
        ("Nine players, three limpers", "As Qs", 9, 0, "c,f,c,f,f,c,r700,f,f,c,f,c,Qd 8c 4h,k,k,r1400,c,f,2s,k,r3500,f"),
        ("Heads-up", "Ad 5d", 2, 0, "r250,c,Qd 8d 3c,k,r350,c,5c,k,k,Kh,r700,c"),
    ]
    let clock = ContinuousClock()
    for item in hands {
        print("\n\(item.name): \(item.hole)")
        var hand = Hand(seats: (0..<item.players).map { Seat(name: "P\($0)", stack: 100_00) }, button: item.button, hero: 0,
                        smallBlind: 50, bigBlind: 100, chip: 50)
        hand.cards[0] = item.hole.split(separator: " ").map { Card($0)! }
        let advisor = Advisor()
        for step in item.script.split(separator: ",") {
            let now = hand
            if now.state.actor == now.hero {
                let start = clock.now
                var first: (seconds: Duration, move: Move)?, last: Advice?, count = 0
                for await advice in advisor.advice(for: now) {
                    first = first ?? (clock.now - start, advice.best.move)
                    (last, count) = (advice, count + 1)
                }
                let total = clock.now - start
                if let first, let last {
                    let same = first.move == last.best.move ? "" : "   (first said \(now.state.describe(first.move)))"
                    print(String(format: "  %-8@ first %5.2fs  final %5.2fs  %d answers  %@ %.0f%%", now.state.street.name as NSString, seconds(first.seconds),
                                 seconds(total), count, now.state.describe(last.best.move) as NSString, last.best.frequency * 100) + same)
                } else { print("  \(now.state.street.name): NO ANSWER") }
                try await Task.sleep(for: .seconds(tap))
            } else {
                let work = Task { await advisor.strategy(for: now) }
                try await Task.sleep(for: .seconds(tap))
                work.cancel()
            }
            switch step.first! {
            case "f": try hand.play(.fold)
            case "k": try hand.play(.check)
            case "c": try hand.play(.call)
            case "r": try hand.play(.raise(to: Int(step.dropFirst())!))
            default: try hand.deal(step.split(separator: " ").map { Card($0)! })
            }
        }
    }
}

private func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }
