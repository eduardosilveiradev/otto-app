import SwiftUI

// What Otto wrote down while answering: money, a memory, a loop, a place, a person,
// a calendar event. Rides the message frame as "recorded", one card each, the same
// shape as the schedule chip. A card's action goes back as a tap, like a button.

struct RecordedCard: Codable, Hashable, Identifiable {
    struct Action: Codable, Hashable { let label: String; let data: String }
    let kind: String; let id: String; let title: String
    let detail: String?; let body: String?; let action: Action?
    /// The label of its action once used, on any device (`Message.use`, and /app/history).
    var done: String? = nil

    /// Where a finished card stands, nil while there's still something to do with it. Forgetting and undoing are Otto's
    /// to carry out after the tap, so the card says they were asked for, not that they happened.
    var outcome: String? {
        guard let done else { return kind == "loop" && action == nil && detail == "Done" ? detail : nil }   // closed as it was written down
        return destructive ? (action?.data.hasPrefix("forget") == true ? "Asked to forget" : "Asked to undo") : done
    }
    var destructive: Bool { action.map { $0.data.hasPrefix("forget") || $0.data.hasPrefix("undo") } ?? false }

    var icon: String {
        if outcome != nil { return "checkmark" }
        return switch kind {
        case "money": "creditcard"
        case "memory": "brain"
        case "loop": "circle.dashed"
        case "place": "mappin"
        case "person": "person"
        default: detail == "Calendar" ? "calendar" : "checkmark"
        }
    }
    var heading: String {
        switch kind {
        case "money": "Spending"
        case "memory": "Memory"
        case "loop": outcome == nil ? "Open loop" : "Closed loop"
        case "place": "Place"
        case "person": "Person"
        default: detail == "Calendar" ? "Calendar" : "Added"
        }
    }
}

/// Sits inside Otto's bubble under the text; tap for the rest and its one action.
struct RecordedChip: View {
    let card: RecordedCard
    let message: Message.ID
    /// The server's detail in the app's style: bare days as "Sat, Nov 7", sentence case ("Eating out · …").
    private var detailLine: String? {
        guard let d = card.detail?.replacing(/\d{4}-\d{2}-\d{2}/, with: { day(String($0.output)) }) else { return nil }
        return d.prefix(1).uppercased() + d.dropFirst()
    }
    @State private var open = false
    @Environment(OttoStore.self) private var store
    /// At accessibility sizes the lines run on: capped, larger text bought less of the words and more ellipses.
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 10) {
                GlyphDisc(symbol: card.icon)
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.title.replacingOccurrences(of: "-", with: "\u{2011}"))   // "E-MOTION" breaks at a space, not its hyphen
                        .font(size: 15, weight: .semibold, relativeTo: .subheadline)
                        .strikethrough(card.kind == "loop" && card.outcome != nil)   // as in the Loops list
                        .foregroundStyle(card.outcome == nil ? Color.primary : Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 2)
                    Text(card.outcome ?? detailLine ?? card.heading)
                        .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(Color.chip, in: .rect(cornerRadius: 8, style: .continuous))   // concentric: 14pt in from the bubble's 19
        }
        .buttonStyle(.press)
        .accessibilityLabel("\(card.heading): \(card.title)")
        .accessibilityValue(card.outcome ?? "")
        #if DEBUG
        // `-openRecorded <id>`: that card's sheet up from the start.
        .onAppear { if UserDefaults.standard.string(forKey: "openRecorded") == card.id { open = true } }
        #endif
        .sheet(isPresented: $open) {
            NavigationStack {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.title).font(.headline)
                            if let d = detailLine, card.outcome == nil || (d != card.outcome && d != "Open") { Text(d).font(.subheadline).foregroundStyle(Color.quietInk) }
                            if let o = card.outcome {
                                HStack(spacing: 5) { Image(systemName: "checkmark").imageScale(.small).accessibilityHidden(true); Text(o) }
                                    .font(.subheadline).foregroundStyle(Color.quietInk)
                            }
                        }
                    }
                    if let b = card.body { Section { Text(b).font(.callout).textSelection(.enabled) } }
                }
                .navigationTitle(card.heading).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { open = false }.tint(.primary) }   // not the bubble's blue
                }
                // The half-height sheet is glass, with no colour for a bar to fade the text into, so the text fades itself
                // (as the contact card's does at the top): gone by the button, whole again 20pt above it.
                .mask {
                    GeometryReader { g in
                        VStack(spacing: 0) {
                            Color.black
                            if pending != nil {
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 20)
                                Color.clear.frame(height: g.safeAreaInsets.bottom)
                            }
                        }
                        .ignoresSafeArea()
                    }
                }
                // Always in reach: a loop's title is all of what you said, and the button used to come after the last of it.
                .safeAreaBar(edge: .bottom) {
                    if let a = pending { actionButton(a).controlSize(.large).padding(.horizontal, 16).padding(.vertical, 12) }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    /// The action, while it's still there to use.
    private var pending: RecordedCard.Action? { card.outcome == nil ? card.action : nil }

    @ViewBuilder private func actionButton(_ a: RecordedCard.Action) -> some View {
        let button = Button(role: card.destructive ? .destructive : nil) {
            open = false
            store.tap(ActionButton(label: a.label, data: a.data), on: message, card: card.id)
        } label: { Text(a.label).frame(maxWidth: .infinity) }
        // Blue commits; forgetting and undoing stay quieter than that. Its colours are said here: a sheet takes the bubble's.
        if card.destructive { button.quietButton(ink: .redInk) } else { button.buttonStyle(.borderedProminent).tint(.blue).foregroundStyle(.white) }
    }
}
