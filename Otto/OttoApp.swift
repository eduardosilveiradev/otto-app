import ActivityKit
import AudioToolbox
import CoreSpotlight
import MWDATCore
import Network
import PhotosUI
import QuickLook
import SwiftUI
import ThinkingOrbsKit
import WidgetKit

@main
struct OttoApp: App {
    /// Already paired means already set up: an install from before onboarding existed skips it. Read once `init` has
    /// run (its DEBUG arguments write it), saved on every change. State, not @AppStorage: at the App level that re-ran
    /// the body for one flip and not the next, so setup finished after the Mac refused the token stayed on its last page.
    @State private var onboarded: Bool
    /// Which store the screen is on (OttoStore.renew).
    @State private var epoch = 0

    init() {
        #if DEBUG
        // `-wipeDefaults` (Scripts/shoot.sh, on every launch): start from no saved settings, so what one
        // screenshot's state left behind (a draft in the composer, a pasted pairing link) can't show in the next.
        if CommandLine.arguments.contains("-wipeDefaults"), let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        #endif
        Notifier.shared.register()   // the background task must be registered before launch ends
        Dictation.shared.setUp()     // the keyboard's mic requests arrive any time
        try? Wearables.configure()
        // What reaches the app from its widgets and controls (WidgetData's intents run here).
        OpenWalkieControl.run = { Doors.open("walkie") }
        MuteOttoTalk.run = { TalkSession.current?.muted.toggle() }
        EndOttoTalk.run = { TalkSession.current?.end() }
        MuteOttoCall.run = { CallManager.current?.toggleMute() }
        HangUpOttoCall.run = { CallManager.current?.hangUp() }
        // A call's Live Activity outlives an app that was killed mid-call; no call is live at launch.
        Task { for a in Activity<CallActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
        // The "Otto is working" activity is gone; one an older build left running ends here.
        Task { for a in Activity<WorkActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
        Task { for a in Activity<TalkActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
        // Nor a screen share: one left by a talk that was killed is finished, and its frame goes.
        ScreenShare.clear(); DictationBridge.post(ScreenShare.stop)
        #if DEBUG
        if CommandLine.arguments.contains("-onboarding") { UserDefaults.standard.set(false, forKey: "onboarded") }
        // `-openPerson <name>` (`A|B`: one, then the other; `-openPersonAfter <seconds>` before each): as if tapped in iPhone Search.
        if let names = UserDefaults.standard.string(forKey: "openPerson") {
            Task {
                for name in names.split(separator: "|") {
                    try? await Task.sleep(for: .seconds(UserDefaults.standard.double(forKey: "openPersonAfter")))
                    Doors.open("person", person: String(name))
                }
            }
        }
        // `-callActivity`: a call's Live Activity 83 seconds in, for screenshots of the Lock Screen and the Dynamic Island.
        if CommandLine.arguments.contains("-callActivity") {
            Task {
                try? await Task.sleep(for: .seconds(1))   // after the clean-up above
                _ = try? Activity.request(attributes: CallActivityAttributes(), content: .init(state: .init(started: .now.addingTimeInterval(-83)), staleDate: nil))
            }
        }
        #endif
        Crashes.shared.start()
        Pairing.noteLast()
        _onboarded = State(initialValue: Pairing.setUp())
    }

    var body: some Scene {
        WindowGroup {
            // The store is made only once onboarding is over, so it starts on the server just paired.
            Group {
                if onboarded { MainRoot().id(epoch) } else { OnboardingFlow { LaunchMorph.skip(); withAnimation { onboarded = true } } }
            }
            .onOpenURL { url in
                if url.host == "dictate" { Dictation.shared.openedFromKeyboard(); return }
                // The widgets: Otto's thread, talk mode (still at its walkie-talkie address), an approval put off with Later,
                // the Packages page (Arriving today) or Money on this month (This month's spending).
                if url.scheme == "otto", let door = url.host, ["chat", "walkie", "approval", "packages", "money"].contains(door) { Doors.open(door); return }
                // A pairing link from the Camera's QR banner, AirDrop or a message. Anyone can make one, so it is
                // only held here: onboarding and the main screen each ask, naming the Mac, before any of it is used.
                if let link = PairingLink(url.absoluteString) { PairInbox.shared.link = link; return }
                // Meta AI comes back here after connecting the glasses.
                if url.query()?.contains("metaWearablesAction") == true { Task { _ = try? await Wearables.shared.handleUrl(url) }; return }
                // A bare otto:// (what the Mac's Bark alerts open), or an old link to a thread that's gone: Otto's thread,
                // where a waiting approval shows.
                if url.scheme == "otto" { Doors.open("chat") }
            }
            // Someone tapped in iPhone Search (PeopleSearch): their page, under People in the contact card.
            .onContinueUserActivity(CSSearchableItemActionType) { a in
                if let name = a.userInfo?[CSSearchableItemActivityIdentifier] as? String { Doors.open("person", person: name) }
            }
            // Handoff: while Otto is open here, his icon shows in the Mac's Dock and app switcher, and opens the Mac app.
            .userActivity("dev.otto.chat") { a in
                a.title = "Otto"
                a.isEligibleForHandoff = true
                a.isEligibleForSearch = false
            }
            .modifier(DictationCover())
            .onChange(of: onboarded) { _, on in UserDefaults.standard.set(on, forKey: "onboarded") }
            // The Mac refused the token (LiveBackend): back to setup.
            .onReceive(NotificationCenter.default.publisher(for: Pairing.forgotten)) { _ in onboarded = false }
            // Another Mac, or a Mac after sample data: everything on screen starts again, on the new store.
            .onReceive(NotificationCenter.default.publisher(for: Pairing.renewed)) { _ in epoch += 1 }
        }
    }
}

/// The ways in from outside the app (widgets, controls, the Action Button): Otto's thread, with talk mode
/// (the "walkie" door, its old name, which placed widgets still use), a call or an approval put off with Later over it. Nothing before setup: there's no store yet.
@MainActor enum Doors {
    static func open(_ door: String, person: String? = nil) {
        LaunchMorph.skip()   // straight to where the door leads, not behind the launch
        guard Pairing.setUp() else { return }
        let store = OttoStore.shared
        switch door {
        case "chat": uncover(store)
        case "walkie": TalkLauncher.shared.open = true   // already open (the island tapped): nothing changes
        case "call": CallLauncher.shared.start()
        // One put off with Later comes back; one not yet answered is already up, over whatever is on screen.
        case "approval": if store.shownApproval == nil, let w = store.waitingApproval { store.reopenApproval(w.id) }
        case "packages": store.openPage = "Packages"
        case "person": store.openPerson = person
        // Over the thread, whatever page or sheet was open.
        case "task": uncover(store); store.openTask = person
        case "money": store.openPage = "Money this month"
        default: break
        }
    }

    /// What hides Otto's thread: the contact card, a sheet, a photo, a call. Not an alert or a popover: the thread shows around those.
    static var cover: UIViewController? {
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        guard let up = root?.presentedViewController, !(up is UIAlertController), up.modalPresentationStyle != .popover else { return nil }
        return up
    }

    /// Down to the thread: the card and any sheet or cover over it close.
    private static func uncover(_ store: OttoStore) {
        // Not a talk, a call or a dictation: closing would end the first two and leave the third's microphone on with no
        // way to stop it. Nor an approval, which only its own buttons close.
        guard !TalkLauncher.shared.open, !CallLauncher.shared.open, !Dictation.shared.showListening,
              !(ApprovalPresenter.shared.covering && store.shownApproval != nil) else { return }
        // Nor a boarding pass or a code when no message was tapped (the flight's Live Activity comes in this way too, at
        // the gate), or the code when it's its own message that was.
        if store.landOn == nil, GateWatch.shared.open || OTPDrawer.up != nil { return }
        if OTPDrawer.up != nil, store.otpDrawer?.wireID == store.landOn { return }
        // Nor the system's pickers and Quick Look: closed by anything but their own buttons, they may not tell SwiftUI,
        // and then wouldn't open again.
        guard var top = cover, !(top is UIDocumentPickerViewController), !(top is PHPickerViewController), !(top is QLPreviewController) else { return }
        while let next = top.presentedViewController { top = next }
        // From the top, one at a time, so that each hears it has closed (the card gives the header its face back).
        while let under = top.presentingViewController { under.dismiss(animated: false); top = under }
    }
}

private struct MainRoot: View {
    @State private var store = OttoStore.shared
    @Environment(\.scenePhase) private var phase
    /// Up for one fade at launch. The thread is laid out underneath from the first frame: the saved one is read
    /// from disk at once, and an empty one says it's still loading and takes a message meanwhile (EmptyChat).
    /// Nothing here waits for the Mac.
    @State private var splashing = true
    /// The app has been in the background since it was last in front (not merely inactive).
    @State private var wasBackground = false
    /// How a pairing link's Connect went, said once the Mac has answered (or hasn't).
    @State private var paired: (title: String, message: String)?
    /// It went through: the app moves to that Mac once this has been read.
    @State private var switching = false

    /// Up under the status bar: the header's scroll-edge blur then fades the thread out at the
    /// screen's edge. Stopped at the safe area, the blurred bubbles were cut off there in a band.
    private var chat: some View {
        ChatScreen(store: store).ignoresSafeArea(.keyboard).ignoresSafeArea(.container, edges: .top)
            // Under the home indicator too, where the screen itself stops and the window's black showed as a strip.
            .background(Color.ground.ignoresSafeArea())
    }

    var body: some View {
        // A ZStack, not a Group: a Group hands its modifiers to whichever child is showing, so the
        // splash timer, the overlay and store.start() were all restarted when the content swapped in.
        ZStack {
            #if DEBUG
            if FaceLab.on { FaceLab() } else { chat }
            #else
            chat
            #endif
        }
            // Over the content, so it is already laid out underneath when the splash fades.
            .overlay { if splashing { Connecting().transition(.opacity) } }
            .overlay { LaunchOverlay(store: store) }   // a cold launch's greeting (LaunchMorph.swift)
            .task {
                #if DEBUG
                if CommandLine.arguments.contains("-holdSplash") { return }   // screenshots: the splash stays up
                #endif
                withAnimation(.easeOut(duration: 0.25)) { splashing = false }
            }
            // Talk lives here, over the thread, not on it.
            .fullScreenCover(isPresented: Binding(get: { TalkLauncher.shared.open }, set: { TalkLauncher.shared.open = $0 })) { TalkView().environment(store) }
            // (An approval's sheet goes up from ApprovalPresenter, over whatever is on top.)
            // A pairing link opened once the app is set up: named and confirmed before it replaces the Mac. After an
            // approval's sheet, never at the same time: two presentations from one place and neither shows.
            .alert(PairInbox.shared.link?.question ?? "", isPresented: Binding(get: { PairInbox.shared.link != nil && store.shownApproval == nil }, set: { if !$0 { PairInbox.shared.link = nil } }),
                   presenting: PairInbox.shared.link) { link in
                // Nothing the link carries is kept until that Mac has taken its token.
                Button("Connect") {
                    Task {
                        switch await link.problem() {
                        case nil: link.save(); switching = true; paired = ("Connected to \(link.host)", "Otto switches to it now. The conversation with the Mac you were on stays on this phone, and is here again if you go back to it.")
                        case .refused?: paired = ("Not connected", "\(link.host) didn’t accept this link’s token, so nothing was changed. Make a new link on your Mac.")
                        case let problem?: paired = ("Not connected", "Nothing was changed. \(problem == .unreachable ? "Can’t reach \(link.host). Check it’s awake and on Tailscale." : problem.message)")   // .notOtto among them: a page that answered 200 isn't a Mac to pair with
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { link in
                Text("\(link.consequence) It replaces the Mac you’re paired with.")
            }
            .alert(paired?.title ?? "", isPresented: Binding(get: { paired != nil }, set: { if !$0 { paired = nil } })) {
                Button("OK") { if switching { switching = false; OttoStore.renew() } }
            } message: { Text(paired?.message ?? "") }
            .environment(store)
            // Notifications are asked for once, in onboarding, where "Not now" stays not now.
            // Not tied to this view: it goes and comes back when the Mac refuses the token and setup runs again,
            // and the store's readers outlive it (a second reader of one AsyncStream traps). start() runs once.
            .task { Task { await store.start() } }
            .onChange(of: phase, initial: true) { _, p in
                store.foreground = p == .active
                if p != .inactive { store.backend.away(p == .background) }   // before the resync below: that asks for what waited
                // The socket is only pinged after a real stay in the background, where iOS may have frozen it. A
                // Face ID prompt also takes the app out of .active and back: a 2 s ping there shared the socket with
                // the approval's own ack, and on a slow link could cut a healthy connection mid-answer.
                if p == .active { store.sendShared(); Notifier.clearAll(); store.resync(probe: wasBackground); wasBackground = false; ApprovalPresenter.shared.sync(store) }
                // Only the app in front may start a Live Activity: today's flight goes up as Otto comes back, not a poll later.
                if p == .active { GateWatch.shared.syncActivity() }
                if p == .background { wasBackground = true; store.flush(); Notifier.scheduleRefresh() }
                Grace.update(background: p == .background)
                if p != .active { SessionHold.shared.update(front: false) }   // before the keepalive takes the session
                Keepalive.update(background: p == .background)
                if p == .active { SessionHold.shared.update(front: true) }    // and once it has given it back
            }
    }
}

/// While there's nothing to show yet: the orb reconnecting until the server answers.
private struct Connecting: View {
    var body: some View {
        VStack(spacing: 14) {
            MorphingOrb(state: .connecting, size: .px64, displaySize: 96)
            Text("Connecting…").font(.subheadline).foregroundStyle(Color.quietInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ground)
    }
}

@MainActor @Observable
final class OttoStore {
    /// One store for the app, so a background wake-up and a notification reply reach it too.
    /// Real server when Settings has a URL and token; mock data otherwise.
    static var shared: OttoStore {
        if let current { return current }
        rightThread()
        let store = OttoStore(backend: LiveBackend.fromDefaults() ?? MockBackend())
        current = store
        return store
    }
    private static var current: OttoStore?

    /// The pair has changed: this store is done, and the next one starts on the new pair. Nothing to do before there is one.
    static func renew() {
        guard let old = current else { return }
        old.close()
        current = nil
        LaunchMorph.skip()
        NotificationCenter.default.post(name: Pairing.renewed, object: nil)
    }

    /// Written out, its readers ended and its socket closed.
    private func close() {
        flush()
        closed = true
        work.close()
        (backend as? LiveBackend)?.close()
    }
    @ObservationIgnored private var closed = false

    /// The thread's file is the paired Mac's. Paired with another, that one's is put aside under its address, with how far
    /// it was synced, and this one's comes back if it was here before: two Macs' messages never mix.
    private static func rightThread() {
        let d = UserDefaults.standard, dir = URL.applicationSupportDirectory, fm = FileManager.default
        func origin(_ u: URL) -> String { "\(u.scheme ?? "")-\(u.host() ?? "")-\(u.port ?? 0)" }
        guard let now = Pairing.last().map(origin) else { return }
        let was = d.string(forKey: "otto.threadServer") ?? now
        d.set(now, forKey: "otto.threadServer")
        guard was != now else { return }
        let file = dir.appending(path: "chat-otto-server.json"), synced = "otto.syncedThrough"
        func aside(_ server: String) -> URL { dir.appending(path: "chat-otto-server-\(server).json") }
        if fm.fileExists(atPath: file.path) {
            try? fm.removeItem(at: aside(was))
            // Not put aside, not touched: better one thread with two Macs in it than one that's gone.
            guard (try? fm.moveItem(at: file, to: aside(was))) != nil else { return }
        }
        d.set(d.object(forKey: synced), forKey: "\(synced).\(was)")
        d.set(d.object(forKey: "\(synced).\(now)"), forKey: synced)
        try? fm.moveItem(at: aside(now), to: file)
        d.removeObject(forKey: "otto.outbox")   // what still waited to go was for the other Mac
        try? fm.removeItem(at: dir.appending(path: "tasks-out-otto-server.json"))   // and so was this
    }

    let backend: OttoBackend
    /// Coding jobs on the Mac, by id: the cards under Otto's messages read them (Jobs.swift).
    let jobs = JobStore()
    /// The tasks Otto works on by himself (OwnTasks.swift): their page, the line over a message about one, and what you wrote to them.
    @ObservationIgnored private(set) lazy var work = OwnTasks(backend: backend, folder: .applicationSupportDirectory, name: backend.name.lowercased().replacing(" ", with: "-"))
    /// A task to open over the thread, from a notification.
    var openTask: String?
    private var refreshingJobs = false
    var foreground = true
    /// The thread itself is on screen: the app in front, and no contact card, sheet or cover over it. While it isn't,
    /// Otto's messages also go out as local notifications.
    var threadShowing: Bool { foreground && Doors.cover == nil }
    var messages: [Message] = [] { didSet { save() } }
    var brief: Brief?
    var snooze: Snooze?
    /// A newer build than this one, when the Mac has published it.
    var update: Release?
    /// Dots under the thread while a reply is on its way. Otto may also say nothing at all,
    /// so they give up after three minutes; a real answer can take that long, rarely longer.
    var ottoTyping = false {
        didSet {
            if !ottoTyping { ottoStatus = nil; ottoTodos = [] }
            if ottoTyping && !oldValue { armTypingTimeout() }
        }
    }
    /// The step Otto is on: the tool it's running right now.
    var ottoStatus: String? { didSet { ottoShort = nil } }
    /// The same step in at most four words, for the thread's header; nil from an older server (the header cuts the label).
    var ottoShort: String?
    /// Otto's to-do list for this reply: the only bubble in the thread while it works. Gone when the reply lands.
    var ottoTodos: [TodoItem] = []
    /// The dots: Otto is writing the message it's about to send, and the message grows out of them. Driven by the
    /// server's `composing` span (`heardComposing`); the live loop holds a message that lands while they show until
    /// they've been seen. They stay on under a run of bubbles; the last lands in the update that turns them off.
    var ottoComposing = false
    /// The server's span, as last heard. Several bubbles are one span: the dots stay up under them until the last.
    @ObservationIgnored private var serverComposing = false
    /// When the dots came up, or a bubble last went in above them: a span of a few milliseconds still shows them for
    /// `dotsMinimum`, and bubbles that come all at once go in that far apart.
    @ObservationIgnored private var dotsSince = ContinuousClock.now
    @ObservationIgnored private var dotsLater: Task<Void, Never>?
    /// Long enough for the dot to open into the bubble of dots (ComposingDots) and be read as such.
    static let dotsMinimum = 0.7
    /// How long a bubble waits to hear whether it's the last: the server closes its span right behind the last one, and
    /// opens it straight back up for a second message. Most of the time `dotsMinimum` already covers it.
    static let dotsSettle = 0.35
    /// Otto's open to-dos while it isn't working: the pill in the header.
    var openTodos: [TodoItem] = []
    /// Otto's helpers (Helpers.swift), as the Mac last listed them less the done ones past their 6 s. Not tied to
    /// the dots: they keep working after the reply, and their frames say nothing about the turn.
    var helpers: [Helper] = []
    @ObservationIgnored private var helperSweep: Task<Void, Never>?
    func showHelpers(_ list: [Helper]) {
        // Animated here rather than by the thread: its modifier chain is already all the type checker will take.
        // Rows coming, going or wrapping to a new step move the bubble's height, and the thread with it.
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : ThreadScroller.follow) { helpers = Helper.shown(list, at: .now) }
        helperSweep?.cancel()
        guard let next = helpers.compactMap(\.leavesAt).min() else { return }
        helperSweep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            showHelpers(helpers)
        }
    }
    /// The sheet is open: every stopped one is seen, and the Mac can let it go.
    func sawHelpers() {
        for h in helpers where h.state == .failed { Task { await backend.seen(helper: h.id) } }
    }
    /// Pinned messages, oldest first, as the Mac last listed them; the strip over the thread shows the newest (Pins.swift).
    /// Memory only: show-off mode empties them, and a copy saved here could put them on a shared screen.
    var pins: [Pin] = []
    /// Pinning or unpinning didn't take: the thread says why, once.
    var pinProblem: PinProblem?
    /// "Ring my phone" as the Mac last said it; nil while it hasn't (no socket, or a server from before it), which hides its row.
    var ringPhone: RingPhone?
    @ObservationIgnored private var ringEnd: Task<Void, Never>?
    func showRing(_ r: RingPhone?) {
        ringPhone = r
        ringEnd?.cancel()
        guard let until = r?.until else { return }
        // The Mac turns it off at `until` only when something next asks it, so no frame may come then: off here too.
        ringEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            if !Task.isCancelled { self?.ringPhone = RingPhone(on: false, until: nil) }
        }
    }
    /// What Otto is doing in Chrome: the tile over the thinking orb. Memory only, like the frames
    /// it comes from; the picture is decoded once here, not on every pass of the thread.
    var browser: LiveBrowser?
    /// Otto's own browser, on the machine it runs on (OwnBrowser.swift).
    @ObservationIgnored private(set) lazy var own = OwnBrowser(send: { [backend = self.backend] in backend.tell(browser: $0) }, said: { [weak self] in self?.logControl($0) })
    /// Approval screens waiting on you, newest last; `Later` moves one into the pill over the composer.
    var approvals: [ApprovalRequest] = [] { didSet { ApprovalPresenter.shared.sync(self) } }
    var hiddenApprovals: Set<String> = [] { didSet { ApprovalPresenter.shared.sync(self) } }
    /// A code that just came in, open in its drawer (OTP.swift); the chip in its bubble reopens it.
    var otpDrawer: Message? = nil
    var shownApproval: ApprovalRequest? { approvals.last { !hiddenApprovals.contains($0.id) } }
    /// The newest one put off with Later, still live on the Mac: the pill that brings it back.
    var waitingApproval: ApprovalRequest? { approvals.last { hiddenApprovals.contains($0.id) } }
    /// Decisions sent without an answer, by approval: only the same one may be sent again. Kept across a
    /// relaunch: the app killed after a lost ack must not come back offering the other answer for a decision
    /// that may already have landed. Never resent on its own; dropped once the Mac no longer lists the approval.
    var unconfirmedApprovals: [String: ApprovalDecision] = OttoStore.restoreUnconfirmed() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(unconfirmedApprovals), forKey: "otto.unconfirmedApprovals")
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "otto.unconfirmedApprovalsAt")
        }
    }
    /// What was saved, unless it's over an hour old: the Mac holds an approval for half an hour, so by then
    /// every one of them is gone and nothing here can still bind (a server without the pending list never prunes).
    /// At launch: what was saved, with a decision that was still being sent folded in under the same hour's
    /// limit (its own record is then dropped, so it can't be restored launch after launch).
    private static func restoreUnconfirmed() -> [String: ApprovalDecision] {
        let d = UserDefaults.standard
        let all = savedUnconfirmed()
        if d.object(forKey: "otto.sendingApproval") != nil {
            d.set(try? JSONEncoder().encode(all), forKey: "otto.unconfirmedApprovals")
            d.set(Date.now.timeIntervalSince1970, forKey: "otto.unconfirmedApprovalsAt")
            d.removeObject(forKey: "otto.sendingApproval")
        }
        return all
    }

    nonisolated static func savedUnconfirmed(now: Date = .now) -> [String: ApprovalDecision] {
        let d = UserDefaults.standard
        func read(_ key: String) -> [String: ApprovalDecision] { d.data(forKey: key).flatMap { try? JSONDecoder().decode([String: ApprovalDecision].self, from: $0) } ?? [:] }
        // One still marked as being sent means the app died waiting for its ack: unconfirmed, as if no answer had come.
        let sending = read("otto.sendingApproval")
        guard now.timeIntervalSince1970 - d.double(forKey: "otto.unconfirmedApprovalsAt") < 3600 else { return sending }
        return read("otto.unconfirmedApprovals").merging(sending) { kept, _ in kept }
    }
    /// The last one that lapsed on the Mac before it was answered: the pill says so until dismissed.
    var lapsedApproval: ApprovalRequest?
    /// Words for Otto's composer from elsewhere in the app, taken by it once (ChatView).
    var prefill: String?
    /// A contact-card page a door asked for ("Packages", from the Arriving today widget): Otto's thread opens the
    /// card and the card goes to the page, taking it once (DetailsView).
    var openPage: String?
    /// A notification for one of Otto's messages was tapped: the thread opens on it (its wire id).
    var landOn: String?
    /// A person tapped in iPhone Search, by name: the contact card opens on their page, and clears it.
    var openPerson: String?
    /// Memories you asked Otto to forget from their page, marked on their rows while they're still listed.
    var askedToForget: Set<String> = []
    /// Memories the Mac forgot at your word from their page: off the list at once, ahead of its next index.
    /// Kept across launches, or a relaunch before the index is rebuilt would list one again as if it were still known.
    var forgotten = Set(UserDefaults.standard.stringArray(forKey: "otto.forgotten") ?? []) {
        didSet { UserDefaults.standard.set(Array(forgotten), forKey: "otto.forgotten") }
    }
    /// What the widget was last given, so the group's defaults are written only when it changes.
    @ObservationIgnored private var widgetAsk = WidgetData.ask
    /// The server sends "typing" frames; until one arrives (an older server), the app guesses.
    @ObservationIgnored private var serverTyping = false
    /// An "off" heard while a message's dots show, kept for when the message lands.
    @ObservationIgnored private var typingOffHeld = false
    /// The message the live loop holds back while its dots show, so an edit or a deletion that comes meanwhile
    /// still reaches it.
    @ObservationIgnored private var heldBack: Message?
    /// Messages off the socket the live loop hasn't got to yet (one is held back, behind its dots). An edit, a voice or
    /// a deletion reaches them here, so they land as the server has them now.
    @ObservationIgnored private var behind: [Message] = []
    /// Another bubble of Otto's is on its way: the server's span is still open, or one already waits its turn.
    private var moreComing: Bool { serverComposing || behind.contains(where: takesDots) }
    /// Whether a message waits for the dots: one of Otto's, with words, not here yet (history can bring it first). What the
    /// server writes by itself never does: nobody was typing it.
    private func takesDots(_ m: Message) -> Bool {
        m.from == .otto && !m.text.isEmpty && m.component?.kind == nil && !messages.contains { $0.wireID == m.wireID }
    }

    /// A "typing off" waiting for a message to finish growing in (`doneComposing`).
    @ObservationIgnored private var typingOffLater: Task<Void, Never>?

    /// A message the dots were for has landed. With more on the way they stay up, untouched, and it went in above them;
    /// the last one takes their place. A "typing off" heard meanwhile, or guessed from the message (`guessOff`, an older
    /// server), takes the thinking bubble down only once that last one has grown into place, so the bubble above it
    /// stays where it is while it grows.
    func doneComposing(guessOff: Bool = false) {
        if guessOff { typingOffHeld = true }
        guard !moreComing else { dotsSince = .now; return }
        ottoComposing = false
        guard typingOffHeld else { return }
        typingOffHeld = false
        typingOffLater?.cancel()
        typingOffLater = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.5))
            guard !Task.isCancelled else { return }
            self?.ottoTyping = false
        }
    }

    /// The server's `composing` frame. On: the dots, or the ones already up carry on.
    func heardComposing(_ on: Bool) {
        serverComposing = on
        dotsLater?.cancel()
        if !on { retireDots() } else if !ottoComposing { ottoComposing = true; dotsSince = .now }
    }

    /// The dots with no message to take their place (the call failed, the message is already in, or was deleted): they
    /// go once they've had their time, and a little after, so a message whose frame was taken in just behind, or a span
    /// opened straight back up, still finds them there.
    private func retireDots() {
        guard ottoComposing, heldBack == nil, !moreComing else { return }
        dotsLater?.cancel()
        let left = max(Self.dotsSettle, Self.dotsMinimum - (ContinuousClock.now - dotsSince) / .seconds(1))
        dotsLater = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled, let self, heldBack == nil, !moreComing else { return }
            doneComposing()   // and a "typing off" held for a message that never came goes through
        }
    }

    /// The server's word on the thinking bubble. An "off" while the dots show waits for the message: the server sends
    /// it just after the message, which the live loop holds back while its dots show, and taken in first it took the
    /// bubble down under the dots, a moment before the message took its place.
    func heardTyping(_ on: Bool) {
        serverTyping = true
        typingOffHeld = !on && ottoComposing
        guard !typingOffHeld else { return }
        if on { typingOffLater?.cancel() }
        ottoTyping = on
        if on { reconcileVoiceDelivery(); armTypingTimeout() }
    }

    private func armTypingTimeout() {
        typingTimeout?.cancel()
        // Only a safety net once the server reports typing: a lost "off" can't strand the dots.
        let wait: Double = serverTyping ? 900 : 180
        typingTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.ottoTyping = false }
        }
    }
    @ObservationIgnored private var typingTimeout: Task<Void, Never>?
    /// Off for the first load so the saved thread appears at once instead of popping in.
    var animated = false
    /// Otto sleeps while the server is unreachable.
    var asleep = false
    /// Otto's face wherever it shows: asleep while the Mac can't be reached, needing you while an approval waits
    /// (put off with Later too, but not one already answered and only kept up for its receipt), working while a
    /// reply is on its way.
    var ottoFace: FaceState {
        asleep ? .asleep : approvals.contains { !keptApprovals.contains($0.id) } ? .needs : ottoTyping ? .working : .rest
    }
    /// This phone has no network at all: then that's what's wrong, not the Mac.
    var noNetwork = false
    var connected = false
    /// The message a swipe picked to answer; the composer shows it until you send or cancel.
    var replyingTo: Message.ID?
    #if DEBUG || SCROLLLAB
    /// `-scriptDemo` types through these, so the real composer shows the words going in.
    var demoDraft: String?
    var demoFocus = false
    /// Bumped to press the composer's send button (the scroll lab).
    var demoSend = 0
    /// Opens and closes the to-do pill's list (the scroll lab).
    var demoTodosOpen = false
    #endif

    /// Asks the Mac for its jobs. A miss keeps what's on screen; a second ask while one is out waits for it.
    func refreshJobs() async {
        guard !refreshingJobs else { return }
        refreshingJobs = true
        defer { refreshingJobs = false }
        if let list = await backend.jobs() { jobs.set(list) }
    }

    /// One action on a job (answer, steer, stop, merge, resolve): nil when it went through, or the words for why not.
    func jobAction(_ verb: JobVerb, id: String, text: String?) async -> String? {
        switch await backend.jobAction(verb, id: id, text: text) {
        case .done(let job):
            UINotificationFeedbackGenerator().notificationOccurred(.success)   // felt as well as seen: the Mac took it
            if let job { jobs.put(job) }
            await refreshJobs()
            return nil
        case .failed(let why):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return why
        }
    }

    /// The thread lives on the phone, one file per backend so mock data never mixes
    /// with the real conversation. The server only keeps the last 50.
    private let file: URL

    init(backend: OttoBackend) {
        self.backend = backend
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appending(path: "chat-\(backend.name.lowercased().replacing(" ", with: "-")).json")
        generation = Self.disk.sync { Self.committed }   // a store before this one may have written it
        if let data = try? Data(contentsOf: file) {
            // A code or a sign-in link never outlives the launch it came in: a live one comes back from the server on connect.
            let whole = try? JSONDecoder().decode([Message].self, from: data)
            var saved = whole ?? []
            if whole == nil {
                // Unreadable (a bad row, a schema it doesn't know): kept aside, and the rows that do read carry on.
                try? FileManager.default.copyItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))"))
                let rows: [Message?] = RowByRow.list(data) ?? []
                saved = rows.compactMap { $0 }
                // The sync point was the whole thread's: with rows gone from it, the newest are asked for again.
                if rows.isEmpty || saved.count < rows.count { UserDefaults.standard.removeObject(forKey: "otto.syncedThrough") }
            }
            messages = PipLeftovers.clean(saved, from: data, file: file, name: backend.name).map(\.kept)
            if whole == nil { saveNow() }
        }
        _ = KeyboardCode.current()   // removes a lapsed code nobody read
        if let list = (backend as? LiveBackend)?.keptJobs() { jobs.restore(list) }   // their cards draw with the thread, not after it
    }

    private func checkForUpdate() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-fakeUpdate") {
            update = Release(version: "0.1", build: "999", ipa: "https://example.invalid/Otto.ipa", source: "")
            return
        }
        #endif
        let mine = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        guard let r = await backend.release(), r.build.compare(mine, options: .numeric) == .orderedDescending else { return }
        update = r
    }

    /// The thread carries its photos, so encoding it is megabytes of work: never on the main
    /// thread, and once per burst of changes (a send flips pending, read and typing in a row).
    /// `delay`: how long a burst has to end. None for what must not be lost.
    private func save(after delay: Duration = .milliseconds(400)) {
        guard !closed else { return }   // the file is the next store's
        saving?.cancel()
        generation += 1
        let snapshot = messages, file = file, gen = generation, cursor = syncCursor
        saving = Task.detached(priority: .utility) {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            Self.write(snapshot, gen: gen, to: file, cursor: cursor)
        }
    }
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Bumped per change; a write only lands if nothing newer is already on disk.
    @ObservationIgnored private var generation = 0
    /// How far catch-up has merged the server's history into `messages`. It is stored only by the
    /// write that puts those messages on disk, so a crash can't leave it ahead of the thread.
    @ObservationIgnored private var syncCursor: Date?

    nonisolated private static let disk = DispatchQueue(label: "otto.thread")
    nonisolated(unsafe) private static var committed = 0   // the generation on disk; only touched on `disk`

    /// One write at a time, and never an older snapshot over a newer one: a slow encode that started
    /// before a `saveNow` must not land after it. True when this snapshot (or a newer one) is on disk.
    @discardableResult
    nonisolated private static func write(_ snapshot: [Message], gen: Int, to file: URL, cursor: Date?) -> Bool {
        disk.sync {
            guard gen > committed else { return true }
            // Photos go to their own files; the thread keeps a flag. One whose file can't be written stays inline.
            let lean = snapshot.map { m -> Message in
                var c = m.kept
                guard let jpeg = m.image, ImageStore.save(jpeg, for: m.id) else { return c }
                c.image = nil; c.photo = true; return c
            }
            guard let data = try? JSONEncoder().encode(lean), (try? data.write(to: file, options: .atomic)) != nil else { return false }
            committed = gen
            if let cursor { UserDefaults.standard.set(cursor, forKey: "otto.syncedThrough") }
            return true
        }
    }

    /// Writes now, for when the app is about to be suspended and a pending save could be lost.
    func flush() {
        (backend as? LiveBackend)?.keepJobs()
        guard Self.disk.sync(execute: { Self.committed }) < generation else { return }   // nothing newer than disk
        saveNow()
    }

    /// Writes the thread now, whatever is pending. False when it didn't make it to disk.
    @discardableResult func saveNow() -> Bool {
        guard !closed else { return false }
        saving?.cancel()
        saving = nil
        generation += 1
        return Self.write(messages, gen: generation, to: file, cursor: syncCursor)
    }

    /// A reply whose voice never came (the server restarted mid-synthesis, so neither the frame nor
    /// history will ever carry it) stops waiting after 90s and stays as plain text.
    private func expireVoiceWaits() {
        let cutoff = Date().addingTimeInterval(-90)
        for i in messages.indices where messages[i].from == .otto && messages[i].isVoice
            && messages[i].audio == nil && messages[i].date < cutoff {
            messages[i].isVoice = false
        }
    }

    /// A sign-in link past its time. The server deletes the message then; a phone it can't reach lets go of the link by itself.
    private func dropDeadLinks() {
        for i in messages.indices where messages[i].holdsDeadLink { messages[i].buttons = [] }
    }

    /// isLive isn't observable, so re-read it every second.
    private func tick() async {
        var seen = backend.connections
        var n = 0
        var shown = DropShown()
        while !Task.isCancelled, !closed {
            n += 1
            var live = backend is MockBackend || backend.isLive
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-offline") { live = false; shown.launch = 0 }   // the disconnected UI, in the simulator
            #endif
            // A reconnect is when replies sent into a socket iOS had frozen go missing; catch up.
            // Counted, not sampled: the drop usually lasts under a second and a 1s tick misses it.
            if backend.connections != seen {
                seen = backend.connections
                catchUpDue = .now; catchUpMisses = 0
                Task { await resendPending() }
                Task { work.lookAgain(); await work.flush() }
                Task { await syncApprovals() }   // the connect brings the pending ones; this also drops the ones settled meanwhile
                Task { await reportHealth("connect") }
                Task { await Crashes.send() }
            }
            // Not before the launch's own is over: a message can fall between its answer and the connect, so this one still runs.
            if live, animated, let due = catchUpDue, due <= .now { catchUpDue = nil; Task { await catchUp(notify: !threadShowing) } }
            expireVoiceWaits()
            dropDeadLinks()
            markUndelivered()
            if Notifier.unread > 0, threadShowing { Notifier.clearAll() }   // came in over the card or a sheet, and that has gone
            ApprovalPresenter.shared.sync(self)   // again each second: a sheet that couldn't go up mid-transition goes up now
            // An approval past its time is gone on the Mac too: off the screen, unless it's showing its receipt.
            let lapsed = { (a: ApprovalRequest) in !self.keptApprovals.contains(a.id) && (LiveBackend.date(a.expires).map { $0 < .now } ?? false) }
            if let gone = approvals.last(where: lapsed) {
                // The Mac drops it without a word, so the pill says it lapsed. Not for one whose answer
                // went out unconfirmed: that may have landed, and "expired" might not be true.
                if unconfirmedApprovals[gone.id] == nil { lapsedApproval = gone }
                approvals.removeAll(where: lapsed)
            }
            syncWidget()
            // An ack that never came on a socket that still looks fine, or a task message the Mac was too busy for: try again every 15s.
            if live && n % 15 == 0 { Task { await resendPending() }; Task { await work.flush() } }
            if live != connected { connected = live }
            var cut = LiveBackend.network.currentPath.status == .unsatisfied
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-noNetwork") { cut = true }   // the line that says so, in the simulator
            #endif
            if cut != noNetwork { noNetwork = cut }
            // Asleep means out of reach. At launch the socket is still on its way, and most drops are over in a moment, so
            // Otto gets a few seconds before the face sleeps and the header says so. No network at all is said at once.
            let out = shown.second(live: live, network: !cut, ever: seen > 0)
            if out != asleep { asleep = out }
            (backend as? LiveBackend)?.lookAtPath()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// The "Arriving today" widget, from the Mac's packages list: on coming to the front, on each background wake-up
    /// and after Mark delivered. Never from sample data, which would look real on the Lock Screen.
    /// ponytail: a package the Mac marks delivered shows until the app next runs or midnight; sooner needs a push (APNs).
    func syncArriving() async {
        guard !(backend is MockBackend), let list: DashPackages = await backend.dash("packages") else { return }
        let arriving = list.arriving()
        guard arriving != WidgetData.arriving else { return }
        WidgetData.arriving = arriving
        WidgetCenter.shared.reloadTimelines(ofKind: "dev.otto.arriving")
    }

    /// The "This month's spending" widget, from the Mac's money page for this month: when the arriving one syncs, and
    /// when Otto records a charge. Never from sample data, as above.
    func syncSpending() async {
        guard !(backend is MockBackend), let m: DashMoney = await backend.dash("money", query: ["month": monthKey()]) else { return }
        let spending = m.spending()
        guard spending != WidgetData.spending else { return }
        WidgetData.spending = spending
        WidgetCenter.shared.reloadTimelines(ofKind: "dev.otto.spending")
    }

    /// The Home Screen widget's line: the approval waiting on you, until the Mac would drop it.
    private func syncWidget() {
        let ask = (shownApproval ?? waitingApproval).flatMap { a in LiveBackend.date(a.expires).map { WidgetData.Ask(text: a.ask, expires: $0) } }
        guard ask != widgetAsk else { return }
        widgetAsk = ask
        WidgetData.ask = ask
        WidgetCenter.shared.reloadTimelines(ofKind: "dev.otto.chat")
    }

    /// The Mac's own list of what's pending, for a phone whose socket was frozen or closed when an approval
    /// was raised, answered on the Mac or dropped: the sheet, the pill and the widget then say what's true
    /// without waiting out the half hour. No answer (out of reach, or a server without the route) changes nothing.
    func syncApprovals(background: Bool = false) async {
        let asked = Set(approvals.map(\.id))
        guard let pending = await backend.pendingApprovals(background: background) else { return }
        // Only what was here when the Mac was asked can be called gone: one that came in over the socket
        // while the answer was on its way is newer than the list.
        let since = Set(approvals.map(\.id)).subtracting(asked)
        approvals = Self.reconciled(approvals, with: pending, keeping: keptApprovals.union(since), decided: decidedApprovals)
        unconfirmedApprovals = unconfirmedApprovals.filter { id, _ in approvals.contains { $0.id == id } }
        // One the Mac no longer lists takes its banner with it, as an approval_done does.
        let gone = alertedApprovals.filter { id in !approvals.contains { $0.id == id } }
        alertedApprovals.subtract(gone); Notifier.clear(gone.map(Notifier.approvalID))
        if !pending.isEmpty { lapsedApproval = nil }
        syncWidget()   // here too: a background refresh may run with no scene, so no tick
    }

    /// What the phone holds once the Mac has said what's pending: those, in the order the phone had them and
    /// then the new ones, plus any kept on screen (a receipt). One this phone has answered never comes back
    /// from a list that was read before the answer landed.
    nonisolated static func reconciled(_ held: [ApprovalRequest], with pending: [ApprovalRequest], keeping kept: Set<String>, decided: Set<String>) -> [ApprovalRequest] {
        let live = Set(pending.map(\.id)), had = Set(held.map(\.id))
        // One the Mac still lists is taken as the Mac lists it now (its copy is the newer); one kept for its receipt stays as it is.
        let fresh = Dictionary(pending.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return held.compactMap { kept.contains($0.id) ? $0 : fresh[$0.id] } + pending.filter { !had.contains($0.id) && !decided.contains($0.id) }
    }

    @ObservationIgnored private var started = false
    func start() async {
        guard !started else { return }
        started = true
        #if PERFDEMO
        if ProcessInfo.processInfo.arguments.contains("-perfConnect") { Task { await perfConnect() } }
        #endif
        Task { await tick() }
        dropLooseTaps()
        reconcileDesktop()
        if let sync = backend.desktopSync {
            // No saveNow: that encoded the whole thread on the main thread, once per replayed frame. The change
            // goes out with the thread's debounced save, and the journal itself is already on disk for the next launch.
            Task { for await _ in sync.updates { reconcileDesktop() } }
        }
        #if DEBUG
        // The demo approvals lapse as a live one would: 30 minutes from when it was raised, six ago.
        let demoExpiry = Date.now.addingTimeInterval(24 * 60).ISO8601Format()
        // `-seedThread`: a thread with long bubbles (and a link), for checking layout without a server.
        if ProcessInfo.processInfo.arguments.contains("-seedThread") {
            let long = String(repeating: "this is a long message that should wrap onto several lines. ", count: 6)
            messages = (0..<8).map { Message(from: $0 % 2 == 0 ? .me : .otto, text: $0 == 7 ? "LAST https://www.ovs.it and https://accounts.google.com/o/oauth2/auth?response_type=code&client_id=1234567890&scope=openid " + long : long) }
            messages.insert(Message(from: .terminal, text: "check why the dashboard build fails…"), at: 6)
        }
        // `-markdownThread`: Otto's markdown, its last message growing a few letters at a time (SaidView.swift).
        if ProcessInfo.processInfo.arguments.contains("-markdownThread") {
            messages = Message.markdownThread()
            Task {
                for n in stride(from: 3, to: Message.markdownDemo.count + 3, by: 3) {
                    try? await Task.sleep(for: .milliseconds(40))
                    guard let i = messages.indices.last, messages[i].from == .otto else { return }
                    messages[i].text = String(Message.markdownDemo.prefix(n))
                }
            }
        }
        // `-mediaThread`: three photos, for the media viewer.
        if ProcessInfo.processInfo.arguments.contains("-mediaThread") {
            messages = [UIColor.systemOrange, .systemTeal, .systemPurple].enumerated().map { i, c in
                let img = UIGraphicsImageRenderer(size: CGSize(width: 600, height: i == 1 ? 900 : 450)).image { ctx in c.setFill(); ctx.fill(ctx.format.bounds) }
                return Message(from: .me, text: "photo \(i + 1)", image: img.jpegData(compressionQuality: 0.8))
            }
        }
        // `-scheduleThread`: a reply carrying a schedule chip, against MockBackend's triggers.
        if ProcessInfo.processInfo.arguments.contains("-scheduleThread") {
            messages = [
                Message(from: .me, text: "fix the voice thing at 3am while i’m sleeping", read: true),
                Message(from: .otto, text: "on it. it runs at 3, and you’ll get one line on it in the morning.", scheduled: [MockBackend.triggers[0]]),
                Message(from: .otto, text: "logged it, and the race is in your spending.",
                        recorded: [RecordedCard(kind: "money", id: "m1", title: "€49.80 · E-MOTION Roma", detail: "fun · 2026-10-31", body: "This month at E-MOTION Roma: €49.80 (1)", action: nil),
                                   RecordedCard(kind: "loop", id: "n1", title: "Book the next sim session", detail: "Due 2026-11-07", body: nil, action: .init(label: "Done", data: "close loop n1"))]),
                Message(from: .otto, text: "saved all three.",
                        recorded: [RecordedCard(kind: "memory", id: "claude-plan", title: "Stay on Max 5x until Desk launches", detail: "Remembered", body: "Upgrade to Ultra when Desk starts selling, for the API credits.", action: .init(label: "Forget it", data: "forget memory claude-plan")),
                                   RecordedCard(kind: "place", id: "p1", title: "E-MOTION Roma", detail: "loved · Rome", body: "the sim rigs", action: nil),
                                   RecordedCard(kind: "write", id: "w1", title: "Sim racing, Sat 7 Nov 12:00", detail: "Calendar", body: "Undo: delete the event", action: .init(label: "Undo it", data: "undo write w1"))]),
                Message(from: .otto, text: "here, one per seat.",
                        files: [RemoteFile(id: "demo-pass-1", name: "Pass_1.pkpass", kind: "file"), RemoteFile(id: "demo-pass-2", name: "Pass_2.pkpass", kind: "file")]),
            ]
        }
        // `-recordedThread`: a loop as long as you said it, and cards already used (`-openRecorded <id>` opens one's sheet).
        if ProcessInfo.processInfo.arguments.contains("-recordedThread") {
            let long = "Ask the landlord about the boiler: it drops out every time the shower and the kitchen tap run together, the pressure gauge sits under 1 bar by the evening, and the engineer who came in October said the expansion vessel needs replacing but never sent the quote. Get the quote in writing, check whether the contract makes it the landlord’s bill, and settle a day for the work before the cold week. Mention the damp patch under the bathroom window as well, with the photos from last Sunday, and ask who pays for the second visit if the part has to be ordered. If there is no answer by Friday, call the agency instead and ask for Teresa, who handled the last repair."
            messages = [
                Message(from: .me, text: "remind me to sort the boiler out", read: true),
                Message(from: .otto, text: "noted, with everything you said.",
                        recorded: [RecordedCard(kind: "loop", id: "long", title: long, detail: "Open", body: nil, action: .init(label: "Done", data: "close loop long")),
                                   RecordedCard(kind: "memory", id: "memory", title: "The boiler engineer is called Paolo", detail: "Remembered", body: "He came in October.", action: .init(label: "Forget it", data: "forget note memory"))]),
                Message(from: .otto, text: "these are dealt with.",
                        recorded: [RecordedCard(kind: "loop", id: "done", title: "Book the next sim session", detail: "Due 2026-11-07", body: nil, action: .init(label: "Done", data: "close loop done"), done: "Done"),
                                   RecordedCard(kind: "memory", id: "forgotten", title: "Stay on Max 5x until Desk launches", detail: "Remembered", body: nil, action: .init(label: "Forget it", data: "forget note forgotten"), done: "Forget it"),
                                   RecordedCard(kind: "write", id: "undone", title: "Sim racing, Sat 7 Nov 12:00", detail: "Calendar", body: nil, action: .init(label: "Undo it", data: "undo write undone"), done: "Undo it")]),
            ]
        }
        // `-cardThread [types]`: Otto's cards, one per block type (Cards.swift).
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-cardThread") {
            let args = ProcessInfo.processInfo.arguments
            messages = Card.demoThread(i + 1 < args.count && !args[i + 1].hasPrefix("-") ? args[i + 1] : nil)
        }
        // `-components <name>`: one of the components the server writes, normal or worst (ComponentSamples.swift). With
        // `-serviceBack`, a service that's down comes back in its own row after three seconds.
        if let name = UserDefaults.standard.string(forKey: "components") {
            messages = Component.demoThread(name)
            if ProcessInfo.processInfo.arguments.contains("-serviceBack") {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard let i = messages.indices.last else { return }
                    messages[i].rewrite(Rewrite(id: "", text: "Coding jobs are back.", component: Component.demoThread("service-back").last?.component))
                }
            }
        }
        // `-paymentDemo`: a payment confirmation up over the thread.
        if ProcessInfo.processInfo.arguments.contains("-paymentDemo") {
            approvals = [ApprovalRequest(id: "demo-pay", title: "Pay 17.00 EUR", summary: "Multisala Lux Roma", files: [], branch: nil, stat: nil, expires: demoExpiry,
                payment: .init(merchant: "Multisala Lux Roma", site: "lux.cdr.18tickets.it",
                               items: [.init(name: "Primetime ticket", detail: "Sun 1 Nov 17:50 · Sala 6 · E4", quantity: 1, unit: 8.5),
                                       .init(name: "Primetime ticket", detail: "Sun 1 Nov 17:50 · Sala 6 · E5", quantity: 1, unit: 8.5)],
                               total: 17, currency: "EUR", method: "Link card ending 4242",
                               notes: ["No refunds on cinema tickets", "Seats held until 16:14"], test: nil))]
        }
        // `-approvalDemo`: a change to Otto's core waiting on Approve.
        // With `-paymentDemo` too, both wait: the pill then says how many.
        if ProcessInfo.processInfo.arguments.contains("-approvalDemo") {
            approvals = (ProcessInfo.processInfo.arguments.contains("-paymentDemo") ? approvals : []) + [ApprovalRequest(id: "demo-change", title: "Change Otto’s core",
                summary: "Adds a Sunday digest of the links you saved that week, one message, normal priority.",
                files: [.init(path: "otto/digest.ts", tier: "guarded", why: "the new digest",
                              lines: ["+export async function sundayDigest() {", "+  const links = await savedThisWeek()", "+  if (links.length) await send(digest(links))"]),
                        .init(path: "otto/server.ts", tier: "guarded", why: "runs it on Sundays at 10:00",
                              lines: ["-  schedule(weekly, review)", "+  schedule(weekly, review, sundayDigest)"]),
                        .init(path: "otto/tests/digest.test.ts", tier: "free", why: "an empty week sends nothing",
                              lines: ["+test('an empty week sends nothing', async () => {"])],
                branch: "otto/sunday-digest", stat: "3 files changed, 142 insertions(+), 6 deletions(-)", expires: demoExpiry)]
            // `-approvalDemo diet`: a change whose detail is its lines, not a git stat (the memory clean-up).
            if UserDefaults.standard.string(forKey: "approvalDemo") == "diet" {
                approvals = [ApprovalRequest(id: "demo-diet", title: "Memory diet",
                    summary: "About 9k tokens load before you type. This drops 2 index lines for memories nothing has recalled (the memories stay searchable) and deletes 1 memory a newer one replaces.",
                    files: [.init(path: "~/.otto/memory/home/MEMORY.md", tier: "free", why: "2 index lines dropped"),
                            .init(path: "~/.otto/memory/home/boiler-2025.md", tier: "free", why: "deleted, boiler-2026 replaces it")],
                    branch: nil, stat: "--- home/MEMORY.md\n- [Boiler service 2025](boiler-2025.md): the yearly check, the landlord books it\n- [Gym hours](gym-hours.md): closed since March\n--- home/boiler-2025.md (deleted; boiler-2026 replaces it)\n- The boiler is serviced every November.\n- The landlord books the engineer through the building office, which only takes requests by email and wants the flat number, the serial number from the sticker inside the boiler door, two mornings that work, and a phone number the engineer can ring from the street, because the entry phone on this stair has been broken since the spring before last.", expires: demoExpiry)]
            }
        }
        // `-approvalDemo scopes`: an everyday ask the Mac will take a wider yes for (`-approvalScope always` opens on it).
        // `scopes-worst`: the longest rule a server might name, for the picker's line.
        if let demo = UserDefaults.standard.string(forKey: "approvalDemo"), demo.hasPrefix("scopes") {
            approvals = [ApprovalRequest(id: "demo-scopes", title: "Add 3 events to your calendar",
                summary: "Adds the three parent meetings from Marta’s email to your Home calendar: 18 Nov, 25 Nov and 2 Dec, each at 16:00.",
                files: [], branch: nil, stat: nil, expires: demoExpiry, scopes: ["task", "always"],
                rule: demo == "scopes-worst" ? "adding, moving and deleting events on every calendar you own, shared ones too" : "adding events to your calendar")]
        }
        // `-approvalDemo draft`: an email Otto wants to send in your name, every recipient on the sheet.
        // `-approvalDemo draft-worst`: fourteen recipients (a one-word name, an unbreakable address), no subject,
        // a channel this build has no name for, and a body with a long link.
        if UserDefaults.standard.string(forKey: "approvalDemo") == "draft-worst" {
            approvals = [ApprovalRequest(id: "demo-draft-worst", title: "Send to the whole street group", summary: "",
                files: [], branch: nil, stat: nil, expires: demoExpiry, scopes: ["task", "always"], rule: "messages to the street group",
                draft: .init(channel: "signal",
                             to: ["Jo", "Aleksandra Wiśniewska-Kowalczyk <aleksandra.wisniewska-kowalczyk@uniwersytet.example.pl>",
                                  "bartholomew.fitzgerald@northwind-industries-holdings.example.com"] + (4...14).map { "Neighbour \($0) <n\($0)@via-roma.example>" },
                             body: "The water is off on Thursday from 9 to 13. The notice is at https://comune.example.it/avvisi/2026/11/interruzione-idrica-via-roma-dal-civico-1-al-civico-48?lang=it and I’ll put a copy in every letterbox tonight.\n\nSam"))]
        }
        if UserDefaults.standard.string(forKey: "approvalDemo") == "draft" {
            approvals = [ApprovalRequest(id: "demo-draft", title: "Send email", summary: "You asked me this morning to tell the parents once the hall was booked.",
                files: [], branch: nil, stat: nil, expires: demoExpiry,
                draft: .init(channel: "email", to: ["Marta Bianchi <marta@studiobianchi.example>", "Luca Ferri <luca.ferri@example.com>", "parents-3b@scuola.example"],
                             cc: ["segreteria@scuola.example"], subject: "Parent meetings: hall booked, three dates",
                             body: "Hi all,\n\nThe hall is booked for the three parent meetings: 18 Nov, 25 Nov and 2 Dec, each at 16:00. Marta has the keys.\n\nSee you there,\nSam",
                             attachments: ["Hall booking.pdf"]),
                notes: ["parents-3b@scuola.example is a list: everyone on it gets this."])]
        }
        // `-approvalWorst`: a payment with a long payee and a five-figure total, for the pill's worst case.
        if ProcessInfo.processInfo.arguments.contains("-approvalWorst") {
            approvals = [ApprovalRequest(id: "demo-worst", title: "Pay", summary: "", files: [], branch: nil, stat: nil, expires: demoExpiry,
                payment: .init(merchant: "Ristorante e Pizzeria Da Gennaro alla Stazione Termini di Roma", site: nil,
                               items: [.init(name: "Dinner for 40, deposit", detail: nil, quantity: 1, unit: 12_480.5)],
                               total: 12_480.5, currency: "EUR", method: "Link card ending 4242", notes: [], test: nil))]
        }
        // `-approvalLater`: the demo approval already put off with Later, waiting in its pill over the composer.
        if ProcessInfo.processInfo.arguments.contains("-approvalLater") { hiddenApprovals = Set(approvals.map(\.id)) }
        // `-approvalLapsed`: it ran out on the Mac before an answer, and the pill says so.
        if ProcessInfo.processInfo.arguments.contains("-approvalLapsed") { lapsedApproval = approvals.last; approvals = [] }
        // `-longThread`: one of everything a thread can hold, for the design review.
        if ProcessInfo.processInfo.arguments.contains("-longThread") {
            func m(_ from: Sender, _ text: String, _ edit: (inout Message) -> Void = { _ in }) -> Message {
                var x = Message(from: from, text: text); x.read = from == .me ? true : nil; edit(&x); return x
            }
            let photo = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 450)).jpegData(withCompressionQuality: 0.8) { ctx in
                UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 450))
                UIColor.systemOrange.setFill(); ctx.fill(CGRect(x: 0, y: 300, width: 600, height: 150))
            }
            var all: [Message] = [
                m(.otto, "morning. design review at 14:00, then you’re free until 16:30. electricity bill, €112, due friday.") { $0.serverID = "long-1" },
                m(.me, "can you tell the landlord tuesday morning works for the boiler") { $0.replyTo = "long-1" },
                m(.otto, "draft to Luca:\nHi Luca, Tuesday morning works for the boiler service. I’ll be home from 9. Thanks!") {
                    $0.buttons = [ActionButton(label: "send ✓", data: "send"), ActionButton(label: "discard", data: "discard")] },
                m(.me, "remind me to call the plumber when I’m home, and is tuesday free for the dentist") {
                    $0.isVoice = true; $0.audio = RemoteFile(id: "demo-voice-me", name: "note.wav", kind: "audio") },
                m(.otto, "plumber reminder set for when you’re home. tuesday after 16:00 is free.") {
                    $0.isVoice = true; $0.audio = RemoteFile(id: "demo-voice", name: "reply.wav", kind: "audio") },
                m(.me, "") { $0.image = photo; $0.reaction = "❤️" },
                m(.otto, "that’s the good shelf. the menu’s here: https://www.example.com/menu") { $0.reaction = "👍" },
                m(.terminal, "check why the dashboard build fails…"),
            ]
            all += Card.demoThread("mixed")
            all += [
                m(.otto, "on it. it runs at 3, and you’ll get one line on it in the morning.") { $0.scheduled = [MockBackend.triggers[0]] },
                m(.otto, "saved both.") { $0.recorded = [
                    RecordedCard(kind: "money", id: "m1", title: "€49.80 · Linden Café", detail: "eating out · 2026-11-09", body: "This month at Linden Café: €49.80 (1)", action: nil),
                    RecordedCard(kind: "loop", id: "n1", title: "Book the next dentist visit", detail: "Due 2026-11-17", body: nil, action: .init(label: "Done", data: "close loop n1"))] },
                m(.otto, "here, one per seat.") { $0.files = [RemoteFile(id: "demo-pass-1", name: "Ticket_1.pdf", kind: "file")] },
                m(.otto, "Northside code") { $0.otp = .init(code: "482915", sender: "Northside") },
                m(.me, "and move the dentist to 17:00") { $0.failed = true },
                m(.me, "actually 17:30") { $0.read = nil; $0.pending = true },
            ]
            messages = all
            // `-longThread a|b`: its first eight messages, or the rest, so each fits one screen.
            let args = ProcessInfo.processInfo.arguments, i = args.firstIndex(of: "-longThread")! + 1
            if i < args.count, args[i] == "a" { messages = Array(messages.prefix(8)) }
            if i < args.count, args[i] == "b" { messages = Array(messages.dropFirst(8)) }
        }
        // `-deleteDemo`: Otto deletes a message you answered 2s in, as a live "delete" frame would.
        if ProcessInfo.processInfo.arguments.contains("-deleteDemo") {
            messages = [Message(from: .otto, text: "the 18:40 is on time, platform 4.", buttons: [ActionButton(label: "Remind me at 18:10", data: "remind")], serverID: "gone"),
                        Message(from: .me, text: "great, I’ll take that one", read: true, replyTo: "gone"),
                        Message(from: .otto, text: "scratch that: it’s cancelled. the 19:10 is running, same platform.")]
            Task { try? await Task.sleep(for: .seconds(2)); drop(["gone"]) }
        }
        // `-jobsThread`: coding jobs under Otto's messages (Jobs.swift); `-jobOpen <id>` opens one's sheet.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-jobsThread"), i + 1 < ProcessInfo.processInfo.arguments.count,
           ProcessInfo.processInfo.arguments[i + 1] == "worst" {
            // `-jobsThread worst`: the realistic worst case for every value a job's card and sheet draw.
            jobs.set(CodeJob.worst)
            messages = [Message(from: .otto, text: "four jobs, none of them tidy.", jobs: ["worst-script", "worst-failed", "worst-unknown", "worst-input", "gone-from-the-mac"])]
        } else if ProcessInfo.processInfo.arguments.contains("-jobsThread") {
            jobs.set(CodeJob.demo)
            // `-jobsMerge`: the running one (on screen) merges 8 s in, for recordings of that moment.
            if ProcessInfo.processInfo.arguments.contains("-jobsMerge") {
                Task { try? await Task.sleep(for: .seconds(8)); if var j = jobs.byID["demo-running"] { j.state = "merged"; jobs.put(j) } }
            }
            messages = [Message(from: .otto, text: "the quieter route is up for review.", jobs: ["demo-review"]),
                        Message(from: .me, text: "can you compare the three insurance quotes", read: true),
                        Message(from: .otto, text: "on it. that one takes a while.", jobs: ["demo-running"]),
                        Message(from: .otto, text: "and the settings rename has a question for you.", jobs: ["demo-input"])]
        }
        // `-studyThread`: a study set's bubble (MockBackend serves it); `-studyOpen [quiz]` opens it.
        if ProcessInfo.processInfo.arguments.contains("-studyThread") {
            messages = [Message(from: .me, text: "can you make me flashcards from this page", read: true),
                        Message(from: .otto, text: "here, cards first and then a quiz.",
                                files: [RemoteFile(id: "demo-study", name: "Photosynthesis.study.json", kind: "file")])]
        }
        // `-otpDemo [long]`: a code arriving, drawer open and offered to the keyboard, for screenshots.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-otpDemo") {
            let args = ProcessInfo.processInfo.arguments
            let sender = i + 1 < args.count && args[i + 1] == "long" ? "Northside Regional Credit Union of the Valley" : "Northside Bank"
            let m = Message(from: .otto, text: "\(sender) code", serverID: "demo-otp", otp: .init(code: "123456", sender: sender))
            messages.append(m); otpDrawer = m
            offerToKeyboard(m.otp!, sent: m.date)
        }
        // `-demoThread`: the conversation the website shows, for screen recordings.
        if ProcessInfo.processInfo.arguments.contains("-demoThread") {
            messages = [
                Message(from: .otto, text: "morning. design review at 14:00, then you’re free until 16:30. enel bill, €112, due friday. and it’s thursday, so: the boiler"),
                Message(from: .me, text: "can you tell the landlord tuesday morning works for the boiler guy", read: true),
                // Named, as the Mac should always send it; `-draftBare` is one that isn't, for the line that says so.
                Message(from: .otto, text: "\(ProcessInfo.processInfo.arguments.contains("-draftBare") ? "draft" : "draft to Luca (email)"):\n\"Hi, Tuesday morning works for the boiler service. I’ll be home from 9. Thanks!\"",
                        buttons: [ActionButton(label: "send ✓", data: "send"), ActionButton(label: "discard", data: "discard")]),
                Message(id: UUID(uuidString: "0D0D0D0D-0000-4000-8000-000000000001")!, from: .me, text: "remind me to call the plumber when I’m home, and is tuesday free for the dentist", isVoice: true, read: true,
                        audio: RemoteFile(id: "demo-voice-me", name: "note.wav", kind: "audio")),
                Message(from: .otto, text: "plumber reminder set for when you’re home. tuesday after 16:00 is free.", isVoice: true,
                        audio: RemoteFile(id: "demo-voice", name: "reply.wav", kind: "audio")),
                Message(from: .me, text: "whats a good place for dinner near the office thats not pizza", read: true),
            ]
        }
        // `-actionsLab`: one of everything a bubble's actions touch (long text, a photo, voice notes,
        // a link, a reply, tapbacks either way); Otto tapbacks your last text 8s in, to land mid-gesture.
        if ProcessInfo.processInfo.arguments.contains("-actionsLab") {
            let t = Date.now.addingTimeInterval(-300)
            let photo = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 450)).jpegData(withCompressionQuality: 0.8) { ctx in
                UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 450))
                UIColor.systemOrange.setFill(); ctx.fill(CGRect(x: 0, y: 300, width: 600, height: 150))
            }
            let first = Message(from: .otto, text: "morning. design review at 14:00, then you’re free until 16:30.", date: t, serverID: "lab-1")
            messages = [
                first,
                Message(from: .me, text: "nice. what’s the plan for the boiler?", date: t, read: true, replyTo: "lab-1"),
                Message(from: .otto, text: String(repeating: "Here’s the long version, every step spelled out so nothing gets lost between now and Tuesday. ", count: 14), date: t),
                Message(from: .me, text: "", date: t, image: photo, reaction: "❤️", read: true),
                Message(from: .otto, text: "plumber reminder set for when you’re home.", date: t, isVoice: true,
                        audio: RemoteFile(id: "demo-voice", name: "reply.wav", kind: "audio")),
                Message(from: .otto, text: "the menu’s here: https://www.apple.com/newsroom/", date: t, reaction: "👍"),
                Message(from: .me, text: "ok", date: t, read: true),
                Message(from: .me, text: "and can you book the 19:30 table for two?", date: t, read: true),
            ]
            // `-farQuote`: 70 messages between the reply and what it quotes, past the first page.
            if ProcessInfo.processInfo.arguments.contains("-farQuote") {
                messages.insert(contentsOf: (0..<70).map { Message(from: $0 % 2 == 0 ? .otto : .me, text: "filler \($0)", date: t, read: true) }, at: 1)
            }
            Task {
                // `-labReactAt <s>` moves it, to land inside a recorded gesture.
                let at = UserDefaults.standard.double(forKey: "labReactAt")
                try? await Task.sleep(for: .seconds(at > 0 ? at : 8))
                if let i = messages.lastIndex(where: { $0.from == .me }) { messages[i].reaction = "😂" }
            }
        }
        // `-refThread`: the bubbles of a Messages reference screenshot, to compare pixel for pixel.
        if ProcessInfo.processInfo.arguments.contains("-refThread") {
            let t = Date.now.addingTimeInterval(-120)
            messages = [
                Message(from: .otto, text: "you’re basically reading my baby photos", date: t),
                Message(from: .me, text: "how do you handoff work between the conversation agent and the work agent", date: t, read: true),
                Message(from: .otto, text: "brother you are really obsessed with the backend today", date: t),
                Message(from: .otto, text: "externally there is no handoff, i’m just poke doing stuff in the cloud", date: t),
                Message(from: .otto, text: "if you want to build multi-agent setups yourself though, cognition and devin are hiring, or go play around at", date: t),
                Message(from: .me, text: "i’m building a clone of u. basically ur son but OSS", date: t),
                Message(from: .otto, text: "proud father moment i guess, just don’t teach him my bad habitshonestly though, building always-on agents over messaging is fun until you hit carrier rate limits and weird bubble parsinggood luck with the repo, let me know when you need your dad to star it on github", date: t),
            ]
            // `-longRef`: the same exchange many times over, for a thread longer than one page.
            if ProcessInfo.processInfo.arguments.contains("-longRef") {
                messages = (0..<12).flatMap { _ in messages.map { var m = $0; m.id = UUID(); return m } }
            }
            // `-autoSend`: open the keyboard and send through the real path, to record the send.
            if ProcessInfo.processInfo.arguments.contains("-autoSend") {
                Task {
                    try? await Task.sleep(for: .seconds(3)); demoFocus = true
                    try? await Task.sleep(for: .seconds(2)); send("test send")
                }
            }
        }
        // `-e2eSend <text>` / `-e2eTapLast`: once connected, send a message or tap the newest button,
        // through the real paths, for the delivery tests against a throwaway server.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-e2eSend"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let text = ProcessInfo.processInfo.arguments[i + 1]
            Task { try? await Task.sleep(for: .seconds(2)); send(text) }
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-e2eWallet"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let amount = ProcessInfo.processInfo.arguments[i + 1]
            Task {
                try? await Task.sleep(for: .seconds(2))
                var intent = LogPayment(); intent.amount = amount; intent.merchant = "E2E Shop"; intent.card = ""
                _ = try? await intent.perform()
            }
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-e2eShare"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let text = ProcessInfo.processInfo.arguments[i + 1]
            Task { try? await Task.sleep(for: .seconds(2)); _ = ShareOutbox.put(text: text, jpeg: nil); sendShared() }
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-e2eDecide"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let id = ProcessInfo.processInfo.arguments[i + 1]
            Task {
                try? await Task.sleep(for: .seconds(3))
                let outcome = await decide(id, approve: true, keep: true)
                try? "\(outcome)".write(to: .applicationSupportDirectory.appending(path: "e2e-decided"), atomically: true, encoding: .utf8)   // read back by Scripts/delivery-e2e.ts
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-e2eShareLostPhoto") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                _ = ShareOutbox.put(text: "lost photo caption", jpeg: Data([0xFF, 0xD8]))
                // Its JPEG gone before the app drains it.
                if let dir = ShareOutbox.dir, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for f in files where f.pathExtension == "jpg" { try? FileManager.default.removeItem(at: f) }
                }
                sendShared()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-e2ePhoto") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let img = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { ctx in UIColor.systemTeal.setFill(); ctx.fill(ctx.format.bounds) }
                sendPhoto(img, caption: "e2e photo")
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-e2eTapLast") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                if let m = messages.last(where: { !$0.buttons.isEmpty }), let b = m.buttons.first { tap(b, on: m.id) }
            }
        }
        #if DEBUG
        // `-callRow`: a call with Otto that ended a moment ago, as its line at the end of the thread.
        if ProcessInfo.processInfo.arguments.contains("-callRow") {
            logCall(CallRecord(seconds: 192, lines: [
                .init(otto: false, text: "Hey, did the boiler man confirm for Tuesday?"),
                .init(otto: true, text: "He did. Between nine and eleven, and he’ll ring the bell twice."),
                .init(otto: false, text: "Good. Tell the landlord, and move the dentist to five."),
                .init(otto: true, text: "The landlord has the draft from this morning; I’ll send it. The dentist has five on Tuesday, so that’s moved.")]))
        }
        #endif
        // `-scriptDemo`: a scripted session for the launch film; see scriptDemo().
        if ProcessInfo.processInfo.arguments.contains("-scriptDemo") { Task { await scriptDemo() } }
        // `-emptyThread`: Otto's thread with nothing in it, over whatever a fixture seeded.
        if ProcessInfo.processInfo.arguments.contains("-emptyThread") { messages = [] }
        #if DEBUG
        // `-spinnerCheck`: the thinking mark's step table and pose maths.
        if ProcessInfo.processInfo.arguments.contains("-spinnerCheck") { OttoThinkingSpinnerCheck.run() }
        // `-idleCheck`: Otto's idle life schedule (Faces.swift).
        if ProcessInfo.processInfo.arguments.contains("-idleCheck") { IdleCheck.run() }
        // `-approvalCheck`: the approval clock's rounding, and the forget message's name filter.
        if ProcessInfo.processInfo.arguments.contains("-approvalCheck") { ApprovalCheck.run() }
        // `-helpersCheck`: the helpers frame, the capsule's words and the 6 s a done one stays (Helpers.swift).
        if ProcessInfo.processInfo.arguments.contains("-helpersCheck") { HelpersCheck.run() }
        // `-ringCheck on|off`: what the Ring My Phone intent says, against whatever server the app is pointed at.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-ringCheck") {
            let on = ProcessInfo.processInfo.arguments.dropFirst(i + 1).first != "off"
            Task { print("ringCheck \(on ? "on" : "off"):", await RingMyPhone.answer(on)) }
        }
        // `-todoCheck`: where the to-do window sits on the list (TodoWindow.top).
        if ProcessInfo.processInfo.arguments.contains("-todoCheck") { TodoWindowCheck.run() }
        // `-composing`: Otto writing a message that never lands, for the dots.
        if ProcessInfo.processInfo.arguments.contains("-composing") { ottoComposing = true }
        #endif
        // `-thinking`: Otto stuck mid-reply, for the header's step (`-thinkingStatus <label>`, `-thinkingShort <words>`).
        // `-todos`: three to-dos; `-todos <n>` that many, the middle one in progress (30: that one at the server's 120
        // characters), or the one at `-todosAt <i>`; `-todos done` nine, all done. `-stopping`: a Stop on its way.
        if ProcessInfo.processInfo.arguments.contains("-thinking") { ottoTyping = true; ottoStatus = UserDefaults.standard.string(forKey: "thinkingStatus") ?? "Reading ChatView.swift"
            ottoShort = UserDefaults.standard.string(forKey: "thinkingShort")
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-todos") {
                let kind = i + 1 < args.count ? args[i + 1] : ""
                if let n = Int(kind) {
                    let at = UserDefaults.standard.string(forKey: "todosAt").flatMap(Int.init) ?? n / 2
                    ottoTodos = (0..<n).map { k in
                        TodoItem(text: n == 30 && k == at ? "Reconciling the March and April statements against the receipts folder, then flagging anything without a match"
                                                          : "Follow up on invoice #\(k + 1)",
                                 status: k < at ? .completed : k == at ? .in_progress : .pending)
                    }
                } else if kind == "done" {
                    ottoTodos = (1...9).map { TodoItem(text: "Follow up on invoice #\($0)", status: .completed) }
                } else {
                    ottoTodos = [TodoItem(text: "Read the share-sheet code", status: .completed),
                                 TodoItem(text: "Echoing shares to the open app", status: .in_progress),
                                 TodoItem(text: "Build and push", status: .pending)]
                }
            }
            if args.contains("-stopping") { stopping = true } }
        // `-helpers <live|after|mixed|one|eight|worst>`: Otto's helpers (Helper.sample); live and worst with Otto at work,
        // the rest after its reply. `-helpersOpen` opens the sheet, `-helpersStepsOpen` one row's steps in it.
        // `-helpers sequence` plays it out: three at work, one done, one stopped, the reply, one still at it.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-helpers") {
            let args = ProcessInfo.processInfo.arguments, kind = i + 1 < args.count ? args[i + 1] : "live"
            if kind == "sequence" { Task { await helperSequence() } } else {
                showHelpers(Helper.sample(kind))
                if kind == "live" || kind == "worst" { ottoTyping = true; ottoStatus = "Reading the notes from Tuesday" }
            }
        }
        // `-browserTile`: Otto in Chrome, over the thinking orb; `-browserTile private` caption only (a sign-in page),
        // `-browserTile long` the server's 100-character caption. `-browserOpen` opens it full screen.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-browserTile") {
            let args = ProcessInfo.processInfo.arguments, kind = i + 1 < args.count ? args[i + 1] : ""
            let shot = kind == "private" ? nil : Self.fakePage()
            let caption = kind == "private" ? "accounts.example.com, signing in"
                : kind == "long" ? "shop.example-hardware.co.uk, comparing three boiler service plans to find the lowest yearly price"
                : "boilercare.example.com, opening the booking page"
            // `-browserTile control`: a page the Mac will hand over; with `-browserHold`, already in your hands.
            browser = LiveBrowser(tile: BrowserTile(image: shot?.jpegData(compressionQuality: 0.8), caption: kind == "control" ? "accounts.example.com, stuck at the sign-in check" : caption,
                                                    url: "https://example.com/", ts: 1, control: kind == "control",
                                                    held: kind == "control" && ProcessInfo.processInfo.arguments.contains("-browserHold")), shot: shot)
        }
        // `-ownBrowser`, `-ownBrowserOpen` and `-loginForm`: Otto's own browser and its form (OwnBrowser.demo).
        own.demo(ProcessInfo.processInfo.arguments, shot: Self.fakePage())
        // `-openTodos`: two open to-dos for the pill in the header (`-todosOpen` opens it);
        // `-openTodos one` just one, `-openTodos many` the server's cap of 30, the one in progress at its 120 characters,
        // `-openTodos 9` that many.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-openTodos") {
            let args = ProcessInfo.processInfo.arguments, kind = i + 1 < args.count ? args[i + 1] : ""
            openTodos = if let n = Int(kind) { (1...max(1, n)).map { TodoItem(text: "To-do \($0) of \(n)", status: .pending) } } else {
                kind == "one" ? [TodoItem(text: "Book the boiler service", status: .pending)]
                : kind == "many" ? (1...29).map { TodoItem(text: "Follow up on invoice #\($0)", status: .pending) }
                    + [TodoItem(text: "Reconciling the March and April statements against the receipts folder, then flagging anything without a match", status: .in_progress)]
                : [TodoItem(text: "Book the boiler service", status: .pending),
                   TodoItem(text: "Drafting the reply to the landlord", status: .in_progress)]
            }
        }
        seedPins()
        #endif
        // These never touch the thread, so they don't wait for it. The readers under the catch-up do: they look a message up
        // by its id, and an edit or a tapback taken in before its message would be lost.
        Task { for await items in backend.openTodoLists { openTodos = items } }
        Task { for await list in backend.jobLists { jobs.set(list) } }
        Task { for await f in backend.taskLists { work.hear(f); await work.flush() } }
        Task { for await list in backend.helperLists { showHelpers(list) } }
        Task { for await list in backend.pinLists { showPins(list) } }
        Task { for await r in backend.ringPhones { showRing(r) } }
        Task { for await tile in backend.browserTiles { browser = tile.map { LiveBrowser(tile: $0, shot: $0.image.flatMap(UIImage.init(data:))) } } }
        Task { for await e in backend.ownBrowser { await own.hear(e) } }
        Task {
            for await u in backend.approvalUpdates {
                switch u {
                case .show(let a):
                    // One already held, sent again (a reconnect): the Mac's copy is the newer, unless it's up for its receipt.
                    if let i = approvals.firstIndex(where: { $0.id == a.id }) {
                        if !keptApprovals.contains(a.id), approvals[i] != a { approvals[i] = a }
                    } else {
                        approvals.append(a); lapsedApproval = nil
                        // When the Mac leaves the alert to the app: in front, the sheet is the alert; in the background
                        // (keep-awake holds the socket) it's a banner, if iOS will show one. Only then is the Mac told.
                        // Untold (notifications off, the app frozen), it sends its own push, so one always arrives.
                        // In front it's told from the sheet itself, once that is on screen (sawApproval): a call, the
                        // card or another sheet can be in its way, and then the Mac's push must still come.
                        // Background only, not merely inactive (the app switcher, Notification Center pulled down): there
                        // iOS shows no banner for an app that is still in front, and the Mac would be told of an alert nobody got.
                        if backend.alertsApprovals, UIApplication.shared.applicationState == .background {
                            Task {
                                if await Notifier.shared.post(approval: a) { alertedApprovals.insert(a.id); await backend.alerted(approval: a.id) }
                            }
                        }
                    }
                // A paid payment stays for its receipt even though the Mac has settled it.
                case .done(let id):
                    if !keptApprovals.contains(id) { approvals.removeAll { $0.id == id } }
                    if alertedApprovals.remove(id) != nil { Notifier.clear([Notifier.approvalID(id)]) }
                }
            }
        }
        // Anything the server has that's newer than what's saved here, e.g. replies
        // that landed while the app was closed.
        // The mock's canned thread is only a seed for an empty chat.
        await catchUp(notify: false)
        animated = true
        #if PERFDEMO
        if ProcessInfo.processInfo.arguments.contains("-perfDemo") { Task { await perfDemo() } }
        #endif
        Task { await resendPending() }
        sendShared()
        ShareOutbox.observe(ShareOutbox.ping) { [weak self] in MainActor.assumeIsolated { self?.sendShared() } }
        Task { await refreshBrief() }
        Task { await checkForUpdate() }
        Task {
            // Each step is proof Otto is still at it, so it also restarts the timeout.
            for await (text, short) in backend.statuses {
                ottoTyping = true
                ottoStatus = text
                ottoShort = short
                reconcileVoiceDelivery()
                armTypingTimeout()
            }
        }
        Task {
            for await items in backend.todoLists {
                if !items.isEmpty { ottoTyping = true; reconcileVoiceDelivery(); armTypingTimeout() }
                ottoTodos = items
            }
        }
        Task {
            // The server's word on the dots. Once it has spoken, the guesses below (a reply
            // or a tapback ends them) stop: Otto often answers and then keeps working.
            for await on in backend.typing { heardTyping(on) }
        }
        Task { for await on in backend.composing { heardComposing(on) } }
        Task {
            for await ids in backend.reads {
                for id in ids {
                    if let i = messages.firstIndex(where: { $0.wireID == id }) {
                        messages[i].read = true
                        messages[i].pending = nil
                        messages[i].failed = nil
                    }
                }
            }
        }
        Task {
            for await (id, audio) in backend.voices {
                if heldBack?.wireID == id { heldBack?.audio = audio; heldBack?.isVoice = audio != nil }
                if let i = behind.firstIndex(where: { $0.wireID == id }) { behind[i].audio = audio; behind[i].isVoice = audio != nil }
                guard let i = messages.firstIndex(where: { $0.wireID == id }) else { continue }
                messages[i].audio = audio
                messages[i].isVoice = audio != nil
            }
        }
        Task {
            // A focused desktop let go: one banner for what it held. Those messages are already in the thread.
            for await (id, text) in backend.notifies where !threadShowing {
                guard backend.desktopSync?.snapshot.read.contains(id) != true else { continue }
                Notifier.shared.post(text, thread: "otto", id: id)
            }
        }
        Task {
            for await e in backend.edits {
                let id = e.id
                if heldBack?.wireID == id { heldBack?.rewrite(e) }
                if let i = messages.firstIndex(where: { $0.wireID == id }) {
                    if let o = messages[i].otp { KeyboardCode.clear(o.code) }
                    messages[i].rewrite(e)
                } else if let i = behind.firstIndex(where: { $0.wireID == id }) { behind[i].rewrite(e) }
                if otpDrawer?.wireID == id { otpDrawer = nil }
            }
        }
        Task {
            for await id in backend.deletes {
                if heldBack?.wireID == id { heldBack = nil }
                behind.removeAll { $0.wireID == id }
                drop([id])
            }
        }
        Task {
            for await (id, emoji) in backend.reactions {
                // Yours, taken off on another device: no answer of Otto's, so the dots stay.
                if emoji.isEmpty {
                    if let i = messages.firstIndex(where: { $0.wireID == id && $0.from == .otto }) { messages[i].reaction = nil }
                    continue
                }
                // A tapback can be Otto's whole answer, so it ends the typing dots too.
                if !serverTyping { ottoTyping = false }
                if let i = messages.firstIndex(where: { $0.wireID == id }) {
                    messages[i].reaction = emoji
                    if messages[i].from == .me { messages[i].pending = nil; messages[i].failed = nil }
                }
            }
        }
        await landIncoming()
    }

    /// The live loop: each message off the socket into the thread, in order, Otto's by way of the dots.
    private func landIncoming() async {
        // Taken off the socket as they come, into `behind`, so a bubble landing knows whether another follows it.
        let (arrived, arrive) = AsyncStream<Void>.makeStream()
        Task {
            for await m in backend.incoming { behind.append(m); arrive.yield() }
            arrive.finish()
        }
        for await _ in arrived {
            // A message of Otto's that comes while the dots show (the server's `composing` span), with the thread on
            // screen: held until the dots have had their time and it's clear whether another follows. With more to come
            // it goes in above the dots, which stay as they are; the last lands in the update that ends them, so it grows
            // out of them (`doneComposing`). Held back meanwhile, an edit, a voice or a deletion still reaches it
            // (`heldBack`), and what waits behind it (`behind`). No span (an older server): no dots, and the message
            // simply lands.
            var composed = false
            defer { if composed { doneComposing(guessOff: !serverTyping) } else { retireDots() } }
            guard !behind.isEmpty else { continue }   // deleted while it waited
            var m = behind.removeFirst()
            if foreground, animated, ottoComposing, takesDots(m) {
                heldBack = m
                dotsLater?.cancel()
                try? await Task.sleep(until: max(dotsSince + .seconds(Self.dotsMinimum), ContinuousClock.now + .seconds(Self.dotsSettle)))
                guard let held = heldBack else { continue }   // deleted meanwhile, or let in by your send
                m = held
                heldBack = nil
                composed = true
            }
            if !composed, !serverTyping, m.from == .otto { ottoTyping = false }
            // A reply held for a closed app is in /app/history too: a fresh launch reads
            // history first, then the socket flushes the held copy.
            if let i = messages.firstIndex(where: { $0.wireID == m.wireID }) {
                // History already brought a code's masked line; the live copy carries the code.
                if let otp = m.otp, messages[i].otp == nil { messages[i].otp = otp; otpDrawer = messages[i]; offerToKeyboard(otp, sent: m.date) }
                // The same message again with a component that has moved on (a service that's back): the row changes where it is.
                if let c = m.component, messages[i].component != c { messages[i].text = m.text; messages[i].become(c) }
                // History never has a sign-in link's button: only the live copy does.
                if m.component?.isSignInLink == true, messages[i].buttons.isEmpty { messages[i].buttons = m.buttons }
                continue
            }
            add(m)
            if !threadShowing && m.from == .otto && m.quiet != true && backend.desktopSync?.snapshot.read.contains(m.wireID) != true { Notifier.shared.post(m) }
        }
    }

    /// A message from the live loop, into the thread.
    private func add(_ m: Message) {
        // VoiceOver: a reply that lands while the app is in front is read out, as Messages reads a new message. One that
        // comes as a banner over the card or a sheet is iOS's to read.
        if foreground, animated, threadShowing || m.quiet == true, m.from == .otto, !m.text.isEmpty, UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement("Otto: \(m.heard.prefix(300))").post()
        }
        messages.append(m)
        // The reply is in: the to-do bubble goes with the dots (the server sends the list again if it changes).
        if m.from == .otto { ottoTodos = [] }
        reconcileDesktop()
        if m.recorded?.contains(where: { $0.kind == "money" }) == true { Task { await syncSpending() } }   // a charge Otto just wrote down
        if let otp = m.otp { otpDrawer = m; offerToKeyboard(otp, sent: m.date) }
    }

    #if PERFDEMO
    /// `-perfDemo` in a build with `-DPERFDEMO`: sends, typing steps, tapbacks and replies
    /// in a loop, then prints how many frames ran late. Release config, so the numbers mean something.
    private func perfDemo() async {
        let frames = FrameClock()
        try? await Task.sleep(for: .seconds(2))
        frames.reset()
        for i in 0..<15 {
            send("perf \(i)")
            try? await Task.sleep(for: .milliseconds(500))
            for s in ["Reading mail", "Searching the web", "Writing"] {
                ottoStatus = s
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let id = messages.dropLast(4).last?.id { react("❤️", on: id) }
            try? await Task.sleep(for: .milliseconds(400))
            ottoTyping = false
            messages.append(Message(from: .otto, text: "reply \(i), see https://example.com/page/\(i)"))
            try? await Task.sleep(for: .milliseconds(500))
        }
        print("PERF late=\(frames.late) of \(frames.count) frames, worst \(Int(frames.worst * 1000))ms, lost \(Int(frames.lost * 1000))ms")
    }

    /// `-perfConnect`: the frames from launch to 10s after the first connect, the window of the launch hitch.
    /// Counted from launch, not reset at the connect: this check runs on the main thread, so it only
    /// sees the connect after whatever stall the connect caused, and a reset there would drop it.
    private func perfConnect() async {
        let frames = FrameClock()
        while backend.connections == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .seconds(10))
        print("CONNECT late=\(frames.late) of \(frames.count) frames, worst \(Int(frames.worst * 1000))ms, lost \(Int(frames.lost * 1000))ms, hangs \(frames.hangs)")
    }
    #endif

    #if DEBUG
    /// `-helpers sequence`: three helpers through a turn as the Mac would send them. Each one's step moves on;
    /// one finishes at 6 s (and leaves at 12), one stops at 9, Otto answers at 11, and the last works on until 30.
    private func helperSequence() async {
        var list = Helper.sample("live")
        func at(_ s: Double, _ change: () -> Void) async {
            try? await Task.sleep(for: .seconds(s)); change(); showHelpers(list)
        }
        ottoTyping = true; ottoStatus = "Reading the notes from Tuesday"; showHelpers(list)
        await at(3) { list[0].step = "Writing up the action items"; list[1].step = "Comparing the two cheapest" }
        await at(3) { list[0].state = .done; list[0].endedAt = .now }
        await at(3) { list[2].state = .failed; list[2].endedAt = .now; list[2].error = "the test machine didn’t answer" }
        await at(2) { ottoTyping = false; messages.append(Message(from: .otto, text: "the notes are done. flights are still being checked, and the tests stopped.")) }
        await at(5) { list[1].step = "Checking the bag allowance" }
        await at(14) { list[1].state = .done; list[1].endedAt = .now }
    }

    /// A booking page as Chrome would screenshot it, 600×375 like the server's, for `-browserTile`.
    static func fakePage() -> UIImage {
        let r = UIGraphicsImageRendererFormat(); r.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 375), format: r).image { ctx in
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: UIColor, _ radius: CGFloat = 6) {
                c.setFill(); UIBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius).fill()
            }
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 375))
            box(0, 0, 600, 56, UIColor(red: 0.04, green: 0.32, blue: 0.62, alpha: 1), 0)
            box(24, 18, 96, 20, .white.withAlphaComponent(0.9))
            for i in 0..<3 { box(380 + CGFloat(i) * 70, 22, 54, 12, .white.withAlphaComponent(0.6)) }
            ("Book a boiler service" as NSString).draw(at: CGPoint(x: 24, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 28, weight: .bold), .foregroundColor: UIColor(white: 0.1, alpha: 1)])
            box(24, 128, 360, 12, UIColor(white: 0.85, alpha: 1)); box(24, 150, 300, 12, UIColor(white: 0.85, alpha: 1))
            for i in 0..<3 {
                let x = 24 + CGFloat(i) * 188
                box(x, 186, 172, 120, UIColor(white: 0.95, alpha: 1), 10)
                box(x + 14, 202, 90, 14, UIColor(white: 0.7, alpha: 1)); box(x + 14, 228, 60, 22, UIColor(white: 0.25, alpha: 1))
                box(x + 14, 266, 144, 28, i == 1 ? UIColor(red: 0.95, green: 0.45, blue: 0.1, alpha: 1) : UIColor(white: 0.82, alpha: 1), 14)
            }
            box(24, 326, 240, 12, UIColor(white: 0.88, alpha: 1))
        }
    }

    /// `-scriptDemo`: one continuous session, recorded from the simulator for the launch film.
    /// Everything goes straight into the thread, never through the backend, so the mock's
    /// canned "(mock) …" replies can't appear. Timings are tuned for a ~40 s take.
    private func scriptDemo() async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func type(_ text: String) async {
            demoFocus = true
            await wait(0.6)
            var typed = ""
            for c in text {
                typed.append(c)
                demoDraft = typed
                // a little human unevenness: faster mid-word, a beat after spaces
                await wait(c == " " ? 0.11 : Double.random(in: 0.045...0.08))
            }
            await wait(0.45)
        }
        func sendTyped(_ text: String) {
            demoDraft = ""
            messages.append(Message(from: .me, text: text, read: true))
        }
        func think(_ steps: [String], each: Double = 1.1) async {
            ottoTyping = true
            for s in steps { ottoStatus = s; await wait(each) }
        }
        func say(_ text: String, buttons: [ActionButton] = []) {
            ottoTyping = false
            messages.append(Message(from: .otto, text: text, buttons: buttons))
        }

        messages = [Message(from: .otto, text: "morning. dentist at 15:00, then you’re free. enel bill, €112, due friday. and it’s thursday, so: the boiler",
                            date: Date().addingTimeInterval(-7 * 3600))]
        await wait(2.5)

        let ask = "can you tell the landlord tuesday morning works for the boiler guy"
        await type(ask); sendTyped(ask)
        await wait(0.5)
        await think(["Reading your mail", "Finding the landlord’s thread", "Writing"])
        say("draft to Luca (email):\n\"Hi, Tuesday morning works for the boiler service. I’ll be home from 9. Thanks!\"",
            buttons: [ActionButton(label: "send ✓", data: "send"), ActionButton(label: "discard", data: "discard")])
        demoFocus = false
        await wait(2.8)

        // the tap on "send ✓": buttons go, the label lands as your reply, like the real tap()
        if let i = messages.lastIndex(where: { !$0.buttons.isEmpty }) { messages[i].buttons = [] }
        messages.append(Message(from: .me, text: "send ✓", read: true))
        await wait(0.4)
        await think(["Sending"], each: 1.0)
        say("sent. I’ll tell you when they answer.")
        await wait(2.2)

        let ask2 = "and remind me to call the plumber when I’m home"
        await type(ask2); sendTyped(ask2)
        await wait(0.4)
        await think(["Setting a reminder"], each: 1.2)
        say("done. it’ll go off when you get home.")
        demoFocus = false
        await wait(3.5)

        // later, unprompted: the reason it exists
        await think(["Reading your mail"], each: 1.4)
        say("landlord replied: tuesday 9 is perfect, he’ll let the boiler guy in 👍")
        await wait(4)
    }
    #endif

    /// A background refresh: pull anything newer than what's saved and notify for Otto's.
    /// Also the proof that refresh runs at all, which the server's status shows.
    func backgroundSync() async {
        UserDefaults.standard.set(Date(), forKey: "lastRefresh")
        await catchUp(notify: true, background: true)
        // What's still unsent goes too. iOS may have started the app just for this, with the connection still to come.
        if messages.contains(where: { $0.pending == true }) {
            let end = ContinuousClock.now + .seconds(8)
            while !backend.isLive, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            await resendPending()
        }
        await work.flush()
        await syncApprovals(background: true)
        await syncArriving()
        await syncSpending()
        await GateWatch.shared.poll(backend)   // today's flight on the Lock Screen, with Keepalive off
        await reportHealth("refresh")
    }

    /// Live backend only; the mock has nothing to report and older servers answer 404/405, which post() swallows.
    func reportHealth(_ reason: String) async {
        guard let live = backend as? LiveBackend else { return }
        await live.postHealth(await Notifier.health(reason: reason))
    }

    /// Activity has no message id. Check history rather than assuming it is about our upload.
    private func reconcileVoiceDelivery() {
        guard voiceReconcile == nil, messages.contains(where: { $0.from == .me && $0.isVoice && $0.pending == true }) else { return }
        voiceReconcile = Task {
            defer { voiceReconcile = nil }
            await catchUp(notify: !threadShowing)
        }
    }
    @ObservationIgnored private var voiceReconcile: Task<Void, Never>?

    /// The server's history against this thread, matched by id. What isn't here goes in, in its
    /// place by time: Otto's replies that went into a socket iOS had frozen, and yours from
    /// elsewhere (the share sheet, the dashboard). What is here gets what a lost frame carried:
    /// its edit, Otto's tapback, a voice clip, a read receipt, and for one still marked sending,
    /// the fact that the server has it after all.
    /// Back in front: a socket iOS froze in the background looks alive but dropped what was sent into it
    /// (a tapback, an edit, a reply), and no reconnect means no catch-up. One history read fills it in.
    func resync(probe: Bool = true) { if probe { Task { await backend.probe() } }; Task { await catchUp(notify: false) }; Task { await syncApprovals() }; Task { await syncArriving(); await syncSpending() }; Task { await rereadPins() }; Task { await refreshBrief() } }

    /// Otto deleted these (a live "delete" frame, or history on reconnect): out of the thread and the
    /// saved copy, with what pointed at them. An id that isn't here changes nothing.
    /// A live code goes to the keyboard's suggestion bar too, and is taken off disk once it lapses
    /// (if the app is still running then; otherwise the next read or launch removes it).
    private func offerToKeyboard(_ otp: OTPCode, sent: Date) {
        KeyboardCode.offer(otp.code, sender: otp.sender, sent: sent)
        Task { try? await Task.sleep(for: .seconds(KeyboardCode.lifetime + 1)); _ = KeyboardCode.current() }
    }

    private func drop(_ gone: Set<String>) {
        var thread = messages
        if takeOut(gone, of: &thread) { messages = thread }
    }
    /// The same, for a thread that isn't in yet. False when it had nothing of theirs.
    private func takeOut(_ gone: Set<String>, of thread: inout [Message]) -> Bool {
        guard !gone.isEmpty else { return false }
        let leaving = thread.filter { gone.contains($0.wireID) }
        let codes = leaving.compactMap(\.otp)
        guard thread.drop(gone) else { return false }
        if otpDrawer.map({ gone.contains($0.wireID) }) == true { otpDrawer = nil }
        for o in codes { KeyboardCode.clear(o.code) }
        let files = leaving.flatMap { ($0.files ?? []) + [$0.audio].compactMap(\.self) }
        if !files.isEmpty { MediaCache.forget(files) }
        if let r = replyingTo, !thread.contains(where: { $0.id == r }) { replyingTo = nil }
        return true
    }

    private func catchUp(notify: Bool, background: Bool = false) async {
        guard !(backend is MockBackend) else { return }
        // An empty thread (a new phone) has no last sync to reach back to: it takes the newest 500 at once.
        let empty = messages.isEmpty
        guard var all = await backend.history(background: background, limit: empty ? 500 : 50, since: nil) else { return owe() }
        var whole = true
        // Continuous with the last sync only if the page reaches back to it. If even the oldest of the 50
        // is newer, more came in than the page holds (a long time offline): go further back. Anything
        // local in the page (a message just sent) says nothing about what's missing before it.
        let synced = syncCursor ?? UserDefaults.standard.object(forKey: "otto.syncedThrough") as? Date ?? .distantPast
        if let oldest = all.first(where: { $0.patch == nil }), oldest.date > synced, !empty {
            // Everything since the last sync, as far back as the server's history goes; the first sync ever takes 500.
            let more = await backend.history(background: background, limit: 500, since: synced == .distantPast ? nil : synced)
            all = more ?? all
            whole = more != nil
        }
        // Stored with the save that writes these messages (see write), never ahead of them. And never past a hole: when only
        // the page came it still goes in, but the next read starts from before what's missing.
        if whole {
            catchUpMisses = 0
            if let newest = all.map(\.date).max() { syncCursor = max(newest, synced) }
        } else { owe() }
        // Worked out on a copy that goes in once, at the end, and only if something is different. A change to `messages`
        // draws the thread, saves it, and copies the whole of it while the save before holds the old one: row by row that
        // was a stutter, and a catch-up half done could be seen and saved.
        var thread = messages, changed = false
        func put(_ m: Message, at i: Int) { if m != thread[i] { thread[i] = m; changed = true } }
        let lastOtto = thread.last(where: { $0.from == .otto })?.date ?? .distantPast
        let index = Dictionary(thread.indices.map { (thread[$0].wireID, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh: [Message] = []
        var gone = Set<String>()
        // Each new row's predecessor in history, which it never lands above (see the insert below).
        var after: [String: String] = [:], last: String?
        for h in all {
            if h.patch == "delete" { gone.insert(h.wireID); continue }
            if let kind = h.patch {   // an edit or tapback for a message older than the page
                guard let i = index[h.wireID] else { continue }
                var m = thread[i]
                // Otto's tapback, only ever on yours: the one on Otto's is your own, and one you took off stays off.
                if kind == "reaction" { if m.from == .me { m.reaction = h.reaction } } else if m.text != h.text || m.component != h.component { if let o = m.otp { KeyboardCode.clear(o.code) }; m.rewrite(Rewrite(id: h.wireID, text: h.text, component: h.component)) }
                put(m, at: i)
                continue
            }
            guard let i = index[h.wireID] else {
                // Otto's rows from before history carried ids can only be matched by time.
                if h.from == .otto && h.serverID == nil && h.date <= lastOtto.addingTimeInterval(1) { continue }
                after[h.wireID] = last
                last = h.wireID
                fresh.append(h)
                continue
            }
            last = h.wireID
            var m = thread[i]
            // Otto's tapbacks, only on yours: the one on Otto's is your own, already here, and one you took off stays off.
            if let r = h.reaction, m.from == .me { m.reaction = r }
            if h.from == .me {
                if m.pending == true || m.failed == true {
                    m.pending = nil; m.failed = nil
                    if !foreground { Notifier.clear([Notifier.unsentID(m.wireID)]) }
                }
                // A note from another device, kept as text before history said it was voice: it becomes one.
                if h.isVoice { m.isVoice = true; if m.audio == nil { m.audio = h.audio } }
                if m.isVoice {
                    let said = h.text == "(voice message)" ? "" : h.text
                    if !said.isEmpty || m.text == "(voice message)" { m.text = said }
                }
                // The same for a photo from another device, kept as the word "(photo)". One sent from here has its own copy.
                if let f = h.files, m.files == nil, !m.isPhoto { m.files = f; m.text = h.text }
                if h.read == true { m.read = true }
            } else if h.from == .otto {
                m.heal(h.recorded)   // a card used on another device
                if m.isVoice && m.audio == nil && h.audio != nil { m.audio = h.audio }
                // History says no voice is coming (its synthesis failed or is off, and the frame saying so was missed):
                // stop waiting for one, or the thread shows a voice bar, and talk holds the reply back, for 90 s.
                if m.isVoice && m.audio == nil && !h.isVoice { m.isVoice = false }
                // History is the latest text; only one cut at its 8000-character cap keeps the longer local copy.
                if m.text != h.text && !(h.text.count >= 8000 && m.text.hasPrefix(h.text)) { m.text = h.text }
                // The component as history has it now: a code still good is in it, one that ran out isn't. One that changed
                // while the phone was away brings the buttons it changed to.
                if m.component != h.component {
                    if m.component != nil { m.buttons = h.buttons }
                    // A code that ran out while the phone was away goes everywhere it was.
                    if h.component?.raw["kind"] != .string("code"), let o = m.otp { KeyboardCode.clear(o.code); m.otp = nil }
                    m.component = h.component
                }
                for (row, label) in h.used ?? [:] { m.spend(row, label) }
            }
            put(m, at: i)
        }
        // The drawer goes with its code.
        if let d = otpDrawer, thread.first(where: { $0.wireID == d.wireID })?.otp == nil { otpDrawer = nil }
        if takeOut(gone, of: &thread) { changed = true }
        if !serverTyping && fresh.contains(where: { $0.from == .otto }) { ottoTyping = false }
        // By date, but under the row history has before it: a reply's bubbles share the one time history wrote them
        // at, and one that came in live is stamped later, when it went out. By date alone, the rest of the reply
        // caught up mid-pacing landed above it, and its quote ended up under them.
        for m in fresh {
            let byDate = thread.lastIndex { $0.date <= m.date }.map { $0 + 1 } ?? 0
            let below = after[m.wireID].flatMap { p in thread.lastIndex { $0.wireID == p } }.map { $0 + 1 } ?? 0
            thread.insert(m, at: max(byDate, below))
            changed = true
        }
        if applyDesktop(to: &thread) { changed = true }
        if changed { messages = thread } else if whole, syncCursor.map({ $0 > synced }) == true { save() }
        // A new phone's first messages aren't news.
        if notify, synced > .distantPast { for m in fresh where m.from == .otto && m.quiet != true && m.pushed != true && backend.desktopSync?.snapshot.read.contains(m.wireID) != true { Notifier.shared.post(m) } }
    }

    /// When the tick next catches up, while the socket is up: a connect asks for it at once, and a read that didn't come
    /// back is asked for again after 2, 5 and then every 15 seconds. The Mac doesn't resend what a dead socket missed.
    @ObservationIgnored private var catchUpDue: Date?
    @ObservationIgnored private var catchUpMisses = 0
    private func owe() {
        catchUpDue = .now.addingTimeInterval([2, 5, 15][min(catchUpMisses, 2)])
        catchUpMisses += 1
    }

    /// The reader is at the top of what the phone holds: the page before it, from the Mac. False when nothing went in, nil
    /// when no answer came.
    func loadOlder() async -> Bool? {
        guard !(backend is MockBackend), !loadingOlder, let oldest = messages.first?.date else { return false }
        loadingOlder = true
        defer { loadingOlder = false }
        // From just past the oldest one here: a reply's bubbles share one time, and one that came in live is stamped later
        // than history has it. What's here already is left out by its id.
        guard let page = await backend.olderHistory(than: oldest.addingTimeInterval(1)) else { return nil }
        guard let first = messages.first?.date else { return false }
        let here = Set(messages.map(\.wireID))
        let older = page.filter { !here.contains($0.wireID) && ($0.serverID == nil ? $0.date < first : $0.date <= first) }
        guard !older.isEmpty else { return false }
        var thread = older + messages
        _ = applyDesktop(to: &thread)   // a button used long ago isn't offered again
        messages = thread
        return true
    }
    @ObservationIgnored private var loadingOlder = false

    func send(_ text: String, shared: Bool = false, id: UUID = UUID()) {
        // What the dots hold came before this: it lands first, out of the dots, and the loop moves on.
        if let h = heldBack { heldBack = nil; add(h); doneComposing() }
        var m = Message(id: id, from: .me, text: text, pending: true)
        if shared { m.shared = true }
        m.replyTo = takeReply()
        messages.append(m)
        inLine.insert(m.id)
        Task { await deliver(m.id) }
    }

    /// The message a swipe picked, by wire id, used up by whatever the composer sends next.
    func takeReply() -> String? {
        defer { replyingTo = nil }
        return replyingTo.flatMap { id in messages.first { $0.id == id }?.wireID }
    }

    /// For Siri when /app/ask can't be reached: mark it unsent and keep trying until the server has it
    /// or `timeout` runs out. A background launch has no tick loop to retry once the socket comes up.
    /// Left pending on timeout, so the next connection sends it like any other unsent message.
    func sendAndConfirm(_ id: Message.ID, timeout: Duration = .seconds(10)) async -> Bool {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return false }
        messages[i].pending = true
        let end = ContinuousClock.now + timeout
        while ContinuousClock.now < end, !Task.isCancelled {   // cancelled, the sleep returns at once: no spinning
            await deliver(id)
            guard let m = messages.first(where: { $0.id == id }) else { return false }
            if m.pending == nil { return m.failed != true }   // failed and not pending: it can't be sent at all
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    /// Siri's intents: `mine` goes in the thread, `send` hands it to the server over HTTP (the
    /// socket may not be up in a background launch), and Otto's reply joins the thread, so
    /// opening the app shows both. The socket's copy is deduped by id. Nil when there's no live
    /// server or it can't be reached; `mine` stays either way.
    func siri(_ mine: Message, send: (LiveBackend) async -> LiveBackend.Answer?) async -> LiveBackend.Answer? {
        // Pending until the server has it: iOS can end a background intent mid-request, and the
        // saved thread must then say unsent (and send it later), not look delivered.
        var mine = mine
        mine.pending = true
        messages.append(mine)
        flush()
        defer { flush() }   // a background launch can be suspended before the debounced save
        sending.insert(mine.id)   // the socket's retry waits for this request
        defer { sending.remove(mine.id) }
        guard let live = backend as? LiveBackend, let a = await send(live) else { return nil }
        if let i = messages.firstIndex(where: { $0.id == mine.id }) { messages[i].pending = nil }
        if let r = a.reply, !messages.contains(where: { $0.wireID == r.id }) {
            messages.append(Message(from: .otto, text: r.text, buttons: r.buttons, serverID: r.id))
        }
        return a
    }

    /// Message ids being sent right now, so a reconnect retry can't double-send one.
    private var sending: Set<UUID> = []
    /// Yours that are on their way or about to be, from the moment they're sent until that try is over.
    @ObservationIgnored private var inLine: Set<UUID> = []

    /// One of yours goes after those above it that are still on their way: a photo is an upload and a text isn't, so
    /// "what is this?" got there before the photo it asks about. Ten seconds at most: a slow upload doesn't hold up the rest.
    private func turn(_ id: UUID) async {
        guard inLine.count > 1, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let before = Set(messages[..<i].map(\.id)).intersection(inLine)
        let end = ContinuousClock.now + .seconds(10)
        while !inLine.isDisjoint(with: before), ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Hands one of yours to the server; it stays pending (and is retried) until the server has
    /// it. A resend of one that did get through is harmless: the server dedupes on its id.
    private func deliver(_ id: UUID) async {
        guard !sending.contains(id) else { return }
        sending.insert(id); inLine.insert(id)
        defer { sending.remove(id); inLine.remove(id) }
        await turn(id)
        guard let m = messages.first(where: { $0.id == id }), m.pending == true else { return }
        // The server closes the connection on one this long. Sent again at each new one, it kept everything after it from going.
        if m.tooLong { if let i = messages.firstIndex(where: { $0.id == id }) { messages[i].pending = nil; messages[i].failed = true }; return }
        if m.isVoice { return await deliverVoice(m) }
        // A photo whose JPEG is gone has nothing to send: said, rather than sent as its caption alone.
        if m.photo == true && m.imageData == nil { if let i = messages.firstIndex(where: { $0.id == id }) { messages[i].pending = nil; messages[i].failed = true }; return }
        let ok = if let jpeg = m.imageData, m.snap == true, let live = backend as? LiveBackend { await live.snap(jpeg, note: m.text, id: m.wireID) != nil }
            else if let jpeg = m.imageData { await backend.sendPhoto(jpeg, caption: m.text, id: m.wireID, replyTo: m.replyTo, shared: m.shared == true) }
            else if let data = m.tap { await backend.tap(ActionButton(label: m.text, data: data), id: m.wireID, source: m.tapOf) }
            else if let w = m.wallet { await backend.wallet(w, id: m.wireID) }
            else { await backend.send(m.text, id: m.wireID, replyTo: m.replyTo, shared: m.shared == true) }
        guard ok, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].pending = nil
        messages[i].failed = nil
        if !foreground { Notifier.clear([Notifier.unsentID(m.wireID)]) }   // it did go after all; in front, they're all gone already
        ottoTyping = true
        ottoStatus = nil   // a new message starts a new reply; the last one's step is stale
    }

    /// "Not delivered", tapped: try now rather than at the next connection.
    func retry(_ id: Message.ID) {
        guard let i = messages.firstIndex(where: { $0.id == id }), messages[i].pending == true else { return }
        messages[i].failed = nil
        Task { await deliver(id) }
    }

    /// Yours that the server still doesn't have a minute on: "Not delivered", with a retry. They
    /// stay pending, so the next connection still sends them, and the server's ack clears it.
    private func markUndelivered() {
        let cutoff = Date().addingTimeInterval(-60)
        for i in messages.indices where messages[i].pending == true && messages[i].failed != true
            && messages[i].date < cutoff && !sending.contains(messages[i].id) {
            messages[i].failed = true
        }
    }

    /// Whatever the share extension left (see ShareOutbox), sent as if typed here. Runs at
    /// launch, on coming to the front, and the moment the extension pings a running app.
    func sendShared() {
        let draft = replyingTo
        replyingTo = nil   // a share is its own message, not an answer to the one being replied to
        // Each share keeps the id its outbox file was named with, so one handed over twice (the
        // thread didn't save, the files stayed) goes in once; the files go only once the thread is saved.
        let n = ShareOutbox.drain({ id, text, jpeg, photoLost in
            guard !messages.contains(where: { $0.id == id }) else { return }
            if let jpeg, let image = UIImage(data: jpeg) { sendPhoto(image, caption: text, shared: true, id: id) }
            else if photoLost || jpeg != nil {
                // The photo it carried can't be read: shown as yours, not delivered, never sent as its caption alone.
                var m = Message(id: id, from: .me, text: text.isEmpty ? "Photo" : text, shared: true)
                m.failed = true
                messages.append(m)
            }
            else if !text.isEmpty { send(text, shared: true, id: id) }
        }, saved: { saveNow() })
        replyingTo = draft
        if n > 0 { ShareOutbox.post(ShareOutbox.ack) }
    }

    /// Everything still unsent, oldest first. Runs at launch and on every reconnect. A tap older than
    /// ten minutes waits for "Try again": a "send ✓" firing hours later, on a stale draft, is worse than none.
    private func resendPending() async {
        let stale = Date().addingTimeInterval(-600)
        let waiting = messages.filter { $0.pending == true && !sending.contains($0.id) && !($0.tap != nil && $0.date < stale) }.map(\.id)
        inLine.formUnion(waiting)   // all of them now: one you write while these go waits for them
        for id in waiting { await deliver(id) }
    }

    /// A call with Otto that just ended: one line in the thread, with what was said behind it (CallRecord).
    func logCall(_ record: CallRecord) {
        var line = Message(from: .terminal, text: "Call with Otto, \(record.length)", date: .now, serverID: "call|\(UUID().uuidString)")
        line.call = record
        messages.append(line)
    }

    static let controlPrefix = "control|"
    /// You had control of Otto's own browser, on this phone or another device, and it's over: a quiet line. Only here: it
    /// isn't in the server's history.
    func logControl(_ seconds: Int?) {
        messages.append(Message(from: .terminal, text: OwnBrowserWords.line(seconds), date: .now, serverID: Self.controlPrefix + UUID().uuidString))
    }

    /// Asks the Mac to end the turn Otto is on. It says so in the thread; the bubble goes when its typing does.
    func stopTurn() async {
        stopping = true; defer { stopping = false }
        let ok = await backend.stopTurn()
        UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
        stopUnconfirmed = !ok
    }
    /// The Mac didn't confirm a Stop: said in an alert with Try Again, since Otto may still be working.
    var stopUnconfirmed = false
    /// A Stop is on its way to the Mac: the bubble says so until the answer (or the wait for one) is over.
    var stopping = false

    /// An approval's sheet is on screen: when the Mac leaves the alert to the app, that is the alert, and only now
    /// is the Mac told (within its 5 s, or its own push goes out as well, which is the safe way to be late).
    func sawApproval(_ id: String) {
        guard backend.alertsApprovals, sawApprovals.insert(id).inserted else { return }
        // The Mac's push would have chimed; the sheet that stands in for it shouldn't arrive in silence. The
        // system's message tone, or a buzz with the phone on silent.
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        AudioServicesPlayAlertSound(1007)
        Task { await backend.alerted(approval: id) }
    }

    @ObservationIgnored private var sawApprovals: Set<String> = []

    func hideApproval(_ id: String) { hiddenApprovals.insert(id); putOff.insert(id) }
    /// Approvals that were ever put off with Later (see the sheet's `wider`).
    private(set) var putOff: Set<String> = []
    func reopenApproval(_ id: String) { hiddenApprovals.remove(id) }

    /// `keep`: the decision goes out, but the sheet stays up (a payment's receipt) until `closeApproval`.
    /// True once the Mac has the decision. False leaves the approval up: it isn't queued for later,
    /// since a payment approved now shouldn't go through half an hour on, and the Mac shows it again
    /// on the next connect while it's still live.
    func decide(_ id: String, approve: Bool, scope: ApprovalScope = .once, keep: Bool = false) async -> ApprovalOutcome {
        if keep { keptApprovals.insert(id) }   // before the send: the Mac's "done" can beat its reply
        // On disk before it's sent: killed while the ack is awaited, the app comes back holding to this answer
        // (savedUnconfirmed), not offering the other one for a decision the Mac may already have.
        let decision = ApprovalDecision(approve: approve, scope: scope)
        UserDefaults.standard.set(try? JSONEncoder().encode([id: decision]), forKey: "otto.sendingApproval")
        let outcome = await backend.decide(approval: id, approve: approve, scope: scope)
        if outcome == .unknown { unconfirmedApprovals[id] = decision }   // kept (and saved) before the in-flight record goes
        UserDefaults.standard.removeObject(forKey: "otto.sendingApproval")
        if outcome != .done { keptApprovals.remove(id) }
        if outcome == .done || outcome == .gone { decidedApprovals.insert(id) }
        if outcome == .gone || (outcome == .done && !keep) { approvals.removeAll { $0.id == id } }
        return outcome
    }

    /// A message that can't be sent after all (Siri's saved place, with the Mac out of reach).
    func giveUp(_ id: Message.ID) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].pending = nil
        messages[i].failed = true
    }

    func closeApproval(_ id: String) { keptApprovals.remove(id); approvals.removeAll { $0.id == id } }
    @ObservationIgnored private var keptApprovals: Set<String> = []
    /// Approvals this phone posted its own banner for, so only those have one to take down.
    @ObservationIgnored private var alertedApprovals: Set<String> = []
    /// Answered from this phone (or found gone): never shown again by a list of pending ones read just before.
    @ObservationIgnored private var decidedApprovals: Set<String> = []

    /// Downscaled to 1600px so the upload is quick and the saved thread stays small.
    static func jpeg(_ image: UIImage) -> Data? {
        let w = image.size.width * image.scale, h = image.size.height * image.scale, scale = min(1, 1600 / max(w, h, 1))
        // From the box it's that size already (UIImage.downsampled): only the JPEG is left to make.
        if scale == 1, image.imageOrientation == .up { return image.jpegData(compressionQuality: 0.7) }
        let size = CGSize(width: w * scale, height: h * scale)
        // Scale 1: the default format multiplies by the screen scale, which made "1600px" 4800.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.7)
    }

    func sendPhoto(_ image: UIImage, caption: String = "", shared: Bool = false, replyTo: String? = nil, id: UUID = UUID()) {
        guard let jpeg = Self.jpeg(image) else { return }
        // Pending like a text: an upload that fails on a weak network is retried, not lost.
        let m = Message(id: id, from: .me, text: caption, image: jpeg, pending: true, shared: shared ? true : nil, replyTo: replyTo)
        messages.append(m)
        ottoTyping = true
        // One after another, so a burst arrives in order with the caption on the last photo.
        inLine.insert(m.id)
        let previous = photoUpload
        photoUpload = Task { await previous?.value; await deliver(m.id) }
    }
    @ObservationIgnored private var photoUpload: Task<Void, Never>?

    /// The bubble shows up at once; the transcript fills it in when the server has it.
    /// Pending until the upload lands, so a dropped one (a weak hotspot) is retried on the
    /// next connection instead of vanishing.
    /// `wireID`: the id it goes under (a talk turn's, so the Mac keeps one copy of it). `via`: where it was said.
    @discardableResult func sendVoice(_ file: URL, replyTo: String? = nil, wireID: String? = nil, via: String? = nil) -> Message.ID? {
        var m = Message(from: .me, text: "", isVoice: true, pending: true, replyTo: replyTo)
        if let wireID { m.id = UUID(uuidString: wireID) ?? m.id; m.serverID = wireID }
        m.via = via
        // Kept so the note plays back from the thread, and so a retry has the audio.
        try? FileManager.default.removeItem(at: VoiceStore.url(m.id))
        guard (try? FileManager.default.moveItem(at: file, to: VoiceStore.url(m.id))) != nil else { return nil }
        messages.append(m)
        ottoTyping = true
        inLine.insert(m.id)
        Task { await deliver(m.id) }
        return m.id
    }

    private func deliverVoice(_ m: Message) async {
        guard let audio = VoiceStore.data(m.id) else {
            // The audio is gone, so there's nothing to retry: say so rather than look delivered.
            if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i].pending = nil; messages[i].failed = true }
            return
        }
        let text = await backend.sendVoice(audio, id: m.wireID, replyTo: m.replyTo, via: m.via)
        guard let i = messages.firstIndex(where: { $0.id == m.id }) else { return }
        guard let text else {
            // A receipt/history may already have proved delivery while HTTP was still waiting.
            if messages[i].pending == true { messages[i].failed = true }
            await catchUp(notify: !threadShowing)
            return
        }
        // A deduped response can have no transcript; keep one recovered from history.
        if !text.isEmpty { messages[i].text = text }
        messages[i].pending = nil
        messages[i].failed = nil
    }

    private func reconcileDesktop() {
        var thread = messages
        if applyDesktop(to: &thread) { messages = thread }
    }
    /// What was tapped and read on other devices, into `thread`. False when it had all of that already.
    private func applyDesktop(to thread: inout [Message]) -> Bool {
        guard let state = backend.desktopSync?.snapshot else { return false }
        let changed = state.apply(to: &thread)
        // Everything ever read on the Mac is in here, so iOS is asked for each only once.
        let read = state.notificationIDs(in: thread)
        Notifier.clear(read.filter { cleared.insert($0).inserted }, recount: !read.isEmpty)
        return changed
    }
    /// The notifications this launch has already had taken down.
    @ObservationIgnored private var cleared: Set<String> = []

    /// A phone paired late used to show every tap the Mac replayed as a bubble of yours: a pile of button labels above its
    /// first message, saved with the thread. Only that pile goes; one further down has its conversation around it.
    private func dropLooseTaps() {
        guard let taps = backend.desktopSync?.snapshot.taps, !taps.isEmpty else { return }
        let here = Set(messages.map(\.wireID))
        let pile = messages.prefix { m in m.tap == nil && taps[m.wireID].map { !here.contains($0.id) } == true }.count
        if pile > 0 { messages.removeFirst(pile) }
    }

    /// `card`: the recorded card whose action this is.
    func tap(_ button: ActionButton, on id: Message.ID, card: String? = nil) {
        // The what's-new card's door to the change log: opened here, never sent, and the card keeps it.
        if button.data == ActionButton.openChangelog { openPage = "WhatsNew"; return }
        // Buttons are one-shot, same as Telegram: strip them once tapped.
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        var thread = messages
        let source = thread[i].wireID
        thread[i].use(button.data ?? "", label: button.label, card: card)
        if let card, thread[i].recorded?.contains(where: { $0.id == card && $0.kind == "loop" }) == true { loopMarks[card] = (true, .now) }
        // Kept and retried like a message: a "send ✓" lost in a frozen socket would otherwise look sent.
        let m = Message(from: .me, text: button.label, pending: true, tap: button.data ?? "", tapOf: source)
        thread.append(m)
        messages = thread
        save(after: .zero)   // at once, but not here: writing a long thread takes long enough to feel under the finger
        ottoTyping = true
        inLine.insert(m.id)
        Task { await deliver(m.id) }
    }

    /// An answer typed or picked in a component (chapters, what a charge was): it goes out as a reply to that message, in
    /// words, and the component keeps it under `row`. A reply being written in the composer stays as it was.
    func answer(_ text: String, on id: Message.ID, row: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].used = (messages[i].used ?? [:]).merging([row: text]) { _, new in new }
        let was = replyingTo
        replyingTo = id
        send(text)
        replyingTo = was
    }

    /// A tapback, iMessage-style: the same emoji again takes it off.
    func react(_ emoji: String, on id: Message.ID) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let same = messages[i].reaction == emoji
        messages[i].reaction = same ? nil : emoji
        // The id now, not inside the task: a catch-up insert before it runs would shift the index.
        let wire = messages[i].wireID
        Task { if same { await backend.unreact(wire) } else { await backend.react(to: wire, emoji: emoji) } }
    }

    /// The last read of the brief got no answer: there may be a day the phone doesn't know of.
    private(set) var briefMissed = false

    /// Keeps the last one when the Mac can't be reached (an unread brief is stamped `.distantPast`, and never kept as one).
    func refreshBrief() async {
        let b = await backend.brief()
        briefMissed = b.asOf == .distantPast
        guard !briefMissed else { return }
        brief = b
        loopMarks = loopMarks.filter { $0.value.at > b.asOf }
        loopMissed = nil
    }

    /// Loops closed or reopened from this phone since the brief it holds was built: the brief still lists them as they
    /// were. Kept here, not in the contact card, which forgot them as it closed and showed them open again.
    private(set) var loopMarks: [String: (done: Bool, at: Date)] = [:]
    /// The loop whose last change the Mac didn't take.
    private(set) var loopMissed: String?
    static let loopMissedLine = "Didn’t change: your Mac didn’t answer. Try again."

    /// Closes a loop, or reopens it: shown at once, put back (and said) if the Mac doesn't take it.
    @discardableResult func setLoop(_ id: String, done: Bool) async -> Bool {
        let before = loopMarks[id], at = Date.now
        loopMarks[id] = (done, at)
        loopMissed = nil
        if await backend.setLoop(id, done: done) { return true }
        if loopMarks[id]?.at == at { loopMarks[id] = before }
        loopMissed = id
        AccessibilityNotification.Announcement(Self.loopMissedLine).post()
        return false
    }

    /// The Mac didn't take the last change to the snooze.
    private(set) var snoozeMissed = false

    /// Nil just reads it. Keeps the last known state when the Mac can't be reached, and says so of a change.
    func setSnooze(_ change: SnoozeChange?) async {
        if let s = await backend.snooze(change) { snooze = s; snoozeMissed = false }
        else if change != nil { snoozeMissed = true; AccessibilityNotification.Announcement(Self.loopMissedLine).post() }
    }
}

#if PERFDEMO
/// Counts frames that arrived later than one refresh interval, for `-perfDemo`.
@MainActor final class FrameClock: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private(set) var count = 0, late = 0, hangs = 0   // hangs: the main thread stuck 250ms or more
    private(set) var worst: CFTimeInterval = 0, lost: CFTimeInterval = 0

    override init() {
        super.init()
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }
    func reset() { count = 0; late = 0; hangs = 0; worst = 0; lost = 0; last = 0 }
    @objc private func tick(_ l: CADisplayLink) {
        defer { last = l.timestamp }
        guard last > 0 else { return }
        let gap = l.timestamp - last, budget = l.targetTimestamp - l.timestamp
        count += 1
        if gap > budget * 1.5 { late += 1; lost += gap - budget; worst = max(worst, gap) }
        if gap >= 0.25 { hangs += 1 }
    }
}
#endif
