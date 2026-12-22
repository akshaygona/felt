import PokerKit

switch CommandLine.arguments.dropFirst().first {
case "pace": try await measurePace(tap: CommandLine.arguments.dropFirst(2).first.flatMap(Double.init) ?? 0.6)
case "bench": benchPostflop()
default: print("lab pace [seconds between taps]\nlab bench")
}
