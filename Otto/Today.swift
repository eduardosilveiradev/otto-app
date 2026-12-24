import SwiftUI

// Your day, as the brief has it: one line of it under Otto's name in the thread, and the whole of it at the top of the
// contact card.

extension CalEvent {
    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
    func over(_ now: Date) -> Bool { end <= now }
    func on(_ now: Date) -> Bool { start <= now && now < end }
    /// "15:30 to 16:15", or just when it starts for one with no length.
    var hours: String {
        let from = start.formatted(date: .omitted, time: .shortened)
        return minutes > 0 ? "\(from) to \(end.formatted(date: .omitted, time: .shortened))" : from
    }
}

enum NextUp {
    /// What's on now, or next today. Nothing from another day: a brief can be hours old.
    static func event(_ brief: Brief?, at now: Date) -> CalEvent? {
        brief?.events.filter { Calendar.current.isDate($0.start, inSameDayAs: now) && !$0.over(now) }.min { $0.start < $1.start }
    }

    /// Under Otto's name: "Dentist in 52 min", "Dentist at 15:30", "Dentist until 16:15"; the date once the day has nothing left.
    static func line(_ brief: Brief?, at now: Date) -> String {
        guard let e = event(brief, at: now) else { return now.formatted(.dateTime.weekday(.wide).day().month(.wide)) }
        return "\(e.title) \(soon(e, now))"
    }

    static func soon(_ e: CalEvent, _ now: Date) -> String {
        if e.on(now) { return "until \(e.end.formatted(date: .omitted, time: .shortened))" }
        let m = Int((e.start.timeIntervalSince(now) / 60).rounded(.up))
        return m < 60 ? "in \(m) min" : "at \(e.start.formatted(date: .omitted, time: .shortened))"
    }

    /// The day in two or three short sentences: what's next, what's late, what's worth reading.
    static func lead(_ brief: Brief, open: [Loop], at now: Date) -> String {
        var out: [String] = []
        if let e = event(brief, at: now) { out.append("\(e.title) is \(e.on(now) ? "on " : "")\(soon(e, now)).") }
        else { out.append(brief.events.contains { Calendar.current.isDate($0.start, inSameDayAs: now) } ? "Nothing else on the calendar today." : "Nothing on the calendar today.") }
        let today = Calendar.current.startOfDay(for: now)
        let late = open.count { $0.due.map { $0 < today } == true }
        if late > 0 { out.append(late == 1 ? "One thing is overdue." : "\(words(late)) things are overdue.") }
        let mail = brief.inbox.count
        if mail > 0 { out.append(mail == 1 ? "One email is worth a look." : "\(words(mail)) emails are worth a look.") }
        return out.joined(separator: " ")
    }

    /// "Two", "Nine", then "10": the app's own words are English whatever the phone's region writes numbers in.
    private static func words(_ n: Int) -> String {
        guard n < 10 else { return "\(n)" }
        let f = NumberFormatter(); f.numberStyle = .spellOut; f.locale = Locale(identifier: "en")
        return (f.string(from: n as NSNumber) ?? "\(n)").capitalized
    }
}

/// The day in order on one panel: what's over in grey, a line where the clock is now, and the next one large.
struct DayPanel: View {
    let events: [CalEvent]
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 58

    var body: some View {
        TimelineView(.everyMinute) { tl in
            let now = tl.date
            let day = events.sorted { $0.start < $1.start }
            let next = day.first { !$0.over(now) }
            VStack(alignment: .leading, spacing: 14) {
                ForEach(day) { e in
                    // The line stands before the first that hasn't started.
                    if e.id == day.first(where: { $0.start > now })?.id { nowLine }
                    row(e, now: now, next: e.id == next?.id)
                }
                if !day.isEmpty, day.allSatisfy({ $0.start <= now }) { nowLine }
            }
            .panelBox(18)
        }
    }

    private func row(_ e: CalEvent, now: Date, next: Bool) -> some View {
        let over = e.over(now)
        let line = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return line {
            Text(e.start, format: .dateTime.hour().minute()).font(.subheadline).monospacedDigit().foregroundStyle(Color.quietInk)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: type.isAccessibilitySize ? nil : column, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(size: next ? 22 : 17, weight: next ? .semibold : .medium, relativeTo: next ? .title2 : .body)
                    .tracking(next ? -0.3 : 0).foregroundStyle(over ? Color.quietInk : .primary)
                // How soon, once that's a matter of minutes; before that its hours say it all.
                if !over { Text(next && !e.on(now) && e.start.timeIntervalSince(now) < 3600 ? "\(e.hours), \(NextUp.soon(e, now))" : e.hours).font(.subheadline).foregroundStyle(Color.quietInk) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(over ? "Over" : "")
    }

    private var nowLine: some View {
        HStack(spacing: 8) {
            Text("Now").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(Color.onSend)
                .padding(.horizontal, 8).padding(.vertical, 3).background(Color.otto, in: .capsule)
            Capsule().fill(Color.otto).frame(height: 2)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - The card's pieces

/// Rows that belong together on one panel, a hairline between them.
struct Rows<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Rectangle().fill(Color.hairline).frame(height: 0.5).padding(.leading, 16) }
                    row.padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                }
            }
        }
        .background(Color.panel, in: .rect(cornerRadius: 24, style: .continuous))
    }
}

/// A row that opens a page: its name, a word about it, and the way in.
struct RowLink<Page: View, Value: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let page: () -> Page
    @ViewBuilder let value: () -> Value
    var body: some View {
        NavigationLink(destination: page) {
            HStack(spacing: 8) {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                value().foregroundStyle(Color.quietInk)
                Image(systemName: "chevron.right").font(size: 13, weight: .semibold, relativeTo: .footnote).foregroundStyle(Color.faintInk).accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 54).contentShape(.rect).padding(.horizontal, -16)   // the whole row takes the tap
        }
        .buttonStyle(.press)
    }
}

extension RowLink where Value == EmptyView {
    init(_ title: LocalizedStringKey, @ViewBuilder page: @escaping () -> Page) { self.init(title: title, page: page, value: { EmptyView() }) }
}

/// A page with something to say before it's opened: its glyph, its figure, and a line about it.
struct LiveTile<Page: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    /// The figure, large. Nil while there's none to show: the tile is then its name and its line.
    var figure: String? = nil
    var line: String? = nil
    var needs = false
    @ViewBuilder let page: () -> Page
    @Namespace private var zoom
    var body: some View {
        // The tile grows into its page and the page shrinks back into the tile: the system's own zoom, which a finger can
        // catch half way and which is a cross-fade under Reduce Motion.
        NavigationLink { page().navigationTransition(.zoom(sourceID: "tile", in: zoom)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(size: 16, weight: .medium, relativeTo: .callout).accessibilityHidden(true)
                    Text(title).font(size: 16, weight: .medium, relativeTo: .callout).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    if needs { Circle().fill(Color.otto).frame(width: 9, height: 9).accessibilityLabel("Needs you") }
                }
                Spacer(minLength: 14).frame(maxHeight: figure == nil ? .infinity : 26)
                if let figure {
                    Text(figure).font(size: 28, weight: .semibold, relativeTo: .title).tracking(-0.6)
                        .lineLimit(1).minimumScaleFactor(0.5).allowsTightening(true).contentTransition(.numericText())
                }
                Text(line ?? " ").font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(2, reservesSpace: figure == nil).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(.primary)
            .padding(16).frame(maxWidth: .infinity, minHeight: 128, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.panel, in: .rect(cornerRadius: 24, style: .continuous))
            .contentShape(.rect(cornerRadius: 24, style: .continuous))
            .matchedTransitionSource(id: "tile", in: zoom) { $0.clipShape(.rect(cornerRadius: 24, style: .continuous)) }
        }
        .buttonStyle(.press)
        .accessibilityElement(children: .combine)
    }
}

/// A page by its glyph and its name, four to a row, the way the Mac's rail has them. At the accessibility sizes the name
/// goes beside the glyph and each gets a row.
struct Place<Page: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    @ViewBuilder let page: () -> Page
    @Environment(\.dynamicTypeSize) private var type
    @Namespace private var zoom
    var body: some View {
        NavigationLink { page().navigationTransition(.zoom(sourceID: "place", in: zoom)) } label: {
            let line = type.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 8))
            line {
                Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                    .frame(maxWidth: type.isAccessibilitySize ? 64 : .infinity, minHeight: 64)
                    .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
                    .matchedTransitionSource(id: "place", in: zoom) { $0.clipShape(.rect(cornerRadius: 20, style: .continuous)) }
                    .accessibilityHidden(true)
                Text(title).font(size: 13, weight: .medium, relativeTo: .footnote).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: type.isAccessibilitySize ? .leading : .center)
            }
            .foregroundStyle(.primary)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
    }
}
