import SwiftUI

// MARK: - Loops

/// Every open loop, what tonight's hygiene pass would do with them, and what it closed lately.
struct LoopsScreen: View {
    var body: some View {
        Loaded(path: "loops") { (l: DashLoops, reload) in LoopsList(l: l, reload: reload) }
            .pageTitle("Loops")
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
                    Lead(summary).openRows(0)
                }
                Section {
                    ForEach(l.open) { row($0, closed: flipped.contains($0.id)) }.openRows(6)
                }
            }

            let p = l.plan
            if !p.close.isEmpty || !p.propose.isEmpty || !p.avoidance.isEmpty {
                Section {
                    ForEach(p.close, id: \.id) { c in plan("checkmark", text[c.id] ?? c.id, "Will close it: \(c.reason)") }.panelRows()
                    ForEach(p.propose, id: \.id) { c in plan("questionmark", c.text, "Will ask you: \(c.reason)") }.panelRows()
                    ForEach(p.avoidance, id: \.id) { c in plan("arrow.uturn.right", c.text, c.deferrals == 1 ? "Pushed back once" : "Pushed back \(c.deferrals) times") }.panelRows()
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        PartTitle("Overnight tidy-up")
                        Text("Runs at \(Self.fiveAM). Closes what’s clearly done, asks you about the rest.")
                            .font(.subheadline).foregroundStyle(Color.quietInk).textCase(nil)
                    }
                    .partHeader()
                }
            }

            if !l.recent.isEmpty {
                Section {
                    ForEach(l.recent) { row($0, closed: !flipped.contains($0.id)) }.openRows(6)
                } header: { PartTitle("Closed lately").partHeader() }
            }
        }
        .pageList()
        .emptyState(l.open.isEmpty && l.recent.isEmpty && l.plan.close.isEmpty && l.plan.propose.isEmpty && l.plan.avoidance.isEmpty,
                    "Nothing open", "Things you said you’d do show up here.")
        .refreshable { await reload() }
    }

    /// "Four open, one overdue."
    private var summary: String {
        let open = l.open.filter { !flipped.contains($0.id) }, past = open.count { late($0) }
        return "\(open.count) open" + (past > 0 ? ", \(past) overdue." : ".")
    }

    private func row(_ r: LoopRow, closed: Bool) -> some View {
        HStack(spacing: 6) {
            // Its own button beside the link, as in Reminders: the circle closes the loop, the words open it.
            Button { flip(r.id, done: !closed) } label: {
                LoopMark(closed: closed).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.press)
            .padding(.leading, -11).padding(.vertical, -6)   // the mark stays on the page's edge, the target goes round it
            .accessibilityLabel(closed ? "Reopen" : "Done")
            .accessibilityValue(r.text)
            NavigationLink { LoopPage(text: r.text, meta: meta(r), closed: closed) { await set(r.id, done: $0) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.text).lineLimit(3).strikethrough(closed).foregroundStyle(closed ? Color.quietInk : .primary)
                    let m = meta(r)
                    // Only the date goes red when it's passed, as in Reminders; the rest stays secondary.
                    let due = late(r) ? r.due.map { "Was due \(day($0))" } : nil
                    if let due, m.hasPrefix(due) {
                        Text("\(Text(due).foregroundStyle(Color.redInk))\(Text(String(m.dropFirst(due.count))).foregroundStyle(Color.quietInk))")
                            .font(.subheadline).lineLimit(2)
                    } else if !m.isEmpty {
                        Text(m).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(2)
                    }
                    if store.loopMissed == r.id { Text(OttoStore.loopMissedLine).font(.footnote).foregroundStyle(Color.redInk) }
                }
            }
        }
        .swipeActions {
            Button(closed ? "Reopen" : "Done") { flip(r.id, done: !closed) }.tint(closed ? .gray : .green)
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
        if let n = r.deferrals?.count, n > 0 { bits.append("pushed back \(n == 1 ? "once" : "\(n) times")") }
        if let why = r.closedReason { bits.append(why) } else if let at = r.closedAt { bits.append("closed \(ago(at))") }
        // One thing about it is enough on a row: when it was opened, only where there's nothing else to say.
        if bits.isEmpty, r.status == nil || r.status == "open" { bits.append("opened \(ago(r.createdAt))") }
        let line = bits.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    private func plan(_ symbol: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2)
                Text(sub).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(3)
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
struct LoopPage: View {
    let text: String; let meta: String
    @State private var closed: Bool
    let set: (Bool) async -> Bool
    @State private var missed = false

    init(text: String, meta: String, closed: Bool, set: @escaping (Bool) async -> Bool) {
        self.text = text; self.meta = meta; self.set = set
        _closed = State(initialValue: closed)
    }

    var body: some View {
        PageScroll(spacing: 14) {
            LoopMark(closed: closed).padding(.top, 8)
            Text(text).font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).textSelection(.enabled)
            if !meta.isEmpty { Text(meta).font(size: 17, relativeTo: .body).foregroundStyle(Color.quietInk) }
            if missed { Text(OttoStore.loopMissedLine).font(.subheadline).foregroundStyle(Color.redInk) }
        }
        .navigationTitle(closed ? "Closed loop" : "Open loop").navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            let flip = Button {
                let to = !closed
                closed = to
                missed = false
                Task { if !(await set(to)) { closed = !to; missed = true } }
            } label: { Text(closed ? "Reopen" : "Done").font(.headline).frame(maxWidth: .infinity) }
                .controlSize(.large)
            Group { if closed { flip.quietButton() } else { flip.mainButton() } }
                .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }
}

// MARK: - Money

/// Spend from receipts and bank mail, by month and category, in the home currency where the Mac converts it: a figure with
/// some of that in it is marked approximate, and the exact totals per currency stay under the main one. From a Mac that
/// doesn't, in the most used currency, with one combined figure marked approximate that names its ECB rates.
struct MoneyScreen: View {
    @State private var month: String?
    @State private var currency: String?
    @State private var category: String?
    /// The home currency, once this Mac has converted into it: the way back from a single currency (see the menu).
    @State private var home: String?

    /// On one month ("2026-11"), as the spending widget opens it; the card's row opens it on all time.
    init(month: String? = nil) { _month = State(initialValue: month) }

    private var query: [String: String] {
        var q: [String: String] = [:]
        q["month"] = month; q["currency"] = currency; q["category"] = category
        return q
    }

    var body: some View {
        Loaded(path: "money", query: query) { (m: DashMoney, reload) in
            MoneyList(m: m, reload: reload, month: $month, currency: $currency, category: $category, home: $home)
        }
        .pageTitle("Money")
    }
}

private struct MoneyList: View {
    let m: DashMoney
    let reload: () async -> Void
    @Binding var month: String?
    @Binding var currency: String?
    @Binding var category: String?
    @Binding var home: String?
    @Environment(OttoStore.self) private var store
    @State private var rates: ECB.Rates?

    var body: some View {
        let shown = m.shown(in: currency)
        let cur = shown.currency
        // Everything in the home currency. Off when one was picked, or the Mac doesn't convert.
        let combined = currency == nil ? m.combined : nil
        // The main currency is the most used one, first in byCurrency; it can change with the month. None to convert here
        // when the Mac has done it.
        let codes = m.combined == nil ? m.byCurrency.map(\.currency) : []
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Menu {
                        Button("All months") { month = nil }
                        ForEach(m.byMonth.map(\.month).sorted(by: >), id: \.self) { mo in Button(monthName(mo)) { month = mo } }
                    } label: { MenuCapsule(text: month.map(monthName) ?? String(localized: "All months")) }
                    Menu {
                        if let home { Button("All in \(home)") { currency = nil } }
                        ForEach(m.byCurrency, id: \.self) { c in Button("\(c.currency), \(c.count) charges") { currency = c.currency } }
                    } label: { MenuCapsule(text: combined == nil ? cur : String(localized: "All in \(cur)")) }
                    if let category { Chip(text: Self.cased(category), on: true) { self.category = nil }.accessibilityHint("Shows every category") }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(shown.total.figure(cur))
                        .font(size: 56, weight: .semibold, relativeTo: .largeTitle).tracking(-1.8)   // proportional: a tabular 1 leaves a gap at this size
                        .lineLimit(1).minimumScaleFactor(0.5).allowsTightening(true)
                        .accessibilityLabel(shown.total.said(cur))
                    let others = m.byCurrency.filter { $0.currency != cur }
                    if !others.isEmpty {
                        // Beside a converted total, every one of them as it was spent.
                        let exact = (combined == nil ? others : m.byCurrency).map { money($0.total, $0.currency) }.joined(separator: ", ")
                        Text(combined == nil ? "Plus " + exact : "Exactly " + exact)
                            .font(size: 17, relativeTo: .body).foregroundStyle(Color.quietInk)
                    }
                    if let combined { under(combined) }
                    if let r = rates, codes.count > 1, codes.first == r.base,
                       let all = ECB.combined(m.byCurrency, in: r) {
                        let on = dashDate(r.date)?.formatted(.dateTime.day().month(.abbreviated)) ?? r.date
                        Text("About \(money(all, r.base)) total, using ECB rates from \(on)")
                            .font(.subheadline).foregroundStyle(Color.quietInk)
                            .accessibilityLabel("About \(money(all, r.base)) in all, at European Central Bank rates of \(on)")
                    }
                }
                if shown.months.count > 1 {
                    months(shown.months, cur)
                    if !shown.barsMissing.isEmpty { note("Some months are " + DashMoney.without(shown.barsMissing)) }
                }
            }

            if !shown.categories.isEmpty {
                Part("Where it went") { categories(shown.categories, cur) }
            }

            if m.records.isEmpty { Text("No charges.").foregroundStyle(Color.quietInk) } else {
                Part("Charges", count: m.records.count, spacing: 20) {
                    ForEach(byDay, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(group.day).font(.subheadline).foregroundStyle(Color.quietInk)
                            ForEach(group.rows) { charge($0) }
                        }
                    }
                }
            }
        }
        .refreshable { await reload() }
        .onChange(of: m.combined?.currency, initial: true) { _, c in if let c { home = c } }
        .task(id: codes) {
            guard codes.count > 1 else { return }
            rates = store.backend is MockBackend ? MockDash.rates : await ECB.rates(codes[0], Array(codes.dropFirst()))
        }
    }

    private func monthName(_ ym: String) -> String {
        dashDate(ym + "-01")?.formatted(.dateTime.month(.wide).year()) ?? ym
    }

    private static func cased(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }   // sentence case, "Eating out"

    /// Under a converted total: the day of its rates, and the currencies it leaves out.
    @ViewBuilder private func under(_ c: DashMoney.Combined) -> some View {
        if c.total.approximate, let date = c.rateDate {
            let on = dashDate(date)?.formatted(.dateTime.day().month(.abbreviated)) ?? date
            note("Converted at rates from \(on)")
        }
        if !c.total.missing.isEmpty { note(Self.cased(DashMoney.without(c.total.missing)) + ", as there’s no exchange rate") }
    }

    private func note(_ text: String) -> some View { Text(text).font(.subheadline).foregroundStyle(Color.quietInk) }

    /// A bar a month, and the way to pick one: the month you're on wears the ink, and a second tap goes back to all of them.
    private func months(_ series: [DashMoney.Sum], _ cur: String) -> some View {
        let top = series.map(\.total).max() ?? 0
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(series, id: \.name) { s in
                let on = month == nil || s.name == month
                Button { month = month == s.name ? nil : s.name } label: {
                    VStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color.primary : Color.raised)
                            .frame(maxWidth: 48)
                            .frame(height: max(6, top > 0 ? 120 * s.total / top : 6))
                        Text(monthName(s.name).prefix(3)).font(size: 13, relativeTo: .footnote).foregroundStyle(on ? .primary : Color.quietInk)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, minHeight: 148, alignment: .bottom).contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel(monthName(s.name)).accessibilityValue(s.said(cur))
                .accessibilityAddTraits(month == s.name ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)   // twelve months share the width
        .panelBox()
        .sensoryFeedback(.selection, trigger: month)
    }

    /// One bar of the whole, a piece a category, and under it each by name. Greys, largest darkest, in the same order as the
    /// names, so a piece is found by where it is as well as by its tone.
    private func categories(_ list: [DashMoney.Sum], _ cur: String) -> some View {
        let all = list.map(\.total).reduce(0, +)
        func ink(_ i: Int) -> Color { Color.primary.opacity(max(0.14, 0.92 * pow(0.62, Double(i)))) }
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 3) {
                    ForEach(Array(list.enumerated()), id: \.element) { i, c in
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(ink(i))
                            .frame(width: max(5, (g.size.width - 3 * CGFloat(list.count - 1)) * (all > 0 ? c.total / all : 0)))
                    }
                }
                .frame(width: g.size.width, alignment: .leading)
            }
            .frame(height: 36).clipShape(.rect(cornerRadius: 12, style: .continuous)).padding(.bottom, 8)
            .accessibilityHidden(true)
            ForEach(Array(list.enumerated()), id: \.element) { i, c in
                Button { category = category == c.name ? nil : c.name } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(ink(i)).frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.cased(c.name))
                            if !c.missing.isEmpty { note(Self.cased(DashMoney.without(c.missing))).accessibilityHidden(true) }   // said with the figure
                        }
                        if category == c.name { Image(systemName: "checkmark").font(.footnote.weight(.semibold)) }
                        Spacer(minLength: 8)
                        Text(c.figure(cur)).monospacedDigit().lineLimit(1).layoutPriority(1).accessibilityLabel(c.said(cur))
                    }
                    .foregroundStyle(category == nil || category == c.name ? .primary : Color.quietInk)
                    .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityHint("Shows only its charges")
                .accessibilityAddTraits(category == c.name ? .isSelected : [])
            }
        }
    }

    private var byDay: [(day: String, rows: [DashMoney.Row])] {
        var out: [(day: String, rows: [DashMoney.Row])] = []
        for r in m.records {
            let d = day(r.date)
            if out.last?.day == d { out[out.count - 1].rows.append(r) } else { out.append((d, [r])) }
        }
        return out
    }

    private func charge(_ r: DashMoney.Row) -> some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: Self.symbol(r.category), size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.merchant)
                let line = [r.category.map(Self.cased), r.method].compactMap { $0 }.joined(separator: ", ")
                if !line.isEmpty { Text(line).font(.subheadline).foregroundStyle(Color.quietInk) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(money(r.amount, r.currency)).fontWeight(.medium).monospacedDigit().lineLimit(1).layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// A glyph for what kind of spending it was, by the word in it: the Mac names categories itself, in the owner's words.
    private static func symbol(_ category: String?) -> String {
        let c = category?.lowercased() ?? ""
        let known = [("grocer", "basket"), ("eat", "fork.knife"), ("food", "fork.knife"), ("restaurant", "fork.knife"), ("bill", "bolt"), ("utilit", "bolt"),
                     ("travel", "airplane"), ("transport", "tram"), ("fuel", "fuelpump"), ("car", "car"), ("home", "house"), ("rent", "house"), ("health", "cross.case"),
                     ("cloth", "tshirt"), ("shop", "bag"), ("subscription", "arrow.triangle.2.circlepath"), ("entertain", "ticket"), ("school", "book"), ("educat", "book"), ("gift", "gift")]
        return known.first { c.contains($0.0) }?.1 ?? "creditcard"
    }
}

// MARK: - Trips

/// Bookings Otto has on file. Times are where they happen, never converted.
struct TripsScreen: View {
    var body: some View {
        Loaded(path: "trips") { (t: DashTrips, reload) in
            let today = dayKey()
            let upcoming = t.trips.filter { $0.end >= today }.sorted { $0.start < $1.start }
            let past = t.trips.filter { $0.end < today }.sorted { $0.start > $1.start }
            PageScroll {
                if upcoming.isEmpty && !past.isEmpty { Lead("No trips planned.") }
                ForEach(upcoming) { trip($0, t) }
                if !past.isEmpty {
                    NavigationLink {
                        PageScroll { ForEach(past) { trip($0, t) } }.navigationTitle("Past trips").navigationBarTitleDisplayMode(.inline)
                    } label: { MoreRow(text: "Past trips", count: past.count) }
                    .buttonStyle(.press)
                }
            }
            .emptyState(t.trips.isEmpty, "No trips", "Forward a booking confirmation to Otto.")
            .refreshable { await reload() }
        }
        .pageTitle("Trips")
    }

    private func trip(_ trip: DashTrips.Trip, _ t: DashTrips) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(trip.start == trip.end ? day(trip.start) : "\(day(trip.start)) to \(day(trip.end))")
                    .font(size: 20, weight: .semibold, relativeTo: .title3).accessibilityAddTraits(.isHeader)
                if t.current?.id == trip.id { Pill(text: t.current?.mode == "current" ? "Now" : "Next") }
            }
            .padding(.bottom, 2)
            ForEach(Array(trip.segments.enumerated()), id: \.offset) { _, s in
                if s.kind == "flight" { flight(s) } else { stay(s) }
            }
            if let ps = t.problems[trip.id], !ps.isEmpty {
                ForEach(ps, id: \.self) { Text($0).font(.subheadline).foregroundStyle(Color.ottoInk) }
            }
        }
    }

    /// A flight as its ticket has it: where from and where to in the airports' own letters, the times under each.
    private func flight(_ s: DashTrips.Segment) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Text(s.from ?? "—").font(size: 34, weight: .semibold, relativeTo: .largeTitle).tracking(-0.6)
                HStack(spacing: 6) {
                    Capsule().fill(Color.hairline).frame(height: 2)
                    Image(systemName: "airplane").font(size: 16, weight: .medium, relativeTo: .callout).foregroundStyle(Color.quietInk)
                    Capsule().fill(Color.hairline).frame(height: 2)
                }
                .accessibilityHidden(true)
                Text(s.to ?? "—").font(size: 34, weight: .semibold, relativeTo: .largeTitle).tracking(-0.6)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) { ends(s) }
                VStack(alignment: .leading, spacing: 10) { ends(s) }
            }
            let name = [s.carrier, s.flight].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            if !name.isEmpty { Text(name).font(.subheadline).foregroundStyle(Color.quietInk) }
        }
        .panelBox(18)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func ends(_ s: DashTrips.Segment) -> some View {
        if let d = s.depart { moment("Departs", d.local) }
        Spacer(minLength: 16)
        if let a = s.arrive { moment("Arrives", a.local) }
    }

    private func moment(_ word: LocalizedStringKey, _ local: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(word).font(.subheadline).foregroundStyle(Color.quietInk)
            Text(wallClock(local)).fontWeight(.medium).monospacedDigit()
        }
        .fixedSize()
    }

    private func stay(_ s: DashTrips.Segment) -> some View {
        HStack(spacing: 14) {
            GlyphTile(symbol: "bed.double", size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text([s.name, s.city].compactMap { $0 }.joined(separator: ", ")).fontWeight(.medium)
                if let i = s.checkIn, let o = s.checkOut { Text("\(day(i)) to \(day(o))").font(.subheadline).foregroundStyle(Color.quietInk) }
            }
        }
        .panelBox(14)
        .accessibilityElement(children: .combine)
    }
}

/// The way to the rest of something: past trips, what's done or paused.
struct MoreRow: View {
    let text: LocalizedStringKey
    let count: Int
    var body: some View {
        HStack(spacing: 8) {
            Text(text)
            Text(count, format: .number).foregroundStyle(Color.quietInk)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(size: 13, weight: .semibold, relativeTo: .footnote).foregroundStyle(Color.faintInk).accessibilityHidden(true)
        }
        .foregroundStyle(.primary).panelBox()
    }
}

// MARK: - Packages

/// Orders on their way, read from shipping mail on the Mac, and what arrived lately.
struct PackagesScreen: View {
    var body: some View {
        Loaded(path: "packages") { (p: DashPackages, reload) in PackagesList(p: p, reload: reload) }
            .pageTitle("Packages")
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
    /// The package the last "Mark delivered" didn't take for, and why.
    @State private var missed: (id: String, why: String)?

    var body: some View {
        let active = p.packages.filter { $0.status != "delivered" }
        let delivered = p.packages.filter { $0.status == "delivered" }
        PageScroll {
            if !active.isEmpty {
                VStack(spacing: 12) { ForEach(active) { package($0) } }
            }
            if !delivered.isEmpty {
                Part("Delivered") { ForEach(delivered) { package($0) } }
            }
        }
        .emptyState(p.packages.isEmpty, "No packages", "Packages show up here as shipping emails arrive.")
        .refreshable { await reload() }
    }

    private func package(_ pkg: DashPackages.Package) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(arrival(pkg)).font(size: 24, weight: .semibold, relativeTo: .title2).tracking(-0.4)
                    .foregroundStyle(pkg.status == "exception" ? Color.redInk : .primary)
                Text([pkg.item, pkg.merchant].compactMap { $0 }.isEmpty ? pkg.carrierName : [pkg.item, pkg.merchant].compactMap { $0 }.joined(separator: ", "))
                    .foregroundStyle(Color.quietInk).lineLimit(2)
            }
            StageBar(status: pkg.status, events: pkg.events)
            // Only a row with somewhere to go is a button.
            Group {
                if let u = pkg.trackingUrl.flatMap(URL.init(string:)) {
                    Button { openURL(u) } label: { carrierRow(pkg, link: true) }.buttonStyle(.press)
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
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(pkg.events.sorted { (dashDate($0.at) ?? .distantPast) > (dashDate($1.at) ?? .distantPast) }, id: \.self) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.text).foregroundStyle(e.status == "exception" ? Color.redInk : .primary)
                                Text(dashDate(e.at)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) ?? e.at)
                                    .font(.subheadline).foregroundStyle(Color.quietInk)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.top, 12)
                } label: { Text(pkg.events.count == 1 ? "1 update" : "\(pkg.events.count) updates").foregroundStyle(.primary) }
                .tint(Color.faintInk)
            }
            if canWrite && pkg.status != "delivered" {
                Button { Task { await markDelivered(pkg.id) } } label: { Text("Mark delivered").font(.headline).frame(maxWidth: .infinity) }
                    .quietButton().controlSize(.large)
            }
            if let missed, missed.id == pkg.id { Text(missed.why).font(.subheadline).foregroundStyle(Color.redInk) }
        }
        .panelBox(18)
    }

    private func carrierRow(_ pkg: DashPackages.Package, link: Bool) -> some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: "shippingbox", size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(pkg.carrierName).foregroundStyle(.primary)
                Text(pkg.tracking ?? "Updated \(ago(pkg.updatedAt))").font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if link { Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.faintInk).accessibilityHidden(true) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// "Arrives Tue 20 Oct", "Arrives 16–20 Oct", "Delivered Mon 19 Oct".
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
        missed = nil
        if await store.backend.dashData("POST", "packages/done", query: [], body: body) != nil { await reload(); await store.syncArriving(); return }
        let code = store.backend.dashFailure("packages/done")
        // It isn't on the Mac's list any more (delivered meanwhile, or long gone): the list says so once it's read again.
        if code == 404 { await reload(); return }
        if let code, (400..<500).contains(code) {
            canWrite = false
            missed = (id, String(localized: "Your Mac doesn’t let this phone change packages."))
        } else { missed = (id, OttoStore.loopMissedLine) }
        if let missed { AccessibilityNotification.Announcement(missed.why).post() }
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
        let tint: Color = status == "exception" ? .redInk : status == "delivered" ? .greenInk : .primary
        HStack(spacing: 5) {
            ForEach(stages.indices, id: \.self) { i in
                Capsule().fill(i <= reached ? tint : Color.raised).frame(height: 8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(status.replacingOccurrences(of: "_", with: " "))
    }
}

#Preview("Packages, sample data") {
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
