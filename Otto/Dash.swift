import SwiftUI

// The web dashboard's views, on the phone. Everything comes from the Mac's
// dashboard API (/app/dash/*, wire contract in otto/dash-types.ts) with the
// app's own token; nothing here is computed on the phone, except the money
// screen's combined total from a Mac that doesn't send one, from public ECB
// rates (see ECB below).

// MARK: - Wire types (the parts the app shows)

struct DashTrigger: Codable, Hashable, Identifiable {
    let id: String; let type: String; let schedule: String?; let gist: String
    let repeating: Bool; let enabled: Bool; let nextRun: Double?; let lastFired: String?
}

struct MemoryItem: Decodable, Identifiable, Hashable {
    let id: String; let store: String; let kind: String; let scope: String; let name: String
    let description: String; let updated: String; let status: String?; let due: String?
    let tags: [String]?; let closedReason: String?; let hits: Int; let lastHitDays: Int?; let badge: String?
}

struct MemoryDetail: Decodable { let body: String }

struct DashMemory: Decodable {
    struct Cluster: Decodable, Identifiable { let id: Int; let size: Int; let label: String; let terms: [String] }
    struct Graph: Decodable { let c: [Int]?; let clusters: [Cluster]? }
    struct Summary: Decodable { let text: String; let note: String }
    let items: [MemoryItem]
    /// The Mac forgets a memory itself when asked (POST memory/forget); absent on a server that can't.
    var canForget: Bool? = nil
    let summary: Summary
    let generatedAt: String
    let graph: Graph
}

struct PersonCard: Decodable, Identifiable {
    struct Note: Decodable, Hashable { let at: String; let text: String }
    var id: String { name }
    let name: String; let relationship: String?; let city: String?; let timezone: String?; let org: String?
    let notes: [Note]; let inbound: Int; let outbound: Int; let lastContact: String?; let mentions: [Int]
}

struct LoopRow: Decodable, Identifiable {
    let id: String; let text: String; let tags: [String]; let createdAt: String; let due: String?
    let status: String?; let closedReason: String?; let closedBy: String?; let closedAt: String?; let deferrals: [String]?
}

struct DashLoops: Decodable {
    struct Close: Decodable { let id: String; let status: String; let reason: String }
    struct Propose: Decodable { let id: String; let text: String; let reason: String }
    struct Avoid: Decodable { let id: String; let text: String; let deferrals: Int }
    struct Plan: Decodable { let close: [Close]; let propose: [Propose]; let avoidance: [Avoid] }
    let open: [LoopRow]; let plan: Plan; let recent: [LoopRow]
}

struct DashMoney: Decodable {
    struct Row: Decodable, Identifiable {
        let id: String; let merchant: String; let amount: Double; let currency: String; let date: String
        let category: String?; let method: String?; let note: String?
    }
    struct Total: Decodable, Hashable { let currency: String; let total: Double; let count: Int }
    struct Month: Decodable { let month: String; let totals: [Total] }
    struct Category: Decodable, Hashable { let category: String; let total: Double; let count: Int }
    let records: [Row]; let byCurrency: [Total]; let byMonth: [Month]; let byCategory: [Category]
    /// Everything in the home currency, converted on the Mac. Nil from one that doesn't send it, or sends it in a way this
    /// build can't read: that costs only itself, not the page.
    let combined: Combined?

    /// One figure on the page: a total, a month's or a category's. Approximate when some of it was converted; `missing`
    /// are the currencies it leaves out, for want of a rate.
    struct Sum: Decodable, Hashable {
        let name: String; let total: Double; let approximate: Bool; let missing: [String]
        private enum Key: String, CodingKey { case month, category, total, approximate, missing }
        init(name: String = "", total: Double) { self.name = name; self.total = total; approximate = false; missing = [] }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            name = try c.decodeIfPresent(String.self, forKey: .month) ?? c.decodeIfPresent(String.self, forKey: .category) ?? ""
            total = try c.decode(Double.self, forKey: .total)
            approximate = (try? c.decode(Bool.self, forKey: .approximate)) ?? false
            missing = (try? c.decode([String].self, forKey: .missing)) ?? []
        }
        func figure(_ currency: String) -> String { (approximate ? "≈ " : "") + money(total, currency) }
        /// The same for VoiceOver, which reads the sign as "almost equal to".
        func said(_ currency: String) -> String {
            (approximate ? "About " : "") + money(total, currency) + (missing.isEmpty ? "" : ", " + DashMoney.without(missing))
        }
    }
    /// "without BRL and USD": what a figure leaves out.
    static func without(_ codes: [String]) -> String { "without " + codes.formatted(.list(type: .and)) }

    struct Combined: Decodable {
        let currency: String; let total: Sum; let rateDate: String?
        /// Newest first, and largest first.
        let byMonth: [Sum]; let byCategory: [Sum]
        private enum Key: String, CodingKey { case currency, rateDate, byMonth, byCategory }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func rows(_ k: Key) -> [Sum] { ((try? c.decode([Lenient<Sum>].self, forKey: k)) ?? []).compactMap(\.value).filter { !$0.name.isEmpty } }
            currency = try c.decode(String.self, forKey: .currency)
            total = try Sum(from: decoder)
            rateDate = try? c.decode(String.self, forKey: .rateDate)
            byMonth = rows(.byMonth); byCategory = rows(.byCategory)
        }
    }

    private enum Key: String, CodingKey { case records, byCurrency, byMonth, byCategory, combined }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        records = try c.decode([Row].self, forKey: .records); byCurrency = try c.decode([Total].self, forKey: .byCurrency)
        byMonth = try c.decode([Month].self, forKey: .byMonth); byCategory = try c.decode([Category].self, forKey: .byCategory)
        combined = try? c.decode(Combined.self, forKey: .combined)
    }

    /// What the main number, the month bars (oldest first) and "Where it went" show, all in one currency.
    struct Shown {
        let currency: String; let total: Sum; let months: [Sum]; let categories: [Sum]
        /// What some bar leaves out that the main number doesn't, and so isn't named under that.
        var barsMissing: [String] { Set(months.flatMap(\.missing)).subtracting(total.missing).sorted() }
    }

    /// In `picked`, that currency alone. With none picked, everything in the home currency; without `combined`, the most
    /// used one, which byCategory is in then.
    func shown(in picked: String?) -> Shown {
        func bars(_ all: [Sum]) -> [Sum] { all.sorted { $0.name < $1.name }.suffix(12) }
        if picked == nil, let c = combined { return Shown(currency: c.currency, total: c.total, months: bars(c.byMonth), categories: c.byCategory) }
        let cur = picked ?? byCurrency.first?.currency ?? "EUR"
        return Shown(currency: cur, total: Sum(total: byCurrency.first { $0.currency == cur }?.total ?? 0),
                     months: bars(byMonth.compactMap { mo in mo.totals.first { $0.currency == cur }.map { Sum(name: mo.month, total: $0.total) } }),
                     categories: byCategory.map { Sum(name: $0.category, total: $0.total) })
    }
}

/// Outside DashMoney's body: Scripts/money-check.sh lifts that struct into a script without WidgetData.
extension DashMoney {
    /// What "This month's spending" shows, from the page read for `now`'s month: the server's totals, the most used
    /// currency first, and its top category (byCategory comes in that currency, largest first). No charge goes over.
    func spending(on now: Date = .now) -> WidgetData.Spending {
        .init(totals: byCurrency.map { .init(currency: $0.currency, total: $0.total) },
              top: byCategory.first.map { .init(category: $0.category.prefix(1).uppercased() + $0.category.dropFirst(), total: $0.total) },   // "Eating out"
              until: Calendar.current.dateInterval(of: .month, for: now)?.end ?? now)
    }
}

/// "2026-11-07", the calendar day `now` is on here. `.iso8601` alone gives the day it is in Greenwich.
func dayKey(_ now: Date = .now) -> String { now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }

/// "2026-11", the money page's month filter, for the month `now` is in here.
func monthKey(_ now: Date = .now) -> String { now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month()) }

struct DashTrips: Decodable {
    struct Zoned: Decodable { let local: String; let zone: String? }
    struct Segment: Decodable {
        let kind: String
        let flight: String?; let carrier: String?; let from: String?; let to: String?; let depart: Zoned?; let arrive: Zoned?
        let name: String?; let city: String?; let checkIn: String?; let checkOut: String?
    }
    struct Trip: Decodable, Identifiable { let id: String; let start: String; let end: String; let segments: [Segment] }
    struct Current: Decodable { let id: String; let mode: String }
    let trips: [Trip]; let current: Current?; let problems: [String: [String]]
}

struct DashPackages: Decodable {
    struct Event: Decodable, Hashable { let at: String; let status: String; let text: String }
    struct Package: Decodable, Identifiable {
        let id: String; let carrier: String; let carrierName: String; let tracking: String?; let trackingUrl: String?
        let merchant: String?; let item: String?; let status: String
        let eta: String?; let etaLatest: String?; let updatedAt: String; let deliveredAt: String?; let events: [Event]
    }
    /// Active first, then delivered in the last 30 days.
    let packages: [Package]

    /// What the "Arriving today" widget shows on `now`'s day: out for delivery today, or due on exactly this day. Not a
    /// window that only starts today (its out-for-delivery mail will say when it's today), nor one stuck with a problem.
    func arriving(on now: Date = .now) -> WidgetData.Arriving {
        let cal = Calendar.current
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()).prefix(10)
        let today = packages.filter { p in
            let out = p.status == "out_for_delivery"
                && p.events.contains { $0.status == "out_for_delivery" && dashDate($0.at).map { cal.isDate($0, inSameDayAs: now) } == true }
            let due = p.eta?.prefix(10) == day && (p.etaLatest ?? p.eta)?.prefix(10) == day && !["delivered", "exception"].contains(p.status)
            return out || due
        }
        return .init(parcels: today.map { .init(id: $0.id, what: $0.item ?? $0.merchant ?? "A package", carrier: $0.carrierName, out: $0.status == "out_for_delivery") },
                     until: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now)
    }
}

struct SourceStats: Decodable, Identifiable {
    var id: String { src }
    let src: String; let sent: Int; let engaged: Int; let silentStreak: Int; let lastSent: String?; let lastEngaged: String?
}

struct CapRow: Decodable, Identifiable {
    let id: String; let at: String; let what: String; let tier: String; let origin: String; let by: String; let revertedAt: String?
}

struct JobRow: Decodable, Identifiable {
    let id: String; let task: String; let state: String; let createdAt: String; let costUsd: Double?
    let result: String?; let error: String?; let notBefore: String?
}

struct DashStatus: Decodable {
    struct Row: Decodable, Identifiable { let id: String; let label: String; let verdict: String; let at: Double?; let detail: String }
    let rows: [Row]; let repairs: [String]
}

struct Device: Decodable, Identifiable {
    let id: String; let name: String; let created: String; let lastUsed: String?
    let scope: String?; let origin: String?; let expires: String?; let ua: String?
}

/// GET health: what the watch sent. `{connected: false}` without a watch; a null reading is no reading, never a zero.
struct DashHealth: Decodable {
    /// All the contact card asks before it offers the row. Show-off mode answers `hidden: true` (otto/showoff.ts).
    struct Probe: Decodable { let connected: Bool; var hidden: Bool? = nil }
    struct Stages: Decodable { let deep: Int; let light: Int; let rem: Int; let awake: Int }
    struct Sleep: Decodable {
        let minutes: Int; let score: Int?; let qualifier: String?; let from: String?; let to: String?
        let stages: Stages; let awakeCount: Int?; let respiration: Double?; let spo2: Double?
    }
    // Garmin's averages and ranges come as it sends them, so they're read as Double and rounded where shown: an Int
    // would throw on 56.4, and one field that throws empties the whole page.
    struct Battery: Decodable { let now: Int; let high: Double?; let highAt: String?; let low: Double? }
    struct Today: Decodable {
        let sleep: Sleep?; let bodyBattery: Battery?; let steps: Int?; let stepGoal: Int   // stepGoal 0: unknown
        let restingHr: Int?; let restingHr7d: Double?
    }
    /// `bodyBattery` is the day's lowest and highest.
    struct Day: Decodable { let date: String; let sleepHours: Double?; let sleepScore: Double?; let steps: Int?; let bodyBattery: [Double]? }
    struct Activity: Decodable { let date: String; let label: String; let km: Double; let minutes: Int }
    /// Nil when the watch has never sent anything, or Garmin couldn't be reached and nothing was saved.
    let syncedAt: String?; let day: String; let stale: Bool
    let today: Today
    /// 14 days, oldest first; the last one is `day`.
    let days: [Day]
    /// `day`'s heart rate as [minute of the day, bpm], ten-minute averages.
    let heartRate: [[Double]]?
    /// Newest first; walks already rolled up per day.
    let activity: [Activity]
}

// MARK: - Calls

extension OttoBackend {
    func dash<T: Decodable>(_ path: String, query: [String: String] = [:], method: String = "GET", body: [String: Any]? = nil) async -> T? {
        guard let data = await dashData(method, path, query: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) },
                                        body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
        else { return nil }
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            #if DEBUG
            print("[dash] \(path): \(error)")
            #endif
            return nil
        }
    }

    /// What this page showed the last time it could be read, and when: for a Mac that's out of reach now.
    func dashKept<T: Decodable>(_ path: String, query: [String: String] = [:]) -> (value: T, at: Date)? {
        guard let kept = dashKept(path, query: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }),
              let value = try? JSONDecoder().decode(T.self, from: kept.data) else { return nil }
        return (value, kept.at)
    }
}

/// Fetches one dashboard endpoint and hands it to `content` with a reload, or says the Mac is out of reach.
struct Loaded<T: Decodable, Content: View>: View {
    let path: String
    var query: [String: String] = [:]
    @ViewBuilder let content: (T, @escaping () async -> Void) -> Content
    @Environment(OttoStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var value: T?
    /// The question `value` answers: one month's total is never shown under another's name.
    @State private var asked: [String: String]?
    @State private var failed = false
    /// When what's on screen was read, and whether a later read failed: it's then old, and the page says how old.
    @State private var loadedAt = Date.now
    @State private var stale = false

    var body: some View {
        Group {
            if let value, asked == query {
                content(value, load)
                    .environment(\.pageKept, stale)
                    .safeAreaInset(edge: .bottom) {
                        if stale {
                            HStack(spacing: 8) {
                                Text("\(why.stale) This is from \(loadedAt.formatted(date: Calendar.current.isDateInToday(loadedAt) ? .omitted : .abbreviated, time: .shortened)).")
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button("Try again") { Task { await load() } }.font(.subheadline.weight(.semibold)).quietButton()
                            }
                            .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
                            // Solid, not glass: rows scrolled under it would read through its words.
                            .background(Color.card, in: .rect(cornerRadius: 24, style: .continuous))
                            .padding(.horizontal, 16).padding(.bottom, 8)
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: stale)
            }
            else if failed, asked == query {
                NothingHere(title: why.title, line: why.detail, asleep: store.asleep || store.noNetwork) {
                    // Sample data has no Mac to try again: the line above says what the page needs.
                    if !(store.backend is MockBackend) { Button("Try again") { failed = false; Task { await load() } }.quietButton() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.ground)
            } else {
                // The colour the page lands on, so nothing flashes first.
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ground)
            }
        }
        .onChange(of: query, initial: true) {
            guard asked != query else { return }
            asked = query; failed = false; stale = false
            // Another question than the one on screen: what it answered last time, or a spinner, until the Mac says.
            guard value != nil else { return }
            let kept: (value: T, at: Date)? = store.backend.dashKept(path, query: query)
            value = kept?.value
            loadedAt = kept?.at ?? .now
        }
        .task(id: query) { await load() }
        // Left open: read again on coming back to it, and once the Mac is back.
        .onChange(of: phase) { if phase == .active { catchUp() } }
        .onChange(of: store.connected) { if store.connected { catchUp() } }
    }

    private func catchUp() {
        guard phase == .active, failed || stale || Date.now.timeIntervalSince(loadedAt) > 60 else { return }
        Task { await load() }
    }

    /// What went wrong, told apart by the Mac's answer (otto/dash.ts): the thing asked for is gone (a 404 for
    /// one item), the Mac has nothing for the page (a 404 for a page: no index yet, or an older Otto), it isn't
    /// set up there (501: calls without a callbot), the token was refused, an error; or no answer at all, with
    /// this phone offline or the Mac out of reach.
    private var why: (title: String, detail: String, stale: String) {
        switch store.backend.dashFailure(path) {
        case 404? where !query.isEmpty && query != DashTasks.query: ("No longer on your Mac", "It may have been removed since.", "Your Mac no longer has this.")
        case 404?: ("Nothing here yet", "Your Mac has nothing for this page. If its Otto is older than this app, update it there.", "Your Mac has nothing for this page now.")
        // It answered, in words this build can't read.
        case nil where !(store.backend is MockBackend): ("This page needs an update", "Your Mac answered in a way this app can’t read. Update the app, or Otto on your Mac.", "This page needs a newer app, or a newer Otto on your Mac.")
        case 501?: ("Not set up on your Mac", "Otto on your Mac isn’t set up for this yet.", "This isn’t set up on your Mac any more.")
        case 401?, 403?: ("Your Mac didn’t accept this phone", "Its token doesn’t open this page. Pair again from the contact card.", "Your Mac didn’t accept this phone.")
        case let code? where code >= 400: ("Otto hit an error", "Your Mac answered with an error (\(code)). Try again in a moment.", "Otto hit an error (\(code)).")
        default:
            if store.noNetwork { ("You’re offline", "Connect to Wi-Fi or mobile data.", "You’re offline.") }
            else {
                ("Can’t reach your Mac",
                 store.backend is MockBackend ? "This page needs your Mac. You’re looking at sample data."
                 : store.backend.isLive ? "Otto didn’t answer. Try again in a moment." : "Check it’s awake and on Tailscale.",
                 "Couldn’t reach your Mac.")
            }
        }
    }

    private func load() async {
        let v: T? = await store.backend.dash(path, query: query)
        guard asked == query, !Task.isCancelled else { return }   // another month was picked meanwhile, or the page left
        if let v { value = v; failed = false; stale = false; loadedAt = .now }
        // No answer at all (not a refusal or a missing page): what this page showed last time, said to be old.
        else if value == nil, store.backend.dashFailure(path) == 0, let kept: (value: T, at: Date) = store.backend.dashKept(path, query: query) {
            value = kept.value; failed = false; stale = true; loadedAt = kept.at
        }
        else if value == nil { failed = true } else { stale = true }
        #if DEBUG
        // `-staleDash`: as if a later read had failed, for screenshots of the line that says so.
        if value != nil, CommandLine.arguments.contains("-staleDash") { stale = true }
        #endif
    }
}

extension EnvironmentValues {
    /// What a Loaded page shows is from before: the Mac didn't answer the last time it was asked.
    @Entry var pageKept = false
}

extension View {
    /// A search field only where there's something to search: an empty page doesn't offer one.
    @ViewBuilder func searchable(if on: Bool, text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        if on { searchable(text: text, prompt: prompt) } else { self }
    }
}

/// A page with nothing to show, laid out the way the system lays one out, with Otto for its picture: breathing and blinking,
/// he says the page works; asleep, that he can't be reached.
struct NothingHere<Actions: View>: View {
    let title: String
    var line: String? = nil
    var asleep = false
    @ViewBuilder let actions: Actions
    var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { OttoAvatar(size: 88, asleep: asleep, pokeable: true).padding(.bottom, 8) }
        } description: { if let line { Text(line) } } actions: { actions }
    }
}

extension View {
    /// A screen with nothing in it (NothingHere), over
    /// the empty list so pull to refresh still works.
    func emptyState(_ empty: Bool, _ title: String, _ description: String? = nil) -> some View {
        overlay {
            if empty {
                NothingHere(title: title, line: description) { EmptyView() }
                    .background(Color.ground)   // the page's own colour
            }
        }
    }
}

extension View {
    /// Behind a sheet's bottom bar: the sheet's own colour, eased in over the 36pt above it, so rows scrolled under
    /// dissolve instead of reading through the buttons (the thread's treatment; a short straight ramp cut a line in half).
    /// `fade`: how much of the ramp shows, 0 to 1. Nothing under the bar, nothing to dissolve: at 0 the last row stays whole.
    func bottomBarFade(_ fade: Double = 1) -> some View {
        background {
            VStack(spacing: 0) {
                LinearGradient(stops: [(0.0, 0.0), (0.1, 0.18), (0.32, 0.38), (0.6, 0.55), (0.85, 0.72), (0.97, 0.88), (1.0, 1.0)].map { .init(color: Color.ground.opacity($0.0), location: $0.1) },
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 36)
                    .opacity(fade)
                Color.ground
            }
            .padding(.top, -36)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Formatting

/// A server timestamp or bare date, as a Date.
func dashDate(_ s: String?) -> Date? { LiveBackend.date(s) }

/// "3 hours ago", or "" without a date.
func ago(_ s: String?) -> String { dashDate(s).map(ago) ?? "" }
func ago(_ d: Date) -> String { d.formatted(.relative(presentation: .named)) }

/// "Mon 12 Oct" for a bare YYYY-MM-DD, read as a calendar day wherever the phone is.
func day(_ s: String) -> String {
    dashDate(s)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? s
}

/// A wall-clock time where it happens ("2026-08-12T14:35" → "Wed 12 Aug, 14:35"), never converted.
func wallClock(_ local: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .gmt; f.dateFormat = "yyyy-MM-dd'T'HH:mm"
    guard let d = f.date(from: String(local.prefix(16))) else { return local }
    var out = Date.FormatStyle(date: .abbreviated, time: .shortened); out.timeZone = .gmt
    return d.formatted(out)
}

func money(_ amount: Double, _ currency: String) -> String { amount.formatted(.currency(code: currency)) }

/// ECB reference rates from frankfurter.dev, for the money screen's combined total when the Mac sends none. Only
/// currency codes go out: no amounts, no token.
enum ECB {
    /// Units of each currency per 1 `base`, as published on `date` (the last ECB working day).
    struct Rates: Decodable, Equatable { let base: String; let date: String; let rates: [String: Double] }

    /// Every total in `base`, or nil when a rate is missing or odd: a guessed rate is a wrong number.
    static func combined(_ totals: [DashMoney.Total], in r: Rates) -> Double? {
        var sum = 0.0
        for t in totals {
            if t.currency == r.base { sum += t.total; continue }
            guard let rate = r.rates[t.currency], rate.isFinite, rate > 0 else { return nil }
            sum += t.total / rate
        }
        return sum
    }

    @MainActor private static var cache: [String: Rates] = [:]

    /// Once a day per base and set of currencies. Nil when offline or the answer is incomplete, and never cached then.
    @MainActor static func rates(_ base: String, _ others: [String]) async -> Rates? {
        let to = others.sorted().joined(separator: ",")
        let key = "\(Date.now.formatted(.iso8601.year().month().day())) \(base) \(to)"
        if let hit = cache[key] { return hit }
        var u = URLComponents(string: "https://api.frankfurter.dev/v1/latest")!
        u.queryItems = [URLQueryItem(name: "from", value: base), URLQueryItem(name: "to", value: to)]
        guard let url = u.url, let (data, res) = try? await URLSession.shared.data(from: url),
              (res as? HTTPURLResponse)?.statusCode == 200,
              let r = try? JSONDecoder().decode(Rates.self, from: data),
              r.base == base, others.allSatisfy({ r.rates[$0] != nil }) else { return nil }
        cache[key] = r
        return r
    }
}

/// A small capsule label: "Open", "never recalled", "down".
struct Pill: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        // Orange is the "needs you" mark: a dot and a word, never a tinted capsule.
        if tint == .orange { NeedsMark(text: text) } else { capsule }
    }

    private var capsule: some View {
        Text(text.prefix(1).uppercased() + text.dropFirst())   // one case for every badge: "Running", "Live"
            .font(size: 13, weight: .medium, relativeTo: .footnote)
            .foregroundStyle(tint == .secondary ? Color.quietInk : tint == .red ? .redInk : tint == .green ? .greenInk : tint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(tint == .red ? Color.redTint : tint == .green ? .greenTint : .raised, in: .capsule)
            .fixedSize()
    }
}
