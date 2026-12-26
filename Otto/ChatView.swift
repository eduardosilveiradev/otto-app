import SwiftUI
import LocalAuthentication
import PhotosUI
import AVFoundation
import QuickLook
import PassKit
import LinkPresentation
import ThinkingOrbsKit
import VoiceGlowKit

extension OttoStore {
    /// Otto is working on a reply, and the step it's on.
    var typing: Bool { ottoTyping }
    /// Otto's to-do list for the reply: the bubble in the thread while it works (TodoBubble).
    var typingTodos: [TodoItem] { ottoTodos }
    /// Otto is writing the message itself (its send-message tool, not the work before it): the dots.
    var composing: Bool { ottoComposing }
}

/// The whole app is one Messages-style conversation. Tapping Otto's name opens details.
struct ChatView: View {
    @Environment(OttoStore.self) private var store
    @State private var showDetails = ProcessInfo.processInfo.arguments.contains("-details")
    /// What a round button on the contact card asked for, until the card has gone.
    @State private var afterCard: CardAction?
    /// The contact card is coming up or up: the header's face is in it (CardZoom).
    @State private var cardUp = false
    /// The live browser tile, opened full screen.
    @State private var browserOpen = ProcessInfo.processInfo.arguments.contains("-browserOpen")
    /// Otto's Chrome tile, only while the server can be heard (a stale one would mislead).
    private var browser: LiveBrowser? { store.connected ? store.browser : nil }
    /// Otto's helpers, for the rows in its thinking bubble (Helpers.swift).
    private var helpers: [Helper] { store.helpers }
    /// `-call` (with `-vapiPublicKey`, `-vapiAssistantId` and, in DEBUG, `-vapiHost`): open straight into a web call.
    private var webCall: Binding<Bool> { Binding(get: { CallLauncher.shared.open }, set: { CallLauncher.shared.open = $0 }) }
    /// Calls Otto is placing for you; a live one shows as a banner under the header.
    @State private var calls = CallWatch()
    @State private var gate = GateWatch.shared
    private var gateOpen: Binding<Bool> { Binding(get: { gate.open }, set: { gate.open = $0 }) }
    @State private var openCall: DashCall?
    /// When the phone button's "hold for Call Otto or Talk" hint last showed; it comes back every two months.
    /// The key keeps the walkie-talkie's name, so the hint doesn't come back early for anyone who saw that one.
    @AppStorage("walkieHintAt") private var phoneHintAt = 0.0
    @State private var phoneHint = false
    /// What a tap on the phone button opens: the last one picked from its menu ("call" or "talk"). A call until then.
    @AppStorage("phoneButton") private var phonePick = "call"
    /// "Hold to stop Otto", once ever, on the bubble that carries the menu.
    @AppStorage("stopHintShown") private var stopHintShown = false
    @State private var stopHint = false
    /// The header's to-do pill opened into its list (`-todosOpen`: once the thread is up, for screenshots).
    @State private var todosOpen = false
    /// Your open to-dos, in the header while Otto isn't working: at work, its bubble has the list and the bar the step.
    private var todos: [TodoItem] { store.typing ? [] : store.openTodos }
    /// Height for the open list: what's between the bar and the box, so it never covers the field.
    private var todoRoom: CGFloat {
        let v = scroller.view
        return max(120, v.bounds.height - v.contentInset.top - v.verticalScrollIndicatorInsets.bottom - v.safeAreaInsets.bottom - 40)
    }
    /// Asleep for longer than a dropped socket takes to come back (a second or two), so a blip never flashes a line.
    @State private var unreachable = false
    @Environment(\.openURL) private var openURL
    /// Shared with the composer, which lives in its own hosting controller (see KeyboardDock).
    let ui: ComposerUI
    private var focused: Bool { ui.focused }
    /// The thread's scroll view and the only thing that moves it (ThreadScroller.swift). Made by the dock, which
    /// hands it what the composer and keyboard cover from inside their own animations.
    let scroller: ThreadScroller
    /// When the thinking bubble is on screen (ThreadScroll.swift's ThinkingShow).
    @State private var bubble = ThinkingBubble()
    /// The row count as of the last update (see `burst`), and the newest row already told to the scroller.
    /// Boxed: neither should re-run the body.
    @State private var counted = Counted()
    final class Counted {
        var rows = 0; var last: Message.ID?
        /// Your last message sent from this screen: a long answer to it stops the thread with it at the top.
        var asked: Message.ID?
    }
    private var newestOtto: Message? { store.messages.last(where: { $0.from == .otto }) }
    private var seenDate: Date? {
        store.foreground && scroller.watchedVisible && !showingResults ? newestOtto?.date : nil
    }
    /// The first message laid out. The thread isn't lazy (see below), so a long one laid out whole made every
    /// change cost a pass over all of it; reaching the top lays out another page, and back at the end the pages
    /// go (`trim`). A message rather than a count from the end: what lands joins the window without a state change
    /// (one made in the update that inserts a row took the row's insertion animation) and without sliding it.
    @State private var windowTop: Message.ID?
    /// The next ask for an older page that didn't come (`pageUp`), and how many haven't in a row.
    @State private var olderAgain: Task<Void, Never>?
    @State private var olderMisses = 0
    private func windowStart(_ messages: [Message]) -> Int {
        windowTop.flatMap { id in messages.firstIndex { $0.id == id } } ?? max(0, messages.count - Self.page)
    }
    private static let page = 60
    @ScaledMetric(relativeTo: .subheadline) private var chevron: CGFloat = 16

    private var lastMine: Message.ID? { store.messages.last(where: { $0.from == .me })?.id }
    /// A message sent from this screen starts out pending; one of yours that came in from elsewhere doesn't.
    /// (A function, not a closure on the modifier: that chain is at the type-checker's limit.)
    private func sentFromHere(_ old: Message.ID?, _ new: Message.ID?) -> Bool { store.messages.last { $0.id == new }?.pending == true }
    /// The message a tapped quote jumped to, lit up for a moment.
    @State private var flashed: Message.ID?
    /// Beats for the header's face: a reply landed, a job merged, a send that didn't go (see Beats).
    @State private var hops = 0
    @State private var joys = 0
    @State private var fails = 0
    /// A row is being swiped to reply: the thread holds still under it, like Messages.
    @State private var swiping = false
    /// The row a jump is heading for, lit up when it lands.
    @State private var lightUp: Message.ID?
    /// The light on a row; a second jump replaces it, so an old one can't end the new flash early.
    @State private var jumping: Task<Void, Never>?
    /// The pins sheet (Pins.swift).
    @State private var pinSheet: PinSheet?

    /// Search: pulled down past the top of the thread (or on the header), as in Messages and Mail.
    /// Open while `ui.searching`, which the composer reads too.
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// The server's newest 500 that are older than anything in this thread: fetched once a search,
    /// kept until it closes. Nil until they land.
    @State private var older: [Message]?
    @State private var olderFailed = false
    /// The Mac sent as many as were asked for, so there may be older ones search can't see: the results say so.
    @State private var olderCapped = false
    private static let searchReach = 500
    /// What the Mac found in the whole thread for `words`; `rows` nil when it can't search (an older one, or out of
    /// reach), and then the newest 500 are as far back as search goes.
    @State private var found: (words: String, rows: [Message]?)?
    /// A match from further back than the thread goes, on a page of its own.
    @State private var olderHit: Message?
    @State private var fetching: Task<Void, Never>?
    private var searchWords: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var showingResults: Bool { ui.searching && !searchWords.isEmpty }
    private var hits: [Message] {
        let words = searchWords
        let here = (above + store.messages).filter { $0.patch == nil && ThreadSearch.matches($0.words, words) }
        return ThreadSearch.merged(here, mac?.rows ?? [])
    }
    /// `older`, less what the thread has taken in since (a page read at its top): a row twice would show twice.
    private var above: [Message] {
        let oldest = store.messages.first?.date ?? .distantFuture
        return (older ?? []).filter { $0.date < oldest }
    }
    /// The Mac's answer to the words in the field now; nil while it's still looking.
    private var mac: (words: String, rows: [Message]?)? { found?.words == searchWords ? found : nil }
    private func searchMac() async {
        let words = searchWords
        guard !words.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }   // not on every keystroke
        let rows = await store.backend.searchHistory(words)
        if !Task.isCancelled { found = (words, rows) }
    }

    private func openSearch() {
        guard !ui.searching else { return }
        withAnimation(still ? .easeOut(duration: 0.2) : .snappy) { ui.searching = true }
        Task { searchFocused = true }   // once the field is there to take it
    }
    private func closeSearch(animated: Bool = true) {
        fetching?.cancel()
        fetching = nil; older = nil; olderFailed = false; olderCapped = false; found = nil; query = ""
        let motion: Animation? = still ? .easeOut(duration: 0.2) : .snappy
        withAnimation(animated ? motion : nil) { ui.searching = false }
    }
    private func fetchOlder() {
        olderFailed = false
        fetching = Task {
            let rows = await store.backend.history(background: false, limit: Self.searchReach, since: nil)
            guard !Task.isCancelled else { return }
            guard let rows else { olderFailed = true; return }
            olderCapped = rows.count >= Self.searchReach
            older = rows.filter { $0.patch == nil }
        }
    }
    /// A tapped result, in the thread. One from the server's history goes in first, with everything
    /// after it so the thread stays whole, and the ten before it, for context and so it can sit mid-screen.
    /// One from further back than that opens by itself, over the results: the thread would have a hole under it.
    private func show(_ m: Message) {
        let older = above
        if let i = older.firstIndex(where: { $0.id == m.id }) {
            store.messages.insert(contentsOf: older[max(0, i - 10)...], at: 0)
        } else if !store.messages.contains(where: { $0.id == m.id }) { olderHit = m; return }
        closeSearch(animated: false)
        jump(to: m.id)
    }

    /// A tapped quote: scroll its original into the middle (laying out older pages if it's up
    /// there) and light it up, so the eye lands on it. ThreadScroller waits for the row to be laid out.
    private func jump(to id: Message.ID) {
        let messages = store.messages
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        // A page above it, so the jump never ends near the top, where the next page going in would move it.
        if i - Self.page < windowStart(messages) { windowTop = messages[max(0, i - Self.page)].id }
        lightUp = id
        scroller.jump(to: id.uuidString)
    }

    /// The row a jump arrived at, lit for a moment once it has stopped moving.
    private func flash(_ id: Message.ID) {
        jumping?.cancel()
        jumping = Task {
            withAnimation(.easeOut(duration: 0.2)) { flashed = id }
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.4)) { flashed = nil }
        }
    }
    @Environment(\.accessibilityReduceMotion) private var still

    /// The strip's pin: to it in the thread, lit up as a quote's is; one the thread no longer has opens on its own page.
    private func openPin(_ p: Pin) {
        if let m = store.messages.first(where: { $0.wireID == p.id }) { jump(to: m.id) } else { pinSheet = .one(p.id) }
    }

    /// A catch-up: many messages in one update, which land in one step rather than sliding the thread through all of
    /// them. Two or three at once (live replies close together) still glide, as one motion.
    private var burst: Bool { store.messages.count - counted.rows > 4 }

    /// The space above a bubble.
    /// `captioned`: the bubble above has a line under it ("Not delivered", "Sending…"). The next one keeps its
    /// distance, or the line reads as the next bubble's.
    private func gap(stamped: Bool, sameAuthor: Bool, captioned: Bool = false) -> CGFloat {
        stamped ? 0 : sameAuthor && !captioned ? 4 : 12
    }

    var body: some View {
        let messages = store.messages
        threadList
        // Hidden, not removed, under the results: closing the search comes back to the same place.
        .opacity(showingResults ? 0 : 1)
        .allowsHitTesting(!showingResults)
        .accessibilityHidden(showingResults)
        // An empty thread has no width of its own; without this the line wrapped a letter at a time.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if showingResults {
                SearchResults(hits: hits, query: searchWords, loading: mac == nil || (older == nil && !olderFailed),
                              failed: olderFailed && mac?.rows == nil,
                              reach: olderCapped && mac?.rows == nil ? above.count + store.messages.count : nil,
                              full: (mac?.rows?.count ?? 0) >= ThreadSearch.most,
                              bottomInset: ui.bottomInset,
                              who: { $0.from == .otto ? "Otto" : "You" },
                              retry: fetchOlder, open: show, close: { closeSearch() })
            } else if messages.isEmpty && !store.ottoTyping {
                EmptyChat(asleep: store.asleep, loading: !store.animated)
            }
        }
        .onChange(of: searchWords) {
            if !searchWords.isEmpty, fetching == nil { fetchOlder() }
        }
        .modifier(OlderMatch(message: $olderHit, words: searchWords, search: searchMac))
        .background(Color.ground)
        .safeAreaBar(edge: .top, spacing: 0) {
            ottoTop
        }
        // Started again when the connection comes up: at launch the first try is made before it has, and a failed
        // first poll otherwise waits out a minute before the next.
        .modifier(WatchesCalls(calls: calls))
        .task(id: store.asleep) {
            guard store.asleep else { withAnimation(.easeOut(duration: 0.2)) { unreachable = false }; return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            withAnimation(.easeOut(duration: 0.2)) { unreachable = true }
        }
        .task(id: seenDate) {
            guard let date = seenDate, let live = store.backend as? LiveBackend else { return }
            // Under the card, a sheet or a cover it isn't seen until that has gone. Asked again: nothing says so in one place.
            repeat {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            } while Doors.cover != nil
            await live.seen(date)
        }
        .modifier(Beats(store: store, hops: $hops, joys: $joys, fails: $fails))
        .modifier(PinsPresenter(sheet: $pinSheet, messages: messages, jump: jump))
        .task(id: store.connected) { await gate.run(store.backend) }
        .sheet(isPresented: gateOpen) { GateSheet(watch: gate) }
        // `-openGate`: open the boarding pass as soon as there is one, for screenshots.
        .onChange(of: gate.card?.key, initial: true) {
            if ProcessInfo.processInfo.arguments.contains("-openGate"), gate.card != nil { gate.open = true }
        }
        // `-openCall`: open the live call as soon as there is one, for screenshots.
        .onChange(of: calls.live?.id) {
            if ProcessInfo.processInfo.arguments.contains("-openCall"), let live = calls.live { openCall = live }
        }
        .sheet(item: $openCall) { CallSheet(call: $0) }
        .sheet(item: Binding(get: { store.otpDrawer }, set: { store.otpDrawer = $0 })) {
            if let otp = $0.otp { OTPDrawer(otp: otp) }
        }
        // The header's fade, mirrored behind the composer: bubbles dissolve over the 16pt above it
        // and are gone by the top of the field, instead of reading through the glass.
        .overlay(alignment: .bottom) {
            LinearGradient(stops: [(0.0, 0.0), (0.15, 0.2), (0.5, 0.5), (0.85, 0.8), (1.0, 1.0)].map {
                               .init(color: Color.ground.opacity($0.0), location: CGFloat($0.1) * 16 / (ui.bottomInset + 16)) },
                           startPoint: .top, endPoint: .bottom)
                .frame(height: ui.bottomInset + 16)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
        // Back to the newest message, once you've scrolled well away from it; with how many came in while you
        // were up there, and then to the first of those.
        .overlay(alignment: .bottomTrailing) {
            let unread = scroller.pinned ? 0 : scroller.unread?.count ?? 0
            if (scroller.farFromEnd || unread > 0) && !showingResults {
                Button { if unread > 0 { scroller.unreadTapped() } else { scroller.endTapped() } } label: {
                    HStack(spacing: 4) {
                        // Nods down when something new lands below you.
                        Image(systemName: "chevron.down")
                            // With a count, it grows with the number beside it at larger text sizes (16 pt at the default).
                            .font(.system(size: unread > 0 ? chevron : 16, weight: .semibold))
                            .symbolEffect(.bounce.down, value: still ? 0 : messages.count)
                        if unread > 0 {
                            Text(unread > 99 ? "99+" : "\(unread)")
                                .font(size: 15, weight: .semibold, relativeTo: .subheadline)
                                .monospacedDigit()
                                .contentTransition(.numericText(value: Double(unread)))
                        }
                    }
                    .padding(.horizontal, unread > 0 ? 12 : 0)
                    .frame(minWidth: 44, minHeight: 44)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                .tint(.primary)
                .accessibilityLabel(unread > 0 ? Text("^[\(unread) new message](inflect: true)") : Text("Scroll to bottom"))
                .accessibilityHint(unread > 0 ? String(localized: "Goes to the first one") : "")
                .padding(.trailing, 16)
                .padding(.bottom, ui.bottomInset + 12)
                .transition(still ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: scroller.farFromEnd)
        .animation(still ? .easeOut(duration: 0.2) : .snappy, value: scroller.pinned ? 0 : scroller.unread?.count ?? 0)
        // The contact card zooms out of the header's face (CardZoom, on the face below).
        // Something elsewhere put words in the composer (a memory's Correct): the card steps aside for them.
        .onChange(of: store.prefill) { _, words in if words != nil { showDetails = false } }
        // A door asked for one of the card's pages (the Arriving today widget's Packages): the card opens, and goes there.
        .onChange(of: store.openPage, initial: true) { _, page in if page != nil { showDetails = true } }
        // A person tapped in iPhone Search: the card opens on them.
        .onChange(of: store.openPerson, initial: true) { _, name in if name != nil { showDetails = true } }
        // A notification about a task: its page, over the thread.
        .sheet(item: Binding(get: { store.openTask.map { TaskRef(id: $0, title: "", state: nil) } }, set: { store.openTask = $0?.id })) { OwnTaskSheet(id: $0.id).environment(store) }
        .fullScreenCover(isPresented: webCall) { CallView() }
        .fullScreenCover(isPresented: Binding(get: { MediaViewer.shared.start != nil }, set: { if !$0 { MediaViewer.shared.start = nil } })) {
            MediaViewerView(store: store).presentationBackground(.clear)
        }
        .fullScreenCover(isPresented: $browserOpen) { BrowserFullScreen() }
        // On the thread, not on the bubble: hung there, it could wait for a bubble that had gone and come up on Otto's next turn.
        .alert("Couldn’t confirm Stop", isPresented: Binding(get: { store.stopUnconfirmed }, set: { store.stopUnconfirmed = $0 })) {
            Button("Try Again") { Task { await store.stopTurn() } }
            Button("OK", role: .cancel) {}
        } message: { Text("Your Mac didn’t answer, so Otto may still be working.") }
        .alert("Calling Otto", isPresented: Binding(get: { CallLauncher.shared.explain }, set: { CallLauncher.shared.explain = $0 })) {
            Button("OK", role: .cancel) {}
        } message: { Text("Add Otto’s phone number in details (tap Otto’s name).") }
    }

    /// Stop, for the header while it says what Otto is doing. Empty (so no menu at all) unless Otto is working
    /// and the Mac's hello said it can stop a turn.
    @ViewBuilder private var stopMenu: some View {
        if store.typing, store.backend.canStop {
            Button("Stop", systemImage: "stop.circle", role: .destructive) { Task { await store.stopTurn() } }
        }
    }

    @ViewBuilder private var threadList: some View {
        let messages = store.messages
        // Only the rows laid out, and only what they quote: a whole long thread copied on every message was a
        // hitch that grew with the thread.
        let window = windowStart(messages)..<messages.count
        let rows: [(offset: Int, element: Message)] = window.map { ($0, messages[$0]) }
        let quoted = Set(rows.compactMap(\.element.replyTo))
        let byWire = quoted.isEmpty ? [:] : Dictionary(messages.lazy.filter { quoted.contains($0.wireID) }.map { ($0.wireID, $0) },
                                                       uniquingKeysWith: { a, _ in a })
        let lastMine = self.lastMine, composing = store.composing
        // Only while there's a to-do list: what Otto is doing is in the header (`step`).
        let showTyping = bubble.visible(typing: store.typing && !store.typingTodos.isEmpty, composing: composing, newest: newestOtto, last: messages.last?.id,
                                        height: scroller.height(of: "typing"), dotsHeight: scroller.height(of: "composing"), fits: fits)
        // Under the message that was newest when it came up (at the end when that's gone from the window): replies
        // and the dots land below it, and it stays where it is.
        let typingAt = showTyping ? bubble.anchor.flatMap { id in rows.contains { $0.element.id == id } ? id : nil } : nil
        let typingLast = showTyping && (typingAt == nil || typingAt == messages.last?.id)
        // Pinned, rows grow on the scroller's own spring while it carries the end along on the same one, so whatever
        // grows at the bottom stays at the bottom. Reading up the thread, nothing animates: the row being read is
        // then held to the point.
        let follows = scroller.pinned
        let springy: Animation? = follows && !still ? ThreadScroller.follow : nil
        let _ = scroller.instant = burst || !store.animated
        ThreadScrollContainer(scroller: scroller, store: store, scrollEnabled: !swiping) {
            // Not lazy: rows materialised lazily went blank while UIKit animated the
            // thread's frame with the keyboard. A chat is short enough to lay out whole.
            VStack(spacing: 0) {
                ForEach(rows, id: \.element.id) { i, m in
                    let prev = i > 0 ? messages[i - 1] : nil
                    let next = i + 1 < messages.count ? messages[i + 1] : nil
                    let newBlock = prev.map { m.date.timeIntervalSince($0.date) > 3600 } ?? true
                    // Under Reduce Motion the rows don't animate, so these carry their own fade.
                    let fade: AnyTransition = still ? .opacity.animation(.easeOut(duration: 0.2)) : .opacity
                    if newBlock { Stamp(date: m.date).transition(fade) }
                    if let record = m.call {
                        CallLine(record: record, date: m.date, afterStamp: newBlock).id(m.id).threadRow(m.id.uuidString, scroller).transition(fade)
                    } else if m.from == .terminal {
                        TerminalLine(message: m, afterStamp: newBlock).id(m.id).threadRow(m.id.uuidString, scroller).transition(fade)
                    } else if case .done(let what)? = m.component?.kind {
                        DoneLine(what: what, time: m.date.formatted(date: .omitted, time: .shortened), afterStamp: newBlock)
                            .id(m.id).threadRow(m.id.uuidString, scroller).transition(fade)
                    } else {
                        let quote = m.replyTo.flatMap { byWire[$0] }
                        let runEnds = next?.from != m.from || next.map { $0.date.timeIntervalSince(m.date) > 3600 } ?? true
                        Row(message: m,
                            quote: quote, quoteGone: quote == nil && m.replyGone == true,
                            // A card or a job under Otto's bubble ends the run, as a draft card does: no tail mid-stack.
                            tail: runEnds && (m.from == .me || ((m.jobs ?? []).isEmpty && (m.card?.shown.isEmpty ?? true))),
                            // "Read" once the server says Otto has taken the message in; until then it may be sitting in the
                            // queue behind a long turn, which is "Delivered". Not guessed from a later message of Otto's:
                            // that can be a proactive one, or an answer to something else.
                            receipt: m.id == lastMine && m.pending != true && m.failed != true ? m.read == true : nil,
                            fresh: m.from == .me && m.pending == true && Date.now.timeIntervalSince(m.date) < 1,
                            grow: !still && bubble.morph?.id == m.id,
                            field: m.from == .me && m.pending == true ? ui.fieldWidth : 0,
                            lift: ui.height + (ui.focused ? 12 : 0),   // the bubble starts on the field (tuned against recordings)
                            highlighted: flashed == m.id, still: still,
                            onQuote: { if let quote { jump(to: quote.id) } },
                            // The thread holds still under a reply swipe (a finger on it, as far as ThreadScroller knows).
                            onSwiping: { swiping = $0 },
                            onTap: { store.tap($0, on: m.id) })
                            // Only the rows whose message or place changed run again when one lands.
                            .equatable()
                            .padding(.top, gap(stamped: newBlock || prev?.from == .terminal, sameAuthor: prev?.from == m.from,
                                               captioned: prev?.failed == true || prev?.pending == true))
                            .id(m.id)
                            .threadRow(m.id.uuidString, scroller)
                            .transition(.asymmetric(
                                // Yours morphs out of the field inside the row (see Row.fresh), so the row itself just appears.
                                insertion: m.from == .me
                                    ? .identity
                                    // Otto's grows out of the dots inside the row (see Row.grow), its bottom edge held
                                    // where theirs was while the thread makes room for it.
                                    : !still && bubble.morph?.id == m.id
                                        ? .modifier(active: HoldsBottom(height: bubble.morph?.from ?? 0, progress: 0),
                                                    identity: HoldsBottom(height: bubble.morph?.from ?? 0, progress: 1))
                                        // Without the dots before it (history): a fade, a little blurred.
                                        : still ? .opacity.animation(.easeOut(duration: 0.2))
                                        : .opacity.combined(with: .modifier(active: Blurred(radius: 4), identity: Blurred(radius: 0))),
                                removal: still ? .opacity.animation(.easeOut(duration: 0.2)) : .opacity))
                            // After the transition, so the lab reads where the row is laid out, not a fade's offset.
                            .labProbe(String(m.text.prefix(while: \.isNumber)), .top)
                            .labProbe(m.id == messages.last?.id && !typingLast && !composing ? "newest" : nil, .bottom)
                    }
                    if m.id == typingAt { typingRow(newest: typingLast && !composing) }
                }
                // Right over the orb: what Otto is doing in Chrome, while it does it.
                if let browser {
                    Button { browserOpen = true } label: { BrowserTileView(browser: browser) }
                        .buttonStyle(.press)
                        .accessibilityLabel(browser.tile.caption)
                        .accessibilityHint("Shows the page full screen")
                        .padding(.top, 10).id("browser")
                        .transition(.asymmetric(insertion: still ? .opacity : .scale(scale: 0.96, anchor: .bottomLeading).combined(with: .opacity),
                                                removal: .opacity))
                }
                // The page open in Otto's own browser, and the form for a login it needs (OwnBrowserViews.swift).
                OwnBrowserRows(own: store.own, scroller: scroller)
                if showTyping, typingAt == nil { typingRow(newest: !composing) }
                // Otto writing its message, under whatever it's working through. The message takes its place; with more
                // on the way it goes in above, and this row, the same one throughout, moves down on the spring the thread
                // rises on, so on screen the dots stay where they are.
                if composing {
                    // With the gap the message will have, so one a line long takes its place without moving the thread.
                    let last = messages.last
                    ComposingDots().padding(.top, gap(stamped: false, sameAuthor: last?.from == .otto,
                                                       captioned: last?.failed == true || last?.pending == true))
                        .id("composing")
                        .labProbe("newest", .bottom)
                        .threadRow("composing", scroller)
                        // Gone at once when the message takes its place (drawn there at the dots' size); otherwise a quick fade.
                        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.1))))
                }
            }
            .padding(.horizontal, 16)
            // Past the composer's 16pt fade, so the newest line ("Will send when back online", "Read") sits clear of it.
            .padding(.bottom, 18)
            // A finger on the thread (or one just opened): a height change lands at once, so the row held under it
            // stays exactly still. Asked when the change is made; before the animations below, so it wins.
            .transaction { if !scroller.springsRows { $0.animation = nil } }
            // A burst (a catch-up) lands in one step rather than sliding the whole thread by all of it.
            // A row going (Otto deleted it) fades and the rest close up. Under Reduce Motion the rows land in one step,
            // as the scroller does, and only the rows' own fades play (they carry their animation).
            .animation(follows && store.animated && !burst && !still ? ThreadScroller.follow : nil, value: messages.count)
            // Under Reduce Motion these heights change in one step; the rows' own fades still play.
            .animation(springy, value: showTyping)
            // The to-do bubble's helpers and a tapback's room above a bubble change heights too.
            .animation(springy, value: store.typingTodos)
            // The browser tile comes and goes; under Reduce Motion it still fades rather than pops.
            .animation(follows ? (still ? .easeOut(duration: 0.2) : ThreadScroller.follow) : nil, value: browser != nil)
            .animation(springy, value: rows.map(\.element.reaction))
            // A row whose height changes late (a link's card) grows on the thread's spring while it follows.
            .environment(\.threadScroller, scroller)
            // Tapping anywhere in the thread puts the keyboard away; buttons still win their own taps.
            .contentShape(.rect)
            .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        // Under the header and the composer: the scroller insets the rows itself. Not the sides (landscape).
        .ignoresSafeArea(.container, edges: .vertical)
        // After this update's other handlers have run, so they all still see a burst as one.
        .onChange(of: messages.count, initial: true) { _, n in
            if windowTop.flatMap({ id in store.messages.contains { $0.id == id } }) != true {
                windowTop = store.messages.isEmpty ? nil : store.messages[windowStart(store.messages)].id
            }
            Task { counted.rows = n }
        }
        .onChange(of: messages.last?.id, initial: true) { reportAppended() }
        .onChange(of: showTyping) { scroller.endChanged() }
        .onChange(of: newestOtto?.id, initial: true) { scroller.watch = newestOtto?.id.uuidString }
        // A notification tapped: to its message, once it's in the thread.
        .onChange(of: store.landOn, initial: true) { land() }
        .onChange(of: messages.count) { if store.landOn != nil { land() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in scroller.becameActive() }
        // Back at the newest: drop the pages read on the way up (the end stays put, so nothing on screen moves).
        .onChange(of: scroller.pinned) { if scroller.pinned { trim(over: 0) } }
        .onAppear {
            // And now and then while following, once a follow has landed, so a long session stays a page or so.
            scroller.onRest = { trim(over: 20) }
            scroller.onNearTop = pageUp
            scroller.onPullDown = openSearch
            scroller.keyboardUp = { [ui] in ui.raised }
            scroller.onLanded = { id in if let m = UUID(uuidString: id), m == lightUp { lightUp = nil; flash(m) } }
        }
        // They hold this view (and so the scroller itself): let go when the thread closes.
        .onDisappear { scroller.onNearTop = {}; scroller.onPullDown = {}; scroller.onLanded = { _ in }; scroller.onRest = {} }
        // Felt for a message sent from here (it starts out pending), not for one of yours that arrived from the
        // share sheet, the Mac or another device.
        .sensoryFeedback(.impact(weight: .light), trigger: lastMine, condition: sentFromHere)
        #if DEBUG
        // `-search <words>`: the thread searched for them, keyboard down (up with `-searchFocus`), for screenshots.
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-search"), i + 1 < args.count else { return }
            if args.contains("-searchFocus") { openSearch() } else { ui.searching = true }
            query = args[i + 1]
            // With `-searchJump`, then to the oldest match once the older history is in, as a tap would.
            guard args.contains("-searchJump") else { return }
            try? await Task.sleep(for: .seconds(3))
            if let first = hits.first { show(first) }
        }
        #endif
        #if DEBUG || SCROLLLAB
        .task { await ScrollLab.run(store, scroller) }
        #endif
    }

    /// The message a tapped notification was for. The newest one is just the end of the thread.
    private func land() {
        guard let w = store.landOn, let m = store.messages.last(where: { $0.wireID == w || $0.wireID == Message.wire(w) }) else { return }
        store.landOn = nil
        // What hides the thread but isn't a page over it (Doors closes those).
        if showingResults { closeSearch(animated: false) }
        todosOpen = false
        // Otto's newest message is the end of the thread: there, pinned, and lit up.
        if m.id == store.messages.last?.id { scroller.endTapped(); flash(m.id) } else { jump(to: m.id) }
    }

    /// Near the top of what's laid out: another page goes in above it, from the Mac once the phone holds no more.
    private func pageUp() {
        olderAgain?.cancel()
        let start = windowStart(store.messages)
        if start > 0 { windowTop = store.messages[max(0, start - Self.page)].id; return }
        Task {
            guard let went = await store.loadOlder() else {
                // No answer: asked for again after 2, 5 and then every 15 seconds, while the reader is still up here.
                let wait = [2, 5, 15][min(olderMisses, 2)]
                olderMisses += 1
                olderAgain?.cancel()
                olderAgain = Task {
                    try? await Task.sleep(for: .seconds(wait))
                    if !Task.isCancelled { scroller.nearTopAgain() }
                }
                return
            }
            olderMisses = 0
            guard went else { return }
            if scroller.pinned { scroller.trimming = true }   // back at the end by now: it stays where it is on screen
            windowTop = store.messages[max(0, windowStart(store.messages) - Self.page)].id
        }
    }

    /// Drops the laid-out rows above the newest page once there are more than `over` extra. Only while pinned: the
    /// scroller keeps the end exactly where it is on screen through it.
    private func trim(over extra: Int) {
        let messages = store.messages
        // At rest only: mid-follow (your send from far up) the rows still on screen would go.
        guard scroller.following, !scroller.springing, messages.count - windowStart(messages) > Self.page + extra else { return }
        scroller.trimming = true
        windowTop = messages[messages.count - Self.page].id
    }

    /// The to-do bubble as a row of the thread. `newest`: it's the thread's last row (for the lab's probe).
    private func typingRow(newest: Bool) -> some View {
        TodoBubble(todos: store.typingTodos, helpers: helpers).padding(.top, 10).id("typing")
            .labProbe(newest ? "newest" : nil, .bottom)
            .threadRow("typing", scroller)
            // Out quickly when Otto stops: a slower fade would drift with the thread as it closes up.
            .transition(still ? .opacity : .asymmetric(insertion: .scale(scale: 0.5, anchor: .bottomLeading).combined(with: .opacity),
                                                       removal: .opacity.animation(.easeOut(duration: 0.15))))
    }

    /// Whether Otto's answer `m` fits under your message on screen, so it grows out of the dots with the thread
    /// following it (ThinkingBubble); taller, the thread stops with your message at the top (ThreadScroller.parkGoal)
    /// and it fades in. Guessed from its words, since it isn't laid out yet, on the long side (a wide glyph, from CJK
    /// to emoji, as a whole em; a fifth to spare), so a guess that's off only ever fades in one that would have fit.
    /// Anything with a picture or a card isn't guessed: it fades.
    private func fits(_ m: Message) -> Bool {
        // Not a reply with pills under it, a quote over it, a picture or a card, or one starting a new block under a
        // day divider: their bubble doesn't start where the dots were. They fade in.
        guard m.files == nil, m.buttons.isEmpty, m.replyTo == nil, m.draft == nil, Thumbs.image(for: m) == nil, Row.previewURL(m) == nil,
              let prev = store.messages.dropLast().last, m.date.timeIntervalSince(prev.date) <= 3600 else { return false }
        let body = UIFont.preferredFont(forTextStyle: .body)
        let room = UIScreen.main.bounds.width - 32 - Bubble.inset - 2 * Bubble.h
        let lines = m.words.split(separator: "\n", omittingEmptySubsequences: false).reduce(m.isSaid ? Drawn.of(m.text).extraLines : 0) { n, line in
            let width = line.reduce(0) { $0 + ($1.isASCII ? 0.6 : 1.05) * body.pointSize }
            return n + max(1, Int((width / room).rounded(.up)))
        }
        let mine = lastMine.flatMap { scroller.height(of: $0.uuidString) } ?? 0
        let dots = store.composing ? scroller.height(of: "composing") ?? 0 : 0   // they stay under it: another follows
        return (CGFloat(lines) * body.lineHeight + 2 * Bubble.v + 10) * 1.2 + mine + dots <= scroller.visibleHeight - 16
    }

    /// New rows at the end of the thread, told to ThreadScroller: yours sent from here go to the end from anywhere.
    private func reportAppended() {
        let ms = store.messages
        let from = counted.last.flatMap { id in ms.lastIndex { $0.id == id } }.map { $0 + 1 } ?? ms.count
        counted.last = ms.last?.id
        guard from < ms.count else { return }
        let rows = ms[from...].map { m in
            ThreadScroll.Row(id: m.id.uuidString, mine: m.from == .me,
                             sentHere: m.from == .me && m.pending == true && Date.now.timeIntervalSince(m.date) < 1)
        }
        if let sent = rows.last(where: \.sentHere) { counted.asked = UUID(uuidString: sent.id) }
        // Your message sent from here, when only Otto's follow it: a long answer stops with it at the top.
        let answered = counted.asked.flatMap { a in ms.lastIndex { $0.from == .me }.flatMap { ms[$0].id == a && $0 < from ? a.uuidString : nil } }
        scroller.appended(rows, answering: answered, answer: ms[from...].first { $0.from == .otto }?.id.uuidString)
    }

    static func sideStoreInstall(_ ipa: String) -> URL? {
        var c = URLComponents()
        c.scheme = "sidestore"; c.host = "install"
        c.queryItems = [URLQueryItem(name: "url", value: ipa)]
        return c.url
    }

    /// Otto's header, and under it a live call or the flight-day card.
    private var ottoTop: some View {
        VStack(spacing: 8) {
            header
            if ui.searching {
                SearchBar(query: $query, focused: $searchFocused, close: { closeSearch() })
                    .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if !ui.searching, let latest = store.pins.last {
                PinnedStrip(pin: latest, count: store.pins.count, local: store.messages.first { $0.wireID == latest.id },
                            open: { openPin(latest) }, list: { pinSheet = .all }, unpin: { store.unpin(latest.id) })
                    .padding(.bottom, 6)   // clear of the thread, as the header is
                    .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if let live = calls.live {
                CallBanner(call: live) { openCall = live }
                    .padding(.bottom, 6)
                    .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if let card = gate.visible() {
                GateBanner(card: card) { gate.open = true }
                    .padding(.bottom, 6)
                    .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(still ? .easeOut(duration: 0.2) : .snappy, value: calls.live?.id)
        .animation(still ? .easeOut(duration: 0.2) : .snappy, value: gate.card?.key)
        .animation(still ? .easeOut(duration: 0.2) : .snappy, value: store.pins.isEmpty)
        // The thread fades out under the bar, as in Messages: the soft scroll edge alone blurs only up by the
        // status bar, so bubbles read sharp behind the face and the banners. Solid behind the bar's buttons, the face
        // and the two lines under it, then a fade that starts 3pt up, under the second line, and is gone 25pt
        // below the bar, eased at both ends so a line of the thread dissolves into the bar instead of being cut.
        // (A material under the fade, to blur the letters as they go, was tried: on black it shows as a grey band.)
        // A pull down on the bar's empty space opens search too: the top of a long thread is a long way up.
        // Behind the buttons, so they keep their own touches.
        // Where the bar ends is where the thread's first row starts (it scrolls on up under the bar).
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { [scroller] in scroller.setTop($0) }
        .background {
            ZStack {
                VStack(spacing: 0) {
                    Color.ground
                    LinearGradient(stops: [(1.0, 0.0), (0.97, 0.12), (0.85, 0.28), (0.6, 0.45), (0.32, 0.62), (0.1, 0.82), (0.0, 1.0)].map { .init(color: Color.ground.opacity($0.0), location: $0.1) },
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                }
                .padding(.bottom, -25)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                Color.clear.contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height > 50 { openSearch() } })
            }
        }
    }

    /// The face and name give a little under the finger before the card opens (Press).
    private var title: some View {
        Button { showDetails = true } label: {
            HeaderTitle(status: offline, step: step, next: { [brief = store.brief] in NextUp.line(brief, at: $0) }) {
                OttoAvatar(size: 64, listening: listening, hops: hops, joys: joys, fails: fails, roomAbove: false, look: ottoLook).launchSeat().background(cardZoom)
            }
        }
        .buttonStyle(.press)
        .liftedTitle()
    }

    /// The contact card, zoomed out of the face it sits behind, wearing the face the header shows.
    private var cardZoom: CardZoom {
        CardZoom(open: showDetails, look: ottoLook, store: store, act: { afterCard = $0; showDetails = false }) { on in
            // Out quickly as the card's face comes in over it; back in under the closing card, arriving as its face lands.
            withAnimation(on ? .easeIn(duration: 0.3) : .easeOut(duration: 0.12)) { cardUp = !on }
        } closed: {
            cardUp = false
            showDetails = false
            guard let next = afterCard else { return }
            afterCard = nil
            // The card is still on its way out of UIKit's hands in here, and nothing could come up yet.
            DispatchQueue.main.async {
                switch next {
                case .call: CallLauncher.shared.start()
                case .talk: TalkLauncher.shared.open = true
                case .search: openSearch()
                }
            }
        }
    }

    /// What Otto is doing, in a few words, in the name's place while it works: the server's short
    /// form of the step, or the step itself cut to the line.
    private var step: String? {
        guard store.typing else { return nil }
        if !store.connected { return String(localized: "Reconnecting…") }
        if store.stopping { return String(localized: "Stopping…") }
        return store.ottoShort ?? store.ottoStatus
    }

    /// Said under the name once the Mac has been out of reach a few seconds: the sleeping face alone
    /// reads as resting, and says nothing to VoiceOver. Tapping it opens the card with the server's fields.
    private var offline: String? { unreachable ? (store.noNetwork ? String(localized: "You’re offline") : String(localized: "Can’t reach your Mac")) : nil }

    private var ottoLook: FaceLook { .otto.with(store.ottoFace) }

    /// You're talking to Otto: a voice note recording, a talk or a call open. A resting face listens.
    private var listening: Bool { ui.recording || TalkLauncher.shared.open || CallLauncher.shared.open }

    /// A pick from the phone button's menu: opens it now, and is what a tap opens from then on.
    private func pickPhone(_ pick: String) {
        phoneHint = false
        phonePick = pick
        if pick == "talk" { TalkLauncher.shared.open = true } else { CallLauncher.shared.start() }
    }

    private var header: some View {
        ZStack(alignment: Alignment(horizontal: .center, vertical: .headerRow)) {
            HStack(spacing: 8) {
                // The whole conversation, searched: a pull down past the top of the thread opens it too.
                Button(action: openSearch) {
                    Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .tint(.primary)
                .accessibilityLabel("Search messages")
                if let u = store.update, let link = Self.sideStoreInstall(u.ipa) {
                    UpdateButton(link: link)
                }
                Spacer()
                // In the bar, which is always there: the pill coming, going, counting or opening moves nothing.
                if !todos.isEmpty {
                    TodoPill(items: todos, open: $todosOpen, room: todoRoom)
                        .transition(.opacity)
                }
                // A tap opens whichever of Call Otto and Talk was last picked from the menu a hold brings up.
                let talk = phonePick == "talk"
                Button { if talk { TalkLauncher.shared.open = true } else { CallLauncher.shared.start() } } label: {
                    Image(systemName: talk ? "waveform" : "phone").font(.system(size: 18, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .tint(.primary)
                .accessibilityLabel(talk ? "Talk with Otto" : "Call Otto")
                .contextMenu {
                    Button("Call Otto", systemImage: "phone") { pickPhone("call") }
                    Button("Talk", systemImage: "waveform") { pickPhone("talk") }
                }
                .accessibilityActions {
                    Button("Call Otto") { pickPhone("call") }
                    Button("Talk") { pickPhone("talk") }
                }
                .popover(isPresented: $phoneHint, arrowEdge: .top) {
                    Label("Hold for Call Otto or Talk", systemImage: "hand.tap")
                        .font(size: 14, weight: .medium, relativeTo: .subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .presentationCompactAdaptation(.popover)
                }
                .task {
                    var due = Date.now.timeIntervalSince1970 - phoneHintAt > 60 * 86_400
                    #if DEBUG
                    if CommandLine.arguments.contains("-phoneHint") { due = true }
                    #endif
                    guard due else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !TalkLauncher.shared.open else { return }   // under talk, it would take talk down
                    phoneHintAt = Date.now.timeIntervalSince1970
                    phoneHint = true
                    try? await Task.sleep(for: .seconds(6))
                    phoneHint = false
                }
            }
            // Over the title, whose name runs up to 240pt wide: under it, the to-do pill's taps opened the card.
            // The row's empty middle takes no touches, so the face and name still do.
            .zIndex(1)
            // Hidden while the contact card is up, so the header's face doesn't show through its glass as a
            // second, blurred Otto; it's back under the card as it closes, for the card's face to land on.
            // Hidden under an approval sheet too: its top and badge poked over the sheet's edge.
            title.tint(.primary).opacity(cardUp || ApprovalPresenter.shared.covering ? 0 : 1)
                // The pull-downs' way in for VoiceOver and Full Keyboard Access.
                .accessibilityAction(named: "Search messages", openSearch)
                // Touch and hold what Otto is doing to stop it: only with a Mac that can (its hello says so).
                .contextMenu { stopMenu }
                .accessibilityActions { stopMenu }
                // Said once, the first time Otto works on a Mac that can be stopped: a menu behind a
                // hold is otherwise found by nobody (the phone button's hint, for the header).
                .popover(isPresented: $stopHint, arrowEdge: .top) {
                    Label("Hold to stop Otto", systemImage: "stop.circle")
                        .font(size: 14, weight: .medium, relativeTo: .subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .presentationCompactAdaptation(.popover)
                }
                .task(id: store.typing) {
                    guard store.typing, store.backend.canStop, !stopHintShown else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    // Not under talk: a popover from the thread takes talk's full-screen cover down with it.
                    guard !TalkLauncher.shared.open else { return }
                    stopHintShown = true; stopHint = true
                    try? await Task.sleep(for: .seconds(5))
                    stopHint = false
                }
                // VoiceOver hears each new step once, behind anything it's already saying (a reply read out wins).
                .onChange(of: step) { _, s in
                    guard let s, UIAccessibility.isVoiceOverRunning else { return }
                    var a = AttributedString(s)
                    a.accessibilitySpeechAnnouncementPriority = .low
                    AccessibilityNotification.Announcement(a).post()
                }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .animation(still ? nil : .easeOut(duration: 0.2), value: todos.isEmpty)
        // Typing in the box, or the list going (Otto at work, the last one done), closes it.
        .onChange(of: ui.focused) { if ui.focused { todosOpen = false } }
        .onChange(of: todos.isEmpty) { if todos.isEmpty { todosOpen = false } }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-todosOpen") else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !TalkLauncher.shared.open { todosOpen = true }   // a popover takes talk's cover down
        }
        #if DEBUG || SCROLLLAB
        .onChange(of: store.demoTodosOpen) { todosOpen = store.demoTodosOpen }
        #endif
        // Bar text grows only so far, as in Messages' own bar: past this, a name would run into the buttons.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

}


/// The text box, mic and + menu. Hosted on its own and pinned to the keyboard by KeyboardDock.
/// Photos (camera, library, or pasted into the box) wait in the box as attachments
/// until you send, like Messages.
struct Composer: View {
    @Environment(OttoStore.self) private var store
    /// Reduce Motion: the buttons cross-fade instead of scaling in.
    @Environment(\.accessibilityReduceMotion) private var still
    let ui: ComposerUI
    @State private var draft = ""
    @State private var focused = false
    private var raised: Bool { focused || ui.cardField }
    @State private var attachments: [Attachment] = []
    static let draftKey = "otto.draft.app"
    @State private var showCamera = false
    @State private var pickingPDF = false
    /// A PDF that couldn't be read (locked, or not one): said once, in an alert.
    @State private var unreadablePDF = false
    /// A PDF just attached had more pages than go along: said in an alert, with how many did.
    @State private var cutPDF: (shown: Int, total: Int)?
    /// What was in the box when words were put there from elsewhere (a memory's Correct): back once those are sent or cleared.
    @State private var setAside: String?
    @State private var showLibrary = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var recorder = VoiceRecorder()
    /// The finger holding a recording, and whether it's on the ✕.
    @State private var finger = HeldFinger()
    /// Otto's helpers still at it after the reply: the capsule over the box.
    private var helpers: [Helper] { recorder.started == nil ? store.helpers : [] }
    /// Otto at work on a to-do list: its bubble has the helpers, so the capsule steps out of the composer, room and
    /// all (kept unseen, its room was an empty band under the bubble). A reply clears the list until Otto next updates
    /// it, so it waits `grace` for it before coming back (`atWork`): out and back with every reply, it bobbed the
    /// composer and the thread with it. Otto done: back at once. Without a list it stays, and takes taps.
    /// (Your open to-dos are in the header (TodoPill), where coming and going moves nothing.)
    private var working: Bool { store.typing && !store.typingTodos.isEmpty }
    @State private var atWork = false
    private static let grace: Duration = .seconds(3)
    private var capsule: Bool { Helper.summary(helpers) != nil }
    @State private var helpersOpen = false
    /// An approval put off with Later. It needs you, so it takes the helpers' place until it's answered.
    private var waiting: ApprovalRequest? { recorder.started == nil ? store.waitingApproval : nil }
    /// One the Mac let lapse before an answer: said once, in the same place, until tapped away.
    private var lapsed: ApprovalRequest? { recorder.started == nil ? store.lapsedApproval : nil }

    /// `image` is nil while it's still coming (from iCloud, or being drawn): Send waits for it.
    struct Attachment: Identifiable { let id = UUID(); var image: UIImage? }
    /// Pictures that couldn't be had, said rather than left out without a word.
    @State private var lost = 0
    @State private var noCamera = false

    /// A long press on the field while it's down (or VoiceOver's "Record voice note", with no finger on it): the voice
    /// button's own start, then the same bar with send and cancel (and its one haptic). The draft, a reply and photos wait
    /// under it. Not over a talk, a call or the keyboard's dictation: each has the microphone.
    /// Letting go sends the note, as Send would, or drops it: on the ✕, or almost at once (record).
    private func holdToRecord(finger: Bool) -> (() -> Void)? {
        guard !TalkLauncher.shared.open, !TalkSession.active, !CallManager.active, !Dictation.active, !VoiceRecorder.active else { return nil }
        return record(held: finger)
    }

    /// Starts a note, for a finger on the field or on the microphone, and gives back what letting go of it does.
    private func record(held: Bool) -> (() -> Void)? {
        recorder.start(store.backend, held: held)
        guard let began = recorder.started else { return nil }
        return {
            guard recorder.started == began else { return }   // over already: another finger's Send or cancel, or the microphone failed
            if finger.onX || recorder.seconds < VoiceRecorder.shortestHold { cancelVoice() } else { sendVoice() }
        }
    }

    private func cancelVoice() { withAnimation(still ? nil : SpokenWords.grow) { recorder.cancel() } }

    private func sendVoice() {
        let reply = store.takeReply()
        guard let note = withAnimation(still ? nil : SpokenWords.grow, { recorder.stop() }) else { return }
        Task { if let url = await note.finish() { store.sendVoice(url, replyTo: reply) } }
    }

    /// The field turning into the recording's and back: what was there is gone before what comes in shows over it.
    private static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.05)),
                                                       removal: .opacity.animation(.easeOut(duration: 0.06)))

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }
    /// A picture is still on its way into the strip.
    private var loading: Bool { attachments.contains { $0.image == nil } }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
        VStack(alignment: .leading, spacing: 8) {
        if let waiting {
            ApprovalPill(request: waiting, waiting: store.approvals.count { store.hiddenApprovals.contains($0.id) }) { store.reopenApproval(waiting.id) }.transition(.opacity)
        } else if let lapsed {
            ApprovalPill(request: lapsed, lapsed: true) { store.lapsedApproval = nil }.transition(.opacity)
        } else if !atWork, capsule {
            HelperCapsule(helpers: helpers) { helpersOpen = true }.transition(.opacity)
        }
        // One capsule for all of it: the plus, the words, and at the end the microphone or Send.
        VStack(alignment: .leading, spacing: 0) {
            if let m = replying, recorder.started == nil { replyBar(m) }
            if !attachments.isEmpty && recorder.started == nil { strip }
            HStack(alignment: .bottom, spacing: 0) {
                ZStack {
                    if recorder.started != nil {
                        Button(action: cancelVoice) { PlusGlyph(turned: true, armed: finger.onX) }
                            .accessibilityLabel("Cancel recording")
                            .transition(still ? .opacity : PlusGlyph.turn(-45))
                    } else {
                        Menu {
                            Button("Camera", systemImage: "camera") { Task { await openCamera() } }
                                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))   // none (a restriction, the simulator): UIKit raises on presenting it
                            Button("PDF", systemImage: "doc") { pickingPDF = true }
                            Button("Photos", systemImage: "photo.on.rectangle") { showLibrary = true }
                        } label: { PlusGlyph() }
                        .accessibilityLabel("Add photo")
                        .transition(still ? .opacity : PlusGlyph.turn(45))
                    }
                }
                .tint(.primary)
                .background { HeldFinger.Spot(finger: finger) }
                let recording = recorder.started != nil
                ZStack(alignment: .bottomLeading) {
                    // Under the recording it stays, unseen: a finger holding it is still on it, and letting go is what sends.
                    // Taken away, its press went with it. (Not quite 0, which SwiftUI needn't draw at all; UIKit gives no
                    // touch to a view this faint.)
                    ComposerTextView(text: $draft, focused: $focused, placeholder: "Message", onHold: holdToRecord, finger: finger) { images in
                        Task { await attach(images.count) { await images[$0].shrunk() } }
                    }
                    .opacity(recording ? 0.001 : 1)
                    // What was there is gone before what comes in shows over it (swap).
                    .animation(recording ? .easeOut(duration: 0.06) : .easeOut(duration: 0.14).delay(0.05), value: recording)
                    .accessibilityHidden(recording)
                    // One line centred in the bar whatever sits beside it: without this the bottom-aligned
                    // row centred it only while empty, and the send button dropped the text 1pt on the first letter.
                    .frame(minHeight: ComposerUI.bar)
                    .frame(height: recording ? ComposerUI.bar : nil)
                    if recording {
                        RecordingField(recorder: recorder, dropping: finger.onX, resized: ui.relayout, send: sendVoice)
                            .transition(Self.swap)
                    }
                }
                if !canSend {
                    MicButton(recorder: recorder, backend: store.backend, finger: finger, hold: { record(held: true) }, cancel: cancelVoice)
                        // Under the recording it stays too, for the same finger: unseen, below the bar's own Send, and taking
                        // no room from it.
                        .scaleEffect(recording && !still ? 0.6 : 1).opacity(recording ? 0.001 : 1)
                        .animation(still ? .easeOut(duration: 0.15) : .snappy(duration: 0.22), value: recording)
                        .accessibilityHidden(recording)
                        .frame(width: recording ? 0 : MicButton.width, alignment: .trailing)
                        .zIndex(-1)
                        .transition(still ? .opacity.animation(.easeOut(duration: 0.15)) : .scale(scale: 0.6).combined(with: .opacity))
                } else if !recording {
                    Button(action: send) { SendArrow() }
                        .buttonStyle(.press)
                        .disabled(loading).opacity(loading ? 0.4 : 1)   // a picture is still coming: it would be left out
                        .padding(SendArrow.margin)   // all round: the bar's height, so one line centres it rather than the field
                        .accessibilityLabel("Send")
                        .transition(still ? .opacity.animation(.easeOut(duration: 0.15)) : .scale(scale: 0.6).combined(with: .opacity))
                }
            }
        }
        // Reduce Motion: the field takes its new shape at once, and only the button fades (its transition has its own clock).
        .animation(still ? nil : .snappy(duration: 0.22), value: canSend)
        .animation(still ? nil : .snappy(duration: 0.22), value: recorder.started != nil)
        .frame(minHeight: ComposerUI.bar)
        // Grey words over the glow at its brightest were under 3:1: behind them the bar is nearly plain.
        .background { Color.ground.opacity(recorder.words?.begun == true ? 0.75 : 0) }
        .clipShape(.rect(cornerRadius: ComposerUI.bar / 2, style: .continuous))   // words on their way out of a field already smaller than them
        .glassEffect(.regular, in: .rect(cornerRadius: ComposerUI.bar / 2, style: .continuous))
        // A sent bubble starts this wide (Row's FieldWide).
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ui.fieldWidth = $0 }
        }
        .animation(still ? nil : .snappy(duration: 0.22), value: capsule)
        .animation(still ? nil : .snappy(duration: 0.22), value: atWork)
        }
        // Nearer the edges while the keyboard is up; a little further in under it, clear of the display's own corners.
        .padding(.horizontal, raised ? 12 : 20)
        // Measured off Messages: 16pt from the field to the keyboard, 28pt to the screen edge without it.
        // The dock stops at the home indicator (34pt), so without the keyboard the bar sinks 10pt past it: 22 down
        // from its 12 above the keyboard. The 12 stays either way, so the composer is as tall with the keyboard as
        // without: a height that changed with it was re-measured over 0.2 s while this moved on the keyboard's
        // curve, and the hosting controller, centring its root, drew the bar 6pt lower meanwhile.
        .padding(.bottom, 12)
        .offset(y: raised ? 0 : 22)
        // On the keyboard's own curve: it moves with the keyboard, and .snappy's bounce beside it showed.
        .animation(ComposerUI.keyboard, value: raised)
        .padding(.top, 6)   // this 6 and the offset's 22: the empty strip KeyboardDock.loadView passes to the thread (keyboard down)
        .padding(.bottom, 4)
        // Folded away, not removed, while the thread is searched: a draft stays as it was. Not clipped:
        // the offset above sinks the bar 10pt past its frame with the keyboard down, and opacity hides it here.
        .frame(height: ui.searching ? 0 : nil, alignment: .top)
        .opacity(ui.searching ? 0 : 1)
        .allowsHitTesting(!ui.searching)
        .accessibilityHidden(ui.searching)
        .onChange(of: ui.searching) { ui.relayout() }
        // Re-measured: the bar's bottom padding changes with focus, and a stale height left the thread resting 12pt high.
        .onChange(of: focused) { ui.focused = focused; ui.relayout() }
        .onChange(of: ui.cardField) { ui.relayout() }
        .task(id: working) {
            if working { atWork = true; return }
            if store.typing { try? await Task.sleep(for: Self.grace) }
            if !Task.isCancelled { atWork = false }
        }
        .onChange(of: store.typing) { if !store.typing { atWork = false } }
        .onChange(of: atWork) { ui.relayout() }
        .onChange(of: capsule) { ui.relayout() }
        // On the composer, not the capsule: the capsule goes when the last one finishes.
        .sheet(isPresented: $helpersOpen) { HelperSheet() }
        .onChange(of: draft) { ui.relayout() }
        #if DEBUG || SCROLLLAB
        .onChange(of: store.demoDraft) { if let d = store.demoDraft { draft = d } }
        .onChange(of: store.demoFocus) { focused = store.demoFocus }
        .onChange(of: store.demoSend) { send() }
        #endif
        .onChange(of: attachments.count) { ui.relayout() }
        .onChange(of: recorder.started != nil) {
            ui.recording = recorder.started != nil
            if ui.recording { focused = false }   // the keyboard goes down for a note
            ui.relayout()
        }
        .onAppear { [recorder] in ui.level = { recorder.level() } }
        .onChange(of: store.replyingTo) { if store.replyingTo != nil { focused = true }; ui.relayout() }
        // Unsent words survive the app being closed or killed: kept as they're typed, gone
        // once sent or cleared. ponytail: the words only; photos waiting in the strip aren't kept.
        .onAppear { if draft.isEmpty, let kept = UserDefaults.standard.string(forKey: Self.draftKey) { draft = kept } }
        .onChange(of: draft) {
            if draft.isEmpty, let own = setAside { setAside = nil; draft = own; return }   // the prefilled words went: yours come back
            // While yours are set aside they stay the saved draft: a relaunch brings back what you wrote, not the prefill.
            // Nor with pictures or a PDF attached: those can't be kept, and their caption alone ("Ticket.pdf, 2 pages") would come back as a lie.
            if setAside == nil, attachments.isEmpty { UserDefaults.standard.set(draft.isEmpty ? nil : draft, forKey: Self.draftKey) }
        }
        #if DEBUG
        // Layout checks without a keyboard or a server: `-growDraft` types, `-seedDraft`
        // fills the box, `-seedAttachments` adds two photos, `-keyboardDemo` loops focus,
        // `-recordDemo` starts a voice note.
        .task {
            let args = ProcessInfo.processInfo.arguments
            // The seeds land once the thread has settled at the bottom, as typing would, so the
            // composer growing keeps the newest bubble in view the way it does for real.
            if args.contains("-seedAttachments") || args.contains("-seedDraft") { try? await Task.sleep(for: .seconds(1)) }
            if args.contains("-seedAttachments") {
                attachments = [UIColor.systemOrange, .systemTeal].map { c in
                    Attachment(image: UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { ctx in c.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200)) })
                }
            }
            if args.contains("-growDraft") {
                for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(120)); draft += "typing more words " }
            }
            if args.contains("-recordDemo") { recorder.start(store.backend) }
            // `-kbdDemo <text>`: the Otto keyboard's screenshots. Focuses the box with <text> in it;
            // a leading "#kbd …" line drives the keyboard's DEBUG preview (OttoKeyboard/Preview.swift).
            if let i = args.firstIndex(of: "-kbdDemo"), i + 1 < args.count { draft = args[i + 1]; focused = true }
            if args.contains("-seedDraft") {
                draft = String(repeating: "a long draft that should make the box grow. ", count: 5)
            }
            guard args.contains("-keyboardDemo") else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2)); focused = true
                try? await Task.sleep(for: .seconds(2)); focused = false
            }
        }
        #endif
        .sensoryFeedback(trigger: recorder.started != nil) { _, on in on ? nil : .impact(weight: .medium) }   // its start is felt from the recorder
        .micProblem(recorder)
        .modifier(AttachProblems(lost: $lost, noCamera: $noCamera))
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in withAnimation(.snappy) { attachments.append(Attachment(image: img)) } }.ignoresSafeArea()
        }
        // A PDF goes as its pages, drawn (PDFPages): they land in the strip like photos, with its name in the box.
        .fileImporter(isPresented: $pickingPDF, allowedContentTypes: [.pdf]) { result in
            guard let url = try? result.get() else { return }
            Task { await attachPDF(url) }
        }
        .alert("Only the first \(cutPDF?.shown ?? 0) of \(cutPDF?.total ?? 0) pages are attached",
               isPresented: Binding(get: { cutPDF != nil }, set: { if !$0 { cutPDF = nil } })) { Button("OK") {} } message: {
            Text("A PDF goes to Otto as pictures of its pages, eight at most. For the rest, send them as another PDF, or ask Otto to open the file on your Mac.")
        }
        .alert("Couldn’t read that PDF", isPresented: $unreadablePDF) { Button("OK") {} } message: {
            Text("It may be locked with a password. Unlock it, or send screenshots of the pages.")
        }
        // Words put in the box from elsewhere in the app (a memory's Correct): there to finish and send.
        .onChange(of: store.prefill, initial: true) { _, words in
            guard let words else { return }
            store.prefill = nil
            // What was already in the box isn't lost to it: set aside, and back once these words are sent or cleared.
            if !draft.isEmpty, setAside == nil { setAside = draft }
            draft = words; focused = true
        }
        .photosPicker(isPresented: $showLibrary, selection: $picked, maxSelectionCount: 10, matching: .images)
        .onChange(of: picked) {
            let items = picked
            guard !items.isEmpty else { return }
            picked = []
            Task {
                await attach(items.count) { i in
                    guard let data = try? await items[i].loadTransferable(type: Data.self) else { return nil }
                    return await Task.detached { UIImage.downsampled(data) }.value
                }
            }
        }
    }

    /// A place in the strip for each at once, filled as they come: at the size they're sent, never whole.
    private func attach(_ count: Int, _ load: (Int) async -> UIImage?) async {
        let places = (0..<count).map { _ in Attachment() }
        withAnimation(still ? nil : .snappy) { attachments += places }
        var missed = 0
        for (i, place) in places.enumerated() where attachments.contains(where: { $0.id == place.id }) {
            let image = await load(i)
            guard let at = attachments.firstIndex(where: { $0.id == place.id }) else { continue }   // taken out meanwhile
            if image == nil { missed += 1 }
            withAnimation(still ? nil : .snappy) { if let image { attachments[at].image = image } else { attachments.remove(at: at) } }
        }
        if missed > 0 { lost = missed }
    }

    /// Read and drawn off the main thread: one still in iCloud downloads first.
    private func attachPDF(_ url: URL) async {
        let place = Attachment()
        withAnimation(still ? nil : .snappy) { attachments.append(place) }
        let read = await Task.detached { () -> (pages: [UIImage], total: Int)? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return (try? Data(contentsOf: url)).map { PDFPages.images($0) }
        }.value
        guard let at = attachments.firstIndex(where: { $0.id == place.id }) else { return }   // taken out meanwhile
        withAnimation(still ? nil : .snappy) { attachments.replaceSubrange(at...at, with: (read?.pages ?? []).map { Attachment(image: $0) }) }
        guard let read, !read.pages.isEmpty else { unreadablePDF = true; return }
        // Its name and page count go along as words. Cut to its first pages, that is always said: on a line
        // of its own under words already in the box, and in an alert, since Otto won't see the rest.
        let caption = PDFPages.caption(url.lastPathComponent, shown: read.pages.count, total: read.total)
        if draft.isEmpty { draft = caption } else if read.pages.count < read.total { draft += "\n" + caption }
        if read.pages.count < read.total { cutPDF = (read.pages.count, read.total) }
    }

    /// Without the permission the camera opens black, and its shutter waits for a photo that never comes.
    private func openCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: noCamera = true
        case .notDetermined: if await AVCaptureDevice.requestAccess(for: .video) { showCamera = true }
        default: showCamera = true
        }
    }

    private var replying: Message? { store.replyingTo.flatMap { id in store.messages.first { $0.id == id } } }

    /// What a swipe picked to answer, with an ✕ to drop it.
    private func replyBar(_ m: Message) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(m.from == .me ? "Replying to yourself" : "Replying to Otto").font(size: 13, weight: .semibold, relativeTo: .footnote)
                Text(Row.summary(m))
                    .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { withAnimation(.snappy) { store.replyingTo = nil } } label: {
                Image(systemName: "xmark.circle.fill").font(size: 18, relativeTo: .body).foregroundStyle(.secondary)
                    // A 44pt-wide target without growing the bar; not so tall it takes taps meant for the field below.
                    .padding(.horizontal, 13).padding(.vertical, 6).contentShape(.rect).padding(.horizontal, -13).padding(.vertical, -6)
            }
            .accessibilityLabel("Cancel reply")
        }
        .accessibilityElement(children: .contain)
        .padding(.leading, 18).padding(.trailing, 14).padding(.top, 12)
        .transition(.opacity)
    }

    /// Thumbnails waiting to go, each with an ✕ to take it back out.
    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    Group {
                        if let image = a.image { Image(uiImage: image).resizable().scaledToFill() }
                        else { Color.raised.overlay { ProgressView() }.accessibilityElement().accessibilityLabel("Loading photo") }
                    }
                        .frame(width: 72, height: 72)
                        .clipShape(.rect(cornerRadius: 16, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button { withAnimation(still ? nil : .snappy) { attachments.removeAll { $0.id == a.id } } } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.black.opacity(0.6))
                                    .font(.system(size: 20))
                                    .padding(3)
                                    // The thumbnail's top-right 44pt is the target; the glyph stays in its corner.
                                    .frame(width: 44, height: 44, alignment: .topTrailing).contentShape(.rect)
                            }
                            .accessibilityLabel("Remove photo")
                        }
                        .transition(still ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 10).padding(.top, 10)   // 26 less 10: concentric with the bar
        }
    }

    /// Photos go first, each its own bubble; the text rides on the last one as its caption.
    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading else { return }
        let photos = attachments.compactMap(\.image)
        guard !text.isEmpty || !photos.isEmpty else { return }
        // A reply goes with the first photo; the text rides on the last as its caption.
        let reply = photos.isEmpty ? nil : store.takeReply()
        for (i, a) in photos.enumerated() {
            store.sendPhoto(a, caption: i == photos.count - 1 ? text : "", replyTo: i == 0 ? reply : nil)
        }
        if photos.isEmpty { store.send(text) }
        withAnimation(still ? nil : .snappy) { attachments = [] }
        // Empty at once, its placeholder back: the message is already a bubble on the field (Row's SendMorph).
        draft = ""
    }
}

/// UITextView rather than TextField, for one thing: pasting an image. It lands in the
/// composer as an attachment instead of being refused.
struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    /// A long press while the field is down, or VoiceOver's action, with no `finger` to let go; nil where there
    /// are no voice notes. What it gives back runs when the finger lets go. Focused, a long press stays the system's.
    var onHold: ((_ finger: Bool) -> (() -> Void)?)? = nil
    var finger: HeldFinger? = nil
    let onImages: ([UIImage]) -> Void
    private static let maxLines: CGFloat = 6

    func makeUIView(context: Context) -> PastingTextView {
        let v = PastingTextView()
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.backgroundColor = .clear
        v.tintColor = UIColor(Color.otto)   // the caret, where what you say is about to be
        v.isScrollEnabled = false
        v.scrollsToTop = false   // the status-bar tap belongs to the thread; UIKit honours it only with one taker
        // Past the plus by a hair, and one line exactly as tall as the bar.
        v.textContainerInset = UIEdgeInsets(top: 15, left: ComposerUI.textInset - PlusGlyph.width, bottom: 15, right: 4)
        v.textContainer.lineFragmentPadding = 0
        v.delegate = context.coordinator
        v.placeholder.text = placeholder
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let c = context.coordinator, hold = RestingPress { [weak v] in c.held($0, on: v) }
        hold.delegate = c
        v.addGestureRecognizer(hold)
        return v
    }

    func updateUIView(_ v: PastingTextView, context: Context) {
        v.onImages = onImages
        v.onHold = onHold
        v.accessibilityCustomActions = onHold == nil ? nil : [UIAccessibilityCustomAction(name: "Record voice note") { [weak v] _ in _ = v?.onHold?(false); return true }]
        if v.text != text { v.text = text }
        v.placeholder.isHidden = !text.isEmpty
        if focused && !v.isFirstResponder { DispatchQueue.main.async { v.becomeFirstResponder() } }
        if !focused && v.isFirstResponder { DispatchQueue.main.async { v.resignFirstResponder() } }
    }

    /// Grows line by line up to six, then scrolls inside.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: PastingTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let fit = v.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let cap = (v.font?.lineHeight ?? 22) * Self.maxLines + v.textContainerInset.top + v.textContainerInset.bottom
        v.isScrollEnabled = fit > cap
        return CGSize(width: width, height: min(fit, cap))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ComposerTextView
        init(_ p: ComposerTextView) { parent = p }
        func textViewDidChange(_ v: UITextView) {
            parent.text = v.text
            (v as? PastingTextView)?.placeholder.isHidden = !v.text.isEmpty
            if v.isScrollEnabled { v.scrollRangeToVisible(v.selectedRange) }   // past six lines, follow the caret
        }
        func textViewShouldBeginEditing(_ v: UITextView) -> Bool { !VoiceRecorder.active }   // under a recording it's there, but not to type in
        func textViewDidBeginEditing(_ v: UITextView) { if !parent.focused { parent.focused = true } }
        func textViewDidEndEditing(_ v: UITextView) { if parent.focused { parent.focused = false } }

        private var letGo: (() -> Void)?
        /// The note is on from when the press counts as a hold, not from the lift. Gone isn't letting go (a call or an alert
        /// came over the app): the note stays on, with its Send and cancel.
        func held(_ touch: FingerArea.Touch, on v: PastingTextView?) {
            switch touch {
            case .down(let at):
                parent.finger?.landed(at: at)
                letGo = v?.onHold?(true)
            case .moved(let to): if letGo != nil { parent.finger?.moved(to: to) }
            case .up: letGo?(); letGo = nil; parent.finger?.lifted()
            case .gone: letGo = nil; parent.finger?.lifted()
            }
        }
        /// Decided at touch-down: focused, the press never joins, so the loupe, selection and menu are untouched.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let v = g.view as? PastingTextView else { return false }
            return v.onHold != nil && !v.isFirstResponder
        }
        /// Down, the field's own long press (which would focus it and bring up the keyboard) waits for this one.
        /// A tap loses nothing: this fails the moment the finger lifts.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view === g.view
        }
    }
}

final class PastingTextView: UITextView {
    var onImages: ([UIImage]) -> Void = { _ in }
    var onHold: ((_ finger: Bool) -> (() -> Void)?)?
    let placeholder = UILabel()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholder.textColor = .placeholderText
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.adjustsFontForContentSizeCategory = true
        addSubview(placeholder)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = CGRect(x: textContainerInset.left, y: textContainerInset.top,
                                   width: bounds.width - textContainerInset.left - textContainerInset.right,
                                   height: placeholder.intrinsicContentSize.height)
        LaunchMorph.shared.hold(placeholder)   // where the launch's greeting lands
        fadeEdges()
    }

    /// With more of the draft above or below than the box holds, its words fade out at that edge instead of being cut by it.
    /// Laid out again on every scroll, so it follows the finger.
    private let fade = CAGradientLayer()
    private func fadeEdges() {
        let h = bounds.height
        guard isScrollEnabled, h > 60 else { layer.mask = nil; return }
        let above = contentOffset.y > 1, below = contentOffset.y + h < contentSize.height - 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds   // its origin is the scroll, so the mask stays on the box
        fade.colors = [above ? UIColor.clear : .black, .black, .black, below ? .clear : .black].map(\.cgColor)
        fade.locations = [0, 18 / h, 1 - 18 / h, 1].map { NSNumber(value: Double($0)) }
        layer.mask = fade
        CATransaction.commit()
    }

    // Paste is offered when the clipboard holds an image, which a plain text view refuses.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) && UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        if board.hasImages, let images = board.images, !images.isEmpty {
            onImages(images)
            return
        }
        super.paste(sender)
    }
}

// MARK: - Pieces (Unchanged)

/// A message's day and time the way the thread's stamps write it: "Today 2:19 AM", "Monday 2:19 AM",
/// then "Nov 3, 2:19 AM", with the year only when it isn't this one.
func messageWhen(_ d: Date) -> String {
    "\(messageDay(d)) \(d.formatted(date: .omitted, time: .shortened))"
}

/// The day half: Today, Yesterday, a weekday within the week, then the date.
func messageDay(_ d: Date, now: Date = .now) -> String {
    let cal = Calendar.current
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
    switch days {
    case 0: return "Today"
    case 1: return "Yesterday"
    case 2..<7: return d.formatted(.dateTime.weekday(.wide))
    default: return cal.isDate(d, equalTo: now, toGranularity: .year)
        ? d.formatted(.dateTime.month(.abbreviated).day())
        : d.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

struct Stamp: View {
    let date: Date
    /// The day it is now. The date never changes, so without this last night's "Today" was still there in the morning.
    @State private var today = Calendar.current.startOfDay(for: .now)
    var body: some View {
        (Text(messageDay(date, now: today)).fontWeight(.semibold) + Text(" " + date.formatted(date: .omitted, time: .shortened)))
            .font(size: 12, relativeTo: .caption)
            .foregroundStyle(Color.quietInk)
            .frame(maxWidth: .infinity)
            .padding(.top, 20).padding(.bottom, 12)
            // Midnight with the thread open, and coming back, for a night in the background or a new time zone.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in turn() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in turn() }
    }
    /// The day's start, not the time: the same all day, so coming back again that day changes nothing.
    private func turn() { today = Calendar.current.startOfDay(for: .now) }
}

/// A prompt typed into Otto's terminal, set like a Stamp: the time and its first words.
/// A call with Otto, once it's over: one quiet line with how long it ran, as the terminal's line is drawn.
/// Tapped, it shows what was said.
private struct CallLine: View {
    let record: CallRecord
    let date: Date
    /// Right under a Stamp, which already has the spacing above.
    let afterStamp: Bool
    #if DEBUG
    /// `-callTranscript`: the sheet already up, for screenshots.
    @State private var open = ProcessInfo.processInfo.arguments.contains("-callTranscript")
    #else
    @State private var open = false
    #endif
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "phone.fill").imageScale(.small).foregroundStyle(Color.quietInk)
                Text("Call with Otto").fontWeight(.medium).foregroundStyle(.primary)
                Text(record.dropped == true ? "\(record.length), dropped" : record.length).monospacedDigit().foregroundStyle(Color.quietInk)
                if !record.lines.isEmpty { Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Color.faintInk) }
            }
            .font(size: 14, relativeTo: .subheadline)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.panel, in: .capsule)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4).contentShape(.rect).padding(.vertical, -4)   // 44pt to tap
        }
        .buttonStyle(.press)
        .disabled(record.lines.isEmpty)
        .padding(.top, afterStamp ? 2 : 10).padding(.bottom, 6)
        .accessibilityLabel("Call with Otto, \(record.length)\(record.dropped == true ? ", dropped" : "")")
        .accessibilityHint(record.lines.isEmpty ? "" : "Shows what was said")
        .sheet(isPresented: $open) {
            CallTranscript(lines: record.lines, title: "Call, \(date.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}

private struct TerminalLine: View {
    let message: Message
    /// Right under a Stamp, which already has the spacing above.
    let afterStamp: Bool
    @Environment(\.dynamicTypeSize) private var type
    /// Not a prompt but something that happened on this phone: "You took control of the browser, 1 min".
    private var event: Bool { message.serverID?.hasPrefix(OttoStore.controlPrefix) == true }
    var body: some View {
        if event { DoneLine(what: message.text, time: message.date.formatted(date: .omitted, time: .shortened), afterStamp: afterStamp, symbol: "hand.tap", from: nil) } else { prompt }
    }
    private var prompt: some View {
        (Text(Image(systemName: "terminal")) + Text(" " + message.date.formatted(date: .omitted, time: .shortened)).fontWeight(.semibold)
            + Text(" \u{201C}\(message.text)\u{201D}").foregroundStyle(Color.quietInk))
            .font(size: 12, relativeTo: .caption)
            .foregroundStyle(Color.quietInk)
            // One line, until the text is so large that one line would hold only the time.
            .lineLimit(type.isAccessibilitySize ? 3 : 1).truncationMode(.tail)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, afterStamp ? 0 : 14).padding(.bottom, 8)
            .accessibilityLabel("You, in the terminal at \(message.date.formatted(date: .omitted, time: .shortened)): \(message.text)")
    }
}

/// A row runs again only when what it shows changes; its closures don't count (they call into the thread, the
/// same however often they're made).
extension Row: Equatable {
    static func == (a: Row, b: Row) -> Bool {
        a.message == b.message && a.quote == b.quote && a.quoteGone == b.quoteGone
            && a.tail == b.tail && a.receipt == b.receipt && a.fresh == b.fresh && a.grow == b.grow && a.field == b.field && a.lift == b.lift
            && a.highlighted == b.highlighted && a.still == b.still
    }
}

private struct Row: View {
    let message: Message
    /// The message this one answers, shown small above the bubble.
    let quote: Message?
    /// It answers a message Otto has since deleted: the quote is a stub, with nothing to jump to.
    var quoteGone = false
    let tail: Bool
    /// Under your newest message: true is "Read", false "Delivered", nil nothing.
    let receipt: Bool?
    /// Just sent from the composer: the bubble starts as the text field and morphs into place.
    var fresh = false
    /// Otto's, coming out of the dots: the bubble grows out of them (ComposingDots) and its words fade in last.
    var grow = false
    /// The text field's width when it was sent, for a fresh one (it starts out that wide).
    var field: CGFloat = 0
    /// From the bubble's bottom down to the text field's bottom, before the receipt line.
    var lift: CGFloat = 0
    /// Just jumped to from a quote.
    var highlighted = false
    /// Reduce Motion: the highlight brightens without growing.
    var still = false
    /// The send button of a draft that names nobody, tapped: asked about before it goes.
    @State private var blindSend: ActionButton?
    var onQuote: () -> Void = {}
    var onSwiping: (Bool) -> Void = { _ in }
    let onTap: (ActionButton) -> Void
    @Environment(OttoStore.self) private var store
    /// The empty space beside the bubble.
    private static let inset = Bubble.inset
    /// At the accessibility sizes the bubble takes the whole row: huge words in a column short of it wrap every one or two.
    @Environment(\.dynamicTypeSize) private var type
    private var beside: CGFloat {
        if type.isAccessibilitySize { return 0 }
        // A component keeps the width it has on a full-size phone (306) for as long as the row has it to give.
        return component == nil ? Self.inset : min(Self.inset, max(0, UIScreen.main.bounds.width - 32 - 306))
    }
    /// What the server wrote by itself, drawn instead of the bubble and the card.
    private var component: Component.Kind? { mine ? nil : message.component?.kind }
    @GestureState private var dragging = false
    // Where a fresh or growing bubble is on its way in. They start at the start, so the first frame drawn is there:
    // set to it on appear and animated back in the same turn, SwiftUI saw no change and drew none of the way.
    @State private var morph: Double = 0
    @State private var narrowed: Double = 0
    @State private var grownWidth: CGFloat = 0
    @State private var grownHeight: CGFloat = 0
    @State private var words: Double = 0
    /// On its way in: from then on the bubble shows that progress, even once `fresh` or `grow` no longer hold.
    @State private var sent = false
    @State private var grew = false
    /// The lift and the field's width as they were when it was sent: the composer shrinks as the draft clears.
    @State private var sentLift: CGFloat?
    @State private var sentField: CGFloat = 0
    /// How far a sent bubble still is from its own width (1: the field's).
    private var sending: Double { mine && (fresh || sent) && !still ? 1 - narrowed : 0 }
    @State private var swipe: CGFloat = 0
    @State private var rowWidth: CGFloat = 0
    /// The message itself, so a swipe on the empty side of the row does nothing.
    @State private var bubbleWidth: CGFloat = 0
    /// Decided on a drag's first move: sideways is a reply swipe, anything else belongs to the scroll.
    @State private var sideways: Bool?
    @State private var reacted = 0
    /// A flick that replied without reaching the mark, so the arming tick never came.
    @State private var flicked = 0
    @State private var selecting = false
    @State private var link: URL?
    @State private var sharing: URL?
    #if DEBUG
    /// `-whyOpen`: the reasons sheet up from the start, for screenshots.
    @State private var whyShown = false
    private func openWhy() { if message.why != nil, ProcessInfo.processInfo.arguments.contains("-whyOpen") { whyShown = true } }
    #else
    @State private var whyShown = false
    #endif
    @State private var preview: LPLinkMetadata?
    /// The text its card was last looked for in.
    @State private var previewed: String?
    @Environment(\.openURL) private var openURL
    @Environment(\.threadScroller) private var threadScroller
    private var mine: Bool { message.from == .me }
    /// Its words, less the "(held while …)" the label over it says.
    private var said: String { message.held == nil ? message.text : Held.strip(message.text) }

    /// The text with its URLs marked as links (underlined, so they read on either bubble colour).
    /// A long one shows as its start and "…"; the link itself stays whole.
    static func linked(_ s: String) -> AttributedString {
        if let hit = linkedCache[s] { return hit }
        let a = detectLinks(s)
        linkedCache[s] = a
        return a
    }
    /// Every row asks on every pass of the thread; detection costs a millisecond or so a bubble.
    @MainActor private static var linkedCache: [String: AttributedString] = [:]
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// `web`: only what opens a web page, for Otto's words, which can be a stranger's. A mail address, any other kind of
    /// link and a file's name ("README.md") stay plain.
    static func detectLinks(_ s: String, web: Bool = false) -> AttributedString {
        guard let d = detector else { return AttributedString(s) }
        var a = AttributedString()
        var rest = s.startIndex
        for m in d.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let url = m.url, let r = Range(m.range, in: s), !web || (Said.site(url.absoluteString) != nil && !Said.isFileName(String(s[r]))) else { continue }
            a += AttributedString(s[rest..<r.lowerBound])
            var piece = AttributedString(short(String(s[r]), url))
            piece.link = url
            piece.underlineStyle = .single
            a += piece
            rest = r.upperBound
        }
        a += AttributedString(s[rest...])
        return a
    }
    /// A long address as its start and "…", with all of its site: that's what says where it goes.
    static func short(_ address: String, _ url: URL) -> String {
        guard address.count > 40 else { return address }
        var shown = address
        for p in ["https://", "http://", "www."] where shown.hasPrefix(p) { shown.removeFirst(p.count) }
        let most = max(36, url.host()?.count ?? 0)
        return shown.count > most + 4 ? shown.prefix(most) + "…" : shown
    }
    /// What goes in the bubble: a draft card, a voice note, or the text.
    @ViewBuilder private var content: some View {
        if let d = message.draft {
            // A draft is a card: who it's for and that it waits on you, the words as they'd go out, and its two
            // buttons across the foot. The first button is the one that sends.
            let to = Self.draftTitle(d.head)
            VStack(alignment: .leading, spacing: 0) {
                CardHead(symbol: "square.and.pencil", title: to ?? String(localized: "Draft"), line: to == nil ? nil : String(localized: "Draft")) {
                    if !message.buttons.isEmpty { NeedsMark().padding(.top, 2) }
                }
                Text(Self.linked(d.body))
                    .font(size: 16, relativeTo: .callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 12)
                if to == nil, !message.buttons.isEmpty {
                    // A send with no name on it is said as that, before the button that sends it.
                    Text("Otto didn’t say who this goes to. Ask before you send.")
                        .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.ottoInk).padding(.top, 10)
                }
                if !message.buttons.isEmpty {
                    // Side by side while they fit; a third button or a long label stacks them.
                    // With nobody named, the button that sends isn't the filled one and asks first: the card says to ask
                    // who it goes to, and a filled Send one tap away said the opposite.
                    let unnamed = to == nil
                    let buttons = ForEach(Array(message.buttons.enumerated()), id: \.element.id) { i, b in
                        let button = Button { if unnamed && i == 0 { blindSend = b } else { press(b) } } label: {
                            Text(b.words).frame(maxWidth: .infinity)
                        }
                        .font(size: 16, weight: .semibold, relativeTo: .callout).controlSize(.large)
                        if i == 0 && !unnamed { button.mainButton() } else { button.quietButton() }
                    }
                    ButtonRow { buttons }.padding(.top, 16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .confirmationDialog("Send without knowing who gets it?", isPresented: Binding(get: { blindSend != nil }, set: { if !$0 { blindSend = nil } }),
                                titleVisibility: .visible, presenting: blindSend) { b in
                Button("Send Anyway") { press(b) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Otto didn’t say who this draft goes to. Ask Otto first, or send it as it is.") }
        } else if message.isVoice || message.audio != nil {
            VStack(alignment: .leading, spacing: 8) {
                VoiceRow(message: message, mine: mine)
                // What Otto said, so it reads as the message: full-strength text, a step smaller (at 13 it read as a footnote).
                if !mine, !message.text.isEmpty { SaidView(text: message.text, fresh: justCame).font(size: 15, relativeTo: .subheadline) }
            }
        } else if message.isSaid {
            SaidView(text: said, fresh: justCame)
        } else {
            Text(Self.linked(said))
        }
    }
    /// The rest of it may still be on its way (SaidView).
    private var justCame: Bool { abs(message.date.timeIntervalSinceNow) < 5 }

    /// The tap "Less of this" sends: self-contained, like any button data, so it still reads days later.
    /// "draft to Luca:" as the card's title, "To Luca"; a bare "draft:" has none.
    static func draftTitle(_ head: String) -> String? {
        var t = Substring(head)
        if t.lowercased().hasPrefix("draft") { t = t.dropFirst(5) }
        let s = t.trimmingCharacters(in: CharacterSet(charactersIn: ":").union(.whitespaces))
        return s.isEmpty ? nil : s.prefix(1).uppercased() + s.dropFirst()
    }

    static func lessOfThis(_ m: Message) -> String {
        "less of this: \(m.src ?? "unknown") — re: \"\(m.text.prefix(40))\""
    }
    /// The first link worth a card: not for photos, voice notes, audio or drafts.
    static func previewURL(_ m: Message) -> URL? {
        if m.isPhoto || m.isVoice || m.audio != nil || m.draft != nil || m.component?.kind != nil { return nil }
        return links(m).first?.url
    }
    /// What there is to press in it, each with its title.
    static func links(_ m: Message) -> [(title: String, url: URL)] {
        if m.isSaid { return Drawn.of(m.text).links }
        let a = linked(m.text)
        var all: [(title: String, url: URL)] = []
        for (url, range) in a.runs[\.link] { if let url { all.append((String(a[range].characters), url)) } }
        return all
    }
    /// A message that is nothing but the link: the bubble gives way to the card once metadata lands (Messages behaviour).
    static func isOnlyLink(_ m: Message, _ url: URL) -> Bool {
        let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t == url.absoluteString || URL(string: t)?.absoluteString == url.absoluteString
    }
    /// A photo or file with no words is only itself: no empty bubble under it. A voice note is its bubble.
    private var textShown: Bool {
        let attached = message.isPhoto || !(message.files ?? []).isEmpty || !(message.card?.shown.isEmpty ?? true)
        return component == nil && (!attached || !message.text.isEmpty || message.isVoice || message.audio != nil) && !hidesText
    }
    private var hidesText: Bool { preview != nil && Self.previewURL(message).map { Self.isOnlyLink(message, $0) } == true }

    static let tapbacks = ["❤️", "👍", "👎", "😂", "‼️", "❓"]
    /// What VoiceOver calls each one (Messages' names).
    static let tapbackNames = ["❤️": "Heart", "👍": "Thumbs Up", "👎": "Thumbs Down", "😂": "Ha Ha", "‼️": "Emphasize", "❓": "Question"]
    /// How far a swipe has to pull before letting go means "reply".
    private static let replyAt: CGFloat = 60

    /// The tapback row at the top of a bubble's menu; the one already on it shows selected, and
    /// picking it again takes it off.
    /// Only on Otto's: one tapback a message, and the one on yours is Otto's, not yours to change.
    @ViewBuilder static func palette(_ m: Message, react: @escaping (String) -> Void) -> some View {
        // Palette: one row of emoji, like Messages. A plain ControlGroup caps at three
        // across and stacks the rest down the menu.
        if m.from == .otto { ControlGroup {
            ForEach(tapbacks, id: \.self) { e in
                Toggle(isOn: Binding(get: { m.reaction == e }, set: { _ in react(e) })) { Text(e) }
                    .accessibilityLabel(tapbackNames[e] ?? e)
            }
        }
        .controlGroupStyle(.palette)
        // Palette buttons keep the menu open by default; a tapback should close it like Messages.
        .menuActionDismissBehavior(.enabled) }
    }

    /// What a message is, for a quote, the reply bar and VoiceOver: its words, or a word for what it holds.
    static func summary(_ m: Message) -> String {
        if !m.text.isEmpty { return m.draft?.body ?? m.words }
        if m.isVoice || m.audio != nil { return "Voice message" }
        if m.isPhoto { return "Photo" }
        if let c = m.card { return c.title ?? "Card" }
        switch m.files?.first?.kind {
        case "image": return "Photo"
        case "video": return "Video"
        default: return m.files?.first?.name ?? "Attachment"
        }
    }

    /// Yours, from the menu, a double-tap or VoiceOver. One tap of haptic here; Otto's reply landing
    /// has its own softer one, once per reply, on the thread (Beats).
    private func settle() {
        if sideways == true { onSwiping(false) }
        sideways = nil
        guard swipe != 0 else { return }
        withAnimation(still ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.8)) { swipe = 0 }
    }
    /// Pin or Unpin, only once the Mac has the message (it pins from its history).
    private var pinChoice: PinChoice? {
        guard message.pending != true, message.failed != true, message.call == nil, message.from != .terminal else { return nil }
        let id = message.wireID, pinned = store.pins.contains { $0.id == id }
        return PinChoice(pinned: pinned) { [store, message] in if pinned { store.unpin(id) } else { store.pin(message) } }
    }
    private func react(_ e: String) {
        guard !mine else { return }
        store.react(e, on: message.id); reacted += 1
    }
    private func reply() { withAnimation(.snappy) { store.replyingTo = message.id } }
    /// A button under the bubble or on its card: copy, open, or go back to Otto as a tap.
    private func press(_ b: ActionButton) {
        if let c = b.copy { UIPasteboard.general.string = c; UINotificationFeedbackGenerator().notificationOccurred(.success) }
        else if let u = b.url.flatMap(URL.init(string:)) { openURL(u) } else { onTap(b) }
    }
    /// Which pass this is, when the message carries more than one: "Add Pass 2 to Apple Wallet".
    private func passNumber(_ f: RemoteFile) -> Int? {
        let passes = (message.files ?? []).filter { $0.name.lowercased().hasSuffix(".pkpass") }
        return passes.count > 1 ? passes.firstIndex(of: f).map { $0 + 1 } : nil
    }
    /// A draft copies as the words that would go out, without its "draft:" line.
    private func copyText() { UIPasteboard.general.string = message.draft?.body ?? message.copied }
    private var firstLink: URL? { Self.links(message).first?.url }
    /// From a menu, where the link isn't in view: one with a title of its own says where it goes first (the choices a tap gets).
    private func open(_ l: (title: String, url: URL)) {
        if message.isSaid, !l.title.contains(Said.site(l.url.absoluteString) ?? l.title) { link = l.url } else { openURL(l.url) }
    }
    /// Who put the tapback there: on yours it's Otto's, on Otto's it's yours.
    private var reactor: String { mine ? "Otto" : "you" }
    /// What VoiceOver reads for the bubble: who, then what.
    private var spoken: String {
        let who = mine ? "You" : "Otto"
        if message.isVoice || message.audio != nil { return "\(who): voice message. \(message.heard), \(sentAt)" }
        if let d = message.draft { return "\(who): \(d.head) \(d.body), \(sentAt)" }
        return "\(who): \(message.isSaid ? Said.kept(said, .told) : said), \(sentAt)"
    }
    /// When it was sent, as the thread pulled left shows it (SendTime) and VoiceOver reads it after the words.
    private var sentAt: String { message.date.formatted(date: .omitted, time: .shortened) }
    /// The menu's other choices, for VoiceOver, which can't long-press: links are inside the
    /// combined element, so they're here too.
    private var spokenExtras: [(String, () -> Void)] {
        var a: [(String, () -> Void)] = [("Select Text", { selecting = true })]
        if let p = pinChoice { a.insert((p.label, p.toggle), at: 0) }
        if !mine, message.why != nil { a.append(("Why this?", { whyShown = true })) }
        // Each of them, by its title: heard as one element, the bubble gives no other way to the second.
        let links = Self.links(message)
        if links.count == 1 { a.append(("Open Link", { open(links[0]) })) }
        else { for l in links.prefix(8) { a.append((String(localized: "Open Link: \(l.title)"), { open(l) })) } }
        return a
    }
    /// Rows inside the bubble: a schedule, a payment, a person, a place, a code. The rest of what Otto wrote down is one line
    /// under it (NotesLine).
    private var hasChips: Bool { message.otp != nil || (message.recorded ?? []).contains { !$0.isNote } || !(message.scheduled ?? []).isEmpty }
    private var notes: [RecordedCard] { mine ? [] : (message.recorded ?? []).filter(\.isNote) }
    private var chips: some View {
        VStack(spacing: 4) {
            ForEach(message.scheduled ?? []) { ScheduleChip(trigger: $0) }
            ForEach((message.recorded ?? []).filter { !$0.isNote }) { RecordedChip(card: $0, message: message.id) }
            OTPChip(message: message)
        }
        .padding(.horizontal, 8 - Bubble.h).padding(.top, 2)
    }
    /// A long message lifts as its first lines: the whole of it filled the screen and ran under the menu.
    // ponytail: a length/line-count guess, not a measurement; at the largest text sizes a shorter bubble can still fill the screen.
    private var longPreview: Bool {
        message.draft == nil && (message.text.count > 500 || message.text.filter { $0 == "\n" }.count > 12)
    }

    @ViewBuilder private var bubbleMenu: some View {
        Self.palette(message, react: react)
        Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply)
        if let p = pinChoice { p.button }
        Button("Copy", systemImage: "doc.on.doc", action: copyText)
        Button("Select Text", systemImage: "selection.pin.in.out") { selecting = true }
        if !mine, message.why != nil {
            Divider()
            Button("Why this?", systemImage: "questionmark.circle") { whyShown = true }
        }
        // The same choices a tapped link gets, for the first link in the message.
        if let url = firstLink {
            Divider()
            Button("Open Link", systemImage: "safari") { if let l = Self.links(message).first { open(l) } }
            Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
            Button("Share Link…", systemImage: "square.and.arrow.up") { sharing = url }
        }
    }

    /// The menu's lifted copy of a long bubble: its first fourteen lines, the bubble's width and colours.
    private var shortBubble: some View {
        Text(shortText).lineLimit(14)
            .font(.body.leading(.tight))
            // Fewer lines at large text sizes: never more than about 40% of the screen.
            .frame(maxHeight: UIScreen.main.bounds.height * 0.4, alignment: .top)
            .foregroundStyle(mine ? Color.onMine : .primary)
            .padding(.horizontal, Bubble.h).padding(.vertical, Bubble.v)
            .frame(width: UIScreen.main.bounds.width - 32 - Bubble.inset, alignment: .leading)
            .background(mine ? Color.mine : Color.incomingBubble)
    }

    /// One text, so it can stop at a line: a list or code in it as its plain words.
    private var shortText: AttributedString {
        guard message.isSaid else { return Self.linked(said) }
        if case .text(let words) = Drawn.of(said).shape { return words }
        return AttributedString(Said.plain(said, copy: true))
    }

    var body: some View {
        // 4, as between two messages of one run (gap): at 6 a card sat closer to the next message than to its own.
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            if quote != nil || quoteGone {
                // Only Otto's messages get deleted, so a stub sits on its side.
                let quoteMine = quote?.from == .me
                // The answered message, small and faded, on its own sender's side (Messages). Tap to go to it.
                Button(action: onQuote) {
                    // Narrower and fainter than a bubble, so it reads as a quote and not a second copy.
                    Label(quote.map(Self.summary) ?? String(localized: "Message deleted"), systemImage: "arrowshape.turn.up.left.fill")
                        .labelStyle(QuoteLabel())
                        .font(size: 13, relativeTo: .footnote).foregroundStyle(.secondary).lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: 240, alignment: .leading)
                        .background(quoteMine ? AnyShapeStyle(Color.mine.opacity(0.45)) : AnyShapeStyle(Color.panel), in: .rect(cornerRadius: 14, style: .continuous))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.press)
                // Not `disabled`, which would dim the stub below a quote's own grey.
                .allowsHitTesting(quote != nil)
                .accessibilityRemoveTraits(quote == nil ? .isButton : [])
                .frame(maxWidth: .infinity, alignment: quoteMine ? .trailing : .leading)
                // Out past the row's inset when it's the other side's, so it lines up with their bubbles.
                .padding(mine ? .leading : .trailing, quoteMine == mine || type.isAccessibilitySize ? 0 : -Bubble.inset)
                .accessibilityLabel(quote.map { "In reply to \($0.from == .me ? "you" : "Otto"): \(Self.summary($0))" } ?? String(localized: "In reply to a deleted message"))
                .accessibilityHint(quote == nil ? "" : "Shows the original message")
            }
            if let held = message.held { HeldLine(held: held) }
            if !mine, let about = message.task { AboutTask(about: about) }
            if let img = Thumbs.image(for: message) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: 280, maxHeight: 340)
                    .clipShape(.rect(cornerRadius: Bubble.radius, style: .continuous))
                    .bubbleMid()
                    .onTapGesture { MediaViewer.shared.start = message.id.uuidString }
                    .accessibilityLabel(mine ? "You: photo" : "Otto: photo")
                    .accessibilityAddTraits([.isImage, .isButton])
                    .modifier(Reactable(message: message, badge: !textShown, reactor: reactor, react: react, reply: reply, pin: pinChoice, copy: { UIPasteboard.general.image = img }))
            }
            ForEach(Array((message.files ?? []).enumerated()), id: \.element.id) { i, f in
                Group { if StudySet.isStudy(f) { StudyBubble(file: f) } else { RemoteFileView(file: f, mine: mine, passNumber: passNumber(f)) } }
                    .bubbleMid(!message.isPhoto && i == 0)
                    .modifier(Reactable(message: message, badge: !textShown && Thumbs.image(for: message) == nil && i == 0, reactor: reactor, react: react, reply: reply,
                                        pin: pinChoice, copy: f.kind == "image" ? { if let d = MediaCache.data[f.id], let img = UIImage(data: d) { UIPasteboard.general.image = img } } : nil))
            }
            if textShown {
            VStack(alignment: .leading, spacing: 8) {
                // One element for VoiceOver, with the menu as its actions; the chips below keep their own buttons.
                content
                    .modifier(SpokenActions(message: message, label: spoken, reactor: reactor, react: react, reply: reply,
                                            copy: copyText, extra: spokenExtras))
                if hasChips { chips }
            }
                .font(.body.leading(.tight))
                .tint(mine ? Color.onMine : .actionInk)
                // A tapped link asks what to do with it rather than leaving the app.
                .environment(\.openURL, OpenURLAction { url in link = url; return .handled })
                .confirmationDialog(link?.absoluteString ?? "", isPresented: Binding(get: { link != nil }, set: { if !$0 { link = nil } }), titleVisibility: .visible) {
                    if let url = link {
                        Button("Open") { openURL(url) }
                        Button("Copy") { UIPasteboard.general.url = url }
                        Button("Share…") { sharing = url }
                    }
                }
                .padding(.horizontal, message.draft != nil ? 14 : Bubble.h).padding(.top, message.draft != nil ? 14 : Bubble.v)
                // A chip reaches out to 8 from the bubble's edge (Row.chips): the one that ends it has the same 8 under it.
                .padding(.bottom, message.draft != nil ? 14 : hasChips ? 8 : Bubble.v)
                .foregroundStyle(mine ? Color.onMine : .primary)
                .opacity(grow || grew ? words : 1)
                .modifier(FromField(wide: sending, field: sentField))
                .background {
                    if message.draft != nil {
                        RoundedRectangle(cornerRadius: Bubble.radius, style: .continuous).fill(Color.card)
                    } else {
                        FieldWide(mine: mine, tail: tail, wide: sending, field: sentField).fill(mine ? Color.mine : Color.incomingBubble)
                    }
                }
                .clipShape(OutOfDots(width: grow || grew ? grownWidth : 1, height: grow || grew ? grownHeight : 1, tail: tail))
                .bubbleMid(!message.isPhoto && (message.files ?? []).isEmpty)
                // Before the menu, so the bubble lifts with its tapback (and its tail), as it looks in the thread.
                .overlay(alignment: mine ? .topLeading : .topTrailing) {
                    if let r = message.reaction { Tapback(emoji: r, mine: mine) }
                }
                .padding(.top, message.reaction == nil ? 0 : 14)
                .contentShape(.contextMenuPreview, BubblePreview(mine: mine, tail: tail, badge: message.reaction != nil))
                // The field's width and place at 0, the bubble at 1: on the bubble itself, so the
                // stretch is field width over bubble width (the row is as wide as the screen).
                .modifier(SendMorph(progress: fresh || sent ? morph : 1, lift: sentLift ?? lift, still: still))
                .onAppear {
                    if grow {
                        // Wider on its own spring (about 0.38 s to its width, Claude Duet's, measured off a recording);
                        // taller on the thread's, so its top rises with the thread; the words once it's nearly its size.
                        grew = true
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.95)) { grownWidth = 1 }
                        withAnimation(ThreadScroller.follow) { grownHeight = 1 }
                        withAnimation(.easeOut(duration: 0.12).delay(0.3)) { words = 1 }
                    }
                    guard fresh else { return }   // just sent: history and incoming messages are simply there
                    sent = true
                    sentLift = lift
                    sentField = field
                    // Narrower on a quick spring that just settles past its width, up with the thread on its own
                    // spring (Claude Duet, measured off a recording). Reduce Motion fades it in where it lands.
                    if !still { withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) { narrowed = 1 } }
                    withAnimation(still ? .easeOut(duration: 0.2) : ThreadScroller.follow) { morph = 1 }
                }
                // Double-tap: ❤️ straight away, no menu. Again takes it off. Otto's only (see palette).
                // Not attached on yours, so a tap on a link there doesn't wait to see if it's a double.
                .gesture(TapGesture(count: 2).onEnded { react("❤️") }, including: mine ? .subviews : .all)
                .bubbleMenu(long: longPreview) { bubbleMenu } preview: { shortBubble }
                .sheet(isPresented: $selecting) {
                    SelectableText(text: message.copied, web: message.isSaid)
                        .readingSheet()
                        .presentationDragIndicator(.visible)
                }
                // Messages' mark for a send that didn't make it, beside the bubble; the line under it has the retry.
                // It grows in beside the bubble as the bubble steps aside for it (a fade under Reduce Motion).
                .overlay(alignment: .trailing) {
                    if mine, message.failed == true {
                        Image(systemName: "exclamationmark.circle.fill").font(.system(size: 20)).foregroundStyle(.red)
                            .offset(x: 30).accessibilityHidden(true)
                            .transition(still ? .opacity.animation(.easeOut(duration: 0.2)) : .scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .padding(.trailing, mine && message.failed == true ? 30 : 0)
                // Under Reduce Motion the bubble steps aside at once and only the mark fades in.
                .animation(still ? nil : .spring(duration: 0.35, bounce: 0), value: message.failed)
            }
            if let component {
                ComponentView(message: message, kind: component, press: press)
                    .bubbleMid(!message.isPhoto && (message.files ?? []).isEmpty)
                    .modifier(Reactable(message: message, badge: true, reactor: reactor, react: react, reply: reply, pin: pinChoice, copy: copyText,
                                        why: message.why == nil ? nil : { whyShown = true }))
            }
            if !mine, component == nil, let card = message.card, !card.shown.isEmpty {
                // A card with no bubble over it carries the message's menu (Pin, and the rest a bubble has).
                if textShown || Thumbs.image(for: message) != nil || !(message.files ?? []).isEmpty { CardView(card: card, press: press) }
                else { CardView(card: card, press: press).bubbleMid().modifier(Reactable(message: message, badge: true, reactor: reactor, react: react, reply: reply, pin: pinChoice)) }
            }
            if !mine, let ids = message.jobs, !ids.isEmpty {
                // Each coding job this message started, as the Mac has it now (as it last had it, until it answers). One it
                // hasn't told us about yet is asked for; one it no longer lists draws nothing.
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ids, id: \.self) { id in
                        if let job = store.jobs.job(id) { JobCard(job: job, live: store.jobs.byID[id] != nil) }
                    }
                }
                .task(id: ids) { if ids.contains(where: { store.jobs.byID[$0] == nil }) { await store.refreshJobs() } }
            }
            if let md = preview {
                // No frame here: a maxWidth frame is 280 wide and centres a narrower card in it.
                // LinkPreview already caps itself at 280 and hugs its content.
                LinkPreview(metadata: md)
                    .clipShape(.rect(cornerRadius: Bubble.radius, style: .continuous))
                    // A bare link: its card is the message's only bubble.
                    .bubbleMid(!textShown && !message.isPhoto && (message.files ?? []).isEmpty && (mine || message.card?.shown.isEmpty ?? true))
                    // Before the menu, so a bare link's card lifts with its tapback.
                    .overlay(alignment: mine ? .topLeading : .topTrailing) {
                        if !textShown, let r = message.reaction { Tapback(emoji: r, mine: mine) }
                    }
                    .padding(.top, !textShown && message.reaction != nil ? 14 : 0)
                    .contentShape(.contextMenuPreview, BubblePreview(mine: mine, badge: !textShown && message.reaction != nil, corner: Bubble.radius))
                    .contextMenu {
                        // Part of the same message, so the same tapbacks and Reply as its bubble.
                        Self.palette(message, react: react)
                        Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply)
                        if let p = pinChoice { p.button }
                        if let url = Self.previewURL(message) {
                            Button("Open Link", systemImage: "safari") { openURL(url) }
                            Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
                            Button("Share Link…", systemImage: "square.and.arrow.up") { sharing = url }
                        }
                    }
                    // A bare link is only this card: it carries the message's actions for VoiceOver too.
                    .modifier(SpokenActions(message: message, label: nil, reactor: reactor, react: react, reply: reply,
                                            copy: nil, extra: (pinChoice.map { [($0.label, $0.toggle)] } ?? []) + (Self.previewURL(message).map { url in
                                                [("Copy Link", { UIPasteboard.general.url = url }), ("Share Link", { sharing = url })]
                                            } ?? []), enabled: !textShown))
            }
            // What you said, under your voice note; Otto's sits inside its bubble.
            if mine, message.isVoice, !message.text.isEmpty {
                Text(message.text).font(size: 15, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                    .multilineTextAlignment(.trailing).padding(.trailing, 4)
                    .padding(.top, -1)   // 3pt from its note: halfway to the next bubble it read as neither's
            }

            // What Otto wrote down while answering, in one line.
            if !notes.isEmpty { NotesLine(notes: notes, message: message.id) }

            // Otto's buttons, as pills under the bubble. A draft or a component keeps its buttons inside its card.
            if !message.buttons.isEmpty, message.draft == nil, component == nil {
                ActionPills(buttons: message.buttons, press: press).padding(.top, 2)   // 6 under the bubble, for their tap targets (hitSlop)
            }

            // The caption rises out of the field under a sent bubble, with it (it would show before the bubble otherwise:
            // the bubble starts behind the composer).
            Group {
            if message.pending == true && !store.connected {
                // Offline: it waits in the outbox and goes out on the next connection, as on the Mac.
                Text("Will send when back online").font(size: 12, relativeTo: .caption).foregroundStyle(Color.quietInk)
                    .padding(.trailing, 4)
            } else if message.failed == true && message.pending == true {
                // Still retried on its own at the next connection; the tap just doesn't wait for one.
                Button { store.retry(message.id) } label: {
                    (Text("Not delivered. ").foregroundStyle(Color.redInk) + Text("Try again").fontWeight(.semibold).foregroundStyle(Color.actionInk)).hitSlop()
                }
                .font(size: 12, relativeTo: .caption).buttonStyle(.plain)
                .multilineTextAlignment(.trailing)
                .padding(.trailing, 4)
            } else if message.failed == true {
                // Nothing left to send (a voice note whose audio is gone), or more than can be.
                Text(message.tooLong ? "Too long to send" : "Not delivered").font(size: 12, relativeTo: .caption).foregroundStyle(Color.redInk)
                    .padding(.trailing, 4)
            } else if message.pending == true {
                // As tall as the receipt that takes its place, so the thread doesn't move by the difference.
                Text("Sending…").font(size: 12, relativeTo: .caption).foregroundStyle(Color.quietInk)
                    .padding(.trailing, 4).padding(.top, -2)
            } else if let receipt {
                Text(receipt ? "Read" : "Delivered").font(size: 12, relativeTo: .caption).foregroundStyle(Color.quietInk)
                    .padding(.trailing, 4).padding(.top, -2)   // 4: the same right edge as "Not delivered" and "Sending…"
                    .contentTransition(.opacity)
                    .animation(.snappy, value: receipt)
            }
            }
            .padding(.top, 2)   // 6 under the bubble
            .modifier(SendMorph(progress: (fresh && textShown) || sent ? morph : 1, lift: sentLift ?? lift, still: still))
            // "Sending…" to "Delivered" to "Read": the same height, and a fade between them.
            .animation(.easeOut(duration: 0.2), value: message.pending)
        }
        #if DEBUG
        .onAppear(perform: openWhy)
        #endif
        .sheet(isPresented: $whyShown) {
            WhySheet(why: message.why ?? "", src: message.src) { onTap(ActionButton(label: "Less of this", data: Self.lessOfThis(message))) }
        }
        // On the row, not the bubble: a bare link's bubble gives way to its card, and the card shares too.
        .sheet(item: $sharing) { ShareSheet(items: [$0]).presentationDetents([.medium, .large]) }
        .task(id: message.text) {
            // Otto's, changed since it came: more may follow, and half an address is no page to ask for.
            if !mine, let was = previewed, was != message.text {
                try? await Task.sleep(for: .seconds(1.5))
                if Task.isCancelled { return }
            }
            previewed = message.text
            guard let u = Self.previewURL(message) else { preview = nil; return }   // an edit that dropped the link drops its card
            // Late, it changes the row's height: on the thread's spring while the thread follows, so the end
            // stays put; reading up the thread, at once, so the row being read is held exactly.
            @MainActor func grows() -> Animation? { threadScroller?.springsRows == true && !still ? ThreadScroller.follow : nil }
            let cached = LinkMeta.cached(u)
            withAnimation(grows()) { preview = cached }
            if cached == nil { let p = await LinkMeta.load(u); withAnimation(grows()) { preview = p } }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bubbleWidth = $0 }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, beside)
        // Yours slide aside for the time; Otto's only as far as a wide time needs (large text).
        .modifier(SendTime(time: sentAt, free: mine ? 0 : max(0, rowWidth - bubbleWidth), reveal: threadScroller?.reveal))
        .scaleEffect(highlighted && !still ? 1.03 : 1, anchor: mine ? .trailing : .leading)
        .brightness(highlighted ? 0.12 : 0)
        // Its own: the thread's rows are hosted apart, so the highlight's animation doesn't reach them from outside.
        .animation(highlighted ? .easeOut(duration: 0.2) : .easeInOut(duration: 0.4), value: highlighted)
        // Swipe right to reply, as in Messages: the row follows the finger, an arrow
        // fills in behind it, and letting go past the mark picks it.
        .offset(x: swipe)
        .background(alignment: .leading) {
            let armed = swipe >= Self.replyAt
            Image(systemName: "arrowshape.turn.up.left.circle.fill")
                .font(.system(size: 24)).foregroundStyle(.secondary)
                .opacity(min(1, Double(swipe / Self.replyAt)))
                .scaleEffect(still ? 1 : armed ? 1.1 : 0.75)
                // Pops when the pull crosses the mark, with the haptic, rather than snapping.
                .animation(.spring(response: 0.25, dampingFraction: 0.55), value: armed)
                .offset(x: swipe - 32)
                .accessibilityHidden(true)
        }
        // The whole row takes the swipe, not just the bubble: yours start 105pt in from the edge.
        // Behind the row rather than its contentShape, which would cut off the replies' hitSlop below it.
        .background { Color.clear.contentShape(.rect) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .updating($dragging) { _, d, _ in d = true }
                .onChanged { g in
                    let t = g.translation
                    // Locked on the first move, so a drag that drifts diagonally keeps doing one thing.
                    if sideways == nil {
                        // Only on the message: the empty side of one of yours is the thread's, not a reply.
                        let onBubble = !mine || g.startLocation.x >= rowWidth - bubbleWidth - 8
                        sideways = t.width > 0 && t.width > abs(t.height) * 1.5 && onBubble
                        if sideways == true { onSwiping(true) }
                    }
                    guard sideways == true else { return }
                    // Follows the finger to the mark, then resists and eases to a stop 40pt on (Messages' rubber band).
                    let x = max(0, t.width)
                    swipe = x <= Self.replyAt ? x : Self.replyAt + 40 * (1 - exp(-(x - Self.replyAt) / 80))
                }
                .onEnded { g in
                    // Past the mark, or a quick flick that would have carried past it.
                    if sideways == true, swipe >= Self.replyAt || g.predictedEndTranslation.width > Self.replyAt * 1.5 {
                        if swipe < Self.replyAt { flicked += 1 }
                        reply()
                    }
                    settle()
                }
        )
        // A drag the system took away (the menu opening, a call) never ends: put the row back anyway.
        .onChange(of: dragging) { _, on in if !on { settle() } }
        // Gone mid-swipe (paged out, replaced): don't leave the thread unable to scroll.
        .onDisappear { if sideways == true { onSwiping(false) } }
        .sensoryFeedback(.impact(weight: .light), trigger: flicked)
        // A send that didn't make it, felt as it's marked (history that loads already failed isn't news).
        .sensoryFeedback(.error, trigger: message.failed == true) { _, new in new }
        .sensoryFeedback(.impact(weight: .light), trigger: swipe >= Self.replyAt) { _, new in new }
        .sensoryFeedback(.impact(weight: .light), trigger: reacted)
    }
}

extension VerticalAlignment {
    /// The middle of a message's first bubble (its photo, file, words, card or link card), for the time beside it.
    fileprivate enum BubbleMid: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    fileprivate static let bubbleMid = VerticalAlignment(BubbleMid.self)
}

extension View {
    /// Marks the middle of a message's first bubble for its time (SendTime). Only on the first: a stack averages
    /// every one it's given, which put the time between a link's words and its card.
    @ViewBuilder fileprivate func bubbleMid(_ first: Bool = true) -> some View {
        if first { alignmentGuide(.bubbleMid) { $0[VerticalAlignment.center] } } else { self }
    }
}

/// When the message was sent, slid in at the right edge while the thread is pulled left (TimeReveal), across from
/// the middle of its bubble. Yours slide aside with the pull, as in Messages; Otto's stay where they are unless the
/// time needs more than the empty space beside them (`free`). Its own view, so a pull runs only this, never the row.
private struct SendTime: ViewModifier {
    let time: String
    let free: CGFloat
    let reveal: TimeReveal?
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        let x = reveal?.x ?? 0
        content
            .offset(x: -max(0, x - free))
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: .bubbleMid)) {
                if let reveal, x > 0 {
                    Text(time)
                        .font(.system(size: reveal.fontSize)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize()
                        // Reduce Motion: in and out by fading, with its own animation (the thread's rows strip theirs).
                        .opacity(still && !reveal.shown ? 0 : 1)
                        .animation(.easeOut(duration: 0.2), value: reveal.shown)
                        .transition(still ? .opacity.animation(.easeOut(duration: 0.2)) : .identity)
                        .offset(x: reveal.width - x)
                        .accessibilityHidden(true)   // the bubble's label says it
                }
            }
    }
}

/// Asks the Mac for what's been typed in search, and shows a match from further back than the thread goes. (Its own
/// modifier: ChatView's chain is at the type-checker's limit.)
private struct OlderMatch: ViewModifier {
    @Binding var message: Message?
    let words: String
    let search: () async -> Void
    func body(content: Content) -> some View {
        content
            .task(id: words) { await search() }
            .sheet(item: $message) { m in
                NavigationStack {
                    MessagePage(message: m)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { message = nil } } }
                }
                .readingSheet()
                .presentationDragIndicator(.visible)
            }
    }
}

/// A reply landing and a job merging, as beats for the header's face and a tap you feel. A reply buzzes once,
/// softly; a catch-up that lands several at once, the first history, or a second bubble right behind the
/// first are no news. A send of yours that doesn't go through is a moment's failed look, no hop and no buzz.
private struct Beats: ViewModifier {
    let store: OttoStore
    @Binding var hops: Int
    @Binding var joys: Int
    @Binding var fails: Int
    @State private var lastHop = Date.distantPast
    /// On screen a second: what the saved thread already held when it loaded (an old failed send) is no news. Not
    /// `animated`, which waits for the first catch-up, and that never comes while the Mac is out of reach.
    @State private var settled = false

    func body(content: Content) -> some View {
        content
            .onChange(of: store.messages.count) { old, new in
                guard store.animated, new == old + 1, store.messages.last?.from == .otto,
                      Date.now.timeIntervalSince(lastHop) > 0.8 else { return }
                lastHop = .now
                hops += 1
            }
            // Only a job seen before as something else: the first list, full of old merges, is no news either.
            .onChange(of: store.jobs.byID) { old, new in
                if new.contains(where: { id, job in job.state == "merged" && old[id].map { $0.state != "merged" } == true }) { joys += 1 }
            }
            .onChange(of: store.messages.count { $0.from == .me && $0.failed == true }) { old, new in
                if settled, new > old { fails += 1 }
            }
            .task { try? await Task.sleep(for: .seconds(1)); settled = true }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: hops)
            .sensoryFeedback(.success, trigger: joys)
    }
}

/// A quote's small reply arrow, set on its first line.
private struct QuoteLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon.font(size: 9, weight: .semibold, relativeTo: .footnote)
            configuration.title
        }
    }
}

/// A photo, video or file Otto sent, or you did from another device. Photos and videos show inline and open in the media viewer, a Wallet pass opens
/// Add to Wallet, anything else opens in Quick Look.
/// A photo or video holds its place in a still box while its bytes download.
struct RemoteFileView: View {
    @Environment(OttoStore.self) private var store
    let file: RemoteFile
    /// You sent it, from another device.
    var mine = false
    /// Its number among the message's passes, when there's more than one.
    var passNumber: Int? = nil
    @State private var data: Data?
    @State private var thumb: UIImage?
    /// The server says it's gone (a 404).
    @State private var missing = false
    /// Anything else that kept it from loading: tap to retry, and it retries once the connection is back.
    @State private var failed = false
    @State private var tries = 0
    @State private var opening = false
    @State private var preview: URL?
    @State private var pass: PKPass?

    private var visual: Bool { file.kind == "image" || file.kind == "video" }
    private var isPass: Bool { file.name.lowercased().hasSuffix(".pkpass") }

    var body: some View {
        Group {
            if file.kind == "image", let data, let img = UIImage(data: data) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: 280, maxHeight: 340)
                    .clipShape(.rect(cornerRadius: Bubble.radius, style: .continuous))
                    .onTapGesture { MediaViewer.shared.start = file.id }
                    .accessibilityLabel(mine ? "You: photo" : "Otto: photo").accessibilityAddTraits([.isImage, .isButton])
            } else if file.kind == "video", let thumb {
                Image(uiImage: thumb).resizable().scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 320)
                    .overlay {
                        Image(systemName: "play.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 56, height: 56).glassEffect(.regular, in: .circle)
                    }
                    .clipShape(.rect(cornerRadius: Bubble.radius, style: .continuous))
                    .contentShape(.rect)
                    .onTapGesture { MediaViewer.shared.start = file.id }
                    .accessibilityLabel("Video, \(file.name)").accessibilityAddTraits(.isButton)
            } else if visual && !missing {
                // Still downloading, or couldn't be: a box the size of what's coming, in the photo's colour when it's known.
                Group {
                    if failed {
                        Button { tries += 1 } label: {
                            Text.couldntLoad.font(size: 13, relativeTo: .footnote).multilineTextAlignment(.center).padding(12)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.incomingBubble)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(file.kind == "video" ? "Couldn't load video. Retry" : "Couldn't load photo. Retry")
                    } else {
                        MediaPlaceholder(fill: MediaCache.tint(file.id) ?? .incomingBubble)
                            .accessibilityElement().accessibilityLabel(file.kind == "video" ? "Loading video" : "Loading photo")
                    }
                }
                .frame(width: file.kind == "video" ? 180 : MediaCache.box(file.id).width, height: file.kind == "video" ? 320 : MediaCache.box(file.id).height)
                .clipShape(.rect(cornerRadius: Bubble.radius, style: .continuous))
            } else {
                Button(action: open) {
                    HStack(spacing: 12) {
                        GlyphTile(symbol: missing ? "exclamationmark.triangle" : failed ? "arrow.clockwise" : isPass ? "wallet.pass" : "doc")
                            .opacity(opening ? 0 : 1).overlay { if opening { ProgressView().controlSize(.small) } }
                        if failed { Text.couldntLoad.lineLimit(1) }
                        else { Text(missing ? "\(file.name) — no longer available" : isPass ? (passNumber.map { "Add Pass \($0) to Apple Wallet" } ?? "Add to Apple Wallet") : file.name).lineLimit(2) }
                    }
                    .font(.body.leading(.tight)).multilineTextAlignment(.leading)
                    .padding(.leading, 8).padding(.trailing, Bubble.h).padding(.vertical, 8)
                    .background(.incomingBubble, in: .rect(cornerRadius: Bubble.radius, style: .continuous))
                }
                .tint(.primary)
                .disabled(missing || opening)
            }
        }
        .task(id: "\(file.id) \(tries)") {
            failed = false   // a file that isn't fetched until tapped just loses its error once the connection is back
            do {
                if file.kind == "video" {
                    if thumb == nil { thumb = try await MediaCache.thumbnail(file, from: store.backend); missing = thumb == nil }
                    return
                }
                if let hit = MediaCache.data[file.id] { data = hit; return }
                guard file.kind == "image" else { return }
                try await load()
            } catch { failed = !Task.isCancelled }
        }
        .onChange(of: store.connected) { if store.connected && failed { tries += 1 } }
        .quickLookPreview($preview)
        .sheet(item: $pass) { AddPassSheet(pass: $0).ignoresSafeArea() }
    }

    private func load() async throws {
        // The thread lays out whole, so every row asks at once; MediaCache fetches each file once.
        data = try await MediaCache.load(file, from: store.backend)
        missing = data == nil
    }

    private func open() {
        Task {
            opening = true; defer { opening = false }
            if data == nil {
                do { try await load(); failed = false } catch { failed = true; return }
            }
            guard let data else { return }
            if isPass, PKAddPassesViewController.canAddPasses(), let p = try? PKPass(data: data) { pass = p; return }
            let url = URL.temporaryDirectory.appending(path: file.name)
            try? data.write(to: url)
            preview = url
        }
    }
}

/// Your voice notes, kept on the phone so they play back. Otto's live on the server.
/// Your voice notes, kept in Application Support: iOS empties Caches when space runs low, and an
/// unsent note's audio is the only copy. Notes saved by older builds are still read from Caches.
/// Photos you sent, one JPEG per message in Application Support, out of the thread file.
enum ImageStore {
    static func url(_ id: UUID) -> URL {
        let dir = URL.applicationSupportDirectory.appending(path: "images", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "\(id.uuidString).jpg")
    }
    static func data(_ id: UUID) -> Data? { try? Data(contentsOf: url(id)) }
    /// True once it's on disk (already, or now).
    static func save(_ data: Data, for id: UUID) -> Bool {
        let u = url(id)
        return FileManager.default.fileExists(atPath: u.path) || (try? data.write(to: u, options: .atomic)) != nil
    }
}

enum VoiceStore {
    static func url(_ id: UUID) -> URL {
        let dir = URL.applicationSupportDirectory.appending(path: "voice", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "\(id.uuidString).m4a")
    }
    static func data(_ id: UUID) -> Data? {
        (try? Data(contentsOf: url(id))) ?? (try? Data(contentsOf: .cachesDirectory.appending(path: "voice-\(id.uuidString).m4a")))
    }
}

/// A voice note: play, a waveform that fills as it plays, the length.
private struct VoiceRow: View {
    @Environment(OttoStore.self) private var store
    /// The play button grows with the length beside it.
    @ScaledMetric(relativeTo: .subheadline) private var disc: CGFloat = 34
    let message: Message
    let mine: Bool
    @State private var duration: TimeInterval?
    /// The clip couldn't be fetched from the Mac (not sample data, not one still on its way).
    @State private var missing = false
    /// Peak per slice, 0…1, read from the audio itself. Flat until it's decoded.
    @State private var levels: [CGFloat]?
    private var player: AudioPlayer { .shared }
    @Environment(\.accessibilityReduceMotion) private var still
    private var key: String { message.audio?.id ?? message.id.uuidString }

    var body: some View {
        let playing = player.playing == key
        // Paused, the bars stay filled to where it stopped; a clip that wouldn't load says so where its length was.
        let held = player.paused == key, failed = player.failed == key
        let ink: Color = mine ? .onMine : .primary
        // Otto's text is in, its voice isn't yet: a row of dots that breathes until the clip lands.
        let waiting = !mine && message.audio == nil
        HStack(spacing: 10) {
            Button { Task { await player.toggle(key, load: load) } } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: disc * 13 / 34, weight: .bold))
                    .foregroundStyle(mine ? Color.mine : .incomingBubble)
                    .frame(width: disc, height: disc)
                    .background(ink, in: .circle)
                    .contentTransition(still ? .opacity : .symbolEffect(.replace))
                    .opacity(waiting ? 0.4 : 1)
                    // A 44pt target around the 34pt disc; the bubble's padding has the room.
                    .padding(5).contentShape(.rect).padding(-5)
            }
            .accessibilityLabel(playing ? "Pause voice message" : failed ? "Couldn’t play. Try again" : held ? "Resume voice message" : "Play voice message")
            .buttonStyle(.press)
            .disabled(waiting)
            // Reduce Motion: the waiting row holds still at half strength instead of breathing.
            TimelineView(.animation(paused: !playing && (!waiting || still))) { tl in
                let done = playing || held ? player.progress : 0
                let t = tl.date.timeIntervalSinceReferenceDate
                DotWave(levels: levels ?? [], columns: Self.slices, ink: ink) { i in
                    waiting ? (still ? 0.3 : 0.2 + 0.25 * (1 + sin(t * 4 - Double(i) * 0.45)) / 2)
                        : Double(i) / Double(Self.slices) < done || done == 0 ? 1 : 0.5
                }
            }
            if failed {
                Text("Couldn’t play").font(size: 14, weight: .medium, relativeTo: .subheadline).foregroundStyle(ink)
            } else {
                // One slot for the clip's length and, while it plays or is paused part-way, how fast (a tap goes
                // 1×, 1.5×, 2×). Both are always laid out, so the bubble is the same size at rest and playing: in
                // a bubble that grew, the pause button would move out from under the finger that pressed play.
                let active = playing || held
                ZStack(alignment: .trailing) {
                    if missing, duration == nil {
                        Text("Not downloaded").font(size: 14, weight: .medium, relativeTo: .subheadline).foregroundStyle(ink.opacity(0.7))
                    }
                    if let duration {
                        Text(Duration.seconds(duration.rounded()).formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit().font(size: 14, weight: .medium, relativeTo: .subheadline)
                            .foregroundStyle(ink)
                            .opacity(active ? 0 : 1).accessibilityHidden(active)
                    }
                    // The button exists only while it can do something. Its label, hidden, holds the slot open the
                    // rest of the time (.hidden() takes it out of VoiceOver and touches too; an invisible button
                    // was still found by assistive tools).
                    let speed = Text("\(player.rate.formatted())×")
                        .monospacedDigit().font(size: 12, weight: .semibold, relativeTo: .caption)
                        .foregroundStyle(ink)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(ink.opacity(0.18), in: .capsule)
                    speed.hidden()
                    if active {
                        Button { player.nextRate() } label: {
                            speed.padding(.vertical, 10).padding(.horizontal, 4).contentShape(.rect).padding(.vertical, -10).padding(.horizontal, -4)
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel("Playback speed")
                        .accessibilityValue("\(player.rate.formatted()) times")
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: active)
            }
        }
        .padding(.vertical, 2)
        // Again on each connect: a clip that couldn't be fetched (says so where its length goes) is tried once the Mac is back.
        .task(id: "\(key) \(store.connected)") {
            guard duration == nil else { return }
            guard let d = await load() else { missing = !waiting && !(store.backend is MockBackend); return }
            missing = false
            duration = (try? AVAudioPlayer(data: d))?.duration
            let ext = message.audio.map { ($0.name as NSString).pathExtension } ?? "m4a"
            levels = await Task.detached { Self.levels(d, ext: ext.isEmpty ? "m4a" : ext) }.value
        }
    }

    private func load() async -> Data? {
        if let local = VoiceStore.data(message.id) { return local }
        guard let a = message.audio else { return nil }
        return try? await MediaCache.load(a, from: store.backend)   // every row asks on appear, for its length
    }

    static let slices = 24

    /// The loudest sample in each slice of the note, scaled so the loudest slice is 1.
    /// Nil when the audio can't be decoded, which leaves the bars flat.
    nonisolated static func levels(_ data: Data, ext: String) -> [CGFloat]? {
        // AVAudioFile only reads from disk, and goes by the extension.
        let url = URL.temporaryDirectory.appending(path: "wave-\(UUID().uuidString).\(ext)")
        guard (try? data.write(to: url)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let file = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buf)) != nil,
              let ch = buf.floatChannelData?[0] else { return nil }
        let n = Int(buf.frameLength), step = n / slices
        guard step > 0 else { return nil }
        let peaks = (0..<slices).map { i in
            var m: Float = 0
            for j in stride(from: i * step, to: (i + 1) * step, by: 8) { m = max(m, abs(ch[j])) }
            return CGFloat(m)
        }
        guard let top = peaks.max(), top > 0 else { return nil }
        return peaks.map { $0 / top }
    }
}

/// Sound as columns of dots, louder ones taller, mirrored about the middle row: a voice note, and the microphone while one
/// records. Unlit dots stay faintly there, so a quiet stretch still reads as sound that was quiet.
struct DotWave: View {
    /// 0…1 a column; past the end, silence.
    let levels: [CGFloat]
    let columns: Int
    let ink: Color
    var rows = 5
    /// How strong a column's lit dots are.
    var strength: (Int) -> Double = { _ in 1 }
    private let dot: CGFloat = 3, gap: CGFloat = 1.5

    var body: some View {
        Canvas { ctx, _ in
            let mid = rows / 2
            for i in 0..<columns {
                let reach = Int((CGFloat(mid) * (i < levels.count ? min(1, max(0, levels[i])) : 0)).rounded())
                for r in 0..<rows {
                    let lit = abs(r - mid) <= reach
                    let box = CGRect(x: CGFloat(i) * (dot + gap), y: CGFloat(r) * (dot + gap), width: dot, height: dot)
                    ctx.fill(Path(ellipseIn: box), with: .color(ink.opacity(lit ? strength(i) : 0.16)))
                }
            }
        }
        .frame(width: CGFloat(columns) * (dot + gap) - gap, height: CGFloat(rows) * (dot + gap) - gap)
        .accessibilityHidden(true)
    }
}

@MainActor @Observable final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayer()
    /// The RemoteFile id playing now.
    private(set) var playing: String?
    /// The clip held where it was paused: its next tap goes on from there.
    private(set) var paused: String?
    /// The clip that couldn't be loaded or played, until it's tapped again: its row says so.
    private(set) var failed: String?
    /// 1×, 1.5× or 2×: kept from clip to clip and across launches, as Messages keeps it.
    private(set) var rate: Float = { let r = UserDefaults.standard.float(forKey: "otto.voiceRate"); return r > 0 ? r : 1 }()
    @ObservationIgnored private var player: AVAudioPlayer?

    #if DEBUG
    /// `-voicePaused`: the demo reply's clip held part-way, for a screenshot of the speed button.
    override init() { super.init(); if CommandLine.arguments.contains("-voicePaused") { paused = "demo-voice" } }
    #endif

    func nextRate() {
        rate = rate == 1 ? 1.5 : rate == 1.5 ? 2 : 1
        UserDefaults.standard.set(rate, forKey: "otto.voiceRate")
        player?.rate = rate
    }

    func toggle(_ id: String, load: () async -> Data?) async {
        if playing == id { player?.pause(); playing = nil; paused = id; Speaker.give(.clip); return }
        if paused == id, let p = player { paused = nil; playing = id; await play(p, id); return }
        drop()
        failed = nil
        guard let data = await load(), let p = try? AVAudioPlayer(data: data) else { failed = id; if player == nil { Speaker.give(.clip) }; return }
        p.delegate = self
        p.enableRate = true
        p.rate = rate
        player = p
        playing = id
        await play(p, id)
    }

    /// The session is taken every time it plays: a voice note, or the session held ready for one, may have had it since.
    private func play(_ p: AVAudioPlayer, _ id: String) async {
        await Speaker.take(.clip)
        if player === p, playing == id { p.play() }   // not paused or stopped meanwhile
    }

    private func drop() { player?.stop(); player = nil; playing = nil; paused = nil }
    func stop() { drop(); Speaker.give(.clip) }

    /// What's playing waits where it is: a voice note is starting.
    func hold() { if let id = playing { player?.pause(); playing = nil; paused = id; Speaker.leave(.clip) } }

    /// 0…1 through what's playing. Not observed: read it from a TimelineView.
    var progress: Double {
        guard let p = player, p.duration > 0 else { return 0 }
        return p.currentTime / p.duration
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor in if player === p { stop() } }
    }
}

extension View {
    /// A voice note that couldn't start recording says why, and where to fix it.
    func micProblem(_ recorder: VoiceRecorder) -> some View {
        alert(recorder.problem == .denied ? "Otto can’t use the microphone" : "Couldn’t start recording",
              isPresented: Binding(get: { recorder.problem != nil }, set: { if !$0 { recorder.problem = nil } })) {
            if recorder.problem == .denied {
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                Button("Not Now", role: .cancel) {}
            } else { Button("OK") {} }
        } message: {
            Text(recorder.problem == .denied ? "Turn on Microphone for Otto in Settings to send voice notes."
                 : "Something else may be using the microphone. Try again in a moment.")
        }
    }
}

/// A sent bubble rising out of the composer: at 0 it sits on the text field, at 1 in its place, on the thread's own
/// spring so it moves with the thread. Its width is FieldWide's. Reduce Motion: it only fades in.
struct SendMorph: ViewModifier, Animatable {
    var progress: Double
    /// From the row's bottom down to the text field's.
    var lift: CGFloat
    var still = false
    var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let q = 1 - min(max(progress, 0), 1)
        content.opacity(still ? 1 - q : 1).offset(y: still ? 0 : lift * q)
    }
}

/// A sent bubble's outline on its way out of the field: `wide` 1 is as wide as the field (grown to the left, the right
/// edge where it ends), 0 its own width. Drawn, not laid out, so nothing around it moves.
private struct FieldWide: Shape {
    let mine: Bool
    let tail: Bool
    var wide: Double
    /// The field's width.
    let field: CGFloat
    var animatableData: Double { get { wide } set { wide = newValue } }
    func path(in r: CGRect) -> Path {
        let extra = max(0, field - r.width) * wide
        return BubbleShape(mine: mine, tail: tail).path(in: CGRect(x: r.minX - extra, y: r.minY, width: r.width + extra, height: r.height))
    }
}

/// The words of a sent bubble on its way out of the field: where the field had them (past the plus) at 1, in the
/// bubble at 0, with FieldWide.
private struct FromField: ViewModifier, Animatable {
    var wide: Double
    let field: CGFloat
    var animatableData: Double { get { wide } set { wide = newValue } }
    func body(content: Content) -> some View {
        content.visualEffect { [wide, field] c, g in c.offset(x: -max(0, field - g.size.width - ComposerUI.textInset + Bubble.h) * wide) }
    }
}

struct Blurred: ViewModifier { let radius: CGFloat; func body(content: Content) -> some View { content.blur(radius: radius) } }

/// A reply taking the place of rows `height` tall (the dots, and the thinking bubble going with them): drawn with its
/// bottom edge where theirs was, while the scroller carries the thread to the new end on the same spring. A
/// geometry effect sized by the row itself: a GeometryReader in a transition kept SwiftUI from animating it at all.
struct HoldsBottom: GeometryEffect {
    let height: CGFloat
    var progress: CGFloat
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: -(size.height - height) * (1 - progress)))
    }
}

/// Otto writing its message: a dot opens into the bubble of typing dots, in the bubble's own grey throughout (Claude
/// Duet's sequence). The message grows out of it when it lands (Row.grow); without one it fades. Reduce Motion: it
/// fades in, open.
struct ComposingDots: View {
    /// Open: three dots wide, and one line of a reply tall (`body`).
    static let width: CGFloat = 29 + 2 * Bubble.h
    /// One line of a reply's bubble, for the reply growing out of the dots (OutOfDots); the dots measure theirs.
    static var lineHeight: CGFloat { UIFont.preferredFont(forTextStyle: .body).lineHeight + 2 * Bubble.v }
    @State private var open: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        // As tall as a one-line reply (its words' font and padding, unseen): one taking the dots' place leaves the
        // thread where it is.
        Text(verbatim: "A").font(.body.leading(.tight)).padding(.vertical, Bubble.v).hidden()
            .frame(width: Self.width)
            .overlay(alignment: .leading) { Opening(progress: still ? 1 : open) }
            .opacity(still ? open : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            // About 0.3 s from the dot to the open bubble, as long as Duet's dot takes to cross to its place.
            .onAppear { withAnimation(still ? .easeOut(duration: 0.2) : .spring(response: 0.6, dampingFraction: 0.9)) { open = 1 } }
            .accessibilityElement()
            .accessibilityLabel("Otto is writing")
    }

    /// Up to a quarter: the dot appears. Then it widens into the bubble, and the dots and the tail come in at the end.
    private struct Opening: View, Animatable {
        var progress: CGFloat
        var animatableData: CGFloat { get { progress } set { progress = newValue } }
        var body: some View {
            let p = min(max(progress, 0), 1), q = max(0, (p - 0.25) / 0.75)
            ZStack(alignment: .leading) {
                Widening(dot: 8 * min(1, p * 4), open: q).fill(.incomingBubble)
                BubbleShape(mine: false, tail: true).fill(.incomingBubble).opacity(max(0, (q - 0.7) / 0.3))
                TypingDots().frame(width: 29, height: 7).padding(.leading, Bubble.h).opacity(max(0, (q - 0.6) / 0.4))
            }
        }
    }

    /// The dot, `dot` wide, opened `open` of the way into a capsule as big as its frame, from its leading edge.
    private struct Widening: Shape {
        let dot: CGFloat
        let open: CGFloat
        func path(in r: CGRect) -> Path {
            let w = dot + (r.width - dot) * open, h = dot + (r.height - dot) * open
            return Path(roundedRect: CGRect(x: r.minX, y: r.midY - h / 2, width: w, height: h), cornerRadius: h / 2)
        }
    }
}

/// A reply's bubble growing out of the dots: at 0 the dots' bubble on the reply's bottom-left corner, at 1 all of it.
private struct OutOfDots: Shape {
    var width: CGFloat
    var height: CGFloat
    let tail: Bool
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(width, height) }
        set { width = newValue.first; height = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        guard width < 1 || height < 1 else { return Path(r.insetBy(dx: -10_000, dy: -10_000)) }   // nothing cut, a sent bubble's field-wide start included
        let fw = ComposingDots.width, fh = min(r.height, ComposingDots.lineHeight)
        let w = fw + (r.width - fw) * width, h = fh + (r.height - fh) * height
        return BubbleShape(mine: false, tail: tail).path(in: CGRect(x: r.minX, y: r.maxY - h, width: w, height: h))
    }
}

/// Rounded bubble; the last one in a run gets a tail curling out of its bottom corner.
struct BubbleShape: Shape {
    let mine: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        let p = Path(roundedRect: rect, cornerRadius: Bubble.radius, style: .continuous)
        guard tail else { return p }
        // Drawn for the left side, mirrored for yours. Union, not addPath: opposite
        // It leaves the bubble where its side is still straight (the corner's widest point), and its underside
        // curls up a point or two before it settles, level, into the bottom edge. Starting and ending inside the
        // corner left a waist above the tail and a 1.5pt notch under it, where the two outlines crossed; dead flat,
        // the underside read as a foot.
        var t = Path()
        let x = rect.minX, r = Bubble.radius + 1
        t.move(to: CGPoint(x: x, y: rect.maxY - r))
        t.addCurve(to: CGPoint(x: x - 5.5, y: rect.maxY - 1),
                    control1: CGPoint(x: x, y: rect.maxY - 8), control2: CGPoint(x: x - 2, y: rect.maxY - 2))
        t.addCurve(to: CGPoint(x: x + r, y: rect.maxY),
                    control1: CGPoint(x: x + 3, y: rect.maxY - 3), control2: CGPoint(x: x + 12, y: rect.maxY))
        t.addLine(to: CGPoint(x: x + r, y: rect.maxY - r))
        t.closeSubpath()
        if mine {
            t = t.applying(CGAffineTransform(translationX: rect.maxX + rect.minX, y: 0).scaledBy(x: -1, y: 1))
        }
        return p.union(t)
    }
}

/// What a bubble lifts as in its menu: the bubble, its tail, and the tapback on its corner
/// (the 14pt above it is the badge's room; see Tapback for where it sits).
struct BubblePreview: Shape {
    let mine: Bool
    var tail = false
    let badge: Bool
    /// A photo or card: a plain rounded rect of this radius instead of a bubble.
    var corner: CGFloat? = nil
    func path(in rect: CGRect) -> Path {
        let bubble = rect.inset(by: UIEdgeInsets(top: badge ? 14 : 0, left: 0, bottom: 0, right: 0))
        let p = corner.map { Path(roundedRect: bubble, cornerRadius: $0, style: .continuous) }
            ?? BubbleShape(mine: mine, tail: tail).path(in: bubble)
        guard badge else { return p }
        let c = CGPoint(x: mine ? bubble.minX + 2 : bubble.maxX - 2, y: bubble.minY - 1)
        return p.union(Path(ellipseIn: CGRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32)))
    }
}

/// Long press on a photo or file: the same tapback palette a text bubble has. `badge` puts the
/// reaction on this one when there's no text bubble to carry it.
private struct Reactable: ViewModifier {
    let message: Message
    let badge: Bool
    let reactor: String
    let react: (String) -> Void
    let reply: () -> Void
    var pin: PinChoice? = nil
    /// A photo copies as the picture; other files have nothing to copy.
    var copy: (() -> Void)? = nil
    /// Why Otto sent it, on a component (a bubble's menu has its own).
    var why: (() -> Void)? = nil
    func body(content: Content) -> some View {
        let shown = badge && message.reaction != nil
        content
            // Before the menu, so it lifts with its tapback, like a text bubble.
            .overlay(alignment: message.from == .me ? .topLeading : .topTrailing) {
                if badge, let r = message.reaction { Tapback(emoji: r, mine: message.from == .me) }
            }
            .padding(.top, shown ? 14 : 0)
            .contentShape(.contextMenuPreview, BubblePreview(mine: message.from == .me, badge: shown, corner: Bubble.radius))
            .contextMenu {
                Row.palette(message, react: react)
                Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply)
                if let pin { pin.button }
                if let copy { Button("Copy", systemImage: "doc.on.doc", action: copy) }
                if let why { Divider(); Button("Why this?", systemImage: "questionmark.circle", action: why) }
            }
            // The message's own actions once (where the tapback sits); a photo's Copy on every photo.
            .modifier(SpokenActions(message: message, label: nil, reactor: reactor, react: react, reply: reply, copy: copy,
                                    extra: (pin.map { [($0.label, $0.toggle)] } ?? []) + (why.map { [("Why this?", $0)] } ?? []), enabled: badge))
    }
}

/// A bubble's menu, for VoiceOver: Reply, the tapbacks (Otto's messages), Copy and the rest as
/// actions, and the tapback, with whose it is, as its value.
private struct SpokenActions: ViewModifier {
    let message: Message
    /// Makes the bubble one element read as this; nil leaves its elements as they are.
    let label: String?
    let reactor: String
    let react: (String) -> Void
    let reply: () -> Void
    let copy: (() -> Void)?
    let extra: [(String, () -> Void)]
    /// Off where another part of the same message already carries them, so they're said once.
    var enabled = true
    func body(content: Content) -> some View {
        if !enabled {
            // Only what's this part's own: a photo's Copy.
            if let copy { content.accessibilityAction(named: "Copy", copy) } else { content }
        } else {
            labelled(content)
                // When it was sent, unless the label already says it (a text bubble's does): a photo, file, card or
                // bare link carries it here, once per message, as the thread pulled left shows it.
                .accessibilityValue([message.reaction.map { "\(Row.tapbackNames[$0] ?? $0) from \(reactor)" },
                                     label == nil ? message.date.formatted(date: .omitted, time: .shortened) : nil]
                    .compactMap { $0 }.joined(separator: ", "))
                .accessibilityAction(named: "Reply", reply)
                .accessibilityActions {
                    if message.from == .otto {
                        ForEach(Row.tapbacks, id: \.self) { e in
                            let name = Row.tapbackNames[e] ?? e
                            Button(message.reaction == e ? "Remove \(name)" : name) { react(e) }
                        }
                    }
                    if let copy { Button("Copy", action: copy) }
                    ForEach(extra.indices, id: \.self) { i in Button(extra[i].0, action: extra[i].1) }
                }
        }
    }
    @ViewBuilder private func labelled(_ content: Content) -> some View {
        if let label { content.accessibilityElement(children: .combine).accessibilityLabel(label) } else { content }
    }
}

/// The tapback on a bubble's corner: Otto's on yours in grey, yours on Otto's in your bubble's colour.
private struct Tapback: View {
    let emoji: String
    /// On your bubble, so it's Otto's.
    let mine: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Text(emoji).font(.system(size: 16))
            .frame(width: 32, height: 32)
            .background(mine ? Color.incomingBubble : Color.mine, in: .circle)
            .overlay(Circle().strokeBorder(Color.ground, lineWidth: 2.5))
            .offset(x: mine ? -14 : 14, y: -17)
            // Pops onto the corner with a little overshoot, and a new pick pops in over the old.
            .id(emoji)
            .transition(still ? .opacity
                        : .scale(scale: 0.3, anchor: mine ? .bottomTrailing : .bottomLeading).combined(with: .opacity)
                            .animation(.spring(response: 0.35, dampingFraction: 0.6)))
            .accessibilityHidden(true)   // the bubble says it, as its value
    }
}

extension View {
    /// The bubble's long-press menu; a long bubble lifts as `preview` instead of itself.
    @ViewBuilder func bubbleMenu<M: View, P: View>(long: Bool, @ViewBuilder _ menu: () -> M, @ViewBuilder preview: () -> P) -> some View {
        if long { contextMenu(menuItems: menu, preview: preview) } else { contextMenu(menuItems: menu) }
    }

    /// `.system(size:)` that follows the reader's text size, scaling the way `style` does.
    /// Exactly `size` at the default text size, so the metrics measured off Messages hold there.
    /// (A text style itself would bring its own line spacing, taller than Messages' when text wraps.)
    func font(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil, relativeTo style: Font.TextStyle) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design, style: style))
    }

    /// A 44pt-tall tap target for a line of text under a bubble, without moving the text.
    /// It reaches up only across the 6pt gap, never onto the bubble (its double-tap and menu),
    /// and 8pt each side, half the 16pt between suggested replies. Down, it stops where the
    /// next row starts (4–10pt on); on the newest message it runs into the composer's empty
    /// top strip, which DockView hands back to the thread: the full 44 with the keyboard down,
    /// about 30 while typing (the composer keeps its strip then).
    func hitSlop() -> some View {
        background(alignment: .top) {
            Color.clear.contentShape(.rect).frame(minHeight: 44)
                .padding(EdgeInsets(top: -6, leading: -8, bottom: 0, trailing: -8))
        }
    }
}

private struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight?
    let design: Font.Design?
    init(size: CGFloat, weight: Font.Weight?, design: Font.Design?, style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.design = design
    }
    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight, design: design)) }
}

/// Otto's to-do list for the reply, while it works: the only bubble in the thread then (the step is in the header).
/// A window three rows tall onto the list (TodoWindow), under the helpers' rows if there are any. One width the
/// whole time, so a to-do ticked, started or added never moves the thread.
struct TodoBubble: View {
    let todos: [TodoItem]
    /// Otto's helpers, a row each over the list (Helpers.swift).
    var helpers: [Helper] = []
    /// The last list there was: the bubble can outlast it by a moment (ThinkingShow's minimum) on its way out.
    @State private var last: [TodoItem] = []
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !helpers.isEmpty { HelperList(helpers: helpers).transition(.opacity) }
            TodoWindow(items: todos.isEmpty ? last : todos)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, Bubble.h).padding(.vertical, 14)
        // One width while the list changes: as wide as any bubble of Otto's gets, stopping at the row's inset
        // (Bubble.inset); at the accessibility sizes the whole row, as a message's bubble takes.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BubbleShape(mine: false, tail: true).fill(.incomingBubble))
        .padding(.trailing, type.isAccessibilitySize ? 0 : Bubble.inset)
        // Under Reduce Motion the rows change at once; this would otherwise override the thread's nil.
        .animation(still ? nil : ThreadScroller.follow, value: helpers)
        .onChange(of: todos, initial: true) { if !todos.isEmpty { last = todos } }
    }
}

/// Otto's to-do list seen through a window three rows tall: the one in progress in the middle row, the last done
/// above it, the next below, clamped at the ends of the list. It glides to whichever to-do changes. Cut with a mask,
/// not painted over: an outer row fades across its whole height, only on a side that hides more of the list. Three
/// or fewer: the list itself, no fades, no count. The count ("3 of 27") opens the whole list in place.
struct TodoWindow: View {
    let items: [TodoItem]
    static let rows = 3, openRows = 8
    /// `-todoWindowOpen`: open, for screenshots.
    @State private var open = ProcessInfo.processInfo.arguments.contains("-todoWindowOpen")
    /// The window's first row as last laid out, to tell a short step from a long hop.
    @State private var was = 0
    @ScaledMetric(relativeTo: .subheadline) private var row: CGFloat = 20
    /// TodoList's own spacing: the pitch the window steps by is a row and this.
    private let gap: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var still

    /// The window's first row: one above the to-do in progress (or the last done), clamped to the list.
    static func top(_ items: [TodoItem]) -> Int {
        guard items.count > rows else { return 0 }
        let at = items.firstIndex { $0.status == .in_progress } ?? items.lastIndex { $0.status == .completed } ?? 0
        return min(max(at - (rows - 1) / 2, 0), items.count - rows)
    }

    var body: some View {
        let n = items.count, windowed = n > Self.rows, step = row + gap
        let top = Self.top(items), hop = abs(top - was)
        HStack(alignment: .top, spacing: 8) {
            Group {
                if open && windowed {
                    // The whole list, rows wrapping, eight rows tall at most and scrolled inside.
                    ScrollView { TodoList(items: items).frame(maxWidth: .infinity, alignment: .leading) }
                        .scrollIndicators(.hidden)
                        .frame(height: CGFloat(min(n, Self.openRows)) * step - gap)
                        .mask(fades(top: false, bottom: n > Self.openRows, edge: step))
                } else {
                    TodoList(items: items, row: row)
                        .offset(y: -CGFloat(top) * step)
                        // A short step on the thread's own spring; a long hop takes longer, eased at both ends. Inside
                        // the thread's animation for the list, so this one wins. Reduce Motion: the window jumps.
                        .animation(still ? nil : hop > 3 ? .timingCurve(0.77, 0, 0.175, 1, duration: min(0.95, 0.38 + 0.034 * Double(hop)))
                                                         : ThreadScroller.follow, value: top)
                        .frame(height: CGFloat(min(n, Self.rows)) * step - gap, alignment: .top)
                        .clipped()
                        .mask(fades(top: windowed && top > 0, bottom: windowed && top < n - Self.rows, edge: step))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if windowed { count }
        }
        .onChange(of: top) { was = top }
        .onChange(of: windowed) { if !windowed { open = false } }
    }

    /// Opaque where the list shows; an edge row's height fading out on a side that hides more.
    private func fades(top: Bool, bottom: Bool, edge: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom); Color.black.opacity(top ? 0 : 1) }
                .frame(height: edge)
            Color.black
            ZStack { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom); Color.black.opacity(bottom ? 0 : 1) }
                .frame(height: edge)
        }
        // A fade comes and goes as the window reaches an end, under Reduce Motion too.
        .animation(.easeOut(duration: 0.2), value: top)
        .animation(.easeOut(duration: 0.2), value: bottom)
    }

    /// "3 of 27", over the list's trailing edge; opens and closes the whole list.
    private var count: some View {
        let done = items.count { $0.status == .completed }
        return Button { withAnimation(still ? .easeOut(duration: 0.2) : ThreadScroller.follow) { open.toggle() } } label: {
            HStack(spacing: 3) {
                Text("\(done) of \(items.count)").monospacedDigit()
                    .contentTransition(still ? .opacity : .numericText(value: Double(done)))
                Image(systemName: open && still ? "chevron.up" : "chevron.down")
                    .font(size: 9, weight: .semibold, relativeTo: .caption2)
                    .rotationEffect(.degrees(open && !still ? 180 : 0))
            }
            .font(size: 12, weight: .medium, relativeTo: .caption)
            .foregroundStyle(.secondary)
            // Whole, and no bigger than bar text: past that it took the rows' room.
            .fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(height: row)
            // 44pt to tap without growing the bubble: the area reaches into its padding and the gap above it.
            .padding(.vertical, 13).padding(.horizontal, 10).contentShape(.rect).padding(.vertical, -13).padding(.horizontal, -10)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(done) of \(items.count) to-dos done"))
        .accessibilityValue(open ? Text("Expanded") : Text("Collapsed"))
        .accessibilityHint(open ? Text("Shows three") : Text("Shows the whole list"))
    }
}

#if DEBUG
/// The one runnable check: the window's place on the list. Run with `-todoCheck`; it asserts and prints "todo check ok".
enum TodoWindowCheck {
    static func run() {
        func list(_ n: Int, at: Int?, done: Int = 0) -> [TodoItem] {
            (0..<n).map { TodoItem(text: "\($0)", status: $0 == at ? .in_progress : $0 < (at ?? done) ? .completed : .pending) }
        }
        let cases: [([TodoItem], Int)] = [
            (list(1, at: 0), 0), (list(3, at: 2), 0),                        // no window
            (list(9, at: 0), 0), (list(9, at: 1), 0), (list(9, at: 4), 3),   // the one in progress in the middle row…
            (list(9, at: 8), 6), (list(30, at: 15), 14),                     // …clamped at the end
            (list(9, at: nil), 0), (list(9, at: nil, done: 9), 6),           // none started; all done: the last done
            (list(9, at: nil, done: 5), 3),                                  // between two: the last done in the middle
        ]
        for (items, top) in cases { assert(TodoWindow.top(items) == top, "\(items.map(\.status)) → \(TodoWindow.top(items)), not \(top)") }
        print("todo check ok")
    }
}
#endif

/// The browser tile with its picture decoded (OttoStore.browser).
struct LiveBrowser: Equatable {
    let tile: BrowserTile
    let shot: UIImage?
}

/// What Otto is doing in Chrome: the latest screenshot, rounded, with its caption under it. A new
/// frame cross-fades in over the last; the box keeps its size with or without a picture, since
/// frames land every second in a thread pinned to the bottom.
struct BrowserTileView: View {
    let browser: LiveBrowser
    /// Across all of the column it's in (the talk screen), not 60% of the screen as in the thread.
    var full = false

    var body: some View {
        if full { tile } else {
            tile.containerRelativeFrame(.horizontal, alignment: .leading) { w, _ in w * 0.72 }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)   // the row's width takes the tap, as before
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 6) {
            // A ZStack, so old and new frames overlap while they cross-fade.
            ZStack { BrowserShot(shot: browser.shot).id(browser.tile.ts).transition(.opacity) }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(.rect(cornerRadius: Bubble.radius, style: .continuous))
                // Opacity only, so Reduce Motion keeps it as is.
                .animation(.easeOut(duration: 0.3), value: browser.tile.ts)
            Text(browser.tile.caption)
                .font(size: 14, relativeTo: .subheadline)
                .foregroundStyle(Color.quietInk)
                .lineLimit(2, reservesSpace: true)
        }
        .contentShape(.rect)
    }
}

/// The screenshot, or a globe where there's none to show (none yet, or a sign-in or payment page).
private struct BrowserShot: View {
    let shot: UIImage?

    var body: some View {
        Color.panel
            .overlay {
                if let shot { Image(uiImage: shot).resizable().scaledToFill() }
                else { Image(systemName: "globe").font(.system(size: 24, weight: .regular)).foregroundStyle(.tertiary) }
            }
            // A hairline in pure black or white, so a white page doesn't melt into a light thread.
            .overlay { RoundedRectangle(cornerRadius: Bubble.radius, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

/// The tile, full screen: the page as big as it fits, still live while Otto works, and the last
/// frame kept once it's done. A tap anywhere closes it.
struct BrowserFullScreen: View {
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var shown: LiveBrowser?
    /// You have the page: taps and typing go to it, and Otto waits until you hand it back.
    @State private var holding = false
    @State private var busy = false
    @State private var typed = ""
    /// The last thing the Mac didn't take, said under the picture until the next one lands.
    @State private var problem: String?
    /// Where the last tap landed, as fractions of the picture: a ring there, since the page itself answers a second later.
    @State private var tapped: UnitPoint?
    @FocusState private var typing: Bool
    /// A frame has said the page is held. After that, one that doesn't means the Mac took it back.
    @State private var confirmed = false
    /// The inputs still on their way, as a chain (see `send`), and whether typing is among them.
    @State private var queue: Task<Void, Never>?
    @State private var typingOut = false
    /// Goes up each time the Mac doesn't confirm an input: anything queued before that is dropped (see `send`).
    @State private var unsure = 0
    /// Pinched in to read or hit something small, and dragged around while in. Held across frames.
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan = CGSize.zero
    @State private var panBase = CGSize.zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
                // Watching, a tap anywhere closes it. Holding, only the close button does: taps belong to the page.
                .onTapGesture { if !holding { dismiss() } }
            if let shown {
                VStack(spacing: 14) {
                    Spacer(minLength: 0)
                    ZStack {
                        Group {
                            if let shot = shown.shot { Image(uiImage: shot).resizable() }
                            else { BrowserShot(shot: nil) }
                        }
                        .id(shown.tile.ts)
                        .transition(.opacity)
                    }
                    .aspectRatio(shown.shot.map { $0.size.width / max($0.size.height, 1) } ?? 16 / 10, contentMode: .fit)
                    .overlay {
                        GeometryReader { g in
                            if let tapped {
                                Circle().strokeBorder(.white, lineWidth: 2 / zoom).frame(width: 28 / zoom, height: 28 / zoom)
                                    .position(x: tapped.x * g.size.width, y: tapped.y * g.size.height)
                                    .transition(.opacity)
                            }
                        }
                    }
                    .scaleEffect(zoom).offset(pan)
                    .overlay {
                        // The gestures sit on the frame, not on the zoomed picture, so nothing outside it is ever hit.
                        GeometryReader { g in
                            // The picture is the page: a tap on it is a tap there, wherever it's been zoomed and dragged to.
                            Color.clear.contentShape(.rect)
                                .onTapGesture(coordinateSpace: .local) { at in
                                    guard holding else { dismiss(); return }
                                    let spot = Self.spot(at, in: g.size, zoom: zoom, pan: pan)
                                    withAnimation(.easeOut(duration: 0.15)) { tapped = spot }
                                    send(.tap(x: spot.x, y: spot.y))
                                }
                                .gesture(MagnifyGesture()
                                    .onChanged { zoom = min(max(zoomBase * $0.magnification, 1), 4); pan = Self.kept(pan, in: g.size, zoom: zoom) }
                                    .onEnded { _ in
                                        withAnimation(.snappy) { if zoom <= 1.01 { zoom = 1; pan = .zero } }
                                        zoomBase = zoom; panBase = pan
                                    })
                                .simultaneousGesture(DragGesture(minimumDistance: 10)
                                    .onChanged { pan = Self.kept(CGSize(width: panBase.width + $0.translation.width, height: panBase.height + $0.translation.height), in: g.size, zoom: zoom) }
                                    .onEnded { _ in panBase = pan },
                                    including: zoom > 1 ? .all : .subviews)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 16)
                    .accessibilityElement()
                    .accessibilityLabel(holding ? "The page Otto has open. You have it." : "The page Otto has open")
                    .accessibilityHint(holding ? "Touch the page directly to tap it. Pinch to zoom." : "Pinch to zoom")
                    .accessibilityDirectTouch(holding)
                    Text(problem ?? (holding ? "You have the page. Otto waits until you hand it back." : shown.tile.caption))
                        .font(size: 15, relativeTo: .subheadline)
                        .foregroundStyle(problem == nil ? Color.secondary : Color.redInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .allowsHitTesting(false)   // a tap on the caption is a tap on the black behind it: watching, it closes the page
                    Spacer(minLength: 0)
                    if holding { controls } else if shown.tile.control {
                        // Where Otto is stuck (a sign-in, a CAPTCHA), you can do that step yourself. Behind Face ID:
                        // holding the page shows it whole, a sign-in page too, and lets this phone act on your Mac.
                        Button { Task { await take() } } label: {
                            Label("Take over", systemImage: "faceid").frame(maxWidth: .infinity)
                        }
                        .mainButton().controlSize(.large).font(.headline)
                        .disabled(busy)
                        .padding(.horizontal, 20).padding(.bottom, 12)
                    }
                }
                .animation(.easeOut(duration: 0.3), value: shown.tile.ts)
                .animation(.easeOut(duration: 0.2), value: holding)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .tint(.white)
            .accessibilityLabel(holding ? "Hand the page back and close" : "Close")
            .padding(.horizontal, 16)
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            shown = store.browser; if shown == nil { dismiss() }
            // A page already in your hands (the app was closed while holding it; `-browserHold` for screenshots).
            if shown?.tile.held == true { holding = true; confirmed = true }
        }
        .onChange(of: store.browser) { _, b in
            if let b { shown = b; withAnimation(.easeOut(duration: 0.3)) { tapped = nil } }
            // The Mac took the page back on its own (five idle minutes, or the work ended): the controls go.
            // Only after a frame has said "held": one sent just before the take-over doesn't count.
            if b?.tile.held == true { confirmed = true } else if holding, confirmed { holding = false; confirmed = false }
        }
        // Closing never leaves Otto waiting on a page nobody holds.
        // After what's still on its way to the page, in order, like Hand back: a release can't overtake a tap.
        .onDisappear { if holding { Task { [backend = store.backend, queue] in await queue?.value; _ = await backend.holdBrowser(false) } } }
    }

    /// Typing, the keys a sign-in needs, a scroll each way, and the way out.
    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                // What's typed goes to the page and nowhere else: not into the thread, and not kept on the phone.
                PageField(text: $typed, focused: $typing) { sendTyped() }
                Button("Type it", action: sendTyped).buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(typed.isEmpty || busy || typingOut)
            }
            // One row where it fits; on a narrow phone or at large text the way out gets a row of its own.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { keys; Spacer(minLength: 0); handBackButton }
                VStack(spacing: 10) {
                    HStack(spacing: 8) { keys; Spacer(minLength: 0) }
                    handBackButton.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 16).padding(.bottom, 12)
    }

    @ViewBuilder private var keys: some View {
        key("Enter", "return", .key("enter"))
        key("Tab", "arrow.right.to.line", .key("tab"))
        key("Delete", "delete.left", .key("backspace"))
        key("Scroll up", "chevron.up", .scroll(-0.8))
        key("Scroll down", "chevron.down", .scroll(0.8))
    }

    private var handBackButton: some View {
        Button { Task { await handBack() } } label: { Text("Hand back") }
            .mainButton().disabled(busy)
    }

    /// Where on the page a point of the frame is, as fractions of the picture, undoing the zoom (about the
    /// centre) and the drag. Clamped: the frame only ever shows the picture.
    static func spot(_ at: CGPoint, in size: CGSize, zoom: CGFloat, pan: CGSize) -> UnitPoint {
        let x = ((at.x - size.width / 2 - pan.width) / zoom + size.width / 2) / max(size.width, 1)
        let y = ((at.y - size.height / 2 - pan.height) / zoom + size.height / 2) / max(size.height, 1)
        return UnitPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// A drag held to where the zoomed picture still fills its frame: no black edge can be pulled in.
    static func kept(_ pan: CGSize, in size: CGSize, zoom: CGFloat) -> CGSize {
        let w = (zoom - 1) * size.width / 2, h = (zoom - 1) * size.height / 2
        return CGSize(width: min(max(pan.width, -w), w), height: min(max(pan.height, -h), h))
    }

    private func key(_ name: String, _ symbol: String, _ input: BrowserInput) -> some View {
        Button { send(input) } label: { Image(systemName: symbol).frame(width: 34, height: 34) }   // 44pt with the border's padding
            .buttonStyle(.bordered).buttonBorderShape(.circle).tint(.white).disabled(busy)
            .accessibilityLabel(name)
    }

    /// What's typed stays in the field until the Mac says it typed it: a send that fails loses nothing.
    private func sendTyped() {
        let words = typed
        guard !words.isEmpty, !typingOut else { return }
        typingOut = true
        send(.text(words)) { ok in
            typingOut = false
            if ok, typed == words { typed = "" }
        }
    }

    /// One at a time, in the order they were made: each waits for the one before, so Enter can't overtake the
    /// typing it follows. A failure says so; for typing, it says to look first, since the text may have landed.
    private func send(_ input: BrowserInput, then done: @escaping (Bool) -> Void = { _ in }) {
        guard holding, !busy else { done(false); return }   // handing back, or the Mac took it: nothing more goes
        let asked = unsure   // inputs made before one the Mac didn't confirm are dropped, not sent after it
        queue = Task { [queue] in
            await queue?.value
            guard holding else { done(false); return }   // the page went back while this waited its turn
            // An Enter queued behind typing that may not have landed mustn't submit the half-filled form: what was
            // waiting is let go, and the next thing you do (having looked at the page) starts fresh.
            guard asked == unsure else { done(false); return }
            let ok = await store.backend.browserInput(input)
            if !ok { unsure += 1 }
            if case .text = input, !ok { problem = "Your Mac didn’t confirm the typing. Look at the page before you type it again." }
            else { problem = ok ? nil : "Your Mac didn’t take that. Try again." }
            if !ok { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            done(ok)
        }
    }

    private func take() async {
        busy = true; defer { busy = false }
        // Face ID, falling back to the passcode: someone holding an unlocked phone can't drive your Mac's browser.
        guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Take over the page Otto has open on your Mac")) == true else { return }
        if await store.backend.holdBrowser(true) { problem = nil; holding = true }
        else { problem = "Your Mac didn’t hand the page over. Try again." }
    }

    private func handBack() async {
        busy = true; defer { busy = false }
        typing = false
        await queue?.value   // what you did last reaches the page before it goes back to Otto
        if await store.backend.holdBrowser(false) { problem = nil; holding = false; confirmed = false }
        else { problem = "Your Mac didn’t take the page back. Try again, or close this to let it go." }
    }
}

/// The take-over's text field. What goes in is a password or a code as often as not: hidden as it's typed
/// (which also keeps it out of the keyboard's learned words and away from third-party keyboards), with an eye
/// to show it for a CAPTCHA's letters. No autocorrect or capitals either way; submit sends.
private struct PageField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void
    @State private var shown = false
    var body: some View {
        HStack(spacing: 4) {
            Group {
                if shown { TextField("Type into the page", text: $text) } else { SecureField("Type into the page", text: $text) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.send)
            .focused(focused).onSubmit(submit)
            Button { shown.toggle() } label: {
                Image(systemName: shown ? "eye.slash" : "eye").frame(width: 30, height: 40).contentShape(.rect)
            }
            .tint(.secondary)
            .accessibilityLabel(shown ? "Hide what you type" : "Show what you type")
        }
        .padding(.leading, 14).padding(.trailing, 6).frame(minHeight: 40)
        .background(Color.white.opacity(0.12), in: .capsule)
        .font(.body)
    }
}

/// Otto's to-do list: done ones ticked and faded, the current one in full ink.
struct TodoList: View {
    let items: [TodoItem]
    /// Off for the idle list over the composer: nothing pulses, and nothing is done.
    var working = true
    /// Each row one line this tall, cut at the end (TodoWindow); nil wraps.
    var row: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let done = items.filter { $0.status == .completed }.count
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    let ticked = item.status == .completed
                    Image(systemName: icon(item.status))
                        .font(size: 13, weight: .semibold, relativeTo: .footnote)
                        .foregroundStyle(item.status == .in_progress ? Color.otto : Color.quietInk)
                        .symbolEffect(.pulse, isActive: working && item.status == .in_progress)
                        // The check is cut out of the disc and drawn in when the row is ticked off: the row persists,
                        // so this runs on the change and never for a list that arrives already done.
                        .overlay {
                            Tick(drawn: ticked || still ? 1 : 0)
                                .stroke(.black, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))   // opaque: it only cuts
                                .opacity(ticked ? 1 : 0)
                                .blendMode(.destinationOut)
                                .animation(.easeOut(duration: 0.25), value: ticked)
                        }
                        .compositingGroup()
                        .frame(minWidth: 14)
                    Text(item.text)
                        .font(size: 15, weight: item.status == .in_progress ? .medium : .regular, relativeTo: .subheadline)
                        .foregroundStyle(item.status == .in_progress ? Color.primary : Color.quietInk)
                        .strikethrough(item.status == .completed, color: Color.quietInk)
                        .lineLimit(row == nil ? nil : 1)
                        .fixedSize(horizontal: false, vertical: row == nil)
                }
                .frame(height: row)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(working ? "\(done) of \(items.count) done" : "")
    }

    private func icon(_ s: TodoItem.Status) -> String {
        switch s {
        case .completed: "circle.fill"
        case .in_progress: "circle.dotted.circle"
        case .pending: "circle"
        }
    }
}

/// A done to-do's check, trimmed to `drawn` (0 to 1), in the disc's own units: the prototype's
/// `M5.4 10.2l1.8 1.8 3.5-3.8` on a circle of radius 5.5.
private struct Tick: Shape {
    var drawn: Double
    var animatableData: Double { get { drawn } set { drawn = newValue } }

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2, c = CGPoint(x: rect.midX, y: rect.midY)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: c.x + (x - 8) / 5.5 * r, y: c.y + (y - 10) / 5.5 * r) }
        return Path { $0.addLines([p(5.4, 10.2), p(7.2, 12), p(10.7, 8.2)]) }.trimmedPath(from: 0, to: drawn)
    }
}

/// Otto's open to-dos in the header while it isn't working: a glass "2" with a checklist, beside the phone button,
/// that opens the list in a popover, the one in progress first. It scrolls inside `room`, so it never covers the box.
struct TodoPill: View {
    let items: [TodoItem]
    @Binding var open: Bool
    let room: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still
    /// The list as it was when it opened: a popover resized while up drew only part of its rows. The count stays live.
    @State private var shown: [TodoItem] = []

    var body: some View {
        // Two filters, not a sort: the order Otto gave stays within each group.
        let list = items.filter { $0.status == .in_progress } + items.filter { $0.status != .in_progress }
        let label = items.count == 1 ? "1 to-do" : "\(items.count) to-dos"
        Button { shown = list; open = true } label: {
            HStack(spacing: 5) {
                // The list nods and the number rolls when a to-do comes or goes.
                Image(systemName: "checklist").symbolEffect(.bounce, value: still ? 0 : items.count)
                Text("\(items.count)").monospacedDigit()
                    .contentTransition(still ? .opacity : .numericText(value: Double(items.count)))
                    .animation(still ? nil : .snappy(duration: 0.22), value: items.count)
            }
            .font(size: 15, weight: .medium, relativeTo: .subheadline)
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .tint(.primary)
        .accessibilityLabel(label)
        .accessibilityHint("Shows the list")
        .sensoryFeedback(.selection, trigger: open)
        .onChange(of: open) { shown = open ? list : [] }   // opened from elsewhere (-todosOpen, the lab)
        .popover(isPresented: $open, arrowEdge: .top) {
            ScrollView {
                TodoList(items: shown.isEmpty ? list : shown, working: false)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            // As tall as the list up to `room`: left to the popover, the scroll view drew only its first rows.
            .frame(idealWidth: 320, maxHeight: room)
            .fixedSize(horizontal: false, vertical: true)
            // The bar caps its text size; the list, in a popover of its own, takes the reader's.
            .dynamicTypeSize(DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large)
            .presentationCompactAdaptation(.popover)
            // Thicker than the popover's own glass, which let the bubbles through behind grey words.
            .presentationBackground(.thickMaterial)
        }
    }
}

/// SideStore downloads the new build, re-signs and installs it; it asks before replacing the app.
/// A glass circle like the bar's others, so it never crowds the face.
private struct UpdateButton: View {
    let link: URL
    @Environment(\.openURL) private var openURL
    @State private var noStore = false
    var body: some View {
        Button { openURL(link) { if !$0 { noStore = true } } } label: {
            // An app with an arrow into it, not the bare arrow that means "jump to the newest message".
            Image(systemName: "arrow.down.app").font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.onMain)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.tint(Color.main).interactive(), in: .circle)
        }
        .accessibilityLabel("Update Otto")
        .alert("SideStore isn’t on this phone", isPresented: $noStore) { Button("OK") {} } message: {
            Text("There’s a newer Otto, and this button installs it with SideStore. Without it, it goes on the phone the way this one did.")
        }
    }
}

/// First run, or a cleared thread: Otto front and centre with one line of what to do.
private struct EmptyChat: View {
    let asleep: Bool
    /// The first history hasn't come back yet: empty for now, not known to be empty.
    var loading = false

    // Out of reach (not merely still connecting at launch), the header already says so: this says what to check.
    // Still loading, it says that, so "Say hi" never shows ahead of a thread that was about to arrive.
    private var title: LocalizedStringKey { asleep ? "Waiting for your Mac" : loading ? "Getting your conversation" : "Say hi" }
    private var line: String {
        if asleep { return "Check it’s awake and online. What you send goes out when it’s back." }
        if loading { return "You can write in the meantime. It goes out as soon as your Mac answers." }
        return "Reminders, mail, plans: I’ll keep track of the rest."
    }
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(size: 30, weight: .semibold, relativeTo: .title).tracking(-0.6)
                .contentTransition(.opacity)
            Text(line)
                .font(size: 17, relativeTo: .body)
                .foregroundStyle(Color.quietInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 290)
                .contentTransition(.opacity)
        }
        // Getting your conversation → Say hi (or Waiting for your Mac): the words cross-fade, nothing moves.
        .animation(.easeInOut, value: asleep)
        .animation(.easeInOut, value: loading)
        .allowsHitTesting(false)
    }
}

/// What kept a picture out of the box: it couldn't be had, or the camera is switched off for Otto.
private struct AttachProblems: ViewModifier {
    @Binding var lost: Int
    @Binding var noCamera: Bool
    func body(content: Content) -> some View {
        content
            .alert(lost == 1 ? "A photo couldn’t be loaded" : "\(lost) photos couldn’t be loaded", isPresented: Binding(get: { lost > 0 }, set: { if !$0 { lost = 0 } })) {
                Button("OK") {}
            } message: { Text("They may still be in iCloud. Check your connection, then pick them again.") }
            .alert("Otto can’t use the camera", isPresented: $noCamera) {
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                Button("Not Now", role: .cancel) {}
            } message: { Text("Turn on Camera for Otto in Settings to take photos here.") }
    }
}

/// The system camera, for the composer's + menu. Shoots in a burst: each tap of the shutter
/// lands in the composer as an attachment, Done goes back to the box to send them together.
private struct CameraPicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        c.showsCameraControls = false
        c.cameraOverlayView = context.coordinator.overlay(for: c)
        // The bare preview is 4:3 at the top; centre it, uncropped, so what you frame is what's sent.
        let screen = UIScreen.main.bounds.size
        c.cameraViewTransform = CGAffineTransform(translationX: 0, y: max(0, (screen.height - screen.width * 4 / 3) / 2))
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        private weak var picker: UIImagePickerController?
        private let count = UILabel()
        private let flash = UIView()
        private let shutter = UIButton(type: .custom)
        private let done = UIButton(configuration: .filled())
        private let haptic = UIImpactFeedbackGenerator(style: .medium)
        private var shots = 0
        init(_ p: CameraPicker) { parent = p }

        func overlay(for picker: UIImagePickerController) -> UIView {
            self.picker = picker
            let v = UIView(frame: UIScreen.main.bounds)
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]

            flash.backgroundColor = .black
            flash.alpha = 0
            flash.isUserInteractionEnabled = false
            flash.frame = v.bounds
            flash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.addSubview(flash)

            shutter.backgroundColor = .white
            shutter.layer.cornerRadius = 36
            shutter.layer.borderWidth = 5
            shutter.layer.borderColor = UIColor.white.withAlphaComponent(0.4).cgColor
            shutter.accessibilityLabel = "Take photo"
            shutter.addTarget(self, action: #selector(shoot), for: .touchUpInside)

            var cfg = UIButton.Configuration.filled()
            cfg.title = "Done"
            cfg.cornerStyle = .capsule
            cfg.baseBackgroundColor = UIColor.black.withAlphaComponent(0.5)
            done.configuration = cfg
            done.addTarget(self, action: #selector(finish), for: .touchUpInside)

            count.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
            count.textColor = .white
            count.textAlignment = .center
            count.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            count.layer.cornerRadius = 18
            count.clipsToBounds = true
            count.isHidden = true
            haptic.prepare()

            for b in [shutter, done, count] as [UIView] { b.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(b) }
            let g = v.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                shutter.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                shutter.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -24),
                shutter.widthAnchor.constraint(equalToConstant: 72),
                shutter.heightAnchor.constraint(equalToConstant: 72),
                done.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
                done.centerYAnchor.constraint(equalTo: shutter.centerYAnchor),
                count.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -24),
                count.centerYAnchor.constraint(equalTo: shutter.centerYAnchor),
                count.heightAnchor.constraint(equalToConstant: 36),
                count.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            ])
            return v
        }

        /// takePicture() is a no-op while a capture is in flight, so the shutter (and Done, which
        /// would drop that capture) wait for the delegate.
        @objc private func shoot() {
            shutter.isEnabled = false
            done.isEnabled = false
            picker?.takePicture()
            haptic.impactOccurred()
            haptic.prepare()
            flash.alpha = 0.8
            UIView.animate(withDuration: 0.25) { self.flash.alpha = 0 }
            // No photo came of it (the camera was taken away): Done is never out of reach for good.
            let taken = shots
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, shots == taken else { return }
                shutter.isEnabled = true
                done.isEnabled = true
            }
        }
        @objc private func finish() { parent.dismiss() }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            shutter.isEnabled = true
            done.isEnabled = true
            guard let img = info[.originalImage] as? UIImage else { return }
            // A full-res capture is ~50 MB decoded; a burst of them gets the app killed. Keep 1600px.
            let k = min(1, 1600 / max(img.size.width * img.scale, img.size.height * img.scale))
            let size = CGSize(width: img.size.width * img.scale * k, height: img.size.height * img.scale * k)
            shots += 1
            count.text = "  \(shots)  "
            count.accessibilityLabel = "\(shots) photos"
            count.isHidden = false
            UIAccessibility.post(notification: .announcement, argument: "\(shots) photos")
            let onPick = parent.onPick
            Task { onPick(await img.byPreparingThumbnail(ofSize: size) ?? img) }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// The bubble's words and summary, for the pins strip and sheet (Pins.swift).
extension Pin {
    static func summary(_ m: Message) -> String { Row.summary(m) }
    static func linked(_ s: String, web: Bool = false) -> AttributedString { web ? Row.detectLinks(s, web: true) : Row.linked(s) }
    static func short(_ address: String, _ url: URL) -> String { Row.short(address, url) }
}

/// Decoded photos, so scrolling past one doesn't re-decode its JPEG on every frame.
enum Thumbs {
    static let cache = NSCache<NSUUID, UIImage>()
    static func image(for m: Message) -> UIImage? {
        guard m.isPhoto else { return nil }
        if let hit = cache.object(forKey: m.id as NSUUID) { return hit }
        guard let data = m.imageData, let img = UIImage(data: data) else { return nil }
        cache.setObject(img, forKey: m.id as NSUUID)
        return img
    }
}

/// What the thread needs to know about the composer, across the two hosting controllers.
@Observable final class ComposerUI {
    var focused = false
    /// A field in one of the thread's own cards has the keyboard (ChaptersCard).
    var cardField = false
    /// The keyboard is up, whoever has it: the bar stands on it instead of sinking to the screen's edge.
    var raised: Bool { focused || cardField }
    /// How much of the thread's bottom the composer covers.
    var bottomInset: CGFloat = 0
    /// The text field's width, for a sent bubble starting out as wide as it.
    @ObservationIgnored var fieldWidth: CGFloat = 0
    /// UIKit's keyboard curve (curve 7) as a SwiftUI spring, so the thread moves with the keyboard.
    /// Whether the last inset change came from an animation (keyboard open/close, the box
    /// growing) rather than a drag-to-dismiss.
    @ObservationIgnored var insetAnimated = false
    static let keyboard = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500)
    /// Asks the dock to re-measure the composer (a draft wrapped onto a new line).
    @ObservationIgnored var relayout: () -> Void = {}
    /// A voice note is recording, and how loud it is (0–1): drives the screen glow.
    var recording = false
    @ObservationIgnored var level: () -> Double = { 0 }
    /// The composer's height, so a sent bubble knows how far below it the text field was.
    @ObservationIgnored var height: CGFloat = 68
    /// The bar with one line in it, and where its words start.
    static let bar: CGFloat = 52
    static let textInset: CGFloat = 50
    /// The thread is being searched: the composer steps aside, so there's one text field at a time.
    var searching = false
}

/// The voice glow rising from the bottom edge of the screen while a note records. Its own
/// full-screen layer between thread and composer: inside the composer's host it is clipped
/// to the box. Extra gain for a phone at arm's length, a short attack so syllables show.
private struct ScreenGlow: View {
    let ui: ComposerUI
    /// Reduce Motion: the glow is lit while recording but holds its idle level instead of moving with the voice.
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Color.clear
            .voiceGlow(type: .mobile, levelProvider: { [still] in still ? 0 : ui.level() }, active: ui.recording,
                       cornerRadius: 55, options: {   // roughly the display's own corner
                           var o = VoiceGlowOptions()
                           o.sensitivity = 10; o.attack = 0.12; o.release = 0.5; o.idle = 0.4
                           o.brightness = 1.2
                           // Otto's orange, from ember to amber, and only that: its own rainbow was another app's.
                           o.colors = [(255, 122, 26), (255, 160, 60), (230, 92, 16), (255, 138, 40), (214, 76, 12), (255, 176, 84), (240, 108, 24)].map { VoiceGlowColor($0.0, $0.1, $0.2) }
                           o.hueRange = 0
                           o.bandStrength = 0   // the bent line in it splits into red, green and blue
                           return o
                       }())
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// The chat screen. UIKit only for layout: the composer is pinned to
/// `keyboardLayoutGuide`, which follows the keyboard frame by frame, including a
/// drag-to-dismiss — SwiftUI's keyboard safe area jumps there instead.
struct ChatScreen: UIViewControllerRepresentable {
    let store: OttoStore
    func makeUIViewController(context: Context) -> KeyboardDock {
        KeyboardDock(store: store)
    }
    func updateUIViewController(_ vc: KeyboardDock, context: Context) {}
}

/// Stands the composer on its host's bottom edge. The host never changes size, so a field that grows a line or splits
/// into rows does it in SwiftUI's own animation, from the bottom up; a host resized under it cut that short, and one
/// that centred its content (as hosting controllers do) dropped the whole bar for a moment.
private struct StandsOnBottom: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let own = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
        // The dock measures with no limit and gets the composer's own height; the host asks with the height it has.
        guard let h = proposal.height, h < 10_000 else { return own }
        return CGSize(width: own.width, height: h)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: b.midX, y: b.maxY), anchor: .bottom, proposal: .init(width: b.width, height: nil))
    }
}

final class KeyboardDock: UIViewController {
    private let thread: UIHostingController<AnyView>
    private let composer: UIHostingController<AnyView>
    private let glow: UIHostingController<AnyView>
    private let ui: ComposerUI
    /// The thread's scroll view (ThreadScroller.swift): told what the composer and keyboard cover, from inside their animation.
    private let scroller: ThreadScroller
    /// The composer's own height. Its host is as tall as the screen and never changes: see-through above the composer,
    /// where touches go to the thread (DockView).
    private var composerHeight: CGFloat = 74
    private var glowBottom: NSLayoutConstraint!
    /// How far the bar was sunk below its frame (Composer's offset) at the last layout.
    private var lastSink: CGFloat = 12
    /// The composer's height changed since the last layout: told to the scroller with the cover it makes.
    private var resized = false

    init(store: OttoStore) {
        let ui = ComposerUI()
        self.ui = ui
        let scroller = ThreadScroller()
        self.scroller = scroller
        // No blue: what can be pressed is told apart by its shape and its weight, in the text colour.
        thread = UIHostingController(rootView: AnyView(ChatView(ui: ui, scroller: scroller).tint(.primary).environment(store).environment(ui)))
        composer = UIHostingController(rootView: AnyView(StandsOnBottom {
            // Another height for whatever reason (an approval waiting, a line more): the thread makes room for it.
            Composer(ui: ui).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in ui.relayout() }
        }.tint(.primary).environment(store)))
        glow = UIHostingController(rootView: AnyView(ScreenGlow(ui: ui)))
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let dock = DockView()
        dock.thread = thread.view
        dock.composer = composer.view
        // Composer's .padding(.top, 6) plus its .offset(y: 22), while the keyboard is down. Not while
        // typing: a tap just above the field would land on the thread and close the keyboard.
        dock.emptyTop = { [ui] in ui.raised ? 0 : 28 }
        dock.composerTop = { [weak self] in self?.composerTop ?? 0 }
        view = dock
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground
        for host in [thread, glow, composer] {   // back to front
            addChild(host)
            view.addSubview(host.view)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            host.view.backgroundColor = .clear
            host.safeAreaRegions = .container   // the keyboard is handled here, not by SwiftUI
            host.didMove(toParent: self)
        }
        glow.view.isUserInteractionEnabled = false   // touches go through to the thread
        glow.safeAreaRegions = []                    // down to the real screen edge
        // Its host reaches up under the status bar: that inset would be measured as part of the composer.
        composer.safeAreaRegions = []
        // Measured at the real width (intrinsic size measures unconstrained, so a long
        // draft never wrapped and the box stayed one line tall).
        glowBottom = glow.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ui.relayout = { [weak self] in DispatchQueue.main.async { self?.measureComposer(animated: true) } }
        NSLayoutConstraint.activate([
            thread.view.topAnchor.constraint(equalTo: view.topAnchor),
            // Full height: resizing the thread with the keyboard re-laid SwiftUI out at the
            // final size in one jump. The keyboard is an inset instead (below).
            thread.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            thread.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            thread.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glow.view.topAnchor.constraint(equalTo: view.topAnchor),
            glowBottom,
            glow.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glow.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            composer.view.heightAnchor.constraint(equalTo: view.heightAnchor),
        ])
    }

    /// The composer's top edge, at the bottom of its host.
    private var composerTop: CGFloat { composer.view.frame.maxY - composerHeight }

    /// The thread scrolls under the composer (the glass needs something behind it), so
    /// its bottom inset is whatever the composer and keyboard cover.
    private func measureComposer(animated: Bool) {
        guard view.bounds.width > 0 else { return }
        let h = composer.sizeThatFits(in: CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude)).height
        ui.height = h
        guard abs(h - composerHeight) > 0.5 else { return }
        composerHeight = h
        resized = true
        view.setNeedsLayout()   // told to the thread from there, inside this animation
        if animated { UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() } }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        measureComposer(animated: false)
        // This view stops above the home indicator; the glow rises from the glass edge below it.
        if let window = view.window {
            let gap = max(0, window.bounds.maxY - view.convert(view.bounds, to: window).maxY)
            if abs(glowBottom.constant - gap) > 0.5 { glowBottom.constant = gap }
        }
        // Less the 12 the bar has sunk below its frame with the keyboard down (Composer's offset).
        let sink: CGFloat = ui.raised ? 0 : 12
        let covered = max(0, view.bounds.maxY - composerTop - view.safeAreaInsets.bottom - sink)
        // Inside the keyboard's (or the composer's) animation block when they animate: the thread's offset change
        // is then part of the same animation, curve and all, so the newest line rides the composer exactly. The sink
        // changing in a pass of its own (focus comes a moment before the keyboard moves) goes on the keyboard's
        // curve too: at once, the thread jumped 12pt.
        let resunk = sink != lastSink && UIView.inheritedAnimationDuration == 0
        lastSink = sink
        if resunk {
            let a = UIViewPropertyAnimator(duration: 0, timingParameters: UISpringTimingParameters(mass: 3, stiffness: 1000, damping: 500, initialVelocity: .zero))
            a.addAnimations { self.scroller.setCover(covered) }
            a.startAnimation()
        } else {
            scroller.setCover(covered, resized: resized)
        }
        guard abs(ui.bottomInset - covered) > 0.5 else { return }
        resized = false   // only once the cover has moved: a height can be measured a pass before the frame takes it
        // Inside the keyboard's animation block this runs once, with the final frame; a
        // drag-to-dismiss calls it every frame outside any block. On the keyboard's curve, so what
        // SwiftUI sizes from it (the fade behind the composer, in black or white) rises with the
        // composer instead of jumping to the end at once, over the to-dos and the newest bubbles.
        ui.insetAnimated = UIView.inheritedAnimationDuration > 0 || resunk
        withAnimation(ui.insetAnimated ? ComposerUI.keyboard : nil) { ui.bottomInset = covered }
    }
}

/// The dock's own view. The composer's host takes every touch in its frame, but above the composer it's empty, and
/// with the keyboard down so is the composer's top strip, so a tap there goes to the thread behind: the newest
/// message's suggested replies and "Try again" reach into it for their 44pt (see hitSlop).
private final class DockView: UIView {
    weak var thread: UIView?
    weak var composer: UIView?
    var emptyTop: () -> CGFloat = { 0 }
    var composerTop: () -> CGFloat = { 0 }
    override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? {
        if let thread, composer != nil, bounds.contains(p), p.y < composerTop() + emptyTop() {
            return thread.hitTest(convert(p, to: thread), with: event)
        }
        return super.hitTest(p, with: event)
    }
}


extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// The system share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// A message's text with real selection handles, for copying part of it.
/// SwiftUI's `.textSelection` only offers the whole string on iOS.
private struct SelectableText: UIViewRepresentable {
    let text: String
    /// Otto's words, which can be a stranger's: of the links iOS finds in them, only a web page or a phone number is one to press.
    var web = false

    final class Links: NSObject, UITextViewDelegate {
        var web = false
        func textView(_ v: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? { opens(item) ? defaultAction : nil }
        func textView(_ v: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            opens(item) ? UITextItem.MenuConfiguration(menu: defaultMenu) : nil
        }
        private func opens(_ item: UITextItem) -> Bool {
            guard web, case .link(let url) = item.content else { return true }
            return url.scheme?.lowercased() == "tel" || Said.site(url.absoluteString) != nil
        }
    }
    func makeCoordinator() -> Links { Links() }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17))   // 17 at the default text size
        v.adjustsFontForContentSizeCategory = true
        v.textContainerInset = UIEdgeInsets(top: 28, left: 16, bottom: 16, right: 16)
        v.dataDetectorTypes = [.link, .phoneNumber]
        context.coordinator.web = web
        v.delegate = context.coordinator
        v.text = text
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        if v.text != text { v.text = text }
    }
}

extension PKPass: @retroactive Identifiable { public var id: String { serialNumber } }

/// The system Add to Wallet card for one pass.
struct AddPassSheet: UIViewControllerRepresentable {
    let pass: PKPass
    func makeUIViewController(context: Context) -> PKAddPassesViewController { PKAddPassesViewController(pass: pass)! }
    func updateUIViewController(_ vc: PKAddPassesViewController, context: Context) {}
}


extension Message {
    /// Otto's "draft:" messages: the first line is the heading, the rest the words that would go out.
    var draft: (head: String, body: String)? {
        guard from == .otto, let nl = text.firstIndex(of: "\n") else { return nil }
        let head = text[..<nl].trimmingCharacters(in: .whitespaces)
        guard head.lowercased().hasPrefix("draft"), head.hasSuffix(":") else { return nil }
        var body = text[text.index(after: nl)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if body.count > 1, body.first == "\"", body.last == "\"" { body = String(body.dropFirst().dropLast()) }
        return (head, body)
    }
}

extension ShapeStyle where Self == Color {
    /// What's said to you: an untinted grey, a step up from the page.
    static var incomingBubble: Color { .pair(dark: 0x272727, light: 0xF1F1F1, step: 0.08) }
}
