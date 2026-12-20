import Charts
import SwiftUI

// MARK: - Loops

/// Every open loop, what tonight's hygiene pass would do with them, and what it closed lately.
struct LoopsScreen: View {
    var body: some View {
        Loaded(path: "loops") { (l: DashLoops, reload) in LoopsList(l: l, reload: reload) }
            .navigationTitle("Loops").navigationBarTitleDisplayMode(.inline)
    }
}

private struct LoopsList: View {
    let l: DashLoops
    let reload: () async -> Void
    @Environment(OttoStore.self) private var store
    /// Flipped here at once, put back if the Mac doesn't take it.
    @State private var flipped: Set<String> = []

    var body: some View {
        let text = Dictionary(l.open.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        List {
            if !l.open.isEmpty {
                Section {
                    ForEach(l.open) { row($0, closed: flipped.contains($0.id)) }
                } header: { Text("Open · \(l.open.count)") }
            }

            let p = l.plan
            if !p.close.isEmpty || !p.propose.isEmpty || !p.avoidance.isEmpty {
                Section {
                    ForEach(p.close, id: \.id) { c in
                        plan("checkmark.circle", text[c.id] ?? c.id, "Will close it · \(c.reason)")
                    }
                    ForEach(p.propose, id: \.id) { c in plan("questionmark.circle", c.text, "Will ask you · \(c.reason)") }
                    ForEach(p.avoidance, id: \.id) { c in plan("arrow.uturn.right.circle", c.text, "pushed back \(c.deferrals)×") }
                } header: { Text("Overnight tidy-up") } footer: {
                    Text("Runs at \(Self.fiveAM). Closes what’s clearly done, asks you about the rest.")
                }
            }

            if !l.recent.isEmpty {
                Section("Closed lately") {
                    ForEach(l.recent) { row($0, closed: !flipped.contains($0.id)) }
                }
            }
        }
        .emptyState(l.open.isEmpty && l.recent.isEmpty && l.plan.close.isEmpty && l.plan.propose.isEmpty && l.plan.avoidance.isEmpty,
                    "Nothing open", systemImage: "checklist", "Things you said you’d do show up here.")
        .refreshable { await reload() }
    }

    private func row(_ r: LoopRow, closed: Bool) -> some View {
        HStack(spacing: 4) {
            // Its own button beside the link, as in Reminders: the circle closes the loop, the words open it.
            Button { flip(r.id, done: !closed) } label: {
                Image(systemName: closed ? "checkmark.circle.fill" : "circle")   // Reminders' mark, bare
                    .font(.title3.weight(.light)).foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.press)
            .padding(.leading, -9).padding(.vertical, -8)   // the mark stays on the list's edge, the target goes round it
            .accessibilityLabel(closed ? "Reopen" : "Done")
            .accessibilityValue(r.text)
            NavigationLink { LoopPage(text: r.text, meta: meta(r), closed: closed) { await set(r.id, done: $0) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.text).lineLimit(3).strikethrough(closed).foregroundStyle(closed ? .secondary : .primary)
                    let m = meta(r)
                    // Only the date goes red when it's passed, as in Reminders; the rest stays secondary.
                    let due = late(r) ? r.due.map { "was due \(day($0))" } : nil
                    if let due, m.hasPrefix(due) {
                        Text("\(Text(due).foregroundStyle(Color.redInk))\(Text(String(m.dropFirst(due.count))).foregroundStyle(.secondary))")
                            .font(.footnote).lineLimit(2)
                    } else if !m.isEmpty {
                        Text(m).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if store.loopMissed == r.id { Text(OttoStore.loopMissedLine).font(.footnote).foregroundStyle(Color.redInk) }
                }
            }
        }
        .swipeActions {
            Button(closed ? "Reopen" : "Done") { flip(r.id, done: !closed) }.tint(closed ? .gray : .blue)
        }
    }

    /// The tidy-up's 05:00 in the phone's own clock style ("5:00 AM" or "05:00").
    private static var fiveAM: String {
        Calendar.current.date(bySettingHour: 5, minute: 0, second: 0, of: .now)?.formatted(date: .omitted, time: .shortened) ?? "05:00"
    }

    /// Open and past its day. Compared as calendar days ("2026-11-07"), so a time zone can't shift it.
    private func late(_ r: LoopRow) -> Bool {
        guard let due = r.due, r.status == nil || r.status == "open" else { return false }
        return due.prefix(10) < Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    private func meta(_ r: LoopRow) -> String {
        var bits: [String] = []
        if let due = r.due { bits.append("\(late(r) ? "was due" : "due") \(day(due))") }
        if let n = r.deferrals?.count, n > 0 { bits.append("pushed back \(n)×") }
        if let why = r.closedReason { bits.append(why) } else if let at = r.closedAt { bits.append("closed \(ago(at))") }
        if r.status == nil || r.status == "open" { bits.append("opened \(ago(r.createdAt))") }
        return bits.joined(separator: " · ")
    }

    private func plan(_ symbol: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 12) {
            RowIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2)
                Text(sub).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func flip(_ id: String, done: Bool) { Task { await set(id, done: done) } }

    @discardableResult private func set(_ id: String, done: Bool) async -> Bool {
        flipped.formSymmetricDifference([id])
        guard await store.setLoop(id, done: done) else { flipped.formSymmetricDifference([id]); return false }
        await reload()
        flipped.remove(id)
        return true
    }
}

/// One loop in full. It keeps its own word on whether it's closed: closing moves its row to the list's other section,
/// and a page pushed from a row that's gone is never drawn again from the list.
private struct LoopPage: View {
    let text: String; let meta: String
    @State private var closed: Bool
    let set: (Bool) async -> Bool
    @State private var missed = false

    init(text: String, meta: String, closed: Bool, set: @escaping (Bool) async -> Bool) {
        self.text = text; self.meta = meta; self.set = set
        _closed = State(initialValue: closed)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(text).textSelection(.enabled)
                Text(meta).font(.footnote).foregroundStyle(.secondary)
                if missed { Text(OttoStore.loopMissedLine).font(.footnote).foregroundStyle(Color.redInk) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle(closed ? "Closed loop" : "Open loop").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(closed ? "Reopen" : "Done") {
                let to = !closed
                closed = to
                missed = false
                Task { if !(await set(to)) { closed = !to; missed = true } }
            }
        }
    }
}

// MARK: - Money

/// Spend from receipts and bank mail, by month and category. Totals stay per currency; the one
/// combined figure is marked approximate and names its ECB rates.
struct MoneyScreen: View {
    @State private var month: String?
    @State private var currency: String?
    @State private var category: String?

    /// On one month ("2026-11"), as the spending widget opens it; the card's row opens it on all time.
    init(month: String? = nil) { _month = State(initialValue: month) }

    private var query: [String: String] {
        var q: [String: String] = [:]
        q["month"] = month; q["currency"] = currency; q["category"] = category
        return q
    }

    var body: some View {
        Loaded(path: "money", query: query) { (m: DashMoney, reload) in
            MoneyList(m: m, reload: reload, month: $month, currency: $currency, category: $category)
        }
        .navigationTitle("Money").navigationBarTitleDisplayMode(.inline)
    }
}

private struct MoneyList: View {
    let m: DashMoney
    let reload: () async -> Void
    @Binding var month: String?
    @Binding var currency: String?
    @Binding var category: String?
    @Environment(OttoStore.self) private var store
    @State private var rates: ECB.Rates?

    var body: some View {
        // byCategory is in the requested currency, else the most used one.
        let cur = currency ?? m.byCurrency.first?.currency ?? "EUR"
        let top = m.byCategory.map(\.total).max() ?? 0
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(money(m.byCurrency.first { $0.currency == cur }?.total ?? 0, cur))
                        .font(size: 40, weight: .semibold, relativeTo: .largeTitle)   // proportional: a tabular 1 leaves a gap at this size
                        .lineLimit(1).minimumScaleFactor(0.5).allowsTightening(true)
                    Text("\(month.map(monthName) ?? "All time")\(category.map { " · \($0)" } ?? "")")
                        .font(.subheadline).foregroundStyle(Color.quietInk)
                    let others = m.byCurrency.filter { $0.currency != cur }
                    if !others.isEmpty {
                        Text("plus " + others.map { money($0.total, $0.currency) }.joined(separator: ", "))
                            .font(.footnote).foregroundStyle(Color.quietInk)
                    }
                    if let r = rates, m.byCurrency.count > 1, m.byCurrency.first?.currency == r.base,
                       let all = ECB.combined(m.byCurrency, in: r) {
                        let on = dashDate(r.date)?.formatted(.dateTime.day().month(.abbreviated)) ?? r.date
                        Text("≈ \(money(all, r.base)) total · ECB \(on)")
                            .font(.footnote).foregroundStyle(Color.quietInk)
                            .accessibilityLabel("About \(money(all, r.base)) in all, at European Central Bank rates of \(on)")
                    }
                }
                .padding(.vertical, 4)
                HStack {
                    // A word and the up-down chevron, as the approval sheet draws its menu.
                    Menu {
                        Button("All months") { month = nil }
                        ForEach(m.byMonth.map(\.month).sorted(by: >), id: \.self) { mo in Button(monthName(mo)) { month = mo } }
                    } label: { menuLabel(month.map(monthName) ?? String(localized: "All months")) }
                    Spacer()
                    Menu {
                        ForEach(m.byCurrency, id: \.self) { c in Button("\(c.currency) · \(c.count)") { currency = c.currency } }
                    } label: { menuLabel(cur) }
                }
                .tint(Color.actionInk)
            }

            let series = m.byMonth.compactMap { mo in mo.totals.first { $0.currency == cur }.map { (mo.month, $0.total) } }
                .sorted { $0.0 < $1.0 }.suffix(12)
            if series.count > 1 {
                Section("By month · \(cur)") {
                    Chart(Array(series), id: \.0) { mo, total in
                        BarMark(x: .value("Month", String(monthName(mo).prefix(3))), y: .value("Spent", total), width: .fixed(min(28, 135 / CGFloat(series.count))))
                            .foregroundStyle(month == nil || mo == month ? Color.primary : Color.primary.opacity(0.3))
                            .cornerRadius(5)
                    }
                    .chartXAxis { AxisMarks { AxisValueLabel().font(.caption).foregroundStyle(Color.quietInk) } }   // month names, no vertical rules
                    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel().font(.caption).foregroundStyle(Color.quietInk) } }
                    .frame(height: 160)
                    .padding(.vertical, 6)
                }
            }

            if !m.byCategory.isEmpty {
                Section {
                    ForEach(m.byCategory, id: \.self) { c in
                        Button { category = category == c.category ? nil : c.category } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(c.category.prefix(1).uppercased() + c.category.dropFirst())   // sentence case, "Eating out"
                                    if category == c.category { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(.primary) }
                                    Spacer()
                                    Text(money(c.total, cur)).monospacedDigit().foregroundStyle(Color.quietInk).lineLimit(1).layoutPriority(1)
                                }
                                GeometryReader { g in
                                    Capsule().fill(Color.primary.opacity(category == nil || category == c.category ? 1 : 0.25))
                                        .frame(width: top > 0 ? max(4, g.size.width * c.total / top) : 4)
                                }
                                .background(Color.primary.opacity(0.1), in: .capsule)   // a track: without it the fullest bar reads as a divider
                                .frame(height: 4)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowSeparator(.hidden)   // the bars divide the rows: a hairline under each was a second rule
                    }
                } header: { Text("By category · \(cur)") } footer: { Text("Tap one to see only its charges.") }
            }

            Section("Charges · \(m.records.count)") {
                if m.records.isEmpty { Text("None.").foregroundStyle(.secondary) }
                ForEach(m.records) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.merchant)
                            Text([day(r.date), r.category, r.method].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(Color.quietInk)
                        }
                        Spacer(minLength: 8)
                        Text(money(r.amount, r.currency)).monospacedDigit().lineLimit(1).layoutPriority(1)
                    }
                }
            }
        }
        .refreshable { await reload() }
        // The main currency is the most used one, first in byCurrency; it can change with the month.
        .task(id: m.byCurrency.map(\.currency)) {
            let codes = m.byCurrency.map(\.currency)
            guard codes.count > 1 else { return }
            rates = store.backend is MockBackend ? MockDash.rates : await ECB.rates(codes[0], Array(codes.dropFirst()))
        }
    }

    private func monthName(_ ym: String) -> String {
        dashDate(ym + "-01")?.formatted(.dateTime.month(.wide).year()) ?? ym
    }

    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
        }
    }
}

// MARK: - Trips

/// Bookings Otto has on file. Times are where they happen, never converted.
struct TripsScreen: View {
    var body: some View {
        Loaded(path: "trips") { (t: DashTrips, reload) in
            let today = Date.now.formatted(.iso8601.year().month().day())
            let upcoming = t.trips.filter { $0.end >= today }.sorted { $0.start < $1.start }
            let past = t.trips.filter { $0.end < today }.sorted { $0.start > $1.start }
            List {
                if upcoming.isEmpty && !past.isEmpty { Section("Coming up") { Text("No trips planned.").foregroundStyle(.secondary) } }
                ForEach(upcoming) { trip($0, t) }
                if !past.isEmpty {
                    Section {
                        NavigationLink("Past trips · \(past.count)") {
                            List { ForEach(past) { trip($0, t) } }.navigationTitle("Past trips").navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
            }
            .emptyState(t.trips.isEmpty, "No trips", systemImage: "airplane", "Forward a booking confirmation to Otto.")
            .refreshable { await reload() }
        }
        .navigationTitle("Trips").navigationBarTitleDisplayMode(.inline)
    }

    private func trip(_ trip: DashTrips.Trip, _ t: DashTrips) -> some View {
        Section {
            ForEach(Array(trip.segments.enumerated()), id: \.offset) { _, s in
                if s.kind == "flight" {
                    HStack(spacing: 12) {
                        RowIcon(symbol: "airplane")
                        VStack(alignment: .leading, spacing: 2) {
                            Text([s.flight, [s.from, s.to].compactMap { $0 }.joined(separator: " → ")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            if let d = s.depart { Text("departs \(wallClock(d.local))").font(.footnote).foregroundStyle(.secondary) }
                            if let a = s.arrive { Text("arrives \(wallClock(a.local))").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                } else {
                    HStack(spacing: 12) {
                        RowIcon(symbol: "bed.double")
                        VStack(alignment: .leading, spacing: 2) {
                            Text([s.name, s.city].compactMap { $0 }.joined(separator: " · "))
                            if let i = s.checkIn, let o = s.checkOut { Text("\(day(i)) → \(day(o))").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text(trip.start == trip.end ? day(trip.start) : "\(day(trip.start)) – \(day(trip.end))")
                if t.current?.id == trip.id { Pill(text: t.current?.mode == "current" ? "Now" : "Next") }
            }
        } footer: {
            if let ps = t.problems[trip.id], !ps.isEmpty { Text(ps.joined(separator: "\n")).foregroundStyle(Color.ottoInk) }
        }
    }
}

// MARK: - Packages

/// Orders on their way, read from shipping mail on the Mac, and what arrived lately.
struct PackagesScreen: View {
    var body: some View {
        Loaded(path: "packages") { (p: DashPackages, reload) in PackagesList(p: p, reload: reload) }
            .navigationTitle("Packages").navigationBarTitleDisplayMode(.inline)
    }
}

private let stages = ["ordered", "shipped", "in_transit", "out_for_delivery", "delivered"]

struct PackagesList: View {
    let p: DashPackages
    let reload: () async -> Void
    @Environment(OttoStore.self) private var store
    @Environment(\.openURL) private var openURL
    /// Off once the Mac refuses a write (a read-only token), so the action stops being offered.
    @State private var canWrite = true

    var body: some View {
        let active = p.packages.filter { $0.status != "delivered" }
        let delivered = p.packages.filter { $0.status == "delivered" }
        List {
            ForEach(active) { pkg in
                package(pkg, header: pkg.id == active.first?.id ? "On the way · \(active.count)" : nil)
            }
            ForEach(delivered) { pkg in
                package(pkg, header: pkg.id == delivered.first?.id ? "Delivered" : nil)
            }
        }
        .emptyState(p.packages.isEmpty, "No packages", systemImage: "shippingbox", "Packages show up here as shipping emails arrive.")
        .refreshable { await reload() }
    }

    private func package(_ pkg: DashPackages.Package, header: String?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(pkg.item ?? pkg.merchant ?? pkg.carrierName).font(.headline).lineLimit(2)
                if pkg.item != nil, let m = pkg.merchant { Text(m).font(.subheadline).foregroundStyle(.secondary) }
                StageBar(status: pkg.status, events: pkg.events)
                HStack {
                    Text(arrival(pkg)).font(.subheadline.weight(.medium))
                        .foregroundStyle(pkg.status == "exception" ? Color.redInk : .primary)
                    Spacer()
                    Text("Updated \(ago(pkg.updatedAt))").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .swipeActions {
                if canWrite && pkg.status != "delivered" {
                    Button("Mark delivered") { Task { await markDelivered(pkg.id) } }.tint(.green)
                }
            }

            Group {
                // Only a row with somewhere to go is a button.
                if let u = pkg.trackingUrl.flatMap(URL.init(string:)) {
                    Button { openURL(u) } label: { carrierRow(pkg, link: true) }.buttonStyle(.plain)
                } else {
                    carrierRow(pkg, link: false)
                }
            }
            .contextMenu {
                if let t = pkg.tracking {
                    Button("Copy Tracking Number", systemImage: "doc.on.doc") { UIPasteboard.general.string = t }
                }
            }

            if !pkg.events.isEmpty {
                DisclosureGroup("Updates · \(pkg.events.count)") {
                    ForEach(pkg.events.sorted { (dashDate($0.at) ?? .distantPast) > (dashDate($1.at) ?? .distantPast) }, id: \.self) { e in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.text).foregroundStyle(e.status == "exception" ? Color.redInk : .primary)
                            Text(dashDate(e.at)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) ?? e.at)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: { if let header { Text(header) } }
    }

    /// "Arrives Tue 20 Oct", "Arrives 16–20 Oct", "Delivered Mon 19 Oct".
    private func carrierRow(_ pkg: DashPackages.Package, link: Bool) -> some View {
        HStack(spacing: 12) {
            RowIcon(symbol: "shippingbox")
            VStack(alignment: .leading, spacing: 2) {
                Text(pkg.carrierName).foregroundStyle(.primary)
                if let t = pkg.tracking { Text(t).font(.footnote.monospaced()).foregroundStyle(.secondary) }
            }
            Spacer()
            if link { Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.tertiary) }
        }
        .contentShape(.rect)
    }

    private func arrival(_ pkg: DashPackages.Package) -> String {
        if pkg.status == "delivered" {
            let d = dashDate(pkg.deliveredAt) ?? dashDate(pkg.updatedAt)
            return "Delivered" + (d.map { " " + $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) } ?? "")
        }
        if pkg.status == "exception" && pkg.eta == nil { return "Delivery problem" }
        guard let eta = pkg.eta else { return pkg.status == "ordered" ? "Not shipped yet" : "No delivery date yet" }
        // Still on the way after its last possible day: say it was due, as Loops does, not that it arrives.
        if (pkg.etaLatest ?? eta).prefix(10) < Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) {
            return "Was due \(day(eta))"
        }
        if let late = pkg.etaLatest, late != eta, let a = dashDate(eta), let b = dashDate(late), a < b {
            return "Arrives " + (a..<b).formatted(.interval.day().month(.abbreviated))
        }
        return "Arrives \(day(eta))"
    }

    private func markDelivered(_ id: String) async {
        let body = try? JSONSerialization.data(withJSONObject: ["id": id])
        if await store.backend.dashData("POST", "packages/done", query: [], body: body) != nil { await reload(); await store.syncArriving() }
        else { canWrite = false }
    }
}

/// Five segments, ordered → delivered, filled up to where the package is. Red while something's wrong.
private struct StageBar: View {
    let status: String
    let events: [DashPackages.Event]

    var body: some View {
        // An exception sits at the last real stage it reached.
        let reached = stages.firstIndex(of: status)
            ?? events.sorted { $0.at > $1.at }.lazy.compactMap { stages.firstIndex(of: $0.status) }.first
            ?? 2
        // On its way is the text colour: blue is for actions, and this bar is not one.
        let tint: Color = status == "exception" ? .red : status == "delivered" ? .green : .primary
        HStack(spacing: 4) {
            ForEach(stages.indices, id: \.self) { i in
                Capsule().fill(i <= reached ? AnyShapeStyle(tint) : AnyShapeStyle(Color(.tertiarySystemFill))).frame(height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(status.replacingOccurrences(of: "_", with: " "))
    }
}

#Preview("Packages · sample data") {
    // Sample data for the canvas only.
    let json = """
    {"packages":[
     {"id":"a","carrier":"ups","carrierName":"UPS","tracking":"1Z999AA10123456784","trackingUrl":"https://example.com/track",
      "merchant":"Example Store","item":"Desk lamp","status":"in_transit","eta":"2026-10-16","etaLatest":"2026-10-20",
      "updatedAt":"2026-10-14T09:00:00Z","events":[
       {"at":"2026-10-13T08:00:00Z","status":"shipped","text":"Shipped"},
       {"at":"2026-10-14T09:00:00Z","status":"in_transit","text":"Departed facility"}]},
     {"id":"b","carrier":"dhl","carrierName":"DHL","tracking":"JD0000000000","merchant":"Sample Shop","status":"exception",
      "eta":"2026-10-15","updatedAt":"2026-10-14T07:00:00Z","events":[
       {"at":"2026-10-14T07:00:00Z","status":"exception","text":"Address issue"}]},
     {"id":"c","carrier":"usps","carrierName":"USPS","merchant":"Sample Shop","item":"Headphones","status":"delivered",
      "updatedAt":"2026-10-12T15:00:00Z","deliveredAt":"2026-10-12T15:00:00Z","events":[]}
    ]}
    """
    let p = try! JSONDecoder().decode(DashPackages.self, from: Data(json.utf8))
    return NavigationStack { PackagesList(p: p, reload: {}).navigationTitle("Packages") }
        .environment(OttoStore(backend: MockBackend()))
}
