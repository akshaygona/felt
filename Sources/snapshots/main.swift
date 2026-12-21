import FeltUI
import Foundation

let arguments = CommandLine.arguments.dropFirst()
#if os(macOS)
try MainActor.assumeIsolated {
    try Snapshots.renderAll(to: URL(fileURLWithPath: arguments.first ?? "docs/screenshots"), matching: arguments.dropFirst().first ?? "")
}
#endif
