#if os(macOS)
import AppKit
import SwiftUI

/// The app icon: a poker chip lying on the table cloth. Laid out for 1024×1024.
struct AppIcon: View {
    var body: some View {
        let slot = 2 * Double.pi * 420 / 8
        ZStack {
            Color.baize
            Circle().fill(Color(0x0F3125)).padding(40).shadow(color: .black.opacity(0.4), radius: 26, y: 14)
            // Eight brass spots around the rim.
            Circle().inset(by: 92).stroke(Color.brass, style: StrokeStyle(lineWidth: 104, dash: [slot * 0.46, slot * 0.54], dashPhase: slot * 0.23))
            Circle().fill(Color(0x1D6B50)).padding(144)
            Spade().fill(Color.paper).frame(width: 520, height: 558).offset(y: -8)
        }
        .frame(width: 1024, height: 1024)
    }
}

private struct Spade: Shape {
    func path(in box: CGRect) -> Path {
        var path = Path()
        for side in [1.0, -1.0] {
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: box.midX + side * x * box.width / 2, y: box.minY + y * box.height) }
            path.move(to: at(0, 0))
            path.addCurve(to: at(1, 0.57), control1: at(0.2, 0.2), control2: at(1, 0.34))
            path.addCurve(to: at(0.52, 0.81), control1: at(1, 0.71), control2: at(0.78, 0.81))
            path.addCurve(to: at(0.1, 0.7), control1: at(0.34, 0.81), control2: at(0.18, 0.77))
            path.addCurve(to: at(0.4, 1), control1: at(0.12, 0.84), control2: at(0.22, 0.95))
            path.addLine(to: at(0, 1))
        }
        return path
    }
}

extension Snapshots {
    /// Writes the icon without an alpha channel, which the App Store requires.
    public static func renderIcon(to file: URL) throws {
        let renderer = ImageRenderer(content: AppIcon())
        renderer.isOpaque = true
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: file)
        print("wrote \(file.lastPathComponent), \(image.width)×\(image.height)")
    }
}
#endif
