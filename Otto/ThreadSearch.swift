import SwiftUI

/// Finding an old message in the thread. One rule for what matches and what lights up:
/// case- and diacritic-insensitive in the reader's locale, so "perche" finds "perché".
enum ThreadSearch {
    static func matches(_ text: String, _ query: String) -> Bool { text.localizedStandardContains(query) }

    /// Every place `query` is in `text`, by the same rule as `matches`.
    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = [], from = text.startIndex
        while from < text.endIndex, let r = text[from...].localizedStandardRange(of: query), !r.isEmpty {
            found.append(r)
            from = r.upperBound
        }
        return found
    }

    /// What a result shows: the whole text, or when the first match is far in, from a few words
    /// before it, so the match is on screen and not cut off below the bubble's last line.
    static func excerpt(_ text: String, _ query: String) -> String {
        guard let first = ranges(of: query, in: text).first,
              text.distance(from: text.startIndex, to: first.lowerBound) > 80 else { return text }
        var start = text.index(first.lowerBound, offsetBy: -40)
        if let space = text[start..<first.lowerBound].firstIndex(where: \.isWhitespace) { start = text.index(after: space) }
        return "…" + text[start...]
    }
}

/// The field a pull down on the thread reveals, as in Messages and Mail, and the way out of it.
struct SearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $query)
                    .focused(focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Search messages")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, query.isEmpty ? 14 : 0)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .capsule)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .tint(.primary)
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 16)
        .accessibilityAction(.escape, close)
        // A bar, like the header above it: its text grows only so far (the results below grow all the way).
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension ThreadSearch {
    /// How many matches the Mac hands over at most: with that many, there may be older ones it left out.
    static let most = 20

    /// `here`, with what the Mac found besides, in date order. A row is the same message when its id is, or, for one
    /// kept from before ids came with it, when its words and its time are.
    static func merged(_ here: [Message], _ found: [Message]) -> [Message] {
        let ids = Set(here.map(\.wireID))
        let more = found.filter { f in
            !ids.contains(f.wireID) && !here.contains { $0.from == f.from && $0.text == f.text && abs($0.date.timeIntervalSince(f.date)) < 2 }
        }
        return more.isEmpty ? here : (here + more).sorted { $0.date < $1.date }
    }
}

/// The messages that match, in thread order with the newest at the bottom, each under its date.
/// A tap goes to it in the thread.
struct SearchResults: View {
    let hits: [Message]
    let query: String
    /// The older history is still on its way, or didn't come.
    let loading: Bool
    let failed: Bool
    /// How many messages were searched, when that isn't all of them (a Mac that can't search its history hands
    /// over the newest 500): "no results" then says how far back it looked instead of sounding final.
    var reach: Int? = nil
    /// The Mac searched everything, and stopped at its newest matches.
    var full = false
    /// What the composer and keyboard cover.
    let bottomInset: CGFloat
    /// Who wrote it, for VoiceOver.
    let who: (Message) -> String
    let retry: () -> Void
    let open: (Message) -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if hits.isEmpty {
                Group {
                    if loading { searchingOlder } else if failed { couldntLoad }
                    else if let reach {
                        ContentUnavailableView("No results in your newest \(reach) messages", systemImage: "magnifyingglass",
                                               description: Text("Search on the phone doesn’t reach further back yet. Ask Otto to look for it."))
                    } else { ContentUnavailableView.search(text: query) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, bottomInset)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        // Where the older ones go: above the rest.
                        if loading { searchingOlder } else if failed { couldntLoad }
                        else if let reach {
                            Text("From your newest \(reach) messages. Search doesn’t reach further back yet.")
                                .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).multilineTextAlignment(.center).padding(.bottom, 8)
                        } else if full {
                            Text("These are the newest matches. Add a word to find older ones.")
                                .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).multilineTextAlignment(.center).padding(.bottom, 8)
                        }
                        ForEach(hits) { m in
                            SearchHit(message: m, query: query, who: who(m)) { open(m) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .contentMargins(.bottom, bottomInset, for: .scrollContent)
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .accessibilityAction(.escape, close)
    }

    private var searchingOlder: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("Searching older messages…")
        }
        .font(size: 14, relativeTo: .subheadline)
        .foregroundStyle(Color.quietInk)
        .accessibilityElement(children: .combine)
    }

    /// The app's "Couldn't load, Retry", saying what didn't load.
    private var couldntLoad: some View {
        Button(action: retry) {
            (Text("Couldn’t load older messages. ").foregroundStyle(Color.quietInk) + Text("Try again").fontWeight(.semibold).foregroundStyle(Color.actionInk))
                .multilineTextAlignment(.center)
                .hitSlop()
        }
        .buttonStyle(.plain)
        .font(size: 14, relativeTo: .subheadline)
        .padding(.horizontal, 16)
        .accessibilityLabel("Couldn’t load older messages. Retry")
    }
}

/// One result: who said it and when, then its words with each match lit up. Not a bubble: these are pieces of the
/// conversation out of their order, and a page of bubbles read as the conversation itself.
private struct SearchHit: View {
    let message: Message
    let query: String
    let who: String
    let open: () -> Void
    private var mine: Bool { message.from == .me || message.from == .terminal }

    private var text: AttributedString {
        let shown = ThreadSearch.excerpt(message.draft?.body ?? message.words, query)
        var a = AttributedString(shown)
        for r in ThreadSearch.ranges(of: query, in: shown) {
            guard let lit = Range(r, in: a) else { continue }
            // Your bubble's grey with its own ink, in both appearances; bold keeps it from resting on the fill alone.
            a[lit].backgroundColor = .mine
            a[lit].foregroundColor = .onMine
            a[lit].inlinePresentationIntent = .stronglyEmphasized
        }
        return a
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(who).font(size: 15, weight: .semibold, relativeTo: .subheadline)
                    Spacer(minLength: 0)
                    Text(messageWhen(message.date)).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                }
                Text(text).font(size: 16, relativeTo: .callout).lineLimit(4).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.primary)
            .padding(14)
            .background(Color.panel, in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(who), \(message.date.formatted(date: .long, time: .shortened)): \(message.draft?.body ?? message.heard)")
        .accessibilityHint("Shows it in the conversation")
        .accessibilityAction(.default, open)
    }
}
