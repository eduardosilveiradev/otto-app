import SwiftUI
import UserNotifications
import VisionKit

/// What the contact card's round buttons start. Each comes up in the thread or over it, where the card is: it goes first.
enum CardAction { case call, talk, search }

/// The contact card, laid out as a contact is in Messages: Otto's face and name, what you can do with him as a row of round
/// buttons, then plain grouped rows: today, the pages behind them, and the few settings there are.
/// Each part, row and page is a view of its own, and they have to stay so. Swift works out a body's whole type on the main
/// thread's stack, a level for every view and modifier inside another: with the parts written in here it ran out of the 1 MB a
/// phone has, and the card crashed as it opened. (A simulator has 8 MB; ours are built with the phone's, in the project.)
struct DetailsView: View {
    /// The header's face, so the one zooming in is the one that was there.
    var look: FaceLook? = nil
    var act: (CardAction) -> Void = { _ in }
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    // The pair as it's being edited. It's kept (Pairing.keep) only once the Mac has answered Connected: a stray character,
    // or the wrong code scanned, changes nothing. Speak-replies and snooze live on the Mac.
    @State private var server = UserDefaults.standard.string(forKey: "serverURL") ?? ""
    @State private var token = UserDefaults.standard.string(forKey: "serverToken") ?? ""
    /// Another pair than the one the app is on was kept: it moves over as the card closes.
    @State private var moved = false
    /// What a web call needs (CallManager reads them when one starts). Empty, the phone button dials the number above.
    @AppStorage("vapiPublicKey") private var callKey = ""
    @AppStorage("vapiAssistantId") private var callAssistant = ""
    /// Nil until the Mac has said; the switch shows on and stays put until then.
    @State private var speakReplies: Bool?
    @State private var screen: String?
    /// A page asked for from outside the card, until it opens: a widget's door, or `-screen Money`, for screenshots.
    @State private var asked = UserDefaults.standard.string(forKey: "screen")
    /// The card is up, its own opening over.
    @State private var landed = false
    /// What each row hands to what opens from it (opens).
    @Namespace private var zoom
    /// Someone tapped in iPhone Search: their page, over whatever the card is showing (openAsked).
    @State private var person: String?
    /// Set each time the address or token is submitted; the check under the token answers for it.
    @State private var submitted: UUID?
    @State private var serverCheck: ServerCheck?
    /// Whether this phone may show Otto's banners: read on opening and on coming back from Settings.
    @State private var allowed: Notifier.Allowed?
    @Environment(\.scenePhase) private var phase
    /// The pairing link the fields were just filled from, until its check has come back.
    @State private var linked: PairingLink?
    /// The Mac keeps a list of what Otto may do without asking. False until it has answered with one,
    /// so a server from before approval scopes shows no row that leads nowhere.
    @State private var hasRules = false
    /// This Mac has answered for the rules list before: the row stays with the Mac out of reach, since that is
    /// where a lasting yes is taken back (its page shows the kept list, or says it can't reach the Mac).
    @AppStorage("otto.rulesSeen") private var rulesSeen = false
    @State private var scanning = false
    /// A watch is connected on the Mac: only then is there a Health row (most people running this have none).
    @State private var hasHealth = false
    /// The change log, read once per opening for the row's version and dot.
    @State private var changelog: DashChangelog?
    /// This Mac has a change log. Only its 404 (an Otto from before the log) takes the row away, not a Mac that's asleep.
    @AppStorage("otto.hasChangelog") private var hasChangelog = false
    /// What the Loops, Money and Packages rows say, read once per opening and never kept: show-off mode answers them empty.
    @State private var spent: DashMoney?
    @State private var parcels: DashPackages?
    @State private var loops: DashLoops?
    @State private var tasks: DashTasks?
    /// This Mac has the Tasks and Made pages. Only its 404 (an older Otto) takes their rows away, not a Mac that's asleep.
    @AppStorage("otto.hasTasks") private var hasTasks = false
    /// The coding job opened from "needs you".
    @State private var openJob: String?
    enum ServerCheck: Equatable { case checking, connected, failed(String) }
    #if DEBUG
    /// `-details -checkServer` opens scrolled to the server fields and submits them, for screenshots.
    private let checkOnOpen = ProcessInfo.processInfo.arguments.contains("-checkServer")
    #else
    private let checkOnOpen = false
    #endif

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                Section {
                    CardHero(look: look, act: act).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                Group {
                    if store.snoozeMissed { Section { MissedLine() } }
                    if let s = store.snooze, let until = s.until, until > .now { SnoozedPart(s: s, until: until) }
                    NeedsYouPart(job: $openJob, zoom: zoom)
                    if store.brief != nil || store.briefMissed { TodayPart(b: store.brief) }
                    if let b = store.brief { StillOpenPart(loops: b.loops) }
                    PagesPart(hasTasks: hasTasks, tasks: tasks, loops: loops, spent: spent, parcels: parcels, hasHealth: hasHealth, zoom: zoom)
                    if let b = store.brief { InboxPart(b: b); ComingUpPart(triggers: b.triggers) }
                    OttoPart(rules: hasRules || rulesSeen, changes: hasChangelog, changelog: changelog, zoom: zoom)
                    PhonePart(speakReplies: $speakReplies, allowed: $allowed)
                    MacPart(server: $server, token: $token, submitted: $submitted, scanning: $scanning, check: serverCheck, zoom: zoom)
                    CallsPart(key: $callKey, assistant: $callAssistant)
                }
                .panelRows()
            }
            .modifier(CardLook())
            .task { await read() }
            .task(id: phase) { allowed = await Notifier.allowed() }
            .task(id: submitted) { if submitted != nil { await checkServer() } }
            .onChange(of: server) {
                // A pairing link pasted into the address is the whole pairing: both fields, then the check.
                if let link = PairingLink(server) { apply(link); return }
                if linked?.server == server { return }   // just filled from a link: its check is on its way
                submitted = nil; serverCheck = nil
            }
            .onChange(of: token) { if linked?.token == token { return }; submitted = nil; serverCheck = nil }
            // A door's page (Doors' "packages", "money"), taken once, whether the card was just opened for it or already up.
            .onChange(of: store.openPage, initial: true) { _, page in if let page { asked = page; store.openPage = nil } }
            .task(id: landed ? [asked, store.openPerson] : []) { await openAsked(proxy) }
            .background { Landed { landed = true } }
            .modifier(CardOpens(person: $person, screen: $screen, job: $openJob, scanning: $scanning, zoom: zoom) { code in
                guard let code else { serverCheck = .failed("The scanner isn’t available right now. Paste the link into the address instead."); return }
                if let link = PairingLink(code) { apply(link) } else { serverCheck = .failed("That isn’t an Otto pairing code.") }
            })
            .tint(.primary)
            // Messages' card: a back chevron in a glass circle.
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Back")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .containerBackground(.clear, for: .navigation)   // the glass behind is CardZoom's
            .task {
                #if DEBUG
                // `-pasteLink <otto://pair…>`: as if a pairing link had just been pasted into the address, for screenshots.
                if let link = UserDefaults.standard.string(forKey: "pasteLink") {
                    try? await Task.sleep(for: .seconds(1)); server = link
                    try? await Task.sleep(for: .seconds(1)); proxy.scrollTo("server", anchor: .center); return
                }
                #endif
                #if DEBUG
                // `-ringPhone`: its row, mid-screen at any text size.
                if CommandLine.arguments.contains("-ringPhone") { try? await Task.sleep(for: .seconds(2)); proxy.scrollTo("ring", anchor: .center); return }
                // `-notificationsOff`: the row that says so, down the card.
                if CommandLine.arguments.contains("-notificationsOff") { try? await Task.sleep(for: .seconds(2)); proxy.scrollTo("notifications", anchor: .center); return }
                #endif
                guard checkOnOpen else { return }
                submitted = UUID()
                try? await Task.sleep(for: .seconds(2))   // after the brief has loaded above it
                proxy.scrollTo("server", anchor: .center)
            }
            }
        }
        .tint(.primary)   // the pages it opens too: a tint inside the stack stops at the first one
        // Once the card has gone back into the header: everything under it starts again, on the new Mac.
        .onDisappear { if moved { moved = false; Task { try? await Task.sleep(for: .milliseconds(600)); OttoStore.renew() } } }
    }

    // MARK: What it opens

    /// What the card shows of the Mac's, read as it opens: all at once, each there as it comes.
    private func read() async {
        async let brief: Void = store.refreshBrief()   // the one from launch can be hours old
        async let settings: Void = readSettings()
        async let health: Void = readHealth()
        async let counts: Void = readCounts()
        async let changes: Void = readChanges()
        _ = await (brief, settings, health, counts, changes)
    }

    private func readSettings() async {
        async let s: Void = store.setSnooze(nil)
        speakReplies = await store.backend.speakReplies(set: nil)
        hasRules = (await store.backend.dash("rules") as RulesScreen.Rules?) != nil
        if hasRules { rulesSeen = true }
        await s
    }

    /// Once per opening. No watch, a 404, an error, or show-off mode's veil (hidden: true): no row.
    private func readHealth() async {
        let probe: DashHealth.Probe? = await store.backend.dash("health")
        hasHealth = probe.map { $0.connected && $0.hidden != true } ?? false
    }

    private func readCounts() async {
        async let m: DashMoney? = store.backend.dash("money", query: ["month": monthKey()])
        async let p: DashPackages? = store.backend.dash("packages")
        async let l: DashLoops? = store.backend.dash("loops")
        async let t: DashTasks? = store.backend.dash("tasks", query: DashTasks.query)
        let (month, list, open, now) = await (m, p, l, t)
        withAnimation(.easeOut(duration: 0.2)) {
            spent = month; parcels = list; loops = open; tasks = now
            if let now, !now.hidden, let own = now.own { store.work.tell(own) }   // in show-off mode what it heard stays off screen
            if now != nil { hasTasks = true } else if store.backend.dashFailure("tasks") == 404 { hasTasks = false }
        }
    }

    private func readChanges() async {
        changelog = await store.backend.dash("changelog")
        if changelog != nil { hasChangelog = true } else if store.backend.dashFailure("changelog") == 404 { hasChangelog = false }
    }

    /// Opens what was asked for from outside, out of its row, which comes into view first. Only once the card is up: a page there
    /// sooner was to UIKit a part of the card's own opening, and a swipe down on it closed both.
    private func openAsked(_ proxy: ScrollViewProxy) async {
        guard landed, let row = store.openPerson != nil ? "People" : asked.map(CardPage.row) else { return }
        proxy.scrollTo(row, anchor: .center)
        try? await Task.sleep(for: .milliseconds(80))   // the row has to be there to grow out of
        if Task.isCancelled { return }
        if let name = store.openPerson { person = name; store.openPerson = nil } else { screen = asked; asked = nil }
    }

    // MARK: The Mac

    /// From the card's own scanner, or pasted into its address field: the owner's act, so it fills the fields,
    /// where every value it brought can be read, and runs the check.
    private func apply(_ link: PairingLink) {
        linked = link
        server = link.server; token = link.token
        submitted = UUID()   // the call keys it brought wait for this check (checkServer)
    }

    /// Asks the server for this app's settings with the address and token as typed: the same
    /// request onboarding makes before it saves them.
    private func checkServer() async {
        let t = token.trimmingCharacters(in: .whitespaces)
        guard let s = Pairing.address(server), let url = URL(string: s) else {
            serverCheck = .failed("That isn’t an address. It looks like https://your-mac.your-tailnet.ts.net."); return
        }
        guard !t.isEmpty else { serverCheck = .failed("Enter the app token from your Mac."); return }
        serverCheck = .checking
        var req = URLRequest(url: url.appending(path: "app/settings"), timeoutInterval: 10)
        req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        var status: Int?, failure: (any Error)?, otto = false
        do {
            let (body, answer) = try await URLSession.shared.data(for: req)
            status = (answer as? HTTPURLResponse)?.statusCode; otto = ServerProblem.isOtto(body)
        } catch { failure = error }
        guard !Task.isCancelled else { return }   // edited or submitted again meanwhile
        serverCheck = switch ServerProblem(status: status, error: failure) {
        case nil where !otto: .failed(ServerProblem.notOtto.message)
        case nil: .connected
        case .unreachable?, .timedOut?: .failed("Can’t reach that address. Check it, and that Tailscale is on.")
        case .refused?: .failed("The server didn’t accept that token. Check it, or make a new one on your Mac.")
        case let problem?: .failed(problem.message)
        }
        if case .failed(let why) = serverCheck { AccessibilityNotification.Announcement(why).post() }
        else {
            if Pairing.keep(server: s, token: t) { moved = true }
            AccessibilityNotification.Announcement("Connected").post()
            // What a link said about calls is kept only now: that Mac has taken the link's token. Both or neither.
            if let link = linked, link.server == server, link.token == t, let key = link.callKey, let assistant = link.callAssistant { callKey = key; callAssistant = assistant }
            linked = nil
        }
    }

}

// MARK: - Its list

/// How the card's list looks, and what a pull on it does.
private struct CardLook: ViewModifier {
    @Environment(OttoStore.self) private var store
    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .contentMargins(.top, 0, for: .scrollContent)   // the face right under the bar
            .scrollContentBackground(.hidden).background(Color.ground)
            .refreshable { await store.refreshBrief(); await store.setSnooze(nil) }
            // Rows scrolled up blur away under the clock and the back button, as in Settings; no ruled line.
            .scrollEdgeEffectStyle(.soft, for: .top)
    }
}

/// What opens from the card: a person's page, a page, a coding job and the pairing scanner.
private struct CardOpens: ViewModifier {
    @Environment(OttoStore.self) private var store
    @Binding var person: String?
    @Binding var screen: String?
    @Binding var job: String?
    @Binding var scanning: Bool
    let zoom: Namespace.ID
    /// What the scanner read; nil when it couldn't start.
    let scanned: (String?) -> Void
    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $person) { PersonPage(name: $0, zoom: zoom) }
            .navigationDestination(item: $screen) { CardPage(name: $0, zoom: zoom) }
            .sheet(isPresented: Binding(get: { job != nil }, set: { if !$0 { job = nil } })) {
                if let id = job { JobSheet(id: id).environment(store).grows(from: id, in: zoom) }
            }
            .sheet(isPresented: $scanning) { ScanSheet(scanning: $scanning, scanned: scanned).grows(from: "scan", in: zoom) }
    }
}

private struct ScanSheet: View {
    @Binding var scanning: Bool
    let scanned: (String?) -> Void
    var body: some View {
        QRScanner { code in
            scanning = false
            scanned(code)
        } failed: {
            scanning = false
            scanned(nil)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button("Cancel", systemImage: "xmark") { scanning = false }
                .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding()
        }
    }
}

/// Someone tapped in iPhone Search.
private struct PersonPage: View {
    let name: String
    let zoom: Namespace.ID
    var body: some View {
        Loaded(path: "people") { (p: People, _) in
            // Someone the Mac no longer lists: the People list instead.
            if let card = p.cards.first(where: { $0.name == name }) { PersonScreen(card: card) } else { PeopleScreen() }
        }
        .id(name)   // another tap while one is open: that person's own page, not the last one's memories
        .grows(from: "People", in: zoom)
    }
}

/// The page a name opens: from its row, or from a door outside (`asked`), whose names say a little more. It grows out of its row
/// and shrinks back into it.
private struct CardPage: View {
    let name: String
    let zoom: Namespace.ID
    var body: some View { page.grows(from: Self.row(of: name), in: zoom) }

    static func row(of name: String) -> String {
        switch name {
        case "Money this month": "Money"   // the spending widget's door
        case "Sleep", "Body battery", "Steps", "Heart": "Health"
        default: name
        }
    }

    @ViewBuilder private var page: some View {
        switch name {
        case "Tasks": TasksScreen()
        case "Made": MadeScreen()
        case "Loops": LoopsScreen()
        case "Schedules": SchedulesScreen()
        case "Calls": CallsScreen()
        case "Memory": MemoryScreen()
        case "People": PeopleScreen()
        case "Money": MoneyScreen()
        case "Money this month": MoneyScreen(month: monthKey())
        case "Health": HealthScreen()
        case "Sleep": HealthScreen(page: .sleep)
        case "Body battery": HealthScreen(page: .battery)
        case "Steps": HealthScreen(page: .steps)
        case "Heart": HealthScreen(page: .heart)
        case "Trips": TripsScreen()
        case "Passport": PassportScreen()
        case "Packages": PackagesScreen()
        case "Activity": ActivityScreen()
        case "Status": StatusScreen()
        case "Settings": SettingsView()
        case "Glasses": GlassesScreen()
        case "Rules": RulesScreen()
        case "WhatsNew": WhatsNewScreen()
        default: DevicesScreen()
        }
    }
}

/// A row that opens the page of its name.
private struct CardRow: View {
    let name: String
    let title: LocalizedStringKey
    var symbol: String?
    /// What stands at its end.
    var news: String?
    /// Something in there hasn't been seen yet.
    var dot = false
    let zoom: Namespace.ID
    var body: some View {
        NavigationLink { CardPage(name: name, zoom: zoom) } label: {
            // At the largest text sizes a row's words and its value stand one over the other, no wider than they are.
            HStack(spacing: 8) { says.frame(maxWidth: .infinity, alignment: .leading); Chevron() }.fillsRow()
        }
        .navigationLinkIndicatorVisibility(.hidden)   // the list draws its own outside the row's words, where the page couldn't grow over it
        .opens(name, in: zoom)
        .id(name)
    }

    @ViewBuilder private var says: some View {
        if let symbol {
            LabeledContent { if let news { value(news) } } label: { Label(title, systemImage: symbol).labelStyle(PlainIcon()) }
        } else if news != nil || dot {
            LabeledContent(title) {
                HStack(spacing: 8) {
                    if let news { value(news).lineLimit(1) }
                    if dot { Circle().fill(Color.otto).frame(width: 9, height: 9).accessibilityLabel("New release") }
                }
            }
        } else {
            Text(title)
        }
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.faintInk).accessibilityHidden(true)
    }
}

/// A part's name, or what's said under it: in the grey the app reads in, since a list's own is too faint on white.
private func aside(_ words: LocalizedStringKey) -> Text { Text(words).foregroundStyle(Color.quietInk) }

/// What stands at the end of a row.
private func value(_ words: String) -> Text { Text(verbatim: words).monospacedDigit().foregroundStyle(Color.quietInk) }

private struct TwoLines: View {
    @Environment(\.dynamicTypeSize) private var type
    let title: String, line: String
    var ink = Color.primary
    init(_ title: String, _ line: String, ink: Color = .primary) { self.title = title; self.line = line; self.ink = ink }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(ink).lineLimit(type.isAccessibilitySize ? nil : 2)
            Text(line).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(type.isAccessibilitySize ? nil : 2)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label over its field. The field carries the same name for VoiceOver, so the label is hidden from it.
private struct Labeled<Field: View>: View {
    let title: String
    @ViewBuilder let field: Field
    init(_ title: String, @ViewBuilder field: () -> Field) { self.title = title; self.field = field() }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Color.quietInk).accessibilityHidden(true)
            field
        }
    }
}

// MARK: - Its parts

private struct CardHero: View {
    @Environment(OttoStore.self) private var store
    let look: FaceLook?
    let act: (CardAction) -> Void
    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                OttoAvatar(size: 120, asleep: store.asleep, pokeable: true, look: look)   // a tap: a hop and a smile, nothing else
                    .background(CardZoom.Mark())
                Text("Otto").font(.title.bold()).accessibilityAddTraits(.isHeader)
                // isLive isn't observable, so re-read it every second while the card is open.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let line = store.backend is MockBackend ? "Sample data"
                        : store.asleep ? (store.noNetwork ? "This phone is offline." : "This phone can’t reach your Mac.") : nil {
                        Text(line).font(.subheadline).foregroundStyle(Color.quietInk).multilineTextAlignment(.center)
                    }
                }
            }
            CardActions(act: act)
        }
        .frame(maxWidth: .infinity).padding(.bottom, 4)
    }
}

/// The ones he really has. At the accessibility sizes the words need the room of two to a row.
private struct CardActions: View {
    @Environment(OttoStore.self) private var store
    @Environment(\.dynamicTypeSize) private var type
    let act: (CardAction) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: type.isAccessibilitySize ? 2 : 4), spacing: 16) {
            Button { act(.call) } label: { RoundAction(title: "Call") { RoundGlyph(symbol: "phone") } }.accessibilityLabel("Call Otto")
            Button { act(.talk) } label: { RoundAction(title: "Talk") { RoundGlyph(symbol: "waveform") } }.accessibilityLabel("Talk with Otto")
            let until = store.snooze?.until.flatMap { $0 > .now ? $0 : nil }
            RoundAction(title: until == nil ? "Snooze" : "Snoozed") {
                // On the circle alone: a menu takes the glass in its label for its own, and stretched it over the word.
                Menu {
                    Section("Snooze notifications") {
                        if until == nil {
                            ForEach([1, 2, 4], id: \.self) { h in
                                Button("\(h) hour\(h == 1 ? "" : "s")") { snooze(.minutes(h * 60)) }
                            }
                        } else {
                            Button("Another hour") { snooze(.minutes(60)) }
                            Button("Hand them over now") { snooze(.clear) }
                        }
                    }
                } label: { RoundGlyph(symbol: until == nil ? "moon.zzz" : "moon.zzz.fill", on: until != nil) }
                    .menuStyle(.button)
                    .accessibilityLabel(until == nil ? "Snooze notifications" : "Snoozed until \(until!.formatted(date: .omitted, time: .shortened))")
            }
            Button { act(.search) } label: { RoundAction(title: "Search") { RoundGlyph(symbol: "magnifyingglass") } }.accessibilityLabel("Search messages")
        }
        .buttonStyle(.press)   // of its own each, or a tap anywhere on the row would be a tap on all of them
    }

    private func snooze(_ change: SnoozeChange) { Task { await store.setSnooze(change) } }
}

/// How long Otto is holding things back, and what's waiting.
private struct SnoozedPart: View {
    @Environment(OttoStore.self) private var store
    let s: Snooze
    let until: Date
    var body: some View {
        Section {
            LabeledContent("Snoozed until") { value(until.formatted(date: .omitted, time: .shortened)) }
            Button("Another hour") { snooze(.minutes(60)) }.fontWeight(.semibold)
            Button("Hand them over now") { snooze(.clear) }.fontWeight(.semibold)
        }
        if !s.held.isEmpty {
            Section {
                ForEach(s.held, id: \.self) { h in
                    LabeledContent { value(h.at.formatted(date: .omitted, time: .shortened)) } label: { Text(h.text).lineLimit(2) }
                }
            } header: { aside("Held for later") }
        }
    }

    private func snooze(_ change: SnoozeChange) { Task { await store.setSnooze(change) } }
}

/// What waits on your yes or your answer: an approval, a coding job with a question. An approval's row stays while its sheet is
/// up, for Later to shrink it back into.
private struct NeedsYouPart: View {
    @Environment(OttoStore.self) private var store
    @Binding var job: String?
    let zoom: Namespace.ID
    var body: some View {
        let asks = store.approvals
        let jobs = store.jobs.byID.values.filter(\.needsYou).sorted { ($0.startedAt ?? "") > ($1.startedAt ?? "") }
        if !asks.isEmpty || !jobs.isEmpty {
            Section {
                ForEach(asks) { a in
                    waits(a.ask, a.minutesLeft(at: .now).map { "\($0) min left" } ?? "Waiting for your approval") { store.reopenApproval(a.id) }
                        .background(ApprovalPresenter.Row(id: a.id))
                        .opens(a.id, in: zoom)
                }
                ForEach(jobs) { j in
                    waits(j.title.isEmpty ? String(localized: "Coding job") : j.title, j.question?.text ?? "Waiting for your answer") { job = j.id }
                        .opens(j.id, in: zoom)
                }
            } header: { aside("Needs you") }
        }
    }

    private func waits(_ title: String, _ line: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Circle().fill(Color.otto).frame(width: 9, height: 9).accessibilityHidden(true)   // the part's name says it
                TwoLines(title, line)
                Chevron()
            }
            .fillsRow()
        }
    }
}

private struct TodayPart: View {
    @Environment(OttoStore.self) private var store
    let b: Brief?
    var body: some View {
        // Only a brief from today knows what's on today: without one it's not a clear day, and yesterday's isn't today's.
        let now = b.flatMap { Calendar.current.isDateInToday($0.asOf) ? $0 : nil }
        Section {
            if let now { if now.events.isEmpty { Text("Nothing on the calendar").foregroundStyle(Color.quietInk) } }
            else { Text(store.briefMissed ? "Can’t reach your Mac" : "Checking your calendar").foregroundStyle(Color.quietInk) }
            ForEach((now?.events ?? []).sorted { $0.start < $1.start }) { e in
                TimelineView(.everyMinute) { tl in
                    let now = tl.date, over = e.over(now)
                    // How soon, once that's a matter of minutes; before that its hours say it all.
                    let soon = !over && (e.on(now) || e.start.timeIntervalSince(now) < 3600)
                    TwoLines(e.title, soon ? "\(e.hours), \(e.on(now) ? "now" : NextUp.soon(e, now))" : e.hours, ink: over ? .quietInk : .primary)
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(over ? "Over" : "")
                }
            }
        } header: { aside("Today") } footer: { if let now { aside("As of \(now.asOf.formatted(date: .omitted, time: .shortened))") } }
    }
}

/// The circle closes one, and opens it again; the Loops page has the rest of what can be done with them.
private struct StillOpenPart: View {
    @Environment(OttoStore.self) private var store
    @Environment(\.dynamicTypeSize) private var type
    let loops: [Loop]
    var body: some View {
        if !loops.isEmpty {
            Section {
                ForEach(loops) { l in
                    let closed = store.loopMarks[l.id]?.done == true
                    Button {
                        Task { await store.setLoop(l.id, done: !closed) }
                    } label: {
                        HStack(spacing: 14) {
                            LoopMark(closed: closed)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l.title).strikethrough(closed).lineLimit(type.isAccessibilitySize ? nil : 2)
                                    .foregroundStyle(closed ? Color.quietInk : .primary)
                                if let due = l.due, !closed {
                                    let late = due < Calendar.current.startOfDay(for: .now)
                                    Text("\(late ? "Was due" : "Due") \(due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))")
                                        .font(.subheadline).foregroundStyle(late ? Color.redInk : Color.quietInk)
                                }
                                if store.loopMissed == l.id { Text(OttoStore.loopMissedLine).font(.footnote).foregroundStyle(Color.redInk) }
                            }
                            .multilineTextAlignment(.leading)
                        }
                    }
                    .accessibilityValue(closed ? "Closed" : "Open")
                }
            } header: { aside("Still open") }
        }
    }
}

private struct InboxPart: View {
    let b: Brief
    var body: some View {
        if !b.inbox.isEmpty || b.bulk > 0 {
            Section {
                ForEach(b.inbox) { m in TwoLines(m.subject, m.from).accessibilityElement(children: .combine) }
                if b.bulk > 0 { Text("\(b.bulk) more in your inbox").foregroundStyle(Color.quietInk) }
            } header: { aside("Worth a look") }
        }
    }
}

private struct ComingUpPart: View {
    let triggers: [Trigger]
    var body: some View {
        let next = triggers.filter { $0.next > .now }.sorted { $0.next < $1.next }.prefix(5)   // an old brief's have run by now
        if !next.isEmpty {
            Section {
                ForEach(next) { t in
                    LabeledContent { value(t.next.formatted(.relative(presentation: .named))) } label: { Text(t.title).lineLimit(2) }
                }
            } header: { aside("Coming up") }
        }
    }
}

/// Every page behind the card, and in a word what the ones with news have to say.
private struct PagesPart: View {
    @Environment(OttoStore.self) private var store
    let hasTasks: Bool
    let tasks: DashTasks?
    let loops: DashLoops?
    let spent: DashMoney?
    let parcels: DashPackages?
    let hasHealth: Bool
    let zoom: Namespace.ID
    var body: some View {
        Section {
            if hasTasks { page("Tasks", "tray.full", tasks?.news(store.work.rows)) }
            // Counted from the page's own list: the brief names only the loops that matter today.
            let open = loops?.open.filter { store.loopMarks[$0.id]?.done != true }.count
            page("Loops", "checklist", open.map { $0 == 0 ? "None open" : "\($0) open" })
            let next = store.brief?.triggers.map(\.next).filter { $0 > .now }.min()
            page("Schedules", "calendar.badge.clock", next.map { Calendar.current.isDateInToday($0) ? $0.formatted(date: .omitted, time: .shortened) : $0.formatted(.relative(presentation: .named)) })
            page("Money", "creditcard", spent?.byCurrency.first.map { "\(money($0.total, $0.currency)) this month" })
            let arriving = parcels?.arriving().parcels.count ?? 0, coming = parcels?.packages.count { $0.status != "delivered" } ?? 0
            page("Packages", "shippingbox", arriving > 0 ? "\(arriving) arriving today" : coming > 0 ? "\(coming) on the way" : nil)
            if hasTasks { page("Made", "sparkles.rectangle.stack") }
            page("Memory", "brain")
            page("People", "person.2")
            if hasHealth { page("Health", "heart") }
            page("Calls", "phone")
            page("Trips", "airplane")
            page("Passport", "globe.europe.africa")
            page("Activity", "waveform.path.ecg")
            page("Glasses", "eyeglasses")
        }
    }

    private func page(_ name: String, _ symbol: String, _ news: String? = nil) -> CardRow {
        CardRow(name: name, title: LocalizedStringKey(name), symbol: symbol, news: news, zoom: zoom)
    }
}

/// Otto himself: how he's running, what he may do, and what changed in him.
private struct OttoPart: View {
    let rules: Bool
    let changes: Bool
    let changelog: DashChangelog?
    let zoom: Namespace.ID
    @AppStorage("otto.changelogSeen") private var changelogSeen = ""
    var body: some View {
        Section {
            CardRow(name: "Settings", title: "Settings", zoom: zoom)
            CardRow(name: "Status", title: "Status", zoom: zoom)
            CardRow(name: "Devices", title: "Devices", zoom: zoom)
            if rules { CardRow(name: "Rules", title: "Allowed without asking", zoom: zoom) }
            if changes {
                // The version Otto on the Mac runs, and said to be the Mac's: this app may be older ("2026-12-06:0.17" is 0.17 here; its day is on the page), and a dot until its newest
                // release has been opened once.
                let newest = changelog?.releases.first?.name
                CardRow(name: "WhatsNew", title: "What’s new", news: changelog?.currentName?.split(separator: ":").last.map { String(localized: "\(String($0)) on your Mac") },
                        dot: newest != nil && newest != changelogSeen, zoom: zoom)
            }
        } header: { aside("Otto") }
    }
}

/// Under what you changed, when the Mac didn't take it.
private struct MissedLine: View {
    var body: some View { Text(OttoStore.loopMissedLine).font(.subheadline).foregroundStyle(Color.redInk) }
}

private struct PhonePart: View {
    @Environment(OttoStore.self) private var store
    @Binding var speakReplies: Bool?
    @Binding var allowed: Notifier.Allowed?
    /// Keepalive: instant notifications for some battery. Read by Keepalive.enabled.
    @AppStorage("stayAwake") private var stayAwake = true
    @AppStorage("talkSounds") private var talkSounds = true
    /// "Ring my phone" on its way to the Mac: the switch moves under the finger, and the Mac's answer settles it.
    @State private var ringFlip: Bool?
    /// The Mac didn't answer the last flip, so the switch slid back: said under it.
    @State private var ringUnchanged = false
    /// The same for "Speak replies".
    @State private var speakUnchanged = false
    var body: some View {
        Section {
            Group {
                // The Mac's value, never a guess: no row until it has said, and it flips off by itself when the Mac does.
                if let ring = store.ringPhone {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Ring my phone", isOn: Binding(get: { ringFlip ?? ring.on }, set: { flipRing($0) }))
                            .disabled(ringFlip != nil)
                            .accessibilityHint("Otto rings this phone for everything until you use your Mac again.")
                        Text("Otto rings this phone for everything until you use your Mac again.")
                            .font(.subheadline).foregroundStyle(Color.quietInk)
                            .accessibilityHidden(true)   // the switch's hint
                        if ringUnchanged {
                            MissedLine().transition(.opacity)
                        }
                    }
                    .animation(.spring(duration: 0.3, bounce: 0), value: ringUnchanged)
                    .onChange(of: ring) { ringUnchanged = false }   // the Mac has said something newer
                    .id("ring")
                }
                // Only once the server has said: a guessed "on" that can't be changed is worse than no row.
                if let speak = speakReplies {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Speak replies when I speak", isOn: Binding(
                            get: { speak },
                            set: { on in
                                speakReplies = on
                                Task {
                                    let said = await store.backend.speakReplies(set: on)
                                    speakReplies = said ?? !on
                                    speakUnchanged = said == nil
                                    if said == nil { AccessibilityNotification.Announcement(OttoStore.loopMissedLine).post() }
                                }
                            }))
                        if speakUnchanged { MissedLine().transition(.opacity) }
                    }
                    .animation(.spring(duration: 0.3, bounce: 0), value: speakUnchanged)
                }
                Toggle("Talk sounds", isOn: $talkSounds)
                Toggle("Stay connected in background", isOn: $stayAwake)
            }
            .tint(.green)   // the switches' own; the card's is the text colour
            // Off or never asked (onboarding's "Not now"): said here, with the way to turn them on. Only
            // ever on this tap: the system's prompt is never thrown up unasked.
            if let allowed, allowed != .yes {
                Text("Notifications are off on this phone. You’ll only get reminders and approval requests if Bark is set up on your Mac.")
                    .font(.subheadline).foregroundStyle(Color.quietInk)
                    .id("notifications")
                Button(allowed == .no ? "Turn on notifications in Settings" : "Turn on notifications") {
                    Task {
                        if allowed == .no, let url = URL(string: UIApplication.openNotificationSettingsURLString) { await UIApplication.shared.open(url) }
                        else { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
                        self.allowed = await Notifier.allowed()
                    }
                }
                .fontWeight(.semibold)
            }
        } header: { aside("This phone") }
    }

    /// As SettingsView's flips: the switch slides over at once; no answer from the Mac slides it back and says so.
    private func flipRing(_ on: Bool) {
        ringFlip = on
        Task {
            let outcome = await store.backend.ringPhone(on)
            if case .done(let r) = outcome { store.showRing(r) }
            withAnimation(.spring(duration: 0.3, bounce: 0)) {
                ringUnchanged = if case .done = outcome { false } else { true }
                ringFlip = nil
            }
            if ringUnchanged { AccessibilityNotification.Announcement("Didn’t change: your Mac didn’t answer.").post() }
        }
    }
}

private struct MacPart: View {
    @Binding var server: String
    @Binding var token: String
    @Binding var submitted: UUID?
    @Binding var scanning: Bool
    let check: DetailsView.ServerCheck?
    let zoom: Namespace.ID
    @AppStorage("callNumber") private var callNumber = ""
    var body: some View {
        Section {
            Labeled("Server address") {
                TextField("Server address", text: $server, prompt: Text(verbatim: "https://your-mac.your-tailnet.ts.net"))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .onSubmit { submitted = UUID() }
            }
            VStack(alignment: .leading, spacing: 8) {
                Labeled("App token") {
                    // A one-time code field, so iOS offers a code it sees in Messages. The token isn't numeric: default keyboard.
                    SecureField("App token", text: $token, prompt: Text(verbatim: ""))
                        .textContentType(.oneTimeCode)
                        .onSubmit { submitted = UUID() }
                }
                if let check { checkLine(check) }
            }
            .id("server")
            // Return checks it too; a pasted token leaves no keyboard to press it on.
            if check != .checking, (Pairing.address(server) ?? server) != UserDefaults.standard.string(forKey: "serverURL") ?? "" || token != UserDefaults.standard.string(forKey: "serverToken") ?? "" {
                Button { submitted = UUID() } label: { Text("Connect").fillsRow() }.fontWeight(.semibold)
            }
            Labeled("Otto’s phone number") {
                TextField("Otto’s phone number", text: $callNumber, prompt: Text(verbatim: "+1 555 0100")).keyboardType(.phonePad)
            }
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                Button { scanning = true } label: { Text("Scan a pairing code").fillsRow() }.fontWeight(.semibold).opens("scan", in: zoom)
            }
        } header: { aside("Your Mac") } footer: {
            aside("Over Tailscale. Paste a pairing link into the address to fill both. A change is kept once your Mac has answered, and Otto moves to it when you close this card.")
        }
    }

    @ViewBuilder private func checkLine(_ check: DetailsView.ServerCheck) -> some View {
        switch check {
        case .checking:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking…") }
                .font(.subheadline).foregroundStyle(Color.quietInk)
                .accessibilityElement(children: .combine)
        case .connected: status("checkmark.circle.fill", "Connected", icon: .greenInk, text: .quietInk)
        case .failed(let why): status("exclamationmark.triangle.fill", why, icon: .redInk, text: .redInk)
        }
    }

    /// Not a Label: in a list row a Label's icon snaps to the row's icon column, far from its text.
    private func status(_ symbol: String, _ text: String, icon: Color, text tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(icon)
            Text(text).foregroundStyle(tint)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

private struct CallsPart: View {
    @Binding var key: String
    @Binding var assistant: String
    var body: some View {
        Section {
            Labeled("Vapi public key") {
                TextField("Vapi public key", text: $key, prompt: Text(verbatim: "from your Vapi dashboard"))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Labeled("Vapi assistant ID") {
                TextField("Vapi assistant ID", text: $assistant, prompt: Text(verbatim: "the assistant that answers as Otto"))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        } header: { aside("Calls in the app") } footer: {
            aside(key.isEmpty || assistant.isEmpty ? "With both filled in, the phone button calls Otto inside the app. Without them it dials the number above."
                 : "The phone button calls Otto inside the app.")
        }
    }
}

/// Says once that the screen it's on is up, its opening over.
private struct Landed: UIViewControllerRepresentable {
    let then: () -> Void
    func makeUIViewController(context: Context) -> Says { let c = Says(); c.then = then; return c }
    func updateUIViewController(_ c: Says, context: Context) {}
    final class Says: UIViewController {
        var then: (() -> Void)?
        override func viewDidLoad() { super.viewDidLoad(); view.isUserInteractionEnabled = false; view.backgroundColor = .clear }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); then?(); then = nil }
    }
}

private extension View {
    /// What a row says, out to the edges of its cell (opens).
    func fillsRow() -> some View {
        padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(.rect)
    }
    /// A row something opens from. It fills its cell, so what opens grows out of the whole of it, in its colour and with its
    /// corners, and shrinks back into it.
    func opens(_ id: String, in zoom: Namespace.ID) -> some View {
        matchedTransitionSource(id: id, in: zoom) { $0.background(Color.card).clipShape(.rect(cornerRadius: 24, style: .continuous)) }
            .listRowInsets(EdgeInsets())
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 16 }
    }
    /// What opens from that row. The system's own zoom: a finger can catch it half way, and a swipe down on a page at its top
    /// closes it.
    func grows(from id: String, in zoom: Namespace.ID) -> some View { navigationTransition(.zoom(sourceID: id, in: zoom)) }
}

/// One of the contact card's round buttons, with what it does under it.
private struct RoundAction<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let circle: Content
    var body: some View {
        VStack(spacing: 8) {
            circle
            Text(title).font(size: 13, weight: .medium, relativeTo: .footnote).foregroundStyle(Color.primary).lineLimit(1).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity).contentShape(.rect)
    }
}

private struct RoundGlyph: View {
    let symbol: String
    /// It's on now (snoozed): filled.
    var on = false
    var body: some View {
        Image(systemName: symbol).font(.system(size: 22, weight: .medium))
            .foregroundStyle(on ? Color.onMain : Color.primary)   // the colour, not the level: in a menu's label that one is the tint
            .frame(width: 60, height: 60)
            .glassEffect(on ? .regular.tint(Color.main).interactive() : .regular.interactive(), in: .circle)
    }
}

/// The circle that closes a loop, and the check once it's closed.
struct LoopMark: View {
    let closed: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Image(systemName: closed ? "checkmark.circle.fill" : "circle")
            .font(size: 22, relativeTo: .title2).foregroundStyle(closed ? Color.greenInk : Color.faintInk)
            .contentTransition(still ? .opacity : .symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// Opens the contact card from the header's face, Messages-style: the face moves and grows into the card's own as the
/// card zooms open around it, and shrinks back into the header on close (a swipe down too, which can be let go of to
/// stay). UIKit's zoom grows the whole card out of its source's rect, so the source is a stand-in the card's shape,
/// scaled and placed so the card's face starts exactly on the header's (SwiftUI's zoom can't be given one, and UIKit's
/// alignment rect didn't line them up). The header's face fades as the card's comes in over it, and fades back in under
/// the closing card for the card's to land on: where they hand over, the two are the same look in the same place,
/// breathing on the same clock (FaceUIView.phase). Reduce Motion: a cross-fade.
struct CardZoom: UIViewRepresentable {
    let open: Bool
    let look: FaceLook
    let store: OttoStore
    let act: (CardAction) -> Void
    /// Whether the header shows its face: not while the card is up.
    let face: (Bool) -> Void
    /// The card has gone, or couldn't come up.
    let closed: () -> Void

    func makeUIView(context: Context) -> Seat { let s = Seat(); s.isUserInteractionEnabled = false; return s }   // the tap is the header button's
    func updateUIView(_ seat: Seat, context: Context) {
        seat.face = face
        seat.closed = closed
        seat.card?.rootView = card
        seat.want(open ? card : nil)
    }
    private var card: AnyView {
        AnyView(DetailsView(look: look, act: act).environment(store).background {
            // Liquid Glass over the thread, as Messages does, with a wash in both modes so the thread's bubbles don't
            // show through as smudges.
            Color.clear.glassEffect(.regular, in: .rect)
                // Heavy enough that the page is one even tone, the one every page past it stands on: at 0.6 the bubbles behind
                // still read as grey patches.
                .overlay(Color.ground.opacity(0.98))
                .ignoresSafeArea()
        })
    }

    /// Behind the card's face: where the header's face lines up.
    struct Mark: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; CardZoom.mark = v; return v }
        func updateUIView(_ v: UIView, context: Context) {}
    }
    @MainActor fileprivate static weak var mark: UIView?

    /// Behind the header's face: the zoom's source, and what presents the card.
    final class Seat: UIView {
        var face: (Bool) -> Void = { _ in }
        var closed: () -> Void = {}
        fileprivate(set) var card: Host?
        private var wanted: AnyView?

        func want(_ view: AnyView?) { wanted = view; sync() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            DispatchQueue.main.async { self.sync() }   // `-details`: the thread has to be up before anything goes over it
        }

        private func sync() {
            if let wanted, card == nil, window != nil, let from = owner {
                if let up = from.presentedViewController as? Host {
                    // The card is already up, from the seat this one replaced (the header was rebuilt under
                    // it): take it over. Left alone it stayed up with the header's face showing
                    // through its glass, and nothing to close it.
                    up.face = { [weak self] in self?.face($0) }
                    up.gone = { [weak self] in self?.card = nil; self?.closed() }
                    card = up
                    DispatchQueue.main.async { self.face(false) }
                }
                // Something else is up already (a sheet): no card, and the header gets its face back.
                else if from.presentedViewController == nil { present(wanted, from: from) } else { DispatchQueue.main.async(execute: closed) }
            }
            else if wanted == nil, let card, card.presentingViewController != nil, !card.isBeingDismissed {
                // Mid-zoom in: it turns back once it lands.
                if let t = card.transitionCoordinator { t.animate(alongsideTransition: nil) { [weak self] _ in self?.sync() } }
                else { card.dismiss(animated: true) }
            }
        }

        private var owner: UIViewController? {
            var r: UIResponder? = self
            while let n = r?.next { if let vc = n as? UIViewController { return vc }; r = n }
            return nil
        }

        private func present(_ view: AnyView, from: UIViewController) {
            let host = Host(rootView: view)
            host.view.backgroundColor = .clear
            host.face = { [weak self] in self?.face($0) }
            host.gone = { [weak self] in self?.card = nil; self?.closed() }
            if UIAccessibility.isReduceMotionEnabled {
                host.modalTransitionStyle = .crossDissolve
                DispatchQueue.main.async { self.face(false) }   // not inside the view update that asked for the card
            } else {
                let swipe = UIViewController.Transition.ZoomOptions()
                // With a page open the swipe down is that page's: it closes back to the card, and the card stays.
                swipe.interactiveDismissShouldBegin = { [weak host] in $0.willBegin && host?.onPage != true }
                host.preferredTransition = .zoom(options: swipe) { [weak self] ctx in
                    guard let self else { return nil }
                    // Asked for as the zoom starts, both ways. On the way in, the header's face goes only now, so there's no gap.
                    if !ctx.zoomedViewController.isBeingDismissed { self.face(false) }
                    return self.source(for: ctx.zoomedViewController.view)
                }
            }
            host.modalPresentationStyle = .overFullScreen   // after the zoom, which sets its own: the thread stays under the glass
            card = host
            from.present(host, animated: true)
        }

        /// The card's shape at the header face's size, placed so the card's face lies on it. This face itself when the
        /// card's isn't where it opened (scrolled off, or under a pushed page): the card shrinks into it whole.
        private func source(for card: UIView) -> UIView {
            card.layoutIfNeeded()   // on the way in it hasn't been yet
            guard let mark = CardZoom.mark, mark.window != nil, !mark.bounds.isEmpty else { return self }
            let face = mark.convert(mark.bounds, to: card)
            guard card.bounds.contains(face) else { return self }
            let k = bounds.width / face.width
            stand.frame = CGRect(x: -face.minX * k, y: -face.minY * k, width: card.bounds.width * k, height: card.bounds.height * k)
            return stand
        }
        private lazy var stand: UIView = { let v = UIView(); v.isUserInteractionEnabled = false; addSubview(v); return v }()
    }

    /// The card. The header's face comes back under it as it closes: from the start for Back, and for a swipe down only
    /// once it's let go to close (while the finger holds the card, its face is the only one).
    final class Host: UIHostingController<AnyView> {
        var face: (Bool) -> Void = { _ in }
        var gone: () -> Void = {}
        /// A page is open on the card, or still on its way in or out.
        var onPage: Bool {
            func stack(_ vc: UIViewController) -> UINavigationController? { vc as? UINavigationController ?? vc.children.lazy.compactMap(stack).first }
            guard let pages = stack(self) else { return false }
            return pages.viewControllers.count > 1 || pages.transitionCoordinator != nil
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard isBeingDismissed else { return }
            if let t = transitionCoordinator, t.isInteractive {
                t.notifyWhenInteractionChanges { [weak self] c in if !c.isCancelled { self?.face(true) } }
            } else {
                face(true)
            }
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            face(false)
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if isBeingDismissed { gone() }
        }
    }
}
