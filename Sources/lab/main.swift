import PokerKit

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "equity" where arguments.count == 2: try writeEquityTable(to: arguments[1])
case "charts" where arguments.count == 3: printCharts(seats: Int(arguments[1])!, stack: Int(arguments[2])!)
case "speed": await measurePreflopSpeed()
default: print("usage: lab equity <file> | lab charts <seats> <big blinds> | lab speed")
}
