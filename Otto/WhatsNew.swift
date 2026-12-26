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
            PageScroll(spacing: 40) {
                if !week.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("This week").font(size: 24, weight: .semibold, relativeTo: .title2).tracking(-0.3).accessibilityAddTraits(.isHeader)
                            Text("Otto on your Mac already has these, a few days before everyone else. What’s for the iPhone comes with the app’s next update.").foregroundStyle(Color.quietInk)
                        }
                        Entries(entries: week)
                    }
                    .panelBox(18)
                }
                ForEach(shape.full, id: \.self) { ReleaseSection(release: $0, dot: $0.name == newest && newest != seen) }
                if !shape.folds.isEmpty {
                    Part("Earlier") {
                        ForEach(shape.folds, id: \.self) { fold in
                            NavigationLink {
                                PageScroll(spacing: 40) { ForEach(fold.releases, id: \.self) { ReleaseSection(release: $0) } }
                                    .pageTitle(fold.title)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(fold.title).frame(maxWidth: .infinity, alignment: .leading)
                                    Text("^[\(fold.releases.count) release](inflect: true)").foregroundStyle(Color.quietInk)
                                    Image(systemName: "chevron.right").font(size: 13, weight: .semibold, relativeTo: .footnote).foregroundStyle(Color.faintInk).accessibilityHidden(true)
                                }
                                .foregroundStyle(.primary).panelBox()
                            }
                            .buttonStyle(.press)
                        }
                    }
                }
            }
            .emptyState(week.isEmpty && log.releases.isEmpty, "Nothing here yet",
                        "The first note lands after the next update.")
            .refreshable { await reload() }
            // Seen once you leave it, so the newest release keeps its dot while you read.
            .onDisappear { if let newest { seen = newest } }
        }
        .pageTitle("What’s new")
    }
}

/// One release: its day, large, then its lines.
private struct ReleaseSection: View {
    let release: DashChangelog.Release
    var dot = false

    var body: some View {
        let mine = release.mine
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if dot { Circle().fill(Color.otto).frame(width: 9, height: 9) }
                name
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken + (dot ? String(localized: ", new") : ""))
            .accessibilityAddTraits(.isHeader)
            if mine.isEmpty {
                // The server sent nothing (a release that was only inside work), or only the Mac's lines.
                Text(release.entries.isEmpty ? "Behind the scenes only" : "Changes to the Mac app only").foregroundStyle(Color.quietInk)
            } else { Entries(entries: mine) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The day as this phone writes dates ("6 Dec 2026"), the version after it in grey: "2026-12-06:0.17" read as one
    /// identifier. The server's name as written when the date doesn't parse; then only what's after the last colon is grey.
    private var name: Text {
        // The system's own styles, not a size of ours: they stay a Text, which the two are joined into.
        func big(_ s: String) -> Text { Text(verbatim: s).font(.title2.weight(.semibold)).tracking(-0.3) }
        func small(_ s: String) -> Text { Text(verbatim: s).font(.body).foregroundStyle(Color.quietInk) }
        if let d = day {
            let date = big(d.formatted(.dateTime.day().month(.abbreviated).year()))
            return release.version.map { Text("\(date)\(small("  " + $0))") } ?? date
        }
        let n = release.name ?? release.date ?? ""
        guard let i = n.lastIndex(of: ":") else { return big(n) }
        return Text("\(big(String(n[..<i])))\(small("  " + String(n[n.index(after: i)...])))")
    }

    /// Read in this phone's zone, so it's the same day that's shown (UTC midnight is the day before, west of UTC).
    private var day: Date? { release.date.flatMap { try? Date.ISO8601FormatStyle(timeZone: .current).year().month().day().parse($0) } }

    /// "6 December 2026, version 0.17" for VoiceOver, which would read the name out digit by digit.
    private var spoken: String {
        guard let d = day else { return release.name ?? "" }
        let when = d.formatted(.dateTime.day().month(.wide).year())
        return release.version.map { String(localized: "\(when), version \($0)") } ?? when
    }
}

/// A release's lines, what's new before what's fixed, the word standing once in a column of its own.
private struct Entries: View {
    let entries: [DashChangelog.Entry]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let kinds = entries.reduce(into: [String]()) { if !$0.contains($1.kind) { $0.append($1.kind) } }
        let line = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        VStack(alignment: .leading, spacing: 20) {
            ForEach(kinds, id: \.self) { kind in
                line {
                    Text(word(kind)).font(size: 15, weight: .medium, relativeTo: .subheadline).foregroundStyle(kind == "new" ? Color.greenInk : .quietInk)
                        .frame(width: type.isAccessibilitySize ? nil : 52, alignment: .leading)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(entries.filter { $0.kind == kind }.enumerated()), id: \.offset) { _, e in
                            Text(e.text).frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityLabel("\(word(kind)): \(e.text)")
                        }
                    }
                }
            }
        }
    }

    private func word(_ kind: String) -> String {
        switch kind {
        case "new": String(localized: "New")
        case "fixed": String(localized: "Fixed")
        default: kind.capitalizedFirst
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
