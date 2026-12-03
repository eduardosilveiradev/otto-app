import SwiftUI

/// The thread header's way into the conversations drawer: three lines stepping shorter, left-aligned,
/// with more air between them than `line.3.horizontal`. Sized for the header's 18 pt glyphs and fixed like
/// them; the stroke matches their medium weight and goes to bold with Bold Text, as the symbols do.
struct MenuGlyph: View {
    @Environment(\.legibilityWeight) private var legibility

    var body: some View {
        Lines()
            .stroke(style: StrokeStyle(lineWidth: legibility == .bold ? 2 : 1.5, lineCap: .round))
            // Centre to centre: 15.5 × 12 pt, so 17 / 14 / 8 pt long with the caps, 6 pt apart.
            .frame(width: 15.5, height: 12)
            // The weight sits to the left of the box; half a point brings it to the circle's middle.
            .offset(x: 0.5)
    }

    private struct Lines: Shape {
        func path(in r: CGRect) -> Path {
            Path { p in
                for (i, length) in [15.5, 12.5, 6.5].enumerated() {
                    let y = r.minY + r.height * CGFloat(i) / 2
                    p.move(to: CGPoint(x: r.minX, y: y))
                    p.addLine(to: CGPoint(x: r.minX + r.width * length / 15.5, y: y))
                }
            }
        }
    }
}
