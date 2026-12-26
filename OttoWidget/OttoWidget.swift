import SwiftUI
import WidgetKit

/// Otto outside the app: a Home Screen tile that opens the conversation (and says when an approval
/// is waiting on you), a Lock Screen one that opens talk mode, and a call or a talk in progress on the Lock
/// Screen and in the Dynamic Island. The tiles go through the app's own otto:// links (OttoApp's onOpenURL).
@main
struct OttoWidgets: WidgetBundle {
    var body: some Widget {
        OttoChatWidget()
        OttoArrivingWidget()
        OttoSpendingWidget()
        OttoWalkieWidget()
        OttoWalkieControl()
        OttoCallActivity()
        OttoTalkActivity()
        OttoFlightActivity()
    }
}

struct DoorEntry: TimelineEntry {
    let date: Date
    /// An approval waiting on you, from the app; nil once the Mac would have dropped it.
    var ask: WidgetData.Ask? = nil
}

/// The app reloads the tile when what's waiting changes; the timeline itself only has to clear it at its expiry.
struct DoorProvider: TimelineProvider {
    func placeholder(in context: Context) -> DoorEntry { DoorEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (DoorEntry) -> Void) { completion(entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DoorEntry>) -> Void) {
        let now = entry()
        guard let ask = now.ask else { return completion(Timeline(entries: [now], policy: .never)) }
        completion(Timeline(entries: [now, DoorEntry(date: ask.expires)], policy: .never))
    }
    private func entry() -> DoorEntry {
        DoorEntry(date: .now, ask: WidgetData.ask.flatMap { $0.expires > .now ? $0 : nil })
    }
}

struct OttoChatWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.otto.chat", provider: DoorProvider()) { entry in
            ChatDoor(ask: entry.ask)
                .containerBackground(Color.ground, for: .widget)
                // With an approval waiting, straight to its sheet; otherwise the thread.
                .widgetURL(URL(string: entry.ask == nil ? "otto://chat" : "otto://approval"))
        }
        .configurationDisplayName("Message Otto")
        .description("Opens your conversation with Otto, and shows an approval waiting on you.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

struct OttoWalkieWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.otto.walkie", provider: WalkieProvider()) { _ in
            WalkieDoor()
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
                .widgetURL(URL(string: "otto://walkie"))
        }
        .configurationDisplayName("Talk with Otto")
        .description("Opens talk mode: talk hands-free, and Otto answers out loud.")
        .supportedFamilies([.accessoryCircular])
    }
}

/// The round Lock Screen one never changes.
struct WalkieProvider: TimelineProvider {
    func placeholder(in context: Context) -> DoorEntry { DoorEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (DoorEntry) -> Void) { completion(DoorEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DoorEntry>) -> Void) {
        completion(Timeline(entries: [DoorEntry(date: .now)], policy: .never))
    }
}

/// The small tile: Otto's face, and under it the field you'd write to it in, or, when an approval is
/// waiting, what it asks and until when (orange marks what needs you, and Send; the rest is the text colours).
struct ChatDoor: View {
    var ask: WidgetData.Ask?
    @Environment(\.widgetFamily) private var family
    var body: some View {
        if family == .accessoryRectangular { lockScreen } else { tile }
    }

    /// The Lock Screen's line: who, and what's waiting (hidden while locked, as below) or what a tap does.
    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                OttoEyes(size: 18, colour: .primary).frame(width: 18, height: 18)
                Text(ask == nil ? "Otto" : "Otto needs you").font(.headline).widgetAccentable()
            }
            if let ask {
                Text(ask.text).font(.subheadline).lineLimit(1).privacySensitive()
                Text("Until \(ask.expires, style: .time)").font(.caption)
            } else {
                Text("Message").font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(DoorLabel(waiting: ask != nil))
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let ask {
                HStack(alignment: .top) {
                    OttoFace(size: 38)
                    Spacer(minLength: 0)
                    Circle().fill(Color.tangerine).frame(width: 11, height: 11).widgetAccentable()
                        .accessibilityLabel("Otto needs you")
                }
                Spacer(minLength: 6)
                // What it asks (an amount, a payee) is hidden while the phone is locked, as in StandBy.
                Text(ask.text).font(.headline).lineLimit(3).minimumScaleFactor(0.85).privacySensitive()
                Text("Until \(ask.expires, style: .time)").font(.footnote).foregroundStyle(Color.quiet).padding(.top, 2)
            } else {
                OttoFace(size: 66)
                Spacer(minLength: 6)
                HStack(spacing: 0) {
                    Text("Message").font(.subheadline).foregroundStyle(Color.quiet).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(white: 0.1))
                        .frame(width: 28, height: 28).background(Color.tangerine, in: .circle).widgetAccentable()
                }
                .padding(.leading, 14).padding(.trailing, 5).frame(height: 38)
                .background(Color.raised, in: .capsule)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .modifier(DoorLabel(waiting: ask != nil))
    }
}

/// What VoiceOver reads. With something waiting it reads the tile's own texts (the dot says "Otto needs you"),
/// so what it asks keeps their privacy (hidden while locked); one label written over them would read it regardless.
struct DoorLabel: ViewModifier {
    let waiting: Bool
    func body(content: Content) -> some View {
        if waiting {
            content.accessibilityElement(children: .combine)
        } else {
            content.accessibilityElement(children: .ignore).accessibilityLabel("Message Otto")
        }
    }
}

struct ArrivingEntry: TimelineEntry {
    let date: Date
    var parcels: [WidgetData.Arriving.Parcel] = []
    /// The app has read today's packages. Without that "nothing today" would be a guess.
    var known = true
}

/// The app writes today's packages and reloads this; the timeline itself only has to clear them at midnight.
struct ArrivingProvider: TimelineProvider {
    /// For the widget gallery and the placeholder only.
    private let sample = ArrivingEntry(date: .now, parcels: [.init(id: "sample", what: "Running shoes", carrier: "DHL", out: true)])
    func placeholder(in context: Context) -> ArrivingEntry { sample }
    func getSnapshot(in context: Context, completion: @escaping (ArrivingEntry) -> Void) {
        let now = entry().0
        completion(context.isPreview && now.parcels.isEmpty ? sample : now)
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ArrivingEntry>) -> Void) {
        let (now, until) = entry()
        completion(Timeline(entries: until.map { [now, ArrivingEntry(date: $0, known: false)] } ?? [now], policy: .never))
    }
    private func entry() -> (ArrivingEntry, Date?) {
        guard let a = WidgetData.arriving, a.until > .now else { return (ArrivingEntry(date: .now, known: false), nil) }
        return (ArrivingEntry(date: .now, parcels: a.parcels), a.until)
    }
}

struct OttoArrivingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.otto.arriving", provider: ArrivingProvider()) { entry in
            ArrivingDoor(parcels: entry.parcels, known: entry.known)
                .containerBackground(Color.ground, for: .widget)
                .widgetURL(URL(string: "otto://packages"))
        }
        .configurationDisplayName("Arriving today")
        .description("Shows a package that’s out for delivery or due today, and its carrier.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

/// What's coming today and who brings it; a tap opens Packages, where Mark delivered is. Orange marks a day
/// with something to stay in for. Item names show while the phone is locked (that glance is the point), tracking
/// numbers never: the app doesn't hand them over.
struct ArrivingDoor: View {
    let parcels: [WidgetData.Arriving.Parcel]
    let known: Bool
    /// As the spending widget says it: opening Otto is what reads them.
    private var none: LocalizedStringKey { known ? "Nothing today" : "Tap to update" }
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular { lockScreen } else { tile }
    }

    private var title: String { parcels.isEmpty ? "Packages" : parcels.count > 1 ? "\(parcels.count) arriving today" : "Arriving today" }

    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: "shippingbox.fill").imageScale(.small).accessibilityHidden(true)
                Text(title)
            }
            .font(.headline).lineLimit(1).minimumScaleFactor(0.75).widgetAccentable()   // shrinks a little at the largest sizes before it's cut
            if let p = parcels.first {
                Text(parcels.count > 1 ? parcels.map(\.what).joined(separator: ", ") : p.what).font(.subheadline).lineLimit(parcels.count > 1 ? 2 : 1)
                if parcels.count == 1 { Text(line(p)).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75) }
            } else {
                Text(none).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: "shippingbox").font(.system(size: 19, weight: .medium))
                .foregroundStyle(parcels.isEmpty ? Color.quiet : .tangerine)
                .frame(width: 42, height: 42).background(Color.raised, in: .rect(cornerRadius: 13, style: .continuous))
                .widgetAccentable().accessibilityHidden(true)
            Spacer(minLength: 6)
            if let p = parcels.first, parcels.count == 1 {
                // The thing itself leads; when and who are the line under it.
                Text(p.what).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                Text(p.out ? line(p) : "Today with \(p.carrier)").font(.footnote).foregroundStyle(Color.quiet).lineLimit(2).minimumScaleFactor(0.85)
            } else if parcels.isEmpty {
                Text("Packages").font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Text(none).font(.footnote).foregroundStyle(Color.quiet)
            } else {
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                // One line each, then how many more. The carrier is said to VoiceOver; here the item needs the width.
                ForEach(parcels.prefix(2)) { p in
                    Text(p.what).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1).accessibilityLabel("\(p.what), \(p.carrier)")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func line(_ p: WidgetData.Arriving.Parcel) -> String { p.out ? "Out for delivery, \(p.carrier)" : p.carrier }
}

struct SpendingEntry: TimelineEntry {
    let date: Date
    /// Nil until the app has read this month's money page: not known, which isn't nothing spent.
    var spending: WidgetData.Spending? = nil
}

/// The app writes the month's totals and reloads this; the timeline itself drops them when the month ends, and asks again
/// each month after that: the tile names the month, known or not, and it stayed on the one it was last drawn in.
struct SpendingProvider: TimelineProvider {
    /// For the widget gallery and the placeholder only.
    private let sample = SpendingEntry(date: .now, spending: .init(totals: [.init(currency: "EUR", total: 1234.50), .init(currency: "USD", total: 86)],
                                                                   top: .init(category: "Eating out", total: 312.40), until: .distantFuture))
    func placeholder(in context: Context) -> SpendingEntry { sample }
    func getSnapshot(in context: Context, completion: @escaping (SpendingEntry) -> Void) {
        let now = entry()
        completion(context.isPreview && now.spending == nil ? sample : now)
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SpendingEntry>) -> Void) {
        let now = entry()
        let next = now.spending?.until ?? Calendar.current.dateInterval(of: .month, for: now.date)?.end ?? .distantFuture
        completion(Timeline(entries: now.spending == nil ? [now] : [now, SpendingEntry(date: next)], policy: .after(next)))
    }
    private func entry() -> SpendingEntry {
        SpendingEntry(date: .now, spending: WidgetData.spending.flatMap { $0.until > .now ? $0 : nil })
    }
}

struct OttoSpendingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.otto.spending", provider: SpendingProvider()) { entry in
            SpendingDoor(entry: entry)
                .containerBackground(Color.ground, for: .widget)
                .widgetURL(URL(string: "otto://money"))
        }
        .configurationDisplayName("This month’s spending")
        .description("Shows what you’ve spent so far this month in each currency, and the category with the most.")
        .supportedFamilies([.systemSmall])
    }
}

/// The month so far: the main currency's total, any others under it as Money writes them, and the category with the
/// most in the main one. A tap opens Money on this month. The amounts are hidden while the phone is locked (StandBy),
/// as an approval's are. No orange: nothing here needs you.
struct SpendingDoor: View {
    let entry: SpendingEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let month = entry.date.formatted(.dateTime.month(.wide))
            ViewThatFits(in: .horizontal) {
                Text("Spent in \(month)")
                Text(month)   // the largest text sizes
            }
            .font(.footnote.weight(.medium)).foregroundStyle(Color.quiet).lineLimit(1)
            if let s = entry.spending, let main = s.totals.first {
                Text(main.total, format: .currency(code: main.currency))
                    .font(.largeTitle.weight(.semibold)).tracking(-1)
                    .lineLimit(1).minimumScaleFactor(0.5).widgetAccentable().privacySensitive()
                    .layoutPriority(2)   // the total keeps its size; the line under it gives way
                let others = s.totals.dropFirst().map { $0.total.formatted(.currency(code: $0.currency)) }
                if let first = others.first {
                    // All of them, else the first and how many more, else only how many (the largest text sizes):
                    // whichever fits the room left, never an amount cut in half. Money has them all.
                    ViewThatFits(in: .vertical) {
                        Text("plus " + others.joined(separator: ", "))
                        if others.count > 1 { Text("plus \(first) and \(others.count - 1) more") }
                        Text("plus \(others.count) more").lineLimit(1)
                    }
                    .font(.footnote).foregroundStyle(Color.quiet).privacySensitive()
                    .layoutPriority(1)   // the room before the gap below takes it
                }
                Spacer(minLength: 6)
                if let top = s.top {
                    // The biggest part of it, as a bar of the whole and in words.
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.raised)
                            Capsule().fill(.primary).frame(width: max(6, g.size.width * min(1, max(0, main.total > 0 ? top.total / main.total : 0)))).widgetAccentable()
                        }
                    }
                    .frame(height: 6).padding(.bottom, 6).privacySensitive().accessibilityHidden(true)
                    Text(top.category).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1)
                    Text(top.total, format: .currency(code: main.currency))
                        .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75).privacySensitive()
                }
            } else {
                // Read, and nothing yet; or not read since the month began, which a tap (the app coming to the front) fixes.
                Text(entry.spending == nil ? "Tap to update" : "Nothing yet").font(.subheadline)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Control Center and the Lock Screen's control slots: talk mode, one press away. Kinds keep the walkie-talkie's
/// names, so the widgets and controls people already placed open talk now.
struct OttoWalkieControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.otto.walkie.control") {
            ControlWidgetButton(action: OpenWalkieControl()) {
                Label("Talk with Otto", systemImage: "waveform")
            }
        }
        .displayName("Talk with Otto")
        .description("Opens talk mode.")
    }
}

/// A web call with Otto while it lasts: the face and how long it's run, on the Lock Screen and in the Dynamic Island.
struct OttoCallActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallActivityAttributes.self) { context in
            HStack(spacing: 12) {
                OttoFace(size: 52)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Call with Otto").font(.subheadline).foregroundStyle(Color.quiet)
                    CallTime(started: context.state.started, alignment: .leading).font(.title2.weight(.semibold))
                }
                Spacer(minLength: 8)
                CallButtons(muted: context.state.muted)
            }
            .padding(16)
            // Dark in either appearance, as the Phone app's own call is: the buttons are drawn for it.
            .environment(\.colorScheme, .dark)
            .activityBackgroundTint(Color(white: 0x12 / 255.0))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { OttoFace(size: 36) }
                DynamicIslandExpandedRegion(.center) { Text("Call with Otto").font(.headline) }
                DynamicIslandExpandedRegion(.trailing) { CallTime(started: context.state.started).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) { CallButtons(muted: context.state.muted) }
            } compactLeading: {
                OttoFace(size: 22)
            } compactTrailing: {
                // Room for h:mm:ss after the first hour, shrinking a little rather than cutting the time off.
                CallTime(started: context.state.started).font(.footnote).minimumScaleFactor(0.75).frame(maxWidth: 56)
            } minimal: {
                OttoFace(size: 22)
            }
        }
    }
}

/// A talk with Otto while you're elsewhere: where it's got to, Otto's words or its latest step, how long it's
/// run, and Mute and End. A tap brings the talk back up (otto://walkie, talk's door).
struct OttoTalkActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TalkActivityAttributes.self) { context in
            HStack(spacing: 12) {
                OttoFace(size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(context.state.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                        if context.state.sharing { Sees() }
                        CallTime(started: context.state.started, alignment: .leading).font(.subheadline).foregroundStyle(Color.quiet)
                    }
                    // Otto's words can name what it's reading or buying: hidden while the phone is locked.
                    if !context.state.line.isEmpty {
                        Text(context.state.line).font(.subheadline).foregroundStyle(Color.quiet).lineLimit(2).privacySensitive()
                    }
                }
                Spacer(minLength: 8)
                TalkButtons(muted: context.state.muted)
            }
            .padding(16)
            .environment(\.colorScheme, .dark)
            .activityBackgroundTint(Color(white: 0x12 / 255.0))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "otto://walkie"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { OttoFace(size: 36) }
                DynamicIslandExpandedRegion(.center) {
                    HStack(spacing: 6) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        if context.state.sharing { Sees() }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) { CallTime(started: context.state.started).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(alignment: .center, spacing: 12) {
                        Text(context.state.line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
                        TalkButtons(muted: context.state.muted)
                    }
                }
            } compactLeading: {
                OttoFace(size: 22)
            } compactTrailing: {
                Image(systemName: context.state.symbol).accessibilityLabel(context.state.title)
            } minimal: {
                OttoFace(size: 22)
            }
            .widgetURL(URL(string: "otto://walkie"))
        }
    }
}

/// Today's flight: the gate, terminal, seat and time to departure, with what flight status says, kept current by
/// the app (GateWatch). Dark in either appearance, as the call and the talk are. A tap opens the thread, whose
/// banner holds the pass.
struct OttoFlightActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    FlightName(flight: context.attributes)
                    Spacer(minLength: 8)
                    FlightStatus(state: context.state).layoutPriority(1)
                }
                FlightFacts(state: context.state, over: context.isStale)
            }
            .padding(16)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)   // inside the Lock Screen's 160pt
            .environment(\.colorScheme, .dark)
            .activityBackgroundTint(Color(white: 0x12 / 255.0))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "otto://chat"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { FlightName(flight: context.attributes, stacked: true) }
                DynamicIslandExpandedRegion(.trailing) { FlightStatus(state: context.state) }
                DynamicIslandExpandedRegion(.bottom) { FlightFacts(state: context.state, over: context.isStale).padding(.top, 8) }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "airplane")
                    if let gate = context.state.gate { Text(gate).fontWeight(.semibold) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(context.state.gate.map { "Gate \($0)" } ?? "Flight \(context.attributes.flight)")
            } compactTrailing: {
                // It counts from eight hours before: room for h:mm:ss, as the call's time has.
                FlightClock(state: context.state, over: context.isStale).font(.footnote).minimumScaleFactor(0.75).lineLimit(1).frame(maxWidth: 56)
            } minimal: {
                Image(systemName: "airplane").accessibilityLabel("Flight \(context.attributes.flight)")
            }
            .widgetURL(URL(string: "otto://chat"))
        }
    }
}

/// "TA 482  SFO → JFK", or the two on their own lines in the island's narrow corner.
struct FlightName: View {
    let flight: FlightActivityAttributes
    var stacked = false
    private var route: String? {
        guard let from = flight.from, let to = flight.to else { return flight.from ?? flight.to }
        return "\(from) → \(to)"
    }
    var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    if let route { Text(route).font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                // Beside a long status the route gives way, not the flight number.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        name
                        if let route { Text(route).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    name
                }
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Flight \(flight.flight)", flight.from.flatMap { f in flight.to.map { "\(f) to \($0)" } }].compactMap { $0 }.joined(separator: ", "))
    }
    private var name: some View { Label(flight.flight, systemImage: "airplane.departure").font(.headline) }
}

/// What flight status says, in the boarding pass's colours for a dark ground.
struct FlightStatus: View {
    let state: FlightActivityAttributes.ContentState
    var body: some View {
        Text(state.status)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ink)
            .lineLimit(1)
    }
    private var ink: Color {
        switch state.tone {
        case .ok: Color(red: 0.122, green: 0.820, blue: 0.588)    // #1FD196
        case .late: .tangerine                                     // a delay needs you
        case .bad: Color(red: 1, green: 0.420, blue: 0.420)       // #FF6B6B
        case .quiet: .secondary
        }
    }
}

/// Gate, terminal and seat, and the time to departure.
struct FlightFacts: View {
    let state: FlightActivityAttributes.ContentState
    /// Past departure (the content's stale date): the time, not a countdown.
    let over: Bool
    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 20) {
            fact("Gate", state.gate)
            fact("Terminal", state.terminal)
            fact("Seat", state.seat)
            VStack(alignment: .trailing, spacing: 2) {
                // The banner's words: "09:25, was 08:45" when it moved.
                Text(FlightClock.counting(state, over: over) ? state.was.map { "\(state.time), was \($0)" } ?? "Departs \(state.time)" : "Departs")
                    .font(.footnote).foregroundStyle(Color.quiet)
                FlightClock(state: state, over: over).font(.title.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func fact(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(Color.quiet)
            Text(value ?? "—").font(.title.weight(.semibold))
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\(title) \($0)" } ?? "\(title) not known yet")
    }
}

/// The countdown to departure, kept by the system; once it's gone (or the flight's cancelled), the time instead.
struct FlightClock: View {
    let state: FlightActivityAttributes.ContentState
    let over: Bool
    static func counting(_ s: FlightActivityAttributes.ContentState, over: Bool) -> Bool { !over && s.tone != .bad }
    var body: some View {
        if Self.counting(state, over: over) {
            // From no later than the end: a range past its end would trap if the view draws after departure.
            Text(timerInterval: min(.now, state.departs)...state.departs, countsDown: true)
                .monospacedDigit().multilineTextAlignment(.trailing)
        } else {
            Text(state.time).monospacedDigit()
        }
    }
}

/// Otto sees your screen: a phone beside the talk's title, as the compact island shows it.
struct Sees: View {
    var body: some View {
        Image(systemName: "iphone").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .accessibilityLabel("Otto sees your screen")
    }
}

/// Mute and End for a talk. They run in the app, which the talk's audio keeps alive (WidgetData's LiveActivityIntents).
struct TalkButtons: View {
    let muted: Bool
    var body: some View {
        HStack(spacing: 4) {
            Button(intent: MuteOttoTalk()) { BarCell(symbol: muted ? "mic.slash.fill" : "mic.fill", on: muted) }
                .buttonStyle(.plain).accessibilityLabel(muted ? "Unmute" : "Mute")
            Button(intent: EndOttoTalk()) { BarCell(symbol: "phone.down.fill", end: true) }
                .buttonStyle(.plain).accessibilityLabel("End talk")
        }
        .padding(4).background(Color.white.opacity(0.1), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

/// Mute and hang up for a call, the same two cells.
struct CallButtons: View {
    let muted: Bool
    var body: some View {
        HStack(spacing: 4) {
            Button(intent: MuteOttoCall()) { BarCell(symbol: muted ? "mic.slash.fill" : "mic.fill", on: muted) }
                .buttonStyle(.plain).accessibilityLabel(muted ? "Unmute" : "Mute")
            Button(intent: HangUpOttoCall()) { BarCell(symbol: "phone.down.fill", end: true) }
                .buttonStyle(.plain).accessibilityLabel("Hang up")
        }
        .padding(4).background(Color.white.opacity(0.1), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

/// One control of the bar the app's own call has: white while it's on, red to end.
private struct BarCell: View {
    let symbol: String
    var on = false
    var end = false
    var body: some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium))
            .foregroundStyle(on ? Color.black : .white)
            .frame(width: 46, height: 44)
            .background(end ? Color(red: 0.82, green: 0.21, blue: 0.21) : on ? .white : .clear, in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
    }
}

/// How long the call has run, kept current by the system (m:ss, then h:mm:ss).
struct CallTime: View {
    let started: Date
    /// A timer's text takes all the width it's offered, so this says which side of it the time sits on.
    var alignment: TextAlignment = .trailing
    var body: some View {
        Text(timerInterval: started...Date.distantFuture, countsDown: false)
            .monospacedDigit().multilineTextAlignment(alignment)
    }
}

/// The Lock Screen's round one: Otto's eyes on the system's disc, in whatever tint the Lock Screen gives it.
struct WalkieDoor: View {
    var body: some View {
        OttoEyes(size: 44, colour: .primary)
            .accessibilityLabel("Talk with Otto")
    }
}

/// Otto's face: the app's renderer's own resting frame (Faces.swift, FaceGPU.image(.otto, b: 0, px: 192)), shipped
/// as otto-face.png. A widget can't run the renderer: it draws in the background, where iOS refuses GPU work.
struct OttoFace: View {
    let size: CGFloat
    var body: some View {
        Image(uiImage: UIImage(named: "otto-face") ?? UIImage()).resizable().interpolation(.high)
            // A tinted or clear Home Screen: the face in its tint, the eyes still darker than the rest.
            .widgetAccentedRenderingMode(.accentedDesaturated)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension Color {
    /// #FF7C1A, the face's own orange.
    static let tangerine = Color(red: 1, green: 0.486, blue: 0.102)
    // The app's greys (Theme.swift): the page, a small thing standing on it, and words that aren't the first you read.
    static let ground = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0x12 / 255, alpha: 1) : .white })
    static let raised = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : UIColor(white: 0, alpha: 0.065) })
    static let quiet = Color(UIColor { UIColor(white: $0.userInterfaceStyle == .dark ? 0.65 : 0.38, alpha: 1) })
}

/// Two capsule eyes as the header's face draws them on its sphere (measured off a screenshot): about
/// an eighth of the face wide, under a third tall, a little above the middle. The icon's are smaller, for a square.
struct OttoEyes: View {
    let size: CGFloat
    let colour: Color
    var body: some View {
        HStack(spacing: size * 0.13) {
            Capsule().fill(colour).frame(width: size * 0.13, height: size * 0.28)
            Capsule().fill(colour).frame(width: size * 0.13, height: size * 0.28)
        }
        .offset(y: -size * 0.03)
    }
}
