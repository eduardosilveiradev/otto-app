import SwiftUI

// What Otto has scheduled: the chip a reply carries when it armed something
// ("scheduled" on the message frame), the full trigger behind it, and the list
// of everything armed. All from the dashboard API's triggers routes.

struct TriggerDetail: Decodable {
    let id: String; let type: String; let schedule: String?; let gist: String
    let repeating: Bool; let enabled: Bool; let nextRun: Double?; let lastFired: String?
    let action: String; let condition: String?; let tz: String?; let createdAt: String
}

extension DashTrigger {
    var next: Date? { nextRun.map { Date(timeIntervalSince1970: $0 / 1000) } }
    /// When it runs, in words, and how soon: one line for Schedules and Activity alike.
    var whenLine: String {
        let line = scheduleLine(type: type, schedule: schedule, repeating: repeating, next: next)
        if !enabled { return lastFired.map { "ran \(ago($0))" } ?? "paused" }
        if repeating, let n = next { return "\(line), next \(ago(n))" }
        if let n = next { return "\(line), \(ago(n))" }
        return line
    }
    var icon: String { type == "email" ? "envelope.badge" : repeating ? "repeat" : "alarm" }
}

/// "Tue 27 Oct, 03:00", "Every day at 08:57", "When matching mail arrives".
func scheduleLine(type: String, schedule: String?, repeating: Bool, next: Date?) -> String {
    if type == "email" { return "When matching mail arrives" }
    if repeating, let s = schedule { return humanCron(s) ?? s }
    guard let next else { return schedule ?? "" }
    // "Today at 4:35 PM", "Tomorrow at 9:00 AM", as first-party apps say it; later days keep their date.
    if Calendar.current.isDateInToday(next) || Calendar.current.isDateInTomorrow(next) {
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true
        return f.string(from: next)
    }
    return next.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
}

/// The common shapes of a 5-field cron in words; nil for anything else, which then shows as written.
func humanCron(_ s: String) -> String? {
    let f = s.split(separator: " ").map(String.init)
    guard f.count == 5, f[2] == "*", f[3] == "*" else { return nil }
    if let n = f[0].stepValue, f[1] == "*" { return "Every \(n) minutes" }
    if let n = f[1].stepValue, let m = Int(f[0]) { return "Every \(n) hours at :\(String(format: "%02d", m))" }
    guard let m = Int(f[0]), let h = Int(f[1]) else { return nil }
    // In the phone's own clock style: "7:30 AM" or "07:30", as every other time on screen.
    let at = Calendar.current.date(from: DateComponents(hour: h, minute: m))?.formatted(date: .omitted, time: .shortened)
        ?? String(format: "%02d:%02d", h, m)
    let names = Calendar.current.weekdaySymbols   // Sunday first, as cron counts
    switch f[4] {
    case "*": return "Every day at \(at)"
    case "1-5": return "Weekdays at \(at)"
    case "0,6", "6,0": return "Weekends at \(at)"
    default:
        let days = f[4].split(separator: ",").compactMap { Int($0) }.map { names[$0 % 7] }
        return days.isEmpty ? nil : "\(days.formatted(.list(type: .and))) at \(at)"
    }
}

private extension String {
    var stepValue: Int? { hasPrefix("*/") ? Int(dropFirst(2)) : nil }
}

/// Sits inside Otto's bubble under the text: what was just scheduled, tap for the whole of it.
struct ScheduleChip: View {
    let trigger: DashTrigger
    #if DEBUG
    /// `-scheduleOpen`: the chip's sheet already up and at full height, for screenshots.
    private static let shot = CommandLine.arguments.contains("-scheduleOpen")
    #else
    private static let shot = false
    #endif
    @State private var open = shot
    @Environment(OttoStore.self) private var store
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 12) {
                GlyphTile(symbol: trigger.icon, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(trigger.gist).font(size: 15, weight: .semibold, relativeTo: .subheadline).foregroundStyle(.primary).lineLimit(type.isAccessibilitySize ? nil : 2)
                    Text(scheduleLine(type: trigger.type, schedule: trigger.schedule, repeating: trigger.repeating, next: trigger.next))
                        .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(Color.faintInk)
            }
            .chipBox()
        }
        .buttonStyle(.press)
        .accessibilityLabel("Scheduled: \(trigger.gist)")
        .sheet(isPresented: $open) {
            NavigationStack {
                ScheduleDetail(id: trigger.id)
                    .toolbar { Button("Done") { open = false } }
            }
            .buttonStyle(.automatic)   // not the chip's plain style, which would come down into its sheet
            .environment(store)
            .presentationDetents(Self.shot ? [.large] : [.medium, .large]).presentationBackground(Color.ground)
        }
    }
}

struct ScheduleDetail: View {
    let id: String
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Loaded(path: "triggers/item", query: ["id": id]) { (t: TriggerDetail, reload) in
            detail(t).refreshable { await reload() }
        }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
    }

    private func detail(_ t: TriggerDetail) -> some View {
        let next = t.nextRun.map { Date(timeIntervalSince1970: $0 / 1000) }
        return PageScroll(spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                GlyphTile(symbol: t.type == "email" ? "envelope.badge" : t.repeating ? "repeat" : "alarm", size: 48)
                Text(t.gist.capitalizedFirst).font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).accessibilityAddTraits(.isHeader)
                if !t.enabled { Pill(text: t.lastFired == nil ? "paused" : "done") }
            }
            VStack(alignment: .leading, spacing: 12) {
                Fact(t.repeating ? "Repeats" : "Runs", scheduleLine(type: t.type, schedule: t.schedule, repeating: t.repeating, next: next))
                if t.repeating, t.enabled, let next { Fact("Next", next.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())) }
                if let tz = t.tz { Fact("Time zone", tz) }
                if let last = t.lastFired { Fact("Last ran", ago(last)) }
                Fact("Set up", ago(t.createdAt))
            }
            .panelBox(18)
            if let c = t.condition { Part("Watching for", spacing: 8) { Text(c) } }
            Part("What Otto will do", spacing: 8) { Text(t.action).textSelection(.enabled) }
            // Otto changes its own schedules, so both open the composer on the words that ask it: you finish
            // the sentence or just send, and Otto answers in the chat. The schedule goes in by a slug of its
            // line, as a memory does: its words come from the Mac and could be anything, and what's sent from
            // here is sent as you.
            if t.enabled {
                let name = MemoryDetailScreen.slug(t.gist)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        // Coloured here, not left to the tint: opened from a chip, the sheet inherits the bubble's ink.
                        Button { ask("change schedule \(name): ") } label: { Text("Change").frame(maxWidth: .infinity) }.quietButton(ink: .actionInk)
                        Button(role: .destructive) { ask("stop schedule \(name)") } label: { Text(t.repeating ? "Stop It" : "Cancel It").frame(maxWidth: .infinity) }.quietButton(ink: .redInk)
                    }
                    .font(.headline).controlSize(.large)
                    Text("Opens the chat with the words ready. Nothing changes until you send them.").font(.subheadline).foregroundStyle(Color.quietInk)
                }
            }
        }
    }

    private func ask(_ words: String) { store.prefill = words; dismiss() }
}

/// Everything armed, soonest first, and what has already run.
struct SchedulesScreen: View {
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        Loaded(path: "triggers") { (t: Triggers, reload) in list(t).refreshable { await reload() } }
            .pageTitle("Schedules")
    }

    private func list(_ t: Triggers) -> some View {
        let on = t.triggers.filter(\.enabled)
        let once = on.filter { $0.type == "cron" && !$0.repeating }.sorted { ($0.nextRun ?? .infinity) < ($1.nextRun ?? .infinity) }
        let repeating = on.filter { $0.type == "cron" && $0.repeating }.sorted { ($0.nextRun ?? .infinity) < ($1.nextRun ?? .infinity) }
        let mail = on.filter { $0.type == "email" }
        let off = t.triggers.filter { !$0.enabled }.sorted { ($0.lastFired ?? "") > ($1.lastFired ?? "") }
        return PageScroll {
            if on.isEmpty && !off.isEmpty { Lead("Nothing scheduled.") }
            if !once.isEmpty { Part("Coming up") { grid(once) } }
            if !repeating.isEmpty { Part("Repeating") { grid(repeating) } }
            if !mail.isEmpty { Part("Watching mail") { grid(mail) } }
            if !off.isEmpty {
                NavigationLink {
                    PageScroll { grid(off) }.navigationTitle("Done or paused").navigationBarTitleDisplayMode(.inline)
                } label: { MoreRow(text: "Done or paused", count: off.count) }
                .buttonStyle(.press)
            }
        }
        .emptyState(t.triggers.isEmpty, "Nothing scheduled", "Ask Otto to remind you, or to check something on a schedule.")
    }

    /// Two across: what sets it off, what it is, and when it's next.
    private func grid(_ list: [DashTrigger]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: type.isAccessibilitySize || list.count == 1 ? 1 : 2), spacing: 10) {   // one on its own has the row
            ForEach(list) { t in
                NavigationLink { ScheduleDetail(id: t.id) } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        GlyphTile(symbol: t.icon)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.gist.capitalizedFirst).font(size: 16, weight: .medium, relativeTo: .callout).lineLimit(4)
                            Text(t.whenLine.prefix(1).uppercased() + t.whenLine.dropFirst()).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(3)
                        }
                    }
                    .foregroundStyle(.primary).multilineTextAlignment(.leading)
                    .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
                    .contentShape(.rect(cornerRadius: 20, style: .continuous))
                    .opacity(t.enabled ? 1 : 0.6)
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.press)
            }
        }
    }
}
