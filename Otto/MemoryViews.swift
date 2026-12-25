import SwiftUI

/// What Otto remembers: the summary, every memory and note, search, and who's who.
struct MemoryScreen: View {
    var body: some View {
        Loaded(path: "memory") { (m: DashMemory, reload) in MemoryList(m: m, reload: reload) }
            .pageTitle("Memory")
    }
}

private struct MemoryList: View {
    let m: DashMemory
    let reload: () async -> Void
    @Environment(OttoStore.self) private var store
    @State private var query = ""
    /// Indexes the Mac ranked for a query, best first, the snapshot they index into and the query itself; nil
    /// while just filtering by text. A refresh brings a new snapshot, and old indexes would point anywhere;
    /// an edited query isn't the one ranked, so it filters by text again until it's submitted.
    @State private var rankedIn: (snapshot: String, query: String, order: [Int])?
    private var typed: String { query.trimmingCharacters(in: .whitespaces) }
    private var ranked: [Int]? {
        rankedIn.flatMap { $0.snapshot == m.generatedAt && $0.query == typed ? $0.order.filter(m.items.indices.contains) : nil }
    }
    @State private var source = "all"
    @State private var cluster: Int?
    @State private var needsLook = false
    @State private var note: String?
    /// The Mac's search is running, or didn't answer: said above the list, which shows text matches meanwhile.
    @State private var searching = false
    @State private var searchFailed = false
    @Environment(\.dynamicTypeSize) private var type

    private var shown: [MemoryItem] {
        let q = typed
        return (ranked ?? m.items.indices.sorted { m.items[$0].updated > m.items[$1].updated }).filter { i in
            let it = m.items[i]
            return !store.forgotten.contains(it.id)   // gone on the Mac; the index catches up at its next rebuild
                && (source == "all" || it.store == source)
                && (cluster == nil || m.graph.c?[safe: i] == cluster)
                && (!needsLook || it.badge != nil)
                && (ranked != nil || q.isEmpty || it.name.localizedCaseInsensitiveContains(q) || it.description.localizedCaseInsensitiveContains(q))
        }.map { m.items[$0] }
    }

    var body: some View {
        let items = shown
        PageScroll(spacing: 24) {
            if let cs = m.graph.clusters, cs.count > 1 { topics(cs) }
            // Not on an empty page: the summary would open on nothing.
            // After a forget the summary may still say what was forgotten, until the Mac rewrites it: not shown meanwhile.
            if query.isEmpty && cluster == nil && !needsLook && source == "all" && !m.items.isEmpty && !m.summary.text.isEmpty && !store.forgotten.isEmpty {
                Text("Otto is rewriting what it knows about you without what you just forgot. It’s back here when that’s done.").foregroundStyle(Color.quietInk).panelBox()
            } else if query.isEmpty && cluster == nil && !needsLook && source == "all" && !m.items.isEmpty && !m.summary.text.isEmpty {
                NavigationLink {
                    PageScroll { MarkdownText(text: m.summary.text).font(size: 18, relativeTo: .body) }
                        .navigationTitle("Summary").navigationBarTitleDisplayMode(.inline)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What Otto knows about you").font(size: 20, weight: .semibold, relativeTo: .title3)
                        // Its opening lines, as plain words: the page has the headings and the lists.
                        Text(Self.plain(m.summary.text)).font(size: 17, relativeTo: .body).lineLimit(4)
                        Text(m.summary.note).font(.subheadline).foregroundStyle(Color.quietInk)
                    }
                    .multilineTextAlignment(.leading).foregroundStyle(.primary).panelBox(18)
                }
                .buttonStyle(.press)
            }
            if let note { Text(note).foregroundStyle(Color.quietInk) }
            if searching {
                HStack(spacing: 10) { ProgressView(); Text("Searching on your Mac…") }.foregroundStyle(Color.quietInk)
            } else if searchFailed {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Couldn’t reach your Mac to search, so these only match the words.").foregroundStyle(Color.quietInk)
                    Button("Try again") { Task { await search() } }.font(.subheadline.weight(.semibold)).quietButton()
                }
            }
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    let total = m.items.count { !store.forgotten.contains($0.id) }
                    if ranked != nil { PartTitle("Best matches", count: items.count) }
                    else if items.count == total { PartTitle("Everything", count: items.count) }
                    else { PartTitle("\(items.count) of \(total)") }
                    // Two across, in the order they're listed: a memory is a line or two, and a full-width row was mostly air.
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: type.isAccessibilitySize ? 1 : 2), spacing: 10) {
                        ForEach(items) { it in
                            NavigationLink { MemoryDetailScreen(item: it, direct: m.canForget == true) } label: { MemoryTile(item: it, asked: store.askedToForget.contains(it.id)) }
                                .buttonStyle(.press)
                        }
                    }
                    Text("Updated \(ago(m.generatedAt))").font(.subheadline).foregroundStyle(Color.quietInk)
                }
            }
        }
        .overlay { if items.isEmpty { empty } }
        .searchable(if: !m.items.isEmpty, text: $query, prompt: "Search memory")   // nothing kept yet: nothing to search
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: query) { searchFailed = false; searching = false; if query.isEmpty { rankedIn = nil } }
        .refreshable { await reload() }
        // A forgotten memory is kept off the list until the Mac's index stops listing it; after that its mark can go.
        .task(id: m.generatedAt) { store.forgotten.formIntersection(m.items.map(\.id)) }
        .toolbar {
            Menu {
                Picker("Show", selection: $source) {
                    Text("Everything").tag("all")
                    Text("Memories").tag("durable")
                    Text("Notes").tag("notes")
                }
                Toggle("Not used yet, or may be outdated", isOn: $needsLook)
                if let cs = m.graph.clusters, !cs.isEmpty {
                    Picker("Topic", selection: $cluster) {
                        Text("All topics").tag(Int?.none)
                        ForEach(cs.sorted { $0.size > $1.size }) { c in Text("\(c.label), \(c.size)").tag(Int?.some(c.id)) }
                    }
                    .pickerStyle(.menu)
                }
                Divider()
                Button("Refresh the list", systemImage: "arrow.clockwise") { Task { await rebuild() } }
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .symbolVariant(source != "all" || cluster != nil || needsLook ? .circle.fill : .none)   // filled while something is left out
            }
        }
    }

    /// What it's about, as Otto sorts it: one at a time, and all of them until one is picked.
    private func topics(_ cs: [DashMemory.Cluster]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Chip(text: String(localized: "All topics"), on: cluster == nil) { withAnimation(.spring(duration: 0.35, bounce: 0)) { cluster = nil } }
                ForEach(cs.sorted { $0.size > $1.size }) { c in Chip(text: c.label, on: cluster == c.id) { withAnimation(.spring(duration: 0.35, bounce: 0)) { cluster = cluster == c.id ? nil : c.id } } }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
        .sensoryFeedback(.selection, trigger: cluster)
    }

    private static func plain(_ markdown: String) -> String {
        markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("#") && $0 != "---" }
            .map { String($0.drop { "-* ".contains($0) }).replacing("**", with: "") }.joined(separator: " ")
    }

    /// Why there's nothing to list: nothing kept yet, nothing matching the search, or filters that leave nothing.
    @ViewBuilder private var empty: some View {
        if m.items.isEmpty {
            NothingHere(title: "No memories yet", line: "Tell Otto something worth keeping and it shows up here.") { EmptyView() }
        } else if m.items.allSatisfy({ store.forgotten.contains($0.id) }) {
            // The last ones were just forgotten: gone, though the Mac's list hasn't caught up. Not a filter's doing.
            NothingHere(title: "Nothing left", line: "Otto has forgotten what was here. Its list catches up overnight.") { EmptyView() }
        } else if !typed.isEmpty {
            ContentUnavailableView.search(text: typed)
        } else {
            NothingHere(title: "Nothing matches these filters") {
                Button("Show everything") { source = "all"; cluster = nil; needsLook = false }.quietButton()
            }
        }
    }

    private func search() async {
        struct Hits: Decodable { let results: [[Double]]; let generatedAt: String? }
        let q = typed
        guard !q.isEmpty else { rankedIn = nil; return }
        let snapshot = m.generatedAt
        searching = true; searchFailed = false
        let r: Hits? = await store.backend.dash("memory/search", query: ["q": q])
        // A ranking for a query that's since been edited would be shown against the new one: drop it.
        guard q == typed else { return }   // `searching` is the newer one's by now, or off since the edit
        searching = false
        searchFailed = r == nil
        // A failed search says the list only matches the words, so it can't keep an older ranking.
        if r == nil { rankedIn = nil }
        if let r {
            // The positions are into the index the Mac searched; if that's newer than this list, reload
            // the list so they line up (until then they're held back, not shown against the old one).
            rankedIn = (r.generatedAt ?? snapshot, q, r.results.compactMap { $0.first.map(Int.init) })
            if let g = r.generatedAt, g != snapshot { await reload() }
        }
    }

    private func rebuild() async {
        struct Started: Decodable { let started: Bool }
        let r: Started? = await store.backend.dash("memory/rebuild", method: "POST")
        note = r == nil ? "Already refreshing, or your Mac didn’t take it." : "Refreshing. Pull down in a minute to see it."
    }
}

/// A memory on a tile of its own: what it says, what kind of thing it is, and how old.
struct MemoryTile: View {
    let item: MemoryItem
    /// Sent Otto a "forget" for it from its page: said on its tile while it's still listed (the index drops a
    /// forgotten one when it's next rebuilt), and true either way: you did ask.
    var asked = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.description).font(size: 16, weight: .medium, relativeTo: .callout).lineLimit(5)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                if item.badge == "never" { NeedsMark(text: String(localized: "Not used yet")) }
                else if item.badge == "stale" { NeedsMark(text: String(localized: "May be outdated")) }
                Text(asked ? "Asked Otto to forget" : [item.kind.prefix(1).uppercased() + item.kind.dropFirst(), item.status, item.due.map { "due \(day($0))" }, ago(item.updated)].compactMap { $0 }.joined(separator: ", "))
                    .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(2)
            }
        }
        .foregroundStyle(.primary).multilineTextAlignment(.leading)
        .padding(14).frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
        .contentShape(.rect(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct MemoryDetailScreen: View {
    let item: MemoryItem
    /// The memory's name (its handle, as memviewer lists it) as the thread's "Forget it" chip sends it (`forget memory <name>`), kept to
    /// letters, digits and -_. so a name the server sent can't turn into a sentence sent in your voice.
    static func slug(_ name: String) -> String {
        String(String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) ? Character($0) : "-" }).prefix(80))
    }
    /// The Mac forgets it itself (POST memory/forget, when its memory page says `canForget`). Without that,
    /// forgetting goes through Otto in the chat, as the thread's "Forget it" does.
    var direct = false
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var forgetting = false
    @State private var failed = false
    var body: some View {
        Loaded(path: "memory/item", query: ["id": item.id]) { (d: MemoryDetail, _) in
            PageScroll {
                MarkdownText(text: d.body).font(size: 20, relativeTo: .title3).textSelection(.enabled)
                VStack(alignment: .leading, spacing: 12) {
                    Fact("Kind", item.kind.prefix(1).uppercased() + item.kind.dropFirst())
                    Fact("Scope", item.scope.prefix(1).uppercased() + item.scope.dropFirst())
                    Fact("Updated", ago(item.updated))
                    Fact("Used", item.hits == 0 ? "Never" : item.hits == 1 ? "Once" : "\(item.hits) times")
                    if let s = item.status { Fact("Status", s) }
                    if let due = item.due { Fact("Due", day(due)) }
                    if let r = item.closedReason { Fact("Closed because", r) }
                    if let tags = item.tags, !tags.isEmpty { Fact("Tags", tags.joined(separator: ", ")) }
                }
                .panelBox(18)
            }
        }
        .navigationTitle(item.kind.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        // Memories only: a note's name is its first line, not a handle "forget memory" can find.
        .toolbar {
            if item.store != "notes" {
                // A wrong fact is put right in the chat, where Otto rewrites it and says so: the box opens on
                // the memory's name, ready for what it should say instead.
                Button("Correct", systemImage: "pencil") { store.prefill = "correct memory \(Self.slug(item.name)): " }
                Button("Forget", systemImage: "trash") { forgetting = true }
            }
        }
        // The words say which of the two will happen: gone now, or asked for in the chat.
        .confirmationDialog(direct ? "Forget this?" : "Ask Otto to forget this?", isPresented: $forgetting, titleVisibility: .visible) {
            Button(direct ? "Forget" : "Ask Otto to forget it", role: .destructive) {
                // Asked to forget: what this phone kept of the Mac's pages goes now, whichever way the asking travels
                // and whether or not its answer comes back. Nothing forgotten is left to read here with the Mac away.
                store.backend.dropKept()
                if direct { Task { await forget() } } else {
                    store.send("forget memory \(Self.slug(item.name))")
                    store.askedToForget.insert(item.id)
                    dismiss()
                }
            }
        } message: {
            // A dialog's message is never clipped, so a long memory is cut to about what its row shows.
            let what = item.description.count > 80 ? String(item.description.prefix(79)) + "…" : item.description
            Text(direct ? "“\(what)” is deleted from what Otto keeps. It can’t be brought back."
                 : "“\(what)” goes to Otto as a message in your chat, and Otto confirms there when it’s gone.")
        }
        // No answer isn't a no: the Mac may have deleted it and the reply been lost. Asking again is safe either way.
        .alert("Couldn’t confirm", isPresented: $failed) {
            Button("Try Again") { Task { await forget() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Mac didn’t answer, so this may or may not be forgotten yet. Trying again does no harm.")
        }
    }

    /// Straight to the Mac.
    private func forget() async {
        struct Done: Decodable {}   // the answer itself is the word: servers have put it differently
        guard (await store.backend.dash("memory/forget", method: "POST", body: ["id": item.id]) as Done?) != nil
                || store.backend.dashFailure("memory/forget") == 404 else { failed = true; return }   // 404: already gone, which is what was asked for
        store.forgotten.insert(item.id)
        dismiss()
    }
}

// MARK: - People

struct PeopleScreen: View {
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let q = query   // by value, or typing wouldn't redraw the list
        Loaded(path: "people") { (p: People, reload) in
            let cards = p.cards.filter { q.isEmpty || [$0.name, $0.relationship, $0.city, $0.org].compactMap { $0 }.joined(separator: " ").localizedCaseInsensitiveContains(q) }
            PageScroll {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: type.isAccessibilitySize ? 1 : 2), spacing: 10) {
                    ForEach(cards) { c in
                        NavigationLink { PersonScreen(card: c) } label: { PersonTile(card: c) }.buttonStyle(.press)
                    }
                }
            }
            .emptyState(p.cards.isEmpty, "Nobody yet", "Tell Otto who someone is and they show up here.")
            .searchable(if: !p.cards.isEmpty, text: $query, prompt: "Search people")
            .refreshable { await reload() }
        }
        .pageTitle("People")
    }
}

/// Someone Otto knows: their picture (drawn from their name), who they are to you, and their time when it isn't yours.
private struct PersonTile: View {
    let card: PersonCard
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                DitherAvatar(name: card.name, size: 52)
                Spacer(minLength: 0)
                if let tz = card.timezone.flatMap(TimeZone.init(identifier:)), tz.secondsFromGMT() != TimeZone.current.secondsFromGMT() {
                    Text(localTime(tz)).font(size: 14, relativeTo: .subheadline).monospacedDigit().foregroundStyle(Color.quietInk)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name).font(size: 17, weight: .semibold, relativeTo: .headline).lineLimit(2)
                let line = [card.relationship, card.city].compactMap { $0 }.joined(separator: ", ")
                if !line.isEmpty { Text(line).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(2) }
            }
        }
        .foregroundStyle(.primary).multilineTextAlignment(.leading)
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
        .contentShape(.rect(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct People: Decodable { let cards: [PersonCard] }

func localTime(_ tz: TimeZone, _ date: Date = .now) -> String {
    var f = Date.FormatStyle(date: .omitted, time: .shortened); f.timeZone = tz
    return date.formatted(f)
}

struct PersonScreen: View {
    let card: PersonCard
    @Environment(OttoStore.self) private var store
    @State private var mentions: [MemoryItem] = []
    @State private var canForget = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                DitherAvatar(name: card.name, size: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.name).font(size: 34, weight: .bold, relativeTo: .largeTitle).tracking(-0.8).accessibilityAddTraits(.isHeader)
                    let who = [card.relationship, card.org].compactMap { $0 }.joined(separator: ", ")
                    if !who.isEmpty { Text(who).font(size: 20, relativeTo: .title3).foregroundStyle(Color.quietInk) }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if let city = card.city { Fact("City", city) }
                if let tz = card.timezone.flatMap(TimeZone.init(identifier:)) {
                    TimelineView(.everyMinute) { tl in
                        Fact("Their time", "\(localTime(tz, tl.date)), \(tz.identifier.split(separator: "/").last.map { $0.replacing("_", with: " ") } ?? "")")
                    }
                }
                Fact("Messages", "\(card.inbound) from them, \(card.outbound) from you")
                if let last = card.lastContact { Fact("Last contact", ago(last)) }
            }
            .panelBox(18)
            if !card.notes.isEmpty {
                Part("In your words") {
                    ForEach(card.notes.reversed(), id: \.self) { n in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(n.text)
                            Text(day(n.at)).font(.subheadline).foregroundStyle(Color.quietInk)
                        }
                    }
                }
            }
            // As the Memory page lists them: one that was forgotten stays off this list too, and Forget here works the same way.
            let mentions = mentions.filter { !store.forgotten.contains($0.id) }
            if !mentions.isEmpty {
                Part("In memory") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: type.isAccessibilitySize ? 1 : 2), spacing: 10) {
                        ForEach(mentions) { it in
                            NavigationLink { MemoryDetailScreen(item: it, direct: canForget) } label: { MemoryTile(item: it, asked: store.askedToForget.contains(it.id)) }.buttonStyle(.press)
                        }
                    }
                }
            }
        }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .task {
            guard !card.mentions.isEmpty else { return }
            // Read together: the card has places in the Mac's list, and those move when a memory goes or the list is made
            // again. An older card's against a newer list were somebody else's memories.
            guard let people: People = await store.backend.dash("people"), let now = people.cards.first(where: { $0.name == card.name }),
                  let m: DashMemory = await store.backend.dash("memory") else { return }
            mentions = now.mentions.compactMap { m.items[safe: $0] }
            canForget = m.canForget == true
        }
    }
}

// MARK: - Markdown

/// Memory bodies and the summary: headings, bullets and inline markdown, one block per line.
struct MarkdownText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") {
                    inline(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                        .font(.headline).padding(.top, 6)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Color.quietInk)
                        inline(String(line.dropFirst(2)))
                    }
                    .padding(.leading, raw.prefix { $0 == " " }.count >= 2 ? 16 : 0)
                } else if line == "---" {
                    Divider()
                } else if !line.isEmpty {
                    inline(line)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ s: String) -> Text {
        Text((try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
