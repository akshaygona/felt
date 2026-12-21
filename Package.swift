// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Felt",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "FeltUI", targets: ["FeltUI"])],
    targets: [
        // Cards, betting rules, solvers and practice logic. No UI.
        .target(name: "PokerKit"),
        // Every screen, in SwiftUI. Also compiles for macOS so it can be tested without Xcode.
        .target(name: "FeltUI", dependencies: ["PokerKit"]),
        // Offline tool: solver benchmarks, and the tables that ship inside PokerKit.
        .executableTarget(name: "lab", dependencies: ["PokerKit"]),
        // Renders every screen to PNG: `swift run snapshots <folder>`.
        .executableTarget(name: "snapshots", dependencies: ["FeltUI"]),
        .testTarget(name: "PokerKitTests", dependencies: ["PokerKit"], resources: [.copy("Golden")]),
        .testTarget(name: "FeltUITests", dependencies: ["FeltUI"]),
    ]
)
