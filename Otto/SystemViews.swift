import SwiftUI

// MARK: - Activity

/// How often Otto speaks up unasked and whether you answer, what it changed about itself,
/// its background jobs, and what's armed.
struct ActivityScreen: View {
    enum Tab: String, CaseIterable { case messages = "Unasked", changes = "Changes", jobs = "Jobs", triggers = "Triggers" }
    /// `-activityTab Jobs` opens on that tab, for screenshots.
    @State private var tab = UserDefaults.standard.string(forKey: "activityTab").flatMap(Tab.init(rawValue:)) ?? .messages
    /// Trigger gists, to name "trigger:<id>" sources.
    @State private var gists: [String: String] = [:]
    @Environment(OttoStore.self) private var store

    var body: some View {
        // Captured by value, so the list redraws when the names arrive after it.
        let names = gists
        Group {
            switch tab {
            case .messages: Loaded(path: "proactivity") { (p: Proactivity, reload) in proactivity(p, names).refreshable { await reload() } }
            case .changes: Loaded(path: "capabilities") { (c: Capabilities, reload) in changes(c).refreshable { await reload() } }
            case .jobs: Loaded(path: "jobs") { (j: Jobs, reload) in jobs(j).refreshable { await reload() } }
            case .triggers: Loaded(path: "triggers") { (t: Triggers, reload) in triggers(t).refreshable { await reload() } }
            }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .safeAreaBar(edge: .top) {
            Picker("Show", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).controlSize(.large).padding(.horizontal, 16).padding(.bottom, 6)
        }
        .pageTitle("Activity")
        .task {
            if let t: Triggers = await store.backend.dash("triggers") {
                gists = Dictionary(t.triggers.map { ($0.id, $0.gist) }, uniquingKeysWith: { a, _ in a })
            }
        }
    }

    private func source(_ src: String, _ names: [String: String]) -> String {
        if src.hasPrefix("trigger:"), let g = names[String(src.dropFirst(8))] { return g }
        let s = src.replacing(#/[-_:]+/#, with: " ").trimmingCharacters(in: .whitespaces)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private func proactivity(_ p: Proactivity, _ names: [String: String]) -> some View {
        let sent = p.stats.reduce(0) { $0 + $1.sent }, engaged = p.stats.reduce(0) { $0 + $1.engaged }
        return PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sent > 0 ? (Double(engaged) / Double(sent)).formatted(.percent.precision(.fractionLength(0))) : "0")
                        .font(size: 56, weight: .semibold, relativeTo: .largeTitle).tracking(-1.8)
                    Text(sent > 0 ? "of the messages Otto sent on its own got a reply (\(engaged) out of \(sent) in the last 30 days)."
                         : "Otto hasn’t sent any messages on its own in the last 30 days.")
                        .font(size: 20, relativeTo: .title3).foregroundStyle(Color.quietInk).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if sent > 0 { Dots(on: engaged, of: sent) }
            }
            if !p.stats.isEmpty {
                Part("Why Otto wrote") {
                    ForEach(p.stats.sorted { $0.sent > $1.sent }) { s in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(source(s.src, names)).font(size: 17, weight: .medium, relativeTo: .body).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(s.engaged) of \(s.sent)").monospacedDigit().foregroundStyle(Color.quietInk).accessibilityLabel("\(s.engaged) of \(s.sent) answered")
                            }
                            Meter(share: s.sent > 0 ? Double(s.engaged) / Double(s.sent) : 0)
                            if s.engaged == 0 && s.sent >= 3 { NeedsMark(text: String(localized: "No replies")) }
                            Text([s.engaged > 0 && s.silentStreak > 1 ? "The last \(s.silentStreak) went unanswered" : nil, s.lastSent.map { "sent \(ago($0))" }].compactMap { $0 }.joined(separator: ", ").capitalizedFirst)
                                .font(.subheadline).foregroundStyle(Color.quietInk)
                        }
                        .accessibilityElement(children: .combine)
                        .panelBox()
                    }
                }
            }
        }
    }

    /// By day, newest first: what Otto changed about itself and what set it off.
    private func changes(_ c: Capabilities) -> some View {
        let days = Dictionary(grouping: c.entries) { dashDate($0.at).map(Calendar.current.startOfDay(for:)) ?? .distantPast }.sorted { $0.key > $1.key }
        return PageScroll(spacing: 28) {
            if c.entries.isEmpty { Lead("Nothing changed in the last 30 days.") }
            ForEach(days, id: \.key) { d, entries in
                Part("\(d == .distantPast ? String(localized: "Undated") : Calendar.current.isDateInToday(d) ? String(localized: "Today") : Calendar.current.isDateInYesterday(d) ? String(localized: "Yesterday") : d.formatted(.dateTime.weekday(.wide).day().month(.wide)))") {
                    ForEach(entries) { e in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(e.what).font(size: 17, weight: .medium, relativeTo: .body).lineLimit(4)
                                .strikethrough(e.revertedAt != nil).foregroundStyle(e.revertedAt != nil ? Color.quietInk : .primary)
                            HStack(spacing: 8) {
                                // What set it off, in words; not a log line of who, tier and origin.
                                Text((["user-message": "You asked", "button-tap": "You tapped"][e.origin] ?? e.origin.replacing("-", with: " ").capitalizedFirst)
                                     + (dashDate(e.at).map { " at \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
                                    .font(.subheadline).foregroundStyle(Color.quietInk)
                                if e.revertedAt != nil { Pill(text: "undone") }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .panelBox()
                    }
                }
            }
        }
    }

    private func jobs(_ j: Jobs) -> some View {
        PageScroll(spacing: 10) {
            ForEach(j.jobs.sorted { $0.createdAt > $1.createdAt }) { job in
                NavigationLink { BackgroundJob(job: job) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(job.task).font(size: 17, weight: .medium, relativeTo: .body).lineLimit(3).multilineTextAlignment(.leading)
                        HStack(spacing: 8) {
                            BackgroundJob.mark(job)
                            Text([ago(job.createdAt), job.costUsd.map { $0.formatted(.currency(code: "USD")) }].compactMap { $0 }.joined(separator: ", "))
                                .font(.subheadline).foregroundStyle(Color.quietInk)
                        }
                    }
                    .foregroundStyle(.primary).panelBox()
                }
                .buttonStyle(.press)
            }
        }
        .emptyState(j.jobs.isEmpty, "No background jobs", "Longer tasks Otto runs on your Mac show up here.")
    }

    private func triggers(_ t: Triggers) -> some View {
        let on = t.triggers.filter(\.enabled).sorted { ($0.nextRun ?? .infinity) < ($1.nextRun ?? .infinity) }
        let off = t.triggers.filter { !$0.enabled }
        return PageScroll {
            if on.isEmpty { Lead("Nothing scheduled.") } else {
                Part("Active", count: on.count) { VStack(alignment: .leading, spacing: 18) { ForEach(on) { trig($0) } }.panelBox() }
            }
            if !off.isEmpty {
                NavigationLink {
                    PageScroll { VStack(alignment: .leading, spacing: 18) { ForEach(off) { trig($0) } }.panelBox() }
                        .navigationTitle("Done or paused").navigationBarTitleDisplayMode(.inline)
                } label: { MoreRow(text: "Done or paused", count: off.count) }
                .buttonStyle(.press)
            }
        }
    }

    private func trig(_ t: DashTrigger) -> some View {
        HStack(alignment: .top, spacing: 12) {
            GlyphTile(symbol: t.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.gist.capitalizedFirst).font(size: 17, weight: .medium, relativeTo: .body).lineLimit(3)
                // The same line Schedules shows for it.
                Text(t.whenLine.capitalizedFirst).font(.subheadline).foregroundStyle(Color.quietInk)
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    /// "Sala 6 · E4", as the server writes two facts on a line, as this app does: "Sala 6, E4".
    var commas: String { replacing(" · ", with: ", ") }
}

/// So many of so many, a dot each while they can be counted at a glance, a bar past that.
private struct Dots: View {
    let on: Int, of: Int
    @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 11
    var body: some View {
        Group {
            if of <= 160 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dot, maximum: dot), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(0..<of, id: \.self) { i in Circle().fill(i < on ? Color.primary : .raised).frame(width: dot, height: dot) }
                }
            } else { Meter(share: Double(on) / Double(of), height: 14) }
        }
        .accessibilityHidden(true)
    }
}

/// One background job: what it was asked, how it went, and what came of it.
private struct BackgroundJob: View {
    let job: JobRow
    var body: some View {
        PageScroll(spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text(job.task).font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Self.mark(job)
                    Text([ago(job.createdAt), job.costUsd.map { $0.formatted(.currency(code: "USD")) }].compactMap { $0 }.joined(separator: ", "))
                        .font(.subheadline).foregroundStyle(Color.quietInk)
                }
            }
            if let r = job.result { MarkdownText(text: r).textSelection(.enabled) }
            if let e = job.error { Part("What went wrong", spacing: 8) { Text(e).textSelection(.enabled) } }
            if job.result == nil && job.error == nil, job.state == "queued" || job.state == "running" {
                Text(job.state == "running" ? "Otto is working on it. The answer will appear here and in the chat." : "Waiting to start.").foregroundStyle(Color.quietInk)
            }
        }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
    }

    /// Where it stands: a glyph and a word in its colour, the way a coding job's does.
    static func mark(_ job: JobRow) -> some View {
        let ink: Color = switch job.state { case "failed": .redInk; case "done": .greenInk; case "running": .blueInk; default: .quietInk }
        return HStack(spacing: 5) {
            switch job.state {
            case "running": ProgressView().controlSize(.mini)
            case "done": Image(systemName: "checkmark").font(size: 11, weight: .semibold, relativeTo: .caption).accessibilityHidden(true)
            case "failed": Image(systemName: "xmark").font(size: 11, weight: .semibold, relativeTo: .caption).accessibilityHidden(true)
            default: EmptyView()
            }
            Text(job.state.capitalizedFirst).font(size: 14, weight: .medium, relativeTo: .subheadline)
        }
        .foregroundStyle(ink)
    }
}

struct Proactivity: Decodable { let stats: [SourceStats] }
struct Capabilities: Decodable { let entries: [CapRow] }
struct Jobs: Decodable { let jobs: [JobRow] }
struct Triggers: Decodable { let triggers: [DashTrigger] }

// MARK: - Status

/// One moving part: whether it's fine, what it is, and what it last said.
private struct PartRow: View {
    let name: String
    let detail: String
    let ink: Color
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle().fill(ink).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(detail).font(.subheadline).foregroundStyle(Color.quietInk).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

/// Every moving part on the Mac and when it last checked in.
struct StatusScreen: View {
    @Environment(OttoStore.self) private var store
    @Environment(\.scenePhase) private var phase
    /// Read when the page opens and each time the app comes back to the front (Settings is where it changes).
    @State private var allowed: Notifier.Allowed?
    var body: some View {
        Loaded(path: "status") { (s: DashStatus, reload) in
            let bad = s.rows.filter { $0.verdict == "down" || $0.verdict == "degraded" }
            let rest = s.rows.filter { r in !bad.contains { $0.id == r.id } }
            PageScroll {
                Text(bad.isEmpty ? "Everything that’s on is up." : bad.count == 1 ? "\(bad[0].label) needs a look." : "\(bad.count) things need a look.")
                    .font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).fixedSize(horizontal: false, vertical: true)
                if !bad.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(bad) { r in
                            VStack(alignment: .leading, spacing: 8) {
                                if bad.count > 1 { Text(r.label).font(size: 20, weight: .semibold, relativeTo: .title3) }   // alone, the line above has named it
                                Text(r.detail)
                                if r.verdict == "down" { Pill(text: r.verdict, tint: .red) } else { NeedsMark(text: r.verdict) }
                            }
                            .accessibilityElement(children: .combine)
                            .panelBox(18)
                        }
                    }
                }
                Part("On the Mac") {
                    Rows { ForEach(rest) { r in PartRow(name: r.label, detail: r.detail, ink: color(r.verdict)) } }
                }
                Part("This phone") {
                    Rows {
                        PartRow(name: "Live connection", detail: store.connected ? "Connected" : "Not connected", ink: store.connected ? .greenInk : .redInk)
                        if let drop = (store.backend as? LiveBackend)?.lastDrop {
                            // When, in words; what the system said about it, behind a tap.
                            let part = drop.split(separator: ": ", maxSplits: 1).map(String.init)
                            DisclosureGroup {
                                Text(part.last ?? drop).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            } label: { Text("Last disconnected \(part[0])") }
                            .font(.subheadline).foregroundStyle(Color.quietInk).tint(Color.faintInk).padding(.vertical, 12)
                        }
                        // What decides whether this phone can alert you and catch up on its own: the same three
                        // things the Mac is told (Notifier.health), said here too.
                        if let allowed {
                            PartRow(name: "Notifications", detail: allowed == .yes ? "Allowed" : allowed == .no ? "Not allowed" : "Not asked yet", ink: allowed == .yes ? .greenInk : .faintInk)
                        }
                        let refresh = UIApplication.shared.backgroundRefreshStatus == .available
                        PartRow(name: "Background App Refresh", detail: refresh ? "On" : "Off", ink: refresh ? .greenInk : .faintInk)
                        PartRow(name: "Stay connected", detail: Keepalive.enabled ? "On" : "Off", ink: Keepalive.enabled ? .greenInk : .faintInk)
                    }
                }
                .task(id: phase) { allowed = await Notifier.allowed() }
                if !s.repairs.isEmpty {
                    Part("Recent repairs") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(s.repairs.enumerated()), id: \.offset) { _, line in Text(line).font(.footnote.monospaced()).foregroundStyle(Color.quietInk) }
                        }
                        .panelBox()
                    }
                }
            }
            .refreshable { await reload() }
        }
        .pageTitle("Status")
    }

    private func color(_ v: String) -> Color {
        switch v { case "up": .greenInk; case "degraded": .otto; case "down": .redInk; default: .faintInk }
    }
}

// MARK: - Devices

/// Paired apps and dashboards. A dashboard can be signed out from here; an app token only from the Mac.
/// What Otto does without asking: each "Always" you gave on an approval, and the way to take it back.
/// The Mac keeps the list (/app/dash/rules); the card only links here when it has one to show.
struct RulesScreen: View {
    struct Rules: Decodable { let rules: [Rule] }
    struct Rule: Decodable, Identifiable {
        let id: String; let label: String; let created: String; let uses: Int?; let lastUsed: String?
    }
    @Environment(OttoStore.self) private var store
    /// A take-back the Mac didn't confirm: Otto may still be allowed, so it's said, not swallowed.
    @State private var failed = false

    var body: some View {
        Loaded(path: "rules") { (r: Rules, reload) in
            List {
                Section {
                    ForEach(r.rules) { rule in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.label.capitalizedFirst).font(size: 17, weight: .medium, relativeTo: .body)
                            Text(detail(rule)).font(.subheadline).foregroundStyle(Color.quietInk)
                        }
                        .padding(.vertical, 8)
                        .panelRows()
                        .swipeActions {
                            Button("Ask Again", role: .destructive) {
                                Task {
                                    struct Revoked: Decodable { let revoked: Bool }
                                    // `revoked` false is the Mac saying it has no such rule: gone either way. Only no answer is a failure.
                                    let done: Revoked? = await store.backend.dash("rules/\(rule.id)", method: "DELETE")
                                    if done == nil { failed = true }
                                    await reload()
                                }
                            }
                        }
                    }
                } header: {
                    if !r.rules.isEmpty {
                        Lead("Otto does these without asking. Swipe one to be asked again.").textCase(nil).padding(.bottom, 8).partHeader()
                    }
                }
            }
            .pageList()
            .emptyState(r.rules.isEmpty, "Otto asks every time",
                        "Choose Always on an approval and it’s listed here, where you can take it back.")
            .refreshable { await reload() }
        }
        .pageTitle("Allowed without asking")
        .alert("Still allowed", isPresented: $failed) { Button("OK") {} } message: {
            Text("Your Mac didn’t confirm, so Otto may still do this without asking. Try again.")
        }
    }

    private func detail(_ r: Rule) -> String {
        // With its year once that isn't this one: "3 Jan" alone would read as this January.
        let given = dashDate(r.created).map { d in
            let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
            return "Allowed \(d.formatted(Calendar.current.isDate(d, equalTo: .now, toGranularity: .year) ? day : day.year()))"
        }
        let used = switch r.uses ?? 0 {
        case 0: "never used"
        case 1: "used once" + (r.lastUsed.map { ", \(ago($0))" } ?? "")
        case let n: "used \(n.formatted()) times" + (r.lastUsed.map { ", most recently \(ago($0))" } ?? "")
        }
        return [given, used].compactMap { $0 }.joined(separator: ", ").capitalizedFirst
    }
}

struct DevicesScreen: View {
    struct Devices: Decodable { let devices: [Device] }
    struct Me: Decodable { let id: String }
    @Environment(OttoStore.self) private var store
    @State private var me: String?
    /// A sign-out the Mac didn't confirm: that dashboard may still be signed in, so it's said.
    @State private var failed = false

    var body: some View {
        Loaded(path: "devices") { (d: Devices, reload) in
            List {
                Section {
                    ForEach(d.devices.sorted { ($0.lastUsed ?? $0.created) > ($1.lastUsed ?? $1.created) }) { dev in
                        HStack(spacing: 12) {
                            GlyphTile(symbol: dev.origin == nil ? "iphone" : "macbook", size: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(dev.name).font(size: 17, weight: .medium, relativeTo: .body)
                                    if dev.id == me { Pill(text: "this phone") }
                                }
                                Text(detail(dev)).font(.subheadline).foregroundStyle(Color.quietInk)
                            }
                        }
                        .padding(.vertical, 8)
                        .panelRows()
                        .swipeActions {
                            if dev.origin != nil {
                                Button("Sign Out", role: .destructive) {
                                    Task {
                                        struct Revoked: Decodable { let revoked: Bool }
                                        let done: Revoked? = await store.backend.dash("devices/\(dev.id)", method: "DELETE")
                                        if done == nil { failed = true }
                                        await reload()
                                    }
                                }
                            }
                        }
                    }
                } footer: { Text("Swipe a dashboard to sign it out. Sign a phone out from your Mac.").font(.subheadline).foregroundStyle(Color.quietInk).padding(.top, 6) }
            }
            .pageList()
            .refreshable { await reload() }
        }
        .pageTitle("Devices")
        .alert("Still signed in", isPresented: $failed) { Button("OK") {} } message: {
            Text("Your Mac didn’t confirm, so that dashboard may still be signed in. Try again.")
        }
        .task { me = (await store.backend.dash("me") as Me?)?.id }
    }

    private func detail(_ d: Device) -> String {
        var bits: [String] = []
        if let o = d.origin { bits.append("\(d.scope == "write" ? "Can change things" : "Read only"), \(URL(string: o)?.host() ?? o)") } else { bits.append("App") }
        if let ua = d.ua { bits.append(ua) }
        bits.append(d.lastUsed.map { "used \(ago($0))" } ?? "never used")
        if let e = d.expires { bits.append(dashDate(e).map { $0 < .now ? "expired" : "until \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "") }
        return bits.joined(separator: ", ")
    }
}
