import SwiftUI

// Your day, as the brief has it: one line of it under Otto's name in the thread, and the whole of it on the contact card.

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
}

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
