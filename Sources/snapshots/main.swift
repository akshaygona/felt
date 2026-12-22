import FeltUI
import Foundation

let arguments = CommandLine.arguments.dropFirst()
#if os(macOS)
try MainActor.assumeIsolated {
    if arguments.first == "icon" {
        try Snapshots.renderIcon(to: URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset/icon.png"))
    } else {
        try Snapshots.renderAll(to: URL(fileURLWithPath: arguments.first ?? "docs/screenshots"), matching: arguments.dropFirst().first ?? "")
    }
}
#endif
