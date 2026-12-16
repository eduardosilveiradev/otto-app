import SwiftUI

// What's new: the change log, one for the server and both apps (GET /app/dash/changelog, DashChangelog in
// otto-core's otto/dash-types.ts). A row in the contact card opens it, and so does the button on the
// what's-new card Otto sends to the thread ("open changelog", opened here and never sent).

struct DashChangelog: Decodable {
    struct Entry: Decodable, Hashable {
        /// "new" or "fixed"; kept a string so a newer kind costs its label, not the whole log.
        let kind: String
        let text: String
        /// "iPhone" or "Mac" when it only touches that app; nil for all of Otto.
        let app: String?
    }
    struct Release: Decodable, Hashable {
        /// The display name ("2026-12-06:0.17"); nil only for the unreleased group.
        let name: String?
        let version: String?
        let date: String?
        /// Empty for a release that was "Behind the scenes only".
        let entries: [Entry]
        /// What this phone shows: its own entries and the shared ones, never the Mac's (docs/app-api.md).
        var mine: [Entry] { entries.filter { $0.app == nil || $0.app == "iPhone" } }
    }
    /// Older releases as one row: a month of the newest release's year ("2026-11"), or a whole year before it ("2025").
    struct Fold: Hashable {
        let key: String
        var releases: [Release]
    }
    let currentName: String?
    /// A release's day ("2026-12-06"), read in this phone's zone so it's the same day that's shown (UTC midnight is
    /// the day before, west of UTC).
    static func day(_ iso: String?) -> Date? { iso.flatMap { try? Date.ISO8601FormatStyle(timeZone: .current).year().month().day().parse($0) } }
    /// A release's name as What's new heads it: "2026-12-06:0.17" as "Dec 6, 2026 · 0.17"; anything else as written.
    static func shown(_ name: String) -> String {
        guard let i = name.lastIndex(of: ":"), let d = day(String(name[..<i])) else { return name }
        return d.formatted(.dateTime.day().month(.abbreviated).year()) + " · " + name[name.index(after: i)...]
    }
    /// Newest first.
    let releases: [Release]
    /// Only on the nightly channel: what landed since the last release.
    let unreleased: Release?

    /// The log as it's drawn. Up to 6 releases, all of them. Past that, the newest release's month in full,
    /// then a row per month for the rest of its year and a row per year before it.
    var shape: (full: [Release], folds: [Fold]) {
        guard releases.count > 6, let month = releases[0].date?.prefix(7) else { return (releases, []) }
        let full = Array(releases.prefix { $0.date?.hasPrefix(month) == true })
        var folds: [Fold] = []
        for r in releases.dropFirst(full.count) {
            let key = r.date.map { $0.hasPrefix(month.prefix(4)) ? String($0.prefix(7)) : String($0.prefix(4)) } ?? ""
            if folds.last?.key == key { folds[folds.count - 1].releases.append(r) } else { folds.append(Fold(key: key, releases: [r])) }
        }
        return (full, folds)
    }
}

/// The screen behind the contact card's "What's new" row.
struct WhatsNewScreen: View {
    /// The newest release this phone has shown; the row's dot waits for the next one.
    @AppStorage("otto.changelogSeen") private var seen = ""

    var body: some View {
        Loaded(path: "changelog") { (log: DashChangelog, reload) in
            let shape = log.shape
            let newest = log.releases.first?.name
            let week = log.unreleased?.mine ?? []
            List {
                if !week.isEmpty {
                    Section {
                        ForEach(Array(week.enumerated()), id: \.offset) { EntryRow(entry: $1) }
                    } header: {
                        // The reading grey for the whole header, not .secondary: inside a header that is the header's grey
                        // dimmed again, and a part in it would be darker than the heading word beside it.
                        VStack(alignment: .leading, spacing: 4) {
                            Text("This week \(Text("not released yet").font(.footnote.weight(.regular)))")
                            Text("On your copy already. Everyone else gets it on Sunday.")
                                .font(.footnote)
                        }
                        .foregroundStyle(Color.quietInk)
                        .textCase(nil)
                    }
                }
                ForEach(shape.full, id: \.self) { ReleaseSection(release: $0, dot: $0.name == newest && newest != seen) }
                if !shape.folds.isEmpty {
                    Section {
                        ForEach(shape.folds, id: \.self) { fold in
                            NavigationLink {
                                List { ForEach(fold.releases, id: \.self) { ReleaseSection(release: $0) } }
                                    .navigationTitle(fold.title).navigationBarTitleDisplayMode(.inline)
                            } label: {
                                LabeledContent(fold.title) { Text("^[\(fold.releases.count) release](inflect: true)") }
                            }
                        }
                    } header: { Text("Earlier").foregroundStyle(Color.quietInk) }   // the releases' header grey
                }
            }
            .emptyState(week.isEmpty && log.releases.isEmpty, "Nothing here yet", systemImage: "newspaper",
                        "The first note lands after the next update.")
            .refreshable { await reload() }
            // Seen once you leave it, so the newest release keeps its dot while you read.
            .onDisappear { if let newest { seen = newest } }
        }
        .navigationTitle("What’s new").navigationBarTitleDisplayMode(.inline)
    }
}

/// One release: its name for a header (the date leads, the number after it is small), then its lines.
private struct ReleaseSection: View {
    let release: DashChangelog.Release
    var dot = false

    var body: some View {
        let mine = release.mine
        Section {
            if mine.isEmpty {
                // The server sent nothing (a release that was only inside work), or only the Mac's lines.
                Text(release.entries.isEmpty ? "Behind the scenes only" : "Changes to the Mac app only")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(mine.enumerated()), id: \.offset) { EntryRow(entry: $1) }
        } header: {
            // The dot inside the text, so it stays on the first line when the name wraps.
            Text("\(dot ? Text("\(Image(systemName: "circle.fill"))\u{00A0}").font(.system(size: 7)).foregroundStyle(Color.otto).baselineOffset(2) : Text(verbatim: ""))\(name)")
            .foregroundStyle(Color.quietInk)   // the reading grey: the system's header grey sat lighter than the small version beside it
            .textCase(nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken + (dot ? String(localized: ", new") : ""))
            .accessibilityAddTraits(.isHeader)
        }
    }

    /// The day as this phone writes dates ("6 Dec 2026"), the number after it small: "2026-12-06:0.17" read as one
    /// identifier. The server's name as written when the date doesn't parse; then only the type changes after the last colon.
    private var name: Text {
        // In the header's colour (the reading grey, set on the header); proportional figures, as in a sentence.
        func small(_ s: String) -> Text { Text(verbatim: s).font(.footnote.weight(.regular)) }
        if let d = day {
            let date = Text(verbatim: d.formatted(.dateTime.day().month(.abbreviated).year()))
            return release.version.map { Text("\(date)\(small(" · " + $0))") } ?? date
        }
        let n = release.name ?? release.date ?? ""
        guard let i = n.lastIndex(of: ":") else { return Text(verbatim: n) }
        return Text("\(Text(verbatim: String(n[..<i])))\(small(String(n[i...])))")
    }

    private var day: Date? { DashChangelog.day(release.date) }

    /// "6 December 2026, version 0.17" for VoiceOver, which would read the name out digit by digit.
    private var spoken: String {
        guard let d = day else { return release.name ?? "" }
        let when = d.formatted(.dateTime.day().month(.wide).year())
        return release.version.map { String(localized: "\(when), version \($0)") } ?? when
    }
}

private struct EntryRow: View {
    let entry: DashChangelog.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.text)
            Text(entry.app.map { "\(kind) · \($0)" } ?? kind).font(.footnote).foregroundStyle(Color.quietInk)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var kind: String {
        switch entry.kind {
        case "new": String(localized: "New")
        case "fixed": String(localized: "Fixed")
        default: entry.kind.prefix(1).uppercased() + entry.kind.dropFirst()
        }
    }
}

private extension DashChangelog.Fold {
    /// "November", or "2025".
    var title: String {
        if key.isEmpty { return String(localized: "Undated") }
        guard key.count == 7, let m = Int(key.suffix(2)), (1...12).contains(m) else { return key }
        return Calendar.current.standaloneMonthSymbols[m - 1]
    }
}

#if DEBUG
extension DashChangelog {
    /// `-changelog <case>`: the log's states, invented notes only. `one` a single release; `long` a weekly one
    /// for 50 weeks, so the older ones fold, the oldest alone in its year; `quiet` a release with nothing to show and one with only the Mac's
    /// lines; `wordy` a very long sentence, an address with no spaces and a two-letter line; `nightlyEmpty` the
    /// nightly channel with nothing since the release. `none` (an Otto from before the log) and `loading` are
    /// MockDash's and MockBackend's. Without it, MockDash's sample: nightly, with this week's changes on top.
    static func fixture(_ c: String) -> Data? {
        func entry(_ kind: String, _ text: String, _ app: String? = nil) -> [String: Any] {
            ["kind": kind, "text": text, "app": app ?? NSNull(), "highlight": false]
        }
        func release(_ date: String, _ v: String, _ e: [[String: Any]]) -> [String: Any] {
            ["name": "\(date):\(v)", "version": v, "date": date, "entries": e]
        }
        let notes = [entry("new", "Done to-dos clear themselves an hour after you tick them."),
                     entry("new", "Start anyway on a board card held back by a low week.", "Mac"),
                     entry("fixed", "Reply bubbles stay in order when you catch up.", "iPhone")]
        var unreleased: Any = NSNull()
        let releases: [[String: Any]]
        switch c {
        case "one": releases = [release("2026-12-06", "0.17", notes)]
        case "long":
            let start = try! Date("2026-12-06", strategy: .iso8601.year().month().day())
            releases = (0..<50).map { i in
                let d = Calendar(identifier: .gregorian).date(byAdding: .day, value: -7 * i, to: start)!
                return release(d.formatted(.iso8601.year().month().day()), "0.\(76 - i)", notes)
            }
        case "quiet":
            releases = [release("2026-12-06", "0.17", []),
                        release("2026-11-29", "0.16", [entry("new", "Coding jobs appear on their project boards.", "Mac")]),
                        release("2026-11-22", "0.15", notes)]
        case "wordy":
            releases = [release("2026-12-06", "0.17", [
                entry("new", "Benachrichtigungseinstellungen für Kalenderüberschneidungen während Auslandsreisen lassen sich jetzt pro Gerät festlegen, auch wenn das iPhone gesperrt ist und der Mac im Ruhezustand bleibt.", "iPhone"),
                entry("fixed", "https://example.com/a/very/long/address/that/never/breaks/on/its/own/and/has/to/wrap/inside/the/row"),
                entry("fixed", "Ok.")])]
        case "nightlyEmpty":
            releases = [release("2026-12-06", "0.17", notes)]
            unreleased = ["name": NSNull(), "version": NSNull(), "date": NSNull(), "entries": []] as [String: Any]
        default: return nil
        }
        let log: [String: Any] = ["channel": c == "nightlyEmpty" ? "nightly" : "release", "currentVersion": NSNull(),
                                  "currentName": releases.first?["name"] ?? NSNull(), "releases": releases, "unreleased": unreleased]
        return try? JSONSerialization.data(withJSONObject: log)
    }
}
#endif
