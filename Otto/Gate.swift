import ActivityKit
import SwiftUI
import PhotosUI

// MARK: - Model

/// The flight-day card (`GET /app/gate`, otto/gate.ts). Times are wall clock at each airport.
struct GateCard: Codable, Equatable {
    let key: String
    let flight: String
    let carrier: String
    var from: String?
    var to: String?
    var fromCity: String?
    var toCity: String?
    let date: String
    let departs: String
    var arrives: String?
    var departsEst: String?
    var arrivesEst: String?
    var departsAt: String?
    var durationMinutes: Int?
    var state: String?
    var delayMinutes: Int?
    var gate: String?
    var terminal: String?
    var seat: String?
    var cabin: String?
    var booking: String?
    var statusAsOf: String?
    var notes: [String] = []

    var departure: Date? { LiveBackend.date(departsAt) }
    /// Not one to go to the gate for any more.
    var over: Bool { ["cancelled", "departed", "landed", "diverted"].contains(state) }
    /// "TA 482": the carrier's code set apart, the way a pass prints it.
    var flightLabel: String {
        flight.hasPrefix(carrier) && flight.count > carrier.count ? "\(carrier) \(flight.dropFirst(carrier.count))" : flight
    }
}

/// `card` nil is the server saying there's no flight coming; the reply itself nil is no answer at all.
struct GateReply: Decodable { let card: GateCard? }

// MARK: - Keeping it on the phone

/// The card and the boarding pass picture live in Application Support, so both are
/// there at the gate with no signal. The server only ever adds to what's known.
@MainActor @Observable
final class GateWatch {
    /// One for the app: the thread's banner reads it and the background refresh polls it.
    static let shared = GateWatch()

    private(set) var card: GateCard?
    private(set) var fetchedAt: Date?
    private(set) var pass: UIImage?
    /// The pass's sheet is up, over the thread.
    var open = false

    private let dir = URL.applicationSupportDirectory
    private var cardFile: URL { dir.appending(path: "gate.json") }
    private func passFile(_ key: String) -> URL {
        dir.appending(path: "gate-pass-\(key.filter { $0.isLetter || $0.isNumber || $0 == "-" }).jpg")
    }

    private struct Saved: Codable { let card: GateCard; let fetchedAt: Date }

    init() {
        if let s = try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: cardFile)) {
            card = s.card; fetchedAt = s.fetchedAt
            pass = UIImage(contentsOfFile: passFile(s.card.key).path)
        }
    }

    /// Shown until an hour after departure, whether or not the server has been reachable since.
    func visible(at now: Date = .now) -> GateCard? {
        guard let c = card else { return nil }
        if let d = c.departure, now.timeIntervalSince(d) > 3600 { return nil }
        return c
    }

    func run(_ backend: OttoBackend) async {
        while !Task.isCancelled {
            let reply = await poll(backend)
            let soon = card?.departure.map { $0.timeIntervalSinceNow < 3 * 3600 } ?? false
            try? await Task.sleep(for: reply == nil || soon ? .seconds(60) : .seconds(300))
        }
    }

    /// One read of the card, then the Lock Screen brought in line with it (also when the Mac didn't answer,
    /// so the activity still goes an hour after departure).
    @discardableResult func poll(_ backend: OttoBackend) async -> GateReply? {
        let reply = await backend.gate()
        if let reply { apply(reply.card) }
        syncActivity()
        return reply
    }

    private func apply(_ next: GateCard?) {
        fetchedAt = .now
        if next?.key != card?.key {
            sweep(keeping: next?.key)
            pass = next.flatMap { UIImage(contentsOfFile: passFile($0.key).path) }
        }
        card = next
        if let next, let data = try? JSONEncoder().encode(Saved(card: next, fetchedAt: .now)) {
            try? data.write(to: cardFile, options: .atomic)
        } else if next == nil {
            try? FileManager.default.removeItem(at: cardFile)
        }
    }

    /// Pictures for flights long gone. Not the last card's: a flight called off, or a Mac that lost track of the trip for a
    /// moment, can be back on the card with its pass still wanted. One is picked at most a day and a half before it flies.
    private func sweep(keeping key: String?) {
        let keep = key.map { passFile($0).lastPathComponent }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files where f.lastPathComponent.hasPrefix("gate-pass-") && f.lastPathComponent != keep {
            let saved = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date.now.timeIntervalSince(saved) > 4 * 86400 { try? FileManager.default.removeItem(at: f) }
        }
    }

    func setPass(_ data: Data) -> Bool {
        guard let c = card, let img = UIImage(data: data), let jpeg = img.jpegData(compressionQuality: 0.92) else { return false }
        guard (try? jpeg.write(to: passFile(c.key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return false }
        pass = img
        return true
    }

    func removePass() {
        if let c = card { try? FileManager.default.removeItem(at: passFile(c.key)) }
        pass = nil
    }
}

// MARK: - On the Lock Screen

/// What the Lock Screen does with a card leaving at `departs`, given whether its activity is up (`live`) and
/// whether one was already started for it. It starts on the day, before departure and at most 8 hours ahead
/// (iOS ends a Live Activity after 8 hours, so an earlier start would freeze before the gate is known). One
/// swiped away stays away. At departure it is ended, kept on screen until an hour after, as the banner is.
enum LockScreenStep: Equatable {
    case start, update, leave(at: Date), none

    static func next(departs d: Date, live: Bool, started: Bool, now: Date) -> LockScreenStep {
        if live { return now < d ? .update : .leave(at: d.addingTimeInterval(3600)) }
        let soon = now < d && d.timeIntervalSince(now) <= 8 * 3600
        return !started && soon && Calendar.current.isDate(d, inSameDayAs: now) ? .start : .none
    }
}

extension GateWatch {
    /// ponytail: updates come from this app's polls (Keepalive keeps them going while locked, else the
    /// background refresh); asleep past departure, it lingers until the next poll. A server push would fix both.
    func syncActivity(now: Date = .now) {
        let card = visible(at: now), all = Activity<FlightActivityAttributes>.activities
        for a in all where a.attributes.key != card?.key { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        guard let card, let d = card.departure else { return }
        let live = all.first { $0.attributes.key == card.key && [.active, .stale].contains($0.activityState) }
        let content = ActivityContent(state: FlightActivityAttributes.ContentState(card, departs: d), staleDate: d)
        let started = UserDefaults.standard.string(forKey: "flightActivity") == card.key
        switch LockScreenStep.next(departs: d, live: live != nil, started: started, now: now) {
        case .start:
            guard ActivityAuthorizationInfo().areActivitiesEnabled,
                  (try? Activity.request(attributes: FlightActivityAttributes(card), content: content)) != nil else { return }
            UserDefaults.standard.set(card.key, forKey: "flightActivity")
        case .update:
            if let live, live.content.state != content.state { Task { await live.update(content) } }
        case .leave(let at):
            if let live { Task { await live.end(content, dismissalPolicy: .after(at)) } }
        case .none: break
        }
    }
}

extension FlightActivityAttributes {
    init(_ c: GateCard) { self.init(key: c.key, flight: c.flightLabel, from: c.from, to: c.to) }
}

extension FlightActivityAttributes.ContentState {
    init(_ c: GateCard, departs: Date) {
        let s = GateStatus(c)
        self.init(departs: departs, time: c.departsEst ?? c.departs, was: c.departsEst == nil ? nil : c.departs,
                  gate: c.gate, terminal: c.terminal, seat: c.seat, status: s.label, tone: s.tone)
    }
}

// MARK: - The banner over the chat

struct GateBanner: View {
    let card: GateCard
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            BannerRow(symbol: "airplane.departure", title: card.gate.map { "\(card.flightLabel), gate \($0)" } ?? card.flightLabel, line: subtitle) {
                if over == nil, let d = card.departure {
                    TimelineView(.periodic(from: .now, by: 30)) { tl in Text(Self.countdown(to: d, from: tl.date)) }
                }
            }
        }
        .tint(.primary)
        .padding(.horizontal, 16)
        .accessibilityLabel("Flight \(card.gate.map { "\(card.flightLabel), gate \($0)" } ?? card.flightLabel). \(subtitle). Open the boarding pass.")
    }

    /// Cancelled, left or landed: said in the line, in place of a time to be there by.
    private var over: String? { card.over ? GateStatus(card).label : nil }

    private var subtitle: String {
        let route = [card.from, card.to].compactMap { $0 }.joined(separator: " → ")
        // The time first: "was 08:45", the reason for the line, never truncates, and the route may.
        let time = over ?? card.departsEst.map { "\($0), was \(card.departs)" } ?? "departs \(card.departs)"
        let line = route.isEmpty ? time : "\(time), \(route)"
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    static func countdown(to d: Date, from now: Date) -> String {
        let m = Int(d.timeIntervalSince(now) / 60)
        if m <= 0 { return "now" }
        return m < 60 ? "in \(m)m" : "in \(m / 60)h \(String(format: "%02d", m % 60))m"
    }
}

// MARK: - Status

/// The badge: what flight status says, or "Scheduled" when nothing live is known.
struct GateStatus: Equatable {
    typealias Tone = FlightActivityAttributes.Tone
    let label: String
    let tone: Tone

    init(_ c: GateCard) {
        switch c.state {
        case "cancelled": (label, tone) = ("Cancelled", .bad)
        case "diverted": (label, tone) = ("Diverted", .late)
        case "departed": (label, tone) = ("Departed", .quiet)
        case "landed": (label, tone) = ("Landed", .quiet)
        case "boarding": (label, tone) = ("Boarding", .ok)
        case nil: (label, tone) = ("Scheduled", .quiet)
        default: (label, tone) = (c.delayMinutes ?? 0 >= 15 ? "Delayed" : "On time", c.delayMinutes ?? 0 >= 15 ? .late : .ok)
        }
    }

    var fill: Color {
        switch tone {
        case .ok: .greenTint
        case .late, .quiet: .raised
        case .bad: .redTint
        }
    }
    var ink: Color {
        switch tone {
        case .ok: .greenInk
        case .late: .ottoInk
        case .bad: .redInk
        case .quiet: .quietInk
        }
    }
}

// MARK: - The sheet

struct GateSheet: View {
    let watch: GateWatch
    @State private var showPass = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let card = watch.card {
                    // What you'd open it for: where to go and by when.
                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.gate.map { "Gate \($0)" } ?? card.flightLabel).font(size: 48, weight: .semibold, relativeTo: .largeTitle).tracking(-1.4)
                            .contentTransition(.numericText()).accessibilityAddTraits(.isHeader)
                        let time = card.departsEst ?? card.departs
                        Text(card.over ? GateStatus(card).label : card.toCity.map { "Leaves for \($0) at \(time)" } ?? "Leaves at \(time)").font(size: 20, relativeTo: .title3).foregroundStyle(Color.quietInk)
                    }
                    BoardingPass(card: card, watch: watch, showPass: $showPass)
                    if !card.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(card.notes, id: \.self) { n in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Image(systemName: "exclamationmark.circle").foregroundStyle(Color.ottoInk).accessibilityHidden(true)
                                    Text(n)
                                }
                            }
                        }
                        .panelBox(18)
                    }
                    if let at = watch.fetchedAt {
                        Group {
                            if Date.now.timeIntervalSince(at) < 60 { Text("Checked just now") }
                            else { Text("Checked \(at, format: .relative(presentation: .named))") }
                        }
                        .font(.subheadline).foregroundStyle(Color.quietInk)
                    }
                }
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.top, 36).padding(.horizontal, 16).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .tint(.primary)
        .readingSheet()
        .presentationDragIndicator(.visible)
        .fullScreenCover(isPresented: $showPass) { PassView(watch: watch) }
    }
}

// MARK: - The pass (after Jakub Antalik's "Boarding Pass Check-in", transitions.dev)

private enum PassAction: Equatable { case add, adding, show }

struct BoardingPass: View {
    let card: GateCard
    let watch: GateWatch
    @Binding var showPass: Bool

    @State private var topHeight: CGFloat = 150
    @State private var picking = false
    @State private var item: PhotosPickerItem?
    @State private var adding = false
    @State private var unread = false
    @Environment(\.colorScheme) private var scheme

    private var action: PassAction { adding ? .adding : watch.pass == nil ? .add : .show }
    private var status: GateStatus { GateStatus(card) }

    var body: some View {
        VStack(spacing: 0) {
            top
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topHeight = $0 }
            perforation
            bottom
        }
        .frame(maxWidth: .infinity)
        // A printed pass, like Wallet's: four cells across a phone hold their words up to this size.
        // The banner over the chat, and VoiceOver, carry the larger sizes.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .background {
            let shape = TicketShape(notchY: topHeight + 12)
            shape.cutFill(Color.card)
                .overlay { Grain().opacity(scheme == .dark ? 0.06 : 0.04).clipShape(shape) }
        }
        .photosPicker(isPresented: $picking, selection: $item, matching: .images)
        .onChange(of: item) {
            guard let item else { return }
            adding = true
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                try? await Task.sleep(for: .milliseconds(450))   // long enough to read the spinner
                withAnimation(.smooth(duration: 0.3)) {
                    if let data, watch.setPass(data) {} else { unread = true }
                    adding = false
                }
                self.item = nil
            }
        }
        .sensoryFeedback(.success, trigger: watch.pass != nil)
        .passUnread($unread)
    }

    // MARK: Top: flight, status, route

    private var top: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Text("\(card.flightLabel), \(Self.day(card.date))")
                    .font(size: 15, weight: .medium, relativeTo: .subheadline).lineLimit(1)
                Spacer(minLength: 0)
                Group {
                    if status.tone == .late { NeedsMark(text: status.label) } else {
                        Text(status.label)
                            .font(size: 13, weight: .medium, relativeTo: .footnote)
                            .padding(.horizontal, 9).frame(minHeight: 24)
                            .foregroundStyle(status.ink)
                            .background(status.fill, in: .capsule)
                    }
                }
                    .id(status.label)
                    .transition(.blurReplace(.upUp))   // exits up, the new word rises in from below
                    .animation(.easeInOut(duration: 0.15), value: status)
            }
            HStack(alignment: .top, spacing: 8) {
                end(code: card.from, city: card.fromCity, time: card.departsEst ?? card.departs, leading: true)
                path.padding(.top, 16)
                end(code: card.to, city: card.toCity, time: card.arrivesEst ?? card.arrives, leading: false)
            }
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 12)
    }

    private func end(code: String?, city: String?, time: String?, leading: Bool) -> some View {
        VStack(alignment: leading ? .leading : .trailing, spacing: 0) {
            Text(code ?? "—").font(size: 44, weight: .semibold, relativeTo: .largeTitle).tracking(-1).frame(minHeight: 52)
            Text(city ?? " ").font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(1)
            if let time {
                Text(time)
                    .monospacedDigit().font(size: 17, weight: .semibold, relativeTo: .headline)
                    .contentTransition(.numericText())
                    .animation(.spring(duration: 0.45, bounce: 0.15), value: time)
                    .padding(.top, 8)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var path: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1.5).frame(width: 6, height: 6)
                Dashes(on: 3, off: 3).dashed(Color.secondary.opacity(0.45), lineWidth: 1).frame(height: 1)
                Image(systemName: "airplane").font(size: 13, weight: .semibold, relativeTo: .footnote).foregroundStyle(.secondary)
                Dashes(on: 3, off: 3).dashed(Color.secondary.opacity(0.45), lineWidth: 1).frame(height: 1)
                Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1.5).frame(width: 6, height: 6)
            }
            if let m = card.durationMinutes {
                Text("\(m / 60)h \(m % 60)m").font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Perforation and bottom

    private var perforation: some View {
        Dashes(on: 4, off: 4).dashed(Color.primary.opacity(0.12), lineWidth: 1)
            .frame(height: 1)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                         .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .padding(.horizontal, 16)
            .frame(height: 24)
    }

    private var bottom: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 8) {
                cell("Gate", card.gate)
                cell("Terminal", card.terminal)
                cell("Seat", card.seat)
                cell("Class", card.cabin)
            }
            HStack(spacing: 12) {
                Text(card.carrier)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.raised, in: .rect(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text(card.booking.map { "Booking \($0)" } ?? card.flightLabel).font(size: 15, weight: .medium, relativeTo: .subheadline).lineLimit(1)
                    Text(watch.pass == nil ? "No pass saved" : "Pass saved on this phone")
                        .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(1)
                }
                Spacer(minLength: 0)
                cta
            }
        }
        .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 24)
    }

    private func cell(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(1).minimumScaleFactor(0.8)
            Text(value ?? "—")
                .monospacedDigit().font(size: 17, weight: .semibold, relativeTo: .headline).lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .animation(.spring(duration: 0.45, bounce: 0.15), value: value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: The button: Add pass → (spinner) → Show pass

    private var cta: some View {
        Button {
            switch action {
            case .add: picking = true
            case .adding: break
            case .show: showPass = true
            }
        } label: {
            HStack(spacing: 0) {
                ZStack {
                    Spinner().opacity(action == .adding ? 1 : 0).scaleEffect(action == .adding ? 1 : 0.25).blur(radius: action == .adding ? 0 : 2)
                    Image(systemName: "qrcode").font(.system(size: 13, weight: .semibold))
                        .opacity(action == .show ? 1 : 0).scaleEffect(action == .show ? 1 : 0.25).blur(radius: action == .show ? 0 : 2)
                }
                .frame(width: action == .add ? 0 : 16, height: 16)
                .padding(.trailing, action == .add ? 0 : 6)
                .clipped()
                Text(label)
                    .id(label)
                    .transition(.blurReplace)
            }
            .font(size: 15, weight: .semibold, relativeTo: .subheadline)
            .lineLimit(1)
            .padding(.leading, action == .add ? 14 : 12).padding(.trailing, 14)
            .frame(minHeight: 40)
            .foregroundStyle(Color.onMain)
            .background(Color.main, in: .capsule)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: action)
        }
        .buttonStyle(.press)
        .accessibilityLabel(action == .show ? "Show boarding pass" : action == .adding ? "Adding boarding pass" : "Add boarding pass from Photos")
    }

    private var label: String {
        switch action { case .add: "Add pass"; case .adding: "Adding"; case .show: "Show pass" }
    }

    private static func day(_ ymd: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        guard let d = f.date(from: ymd) else { return ymd }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

// MARK: - Pieces

/// A rounded ticket with two half-circle bites at the perforation, cut through so whatever is
/// behind the card shows in them.
struct TicketShape: Shape {
    var notchY: CGFloat
    var radius: CGFloat = 24
    var notch: CGFloat = 10

    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: radius, style: .continuous)
        for x in [r.minX, r.maxX] {
            p.addEllipse(in: CGRect(x: x - notch, y: notchY - notch, width: notch * 2, height: notch * 2))
        }
        return p
    }

    /// Even-odd, so the bites are holes rather than more card.
    func cutFill<S: ShapeStyle>(_ style: S) -> some View { fill(style, style: FillStyle(eoFill: true)) }
}

struct Dashes: Shape {
    var on: CGFloat
    var off: CGFloat
    func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    func dashed(_ color: Color, lineWidth: CGFloat) -> some View {
        stroke(color, style: StrokeStyle(lineWidth: lineWidth, dash: [on, off]))
    }
}

/// The paper's grain: fixed specks, drawn once.
private struct Grain: View {
    var body: some View {
        Canvas { ctx, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> CGFloat { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return CGFloat(seed % 10_000) / 10_000 }
            for _ in 0..<Int(size.width * size.height / 5) {
                let g = next()
                ctx.fill(Path(CGRect(x: next() * size.width, y: next() * size.height, width: 1, height: 1)),
                         with: .color(Color(white: g, opacity: 0.9)))
            }
        }
        .drawingGroup()
        .allowsHitTesting(false)
    }
}

private struct Spinner: View {
    @State private var spin = false
    /// Reduce Motion: the ring pulses in place instead of turning.
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Circle()
            .trim(from: 0.1, to: 1)
            .stroke(AngularGradient(colors: [.clear, .onMain], center: .center), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 13, height: 13)
            .rotationEffect(.degrees(spin && !still ? 360 : 0))
            .opacity(spin && still ? 0.35 : 1)
            .animation(still ? .easeInOut(duration: 0.8).repeatForever() : .linear(duration: 0.8).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

private extension View {
    /// A picture picked for the pass that couldn't be had (still in iCloud) or read.
    func passUnread(_ on: Binding<Bool>) -> some View {
        alert("Couldn’t use that picture", isPresented: on) { Button("OK") {} } message: { Text("It didn’t load. Try again, or pick a screenshot of the pass.") }
    }
}

/// The saved pass, full screen on white with the brightness up for the scanner; put back on close.
private struct PassView: View {
    let watch: GateWatch
    @Environment(\.dismiss) private var dismiss
    @State private var before: CGFloat?
    @State private var replacing = false
    @State private var unread = false
    @State private var item: PhotosPickerItem?

    @Environment(\.scenePhase) private var phase

    private func brighten() {
        guard before == nil else { return }
        before = screen?.brightness
        screen?.brightness = 1
    }
    private func giveBack() {
        if let before { screen?.brightness = before }
        before = nil
    }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.white.ignoresSafeArea()
            if let img = watch.pass {
                Image(uiImage: img).resizable().scaledToFit().padding(16)
            }
            HStack(spacing: 6) {   // 10 between the circles, and 16 to the edges
                Menu {
                    Button("Replace pass", systemImage: "photo") { replacing = true }
                    Button("Remove pass", systemImage: "trash", role: .destructive) { watch.removePass(); dismiss() }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .frame(width: 44, height: 44).contentShape(.rect)   // 44pt to tap, drawn at 40
                }
                .accessibilityLabel("Pass options")
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .frame(width: 44, height: 44).contentShape(.rect)   // 44pt to tap, drawn at 40
                }
                .accessibilityLabel("Close")
            }
            .tint(.black)
            .padding(14)
        }
        .onAppear { brighten() }
        .onDisappear { giveBack() }
        // iOS puts your own brightness back once the phone locks or another app is in front: up again at the scanner.
        .onChange(of: phase) { _, now in
            if now == .active { brighten() } else if now == .background { giveBack() }
        }
        .photosPicker(isPresented: $replacing, selection: $item, matching: .images)
        .onChange(of: item) {
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                if let data, watch.setPass(data) {} else { unread = true }
                self.item = nil
            }
        }
        .passUnread($unread)
        .preferredColorScheme(.light)
    }
}
