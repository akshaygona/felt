#if os(macOS)
import AppKit
import PokerKit
import SwiftUI

/// Renders screens to PNG without a simulator: `swift run snapshots <folder> [name filter]`.
@MainActor
public enum Snapshots {
    struct Shot {
        let name: String
        /// Seconds to let animations and background work finish first.
        let wait: Double
        let size: CGSize
        let view: () -> AnyView

        init(_ name: String, wait: Double = 0.3, size: CGSize = CGSize(width: 393, height: 852), _ view: @escaping () -> some View) {
            self.name = name
            self.wait = wait
            self.size = size
            self.view = { AnyView(view()) }
        }
    }

    /// The parts every screen is made of.
    static var kit: [Shot] {
        [Shot("kit-table") {
            var hand = Hand(seats: (1...6).map { Seat(name: "Player \($0)", stack: 100_00) }, button: 3, hero: 0, smallBlind: 50, bigBlind: 1_00)
            hand.cards[0] = [Card("As")!, Card("Td")!]
            for move in [Move.raise(to: 3_00), .fold, .fold, .call, .fold, .call] { try? hand.play(move) }
            try? hand.deal([Card("Ah")!, Card("7c")!, Card("2s")!])
            return VStack {
                TableView(state: hand.state, names: hand.seats.map(\.name), hero: 0, cards: hand.cards).frame(height: 400)
                HStack { ForEach(TableSetup.standard().chips) { ChipView(chip: $0) } }
                RangeGrid(range: HandRange("22+,A2s+,K9s+,QTs+,JTs,ATo+,KQo")!, highlight: HandClass("ATo"))
                HStack { Button("Fold") {}.buttonStyle(BigButton(color: .fold)); Button("Call $3") {}.buttonStyle(BigButton(color: .call)) }
            }.padding()
        }]
    }

    public static func renderAll(to folder: URL, matching filter: String = "") throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.prohibited)
        for shot in kit + play + practice + journey where filter.isEmpty || shot.name.contains(filter) {
            let root = shot.view().frame(width: shot.size.width, height: shot.size.height)
                .background(Color.page).foregroundStyle(Color.ink).tint(.brass).environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: root)
            host.frame = CGRect(origin: .zero, size: shot.size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            RunLoop.main.run(until: .now + shot.wait)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(shot.size.width * 2), pixelsHigh: Int(shot.size.height * 2),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
            bitmap.size = shot.size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: folder.appending(path: shot.name + ".png"))
            print("wrote \(shot.name).png")
        }
    }
}
#endif
