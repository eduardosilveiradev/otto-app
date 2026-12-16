import SwiftUI

// What Otto wrote down while answering: money, a memory, a loop, a place, a person,
// a calendar event. Rides the message frame as "recorded", one card each, the same
// shape as the schedule chip. A card's action goes back as a tap, like a button.

struct RecordedCard: Codable, Hashable, Identifiable {
    struct Action: Codable, Hashable { let label: String; let data: String }
    let kind: String; let id: String; let title: String
    let detail: String?; let body: String?; let action: Action?

    var icon: String {
        switch kind {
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
        case "loop": "Open loop"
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
                        .font(size: 15, weight: .semibold, relativeTo: .subheadline).foregroundStyle(.primary).lineLimit(type.isAccessibilitySize ? nil : 2)
                    Text(detailLine ?? card.heading)
                        .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(.secondary)   // tertiary all but vanished on a light chip
            }
            .padding(10)
            .background(Color.chip, in: .rect(cornerRadius: 8, style: .continuous))   // concentric: 14pt in from the bubble's 19
        }
        .buttonStyle(.press)
        .accessibilityLabel("\(card.heading): \(card.title)")
        .sheet(isPresented: $open) {
            NavigationStack {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.title).font(.headline)
                            if let d = detailLine { Text(d).font(.subheadline).foregroundStyle(.secondary) }
                        }
                    }
                    if let b = card.body { Section { Text(b).font(.callout).textSelection(.enabled) } }
                    if let a = card.action {
                        Section {
                            Button(a.label, role: a.data.hasPrefix("forget") || a.data.hasPrefix("undo") ? .destructive : nil) {
                                open = false
                                store.tap(ActionButton(label: a.label, data: a.data), on: message)
                            }
                        }
                    }
                }
                .navigationTitle(card.heading).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { open = false } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
