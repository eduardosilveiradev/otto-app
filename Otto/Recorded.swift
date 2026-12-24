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
    @State private var open = false
    /// At accessibility sizes the lines run on: capped, larger text bought less of the words and more ellipses.
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 12) {
                GlyphTile(symbol: card.icon, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.titleLine.replacingOccurrences(of: "-", with: "\u{2011}"))   // "E-MOTION" breaks at a space, not its hyphen
                        .font(size: 15, weight: .semibold, relativeTo: .subheadline)
                        .strikethrough(card.kind == "loop" && card.outcome != nil)   // as in the Loops list
                        .foregroundStyle(card.outcome == nil ? Color.primary : Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 2)
                    Text(card.outcome ?? card.detailLine ?? card.heading)
                        .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(Color.faintInk)
            }
            .chipBox()
        }
        .buttonStyle(.press)
        .accessibilityLabel("\(card.heading): \(card.title)")
        .accessibilityValue(card.outcome ?? "")
        #if DEBUG
        // `-openRecorded <id>`: that card's sheet up from the start.
        .onAppear { if UserDefaults.standard.string(forKey: "openRecorded") == card.id { open = true } }
        #endif
        .sheet(isPresented: $open) {
            RecordedSheet(cards: [card], message: message)
        }
    }
}

/// What Otto wrote down, in full, with the one thing to do about it. Several from one message are a panel each.
struct RecordedSheet: View {
    let cards: [RecordedCard]
    let message: Message.ID
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let one = cards.count == 1 ? cards.first : nil
        NavigationStack {
            PageScroll(spacing: 16) {
                if let one {
                    if one.isNote { note(one) } else { row(one) }
                } else {
                    ForEach(cards) { c in
                        VStack(alignment: .leading, spacing: 12) {
                            CardHead(symbol: c.noteIcon, title: c.noteTitle, line: c.noteOutcome ?? c.noteDue.map { "Due \($0)" })
                            if let b = c.noteBody { Text(b).font(size: 16, relativeTo: .callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                            if let a = pending(c) { action(a, of: c).font(size: 15, weight: .medium, relativeTo: .subheadline) }
                        }
                        .panelBox()
                    }
                }
            }
            .font(size: 17, relativeTo: .body)
            .navigationTitle(one.map { $0.isNote ? $0.noteTitle : $0.heading } ?? "Written down").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary) }   // not the bubble's ink
            }
            // Always in reach: a loop's note is all of what you said, and the button used to come after the last of it.
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom) {
                if let one, let a = pending(one) {
                    action(a, of: one, solid: !one.destructive).font(.headline).controlSize(.large).padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
        .readingSheet()
        .presentationDragIndicator(.visible)
    }

    /// A note is its own words; the bar over them says what was done with them.
    @ViewBuilder private func note(_ c: RecordedCard) -> some View {
        if let o = c.noteOutcome { settled(o) } else if let d = c.noteDue { Text("Due \(d)").foregroundStyle(Color.quietInk) }
        Text(c.noteBody ?? c.noteTitle).font(size: 20, relativeTo: .title3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func row(_ c: RecordedCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(c.titleLine).font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).accessibilityAddTraits(.isHeader)
            if let d = c.detailLine, c.outcome == nil || (d != c.outcome && d != "Open") { Text(d).foregroundStyle(Color.quietInk) }
            if let o = c.outcome { settled(o) }
        }
        .fixedSize(horizontal: false, vertical: true)
        if let b = c.body { Text(b).textSelection(.enabled) }
    }

    private func settled(_ words: String) -> some View {
        HStack(spacing: 6) { Image(systemName: "checkmark").imageScale(.small).accessibilityHidden(true); Text(words) }.foregroundStyle(Color.greenInk)
    }

    /// The action, while it's still there to use.
    private func pending(_ c: RecordedCard) -> RecordedCard.Action? { c.outcome == nil ? c.action : nil }

    @ViewBuilder private func action(_ a: RecordedCard.Action, of c: RecordedCard, solid: Bool = false) -> some View {
        let button = Button(role: c.destructive ? .destructive : nil) {
            dismiss()
            store.tap(ActionButton(label: a.label, data: a.data), on: message, card: c.id)
        } label: { Text(a.label).frame(maxWidth: solid || cards.count == 1 ? .infinity : nil) }
        // The solid one commits; forgetting and undoing stay quieter than that.
        if solid { button.mainButton() } else { button.quietButton(ink: c.destructive ? .redInk : .primary) }
    }
}

/// What Otto wrote down while answering, in one quiet line under the message; pressed, the whole of it.
struct NotesLine: View {
    let notes: [RecordedCard]
    let message: Message.ID
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: notes[0].noteIcon).font(size: 12, weight: .medium, relativeTo: .footnote)
                Text(RecordedCard.line(notes)).multilineTextAlignment(.leading)
            }
            .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
            .padding(.leading, Bubble.h).padding(.vertical, 2)
            .hitSlop()
        }
        .buttonStyle(.press)
        .accessibilityHint(notes.count == 1 ? "Shows the note" : "Shows the notes")
        #if DEBUG
        // `-openRecorded <id>`: that note's sheet up from the start.
        .onAppear { if let id = UserDefaults.standard.string(forKey: "openRecorded"), notes.contains(where: { $0.id == id }) { open = true } }
        #endif
        .sheet(isPresented: $open) { RecordedSheet(cards: notes, message: message) }
    }
}

// MARK: - Notes

/// What Otto wrote down while answering, as one short line under the message: a loop, a memory, a link, a change. Money,
/// people and places keep their rows in the bubble.
extension RecordedCard {
    /// The server's detail in the app's style: bare days as "Sat, Nov 7", sentence case ("Eating out, …").
    var detailLine: String? {
        guard let d = detail?.replacing(/\d{4}-\d{2}-\d{2}/, with: { day(String($0.output)) }) else { return nil }
        return (d.prefix(1).uppercased() + d.dropFirst()).replacing(" · ", with: ", ")
    }
    /// The server's "€49.80 · Linden Café", as the rest of the app would write it.
    var titleLine: String { title.replacing(" · ", with: ", ") }

    var isNote: Bool { !["money", "person", "place"].contains(kind) }
    /// The server's own short titles. Any other title is an older row's, with the whole note in it.
    private static let short: Set<String> = ["Opened a loop", "Closed a loop", "Updated a loop", "Saved a memory", "Updated a memory",
                                             "Saved a link", "Saved for later", "Made a change", "Added to your calendar"]
    private var isShort: Bool { Self.short.contains(title) }

    /// What was done, in a few words.
    var noteTitle: String {
        if outcome != nil {
            if kind == "loop" { return "Closed a loop" }
            return outcome == "Asked to forget" ? "Asked to forget a memory" : outcome == "Asked to undo" ? "Asked to undo a change" : title
        }
        if isShort { return title }
        switch kind {
        case "loop": return "Opened a loop"
        case "saved": return hasLink ? "Saved a link" : "Saved for later"
        case "write": return detail == "Calendar" ? "Added to your calendar" : "Made a change"
        default: return detail == "Saved" ? (hasLink ? "Saved a link" : "Saved for later") : "Saved a memory"
        }
    }
    /// What became of it, unless the title already says so.
    var noteOutcome: String? { noteTitle == title ? outcome : nil }
    private var hasLink: Bool { "\(title) \(body ?? "")".contains(#/https?:///#) }
    /// The whole note: the body, or for an older row the title it was all put into.
    var noteBody: String? { isShort ? body : [title, body].compactMap { $0 }.joined(separator: "\n\n") }
    /// A loop's day, the one detail a note still has.
    var noteDue: String? {
        guard kind == "loop", outcome == nil, let d = detail?.firstMatch(of: /\d{4}-\d{2}-\d{2}/) else { return nil }
        return day(String(d.output))
    }
    var noteIcon: String {
        if outcome != nil { return kind == "loop" ? "checkmark.circle" : "arrow.uturn.backward" }
        switch noteTitle {
        case "Closed a loop": return "checkmark.circle"
        case "Opened a loop", "Updated a loop": return "circle.dashed"
        case "Saved a link": return "link"
        case "Saved for later": return "bookmark"
        case "Added to your calendar": return "calendar"
        case "Made a change": return "pencil"
        default: return "brain"
        }
    }

    /// Several on one line: "Opened a loop, saved 2 memories".
    static func line(_ notes: [RecordedCard]) -> String {
        var seen: [(String, Int)] = []
        for n in notes.map(\.noteTitle) { if let i = seen.firstIndex(where: { $0.0 == n }) { seen[i].1 += 1 } else { seen.append((n, 1)) } }
        let many = [" a loop": "loops", " a memory": "memories", " a link": "links", " a change": "changes"]
        let words = seen.map { title, n -> String in
            guard n > 1 else { return title }
            if let m = many.first(where: { title.hasSuffix($0.key) }) { return title.dropLast(m.key.count) + " \(n) \(m.value)" }
            return "\(title), \(n) things"
        }
        let line = words.enumerated().map { $0.offset == 0 ? $0.element : $0.element.prefix(1).lowercased() + $0.element.dropFirst() }.joined(separator: ", ")
        return notes.count == 1 ? line + (notes[0].noteDue.map { ", due \($0)" } ?? "") : line
    }
}
