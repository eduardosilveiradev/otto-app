import SwiftUI

/// Otto's face over the glass name capsule: the thread's top bar.
struct HeaderTitle<Face: View>: View {
    /// A line under the name, for something true of the whole thread (the Mac out of reach).
    var status: String? = nil
    /// What Otto is doing, in a few words: in the name's place while it works, one line, cut at the end.
    var step: String? = nil
    @ViewBuilder let face: () -> Face
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: -6) {
            VStack(spacing: -6) {
                face()
                HStack(spacing: 4) {
                    // The same view, re-texted: name to step and step to step roll letter by letter, as the step
                    // line in the thinking bubble did. One line at the name's size, so the bar never changes height.
                    Text(step ?? "Otto").font(size: 15, weight: .semibold, relativeTo: .subheadline).lineLimit(1)
                        .foregroundStyle(step == nil ? .primary : .secondary)
                        .contentTransition(still ? .opacity : .numericText())
                        .accessibilityLabel("Otto")
                        .accessibilityValue(step ?? "")
                    Image(systemName: "chevron.right").font(size: 11, weight: .semibold, relativeTo: .caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                .frame(maxWidth: 240)
                .animation(still ? .easeOut(duration: 0.2) : .snappy, value: step)
            }
            // The bar's buttons line up with the face and name, so a status line doesn't drag them down.
            .alignmentGuide(.headerRow) { $0[VerticalAlignment.center] }
            if let status { HeaderStatus(text: status) }
        }
        // Bar text, so it grows only so far (see ChatView's header).
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension VerticalAlignment {
    private enum HeaderRow: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    /// The header's face-and-name row, which the bar's buttons center on.
    static let headerRow = VerticalAlignment(HeaderRow.self)
}

extension View {
    /// The title pulled 7pt up the bar. The buttons stay at the middle of what's left, where
    /// they've always been, with or without a status line under the name.
    func liftedTitle() -> some View {
        padding(.top, -7).alignmentGuide(.headerRow) { $0[.headerRow] + 3.5 }
    }
}

/// The line under a header's name: small, quiet, one line, and in the header button's spoken name.
struct HeaderStatus: View {
    let text: String
    var body: some View {
        Text(text).font(size: 12, weight: .medium, relativeTo: .caption).foregroundStyle(.secondary)
            .lineLimit(1).padding(.top, 10)
            .transition(.opacity)
    }
}
