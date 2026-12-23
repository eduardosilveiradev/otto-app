import SwiftUI

/// Otto's face, his name, and one line that's always there: what he's doing, or what's next for you.
/// The line keeps its room whatever it says, so the bar is one height all day.
struct HeaderTitle<Face: View>: View {
    /// Said instead of the line, for something true of the whole thread (the Mac out of reach).
    var status: String? = nil
    /// What Otto is doing, in a few words, while it works: one line, cut at the end.
    var step: String? = nil
    /// The rest of the time: the next thing in your day, or the date, as the clock has it.
    var next: (Date) -> String = { _ in "" }
    @ViewBuilder let face: () -> Face
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.everyMinute) { tl in title(status ?? step ?? next(tl.date)) }
            // Bar text, so it grows only so far (see ChatView's header).
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func title(_ line: String) -> some View {
        VStack(spacing: 4) {
            // The bar's buttons line up with the face, so the lines under it have the bar's whole width.
            face().alignmentGuide(.headerRow) { $0[VerticalAlignment.center] }
            VStack(spacing: 0) {
                Text("Otto").font(size: 16, weight: .semibold, relativeTo: .callout).foregroundStyle(.primary)
                // The same view, re-texted: step to step rolls letter by letter. It says it's working by its ink too,
                // the text colour while something is going on and grey when it's only telling you what's next.
                Text(line).font(size: 13, weight: .medium, relativeTo: .footnote).lineLimit(1)
                    .foregroundStyle(status == nil && step != nil ? Color.primary : Color.quietInk)
                    .contentTransition(still ? .opacity : .numericText())
                    .frame(maxWidth: 300)
                    .animation(still ? .easeOut(duration: 0.2) : .snappy, value: line)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Otto")
        .accessibilityValue(line)
    }
}

extension VerticalAlignment {
    private enum HeaderRow: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    /// The middle of the header's face, which the bar's buttons centre on.
    static let headerRow = VerticalAlignment(HeaderRow.self)
}

extension View {
    /// The title pulled 5pt up the bar, the buttons with it: the face sits right under the island, and under a sheet's top edge.
    func liftedTitle() -> some View { padding(.top, -5) }
}
