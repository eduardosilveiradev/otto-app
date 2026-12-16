import SwiftUI

// The screens from design/multi-otto: the conversations list, the thread pieces, and the sheets.

/// The grey the sheets sit on: white in light mode, raised grey in dark.
private let sheetColour = UIColor.secondarySystemGroupedBackground

// MARK: - Root

/// The open thread on a card, with the conversations under it. The bar's drawer button or a swipe from
/// the left edge slides the card right until a sliver of it peeks at the edge; tapping or swiping that
/// sliver back, or picking a conversation, slides it home.
struct PipRoot: View {
    let store: OttoStore
    @State private var width: CGFloat = 0
    /// The card's offset, as set: where it is headed. `live.x` is where it is on screen this frame.
    @State private var x: CGFloat = 0
    @State private var live = Live()
    /// What the last settle aimed at, so the store's own changes (a row tapped) settle once.
    @State private var target = false
    /// Reduce Motion: the card fades out and comes back where it's going, instead of sliding.
    @State private var faded = false
    /// The list is laid out from the first move until a close has finished; closed, its faces stop.
    @State private var shown = false
    /// The home indicator's strip under the card's frame, which its rounded edge reaches down over.
    @State private var below: CGFloat = 0

    /// `moves`: bumped by every grab and settle, so an older settle's ending can't act after a newer one began.
    final class Live {
        var x: CGFloat = 0, from: CGFloat = 0, dragging = false, moves = 0
        /// The snap's tap: made ready when a drag starts, so it lands with the release rather than a beat after.
        /// Silent on its own when System Haptics is off, so Reduce Motion's cross-fade keeps it too.
        let snap = UIImpactFeedbackGenerator(style: .light)
    }

    private enum Kind { case handoff, page }
    /// One `sheet` in the store, shown by whichever presentation suits it.
    private func pipBinding(_ kind: Kind) -> Binding<PipSheet?> {
        let pips = store.pips
        return Binding(get: {
            switch (kind, pips.sheet) {
            case (.handoff, .handoff?), (.page, .pip?), (.page, .group?): pips.sheet
            default: nil
            }
        }, set: { pips.sheet = $0 })
    }

    /// Out, the card keeps about a fifth of the screen.
    private var out: CGFloat { (width * 0.82).rounded() }
    private var progress: CGFloat { out > 0 ? min(1, max(0, x / out)) : 0 }
    /// Read live, not from the environment: the dock's closures keep the copy of this view they were made with.
    private var still: Bool { UIAccessibility.isReduceMotionEnabled }

    var body: some View {
        let pips = store.pips
        ZStack(alignment: .leading) {
            if shown || pips.drawer {
                HStack(spacing: 0) {
                    ConversationsView(store: store).frame(width: out)
                    sliver
                }
                // The list comes up to meet the hand: 94% and faded with the card home, full size out. Read off the
                // card's own x, so it follows the finger and rides the card's spring. Scale and opacity only, to
                // stay cheap; no scale under Reduce Motion.
                .scaleEffect(still ? 1 : 0.94 + 0.06 * progress, anchor: .leading)
                // Down to the screen's foot from outside the scale: inside it, the search bar couldn't leave the
                // home indicator's strip until the scale reached 1, and dropped 34pt the moment the drawer landed.
                .ignoresSafeArea(.container, edges: .bottom)
                .opacity(0.6 + 0.4 * progress)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityHidden(!pips.drawer)
                .accessibilityAction(.escape) { settle(false) }
            }
            card
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            width = $0
            if pips.drawer { x = out; target = true; shown = true }
        }
        .onChange(of: pips.drawer) { _, open in if open != target { settle(open) } }
        .sheet(item: pipBinding(.handoff)) { if case .handoff(let id) = $0 { HandoffSheet(store: store, id: id) } }
        // Edge to edge with its own close button, and no grabber: the mockup's a full page.
        .fullScreenCover(item: pipBinding(.page)) {
            switch $0 {
            case .pip(let id): PipDetailSheet(store: store, id: id)
            case .group(let id): GroupDetailSheet(store: store, id: id)
            case .handoff: EmptyView()
            }
        }
        #if DEBUG
        // `-drawerCheck`: grabs the card 0.2 s into its slide out, where it must be picked up as it was on screen,
        // then 0.12 s into a slide home, where the list must stay laid out under the finger.
        .task {
            guard CommandLine.arguments.contains("-drawerCheck") else { return }
            try? await Task.sleep(for: .seconds(4))
            settle(true)
            var seen: [Int] = []
            for _ in 0..<8 { try? await Task.sleep(for: .milliseconds(25)); seen.append(Int(live.x)) }
            print("DRAWERCHECK slide \(seen) reduceMotion=\(still)")
            began()
            let ok = live.x > 1 && live.x < out - 1 && x == live.x
            // Under Reduce Motion the card fades instead, so there's no mid-slide to grab.
            print("DRAWERCHECK \(still ? "n/a" : ok ? "PASS" : "FAIL") grabbed at \(Int(live.x)) of \(Int(out)), held at \(Int(x))")
            ended(0, velocity: 0)
            try? await Task.sleep(for: .seconds(1))
            settle(false)
            try? await Task.sleep(for: .milliseconds(120))
            began()
            try? await Task.sleep(for: .milliseconds(600))
            print("DRAWERCHECK \(shown ? "PASS" : "FAIL") list \(shown ? "still" : "not") laid out under a grab at \(Int(live.x)) during a close")
            ended(0, velocity: 0)
        }
        #endif
    }

    private var card: some View {
        let pips = store.pips, id = pips.current
        // Rounded only once it's moving: at rest it's the whole screen.
        let corner = min(44, x / 2)
        return ChatScreen(store: store, thread: id == "app" ? store : pips.thread(id), onDrawer: { settle(true) }, onPan: pan)
            .id(id)
            // Down under the home indicator too, where the dock stops: the card's bottom corners are its own.
            .background(Color(.systemBackground))
            .overlay { Color.black.opacity(0.15 * progress).ignoresSafeArea().allowsHitTesting(false) }
            // A clip, not a mask: a SwiftUI mask over the dock's UIKit views hid the composer once the keyboard
            // moved it (it stayed behind the keyboard); a clip follows it. Inside the safe-area modifiers, so its
            // frame already starts at the screen's top, over the header's face: a clip reaching above its frame
            // hid the composer behind the keyboard again.
            .clipShape(CardShape(corner: corner, below: below))
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { below = $0 }
            .ignoresSafeArea(.keyboard)
            .ignoresSafeArea(.container, edges: .top)
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color(.separator), lineWidth: 0.5)
                    .opacity(progress).ignoresSafeArea().allowsHitTesting(false)
            }
            .modifier(Slide(x: x, live: live))
            .opacity(faded ? 0 : 1)
            // Out, the card is a picture of the thread: the sliver under it takes the touches.
            .allowsHitTesting(!pips.drawer)
            .accessibilityHidden(pips.drawer)
    }

    /// The strip of the card left showing. It sits in the list's layer, under the card, so the
    /// drawer and the way back are one modal region for VoiceOver.
    private var sliver: some View {
        let id = store.pips.current
        let name = id == "app" ? "Otto" : store.pips.row(id)?.name ?? "the chat"
        return Color.clear
            .contentShape(.rect)
            .onTapGesture { settle(false) }
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { g in
                    if !live.dragging { live.dragging = true; began() }
                    moved(g.translation.width)
                }
                .onEnded { g in
                    live.dragging = false
                    ended(g.translation.width, velocity: g.velocity.width)
                })
            .accessibilityElement()
            .accessibilityLabel(Text("Back to \(name)"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { settle(false) }
    }

    private func pan(_ g: UIPanGestureRecognizer) {
        let dx = g.translation(in: nil).x
        switch g.state {
        case .began: began(); moved(dx)
        case .changed: moved(dx)
        case .ended: ended(dx, velocity: g.velocity(in: nil).x)
        default: settle(store.pips.drawer)   // taken away: back where it was
        }
    }

    /// Picked up where it is on screen, mid-flight too, so a grab never makes it jump.
    private func began() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        shown = true
        live.snap.prepare()
        live.moves += 1
        live.from = live.x
        withTransaction(Transaction(animation: nil)) { x = live.x }
    }

    private func moved(_ dx: CGFloat) {
        guard !still else { return }   // Reduce Motion: nothing follows the finger; the release decides
        x = min(out, max(0, live.from + dx))
    }

    private func ended(_ dx: CGFloat, velocity v: CGFloat) {
        // Where a flick would carry it at a scroll view's deceleration, and the nearer end to that.
        let projected = live.from + dx + v / 1000 * 0.998 / (1 - 0.998)
        settle(projected > out / 2, velocity: v)
    }

    private func settle(_ open: Bool, velocity v: CGFloat = 0) {
        let pips = store.pips
        // A tap when it snaps open or shut; not for a drag let go where it was, nor for a close that picking a
        // thread already made (the drawer state changed first, and the row gave its own tick).
        if open != pips.drawer { live.snap.impactOccurred() }
        target = open
        pips.drawer = open
        if open {
            shown = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        let to = open ? out : 0
        live.moves += 1
        let move = live.moves
        let done = {
            guard move == live.moves else { return }   // grabbed or sent elsewhere since: that move finishes up
            if !pips.drawer { shown = false } else { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        }
        if still {
            withAnimation(.easeOut(duration: 0.15)) { faded = true } completion: {
                if move == live.moves { x = to }
                withAnimation(.easeIn(duration: 0.15), { faded = false }, completion: done)
            }
            return
        }
        // The finger's speed carries on into the spring, as a share of the distance left.
        let gap = to - live.x
        withAnimation(.interpolatingSpring(duration: 0.4, bounce: 0, initialVelocity: abs(gap) < 1 ? 0 : v / gap), { x = to }, completion: done)
    }
}

/// The card's slide, which also notes where the card is each frame of an animation.
/// The card's outline: its frame stops at the home indicator, its rounded edge at the screen's foot.
private struct CardShape: Shape {
    var corner: CGFloat
    var below: CGFloat
    var animatableData: CGFloat {
        get { corner }
        set { corner = newValue }
    }
    func path(in r: CGRect) -> Path {
        RoundedRectangle(cornerRadius: corner, style: .continuous).path(in: CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height + below))
    }
}

private struct Slide: GeometryEffect {
    var x: CGFloat
    let live: PipRoot.Live
    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        live.x = x
        return ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

/// Marks a left-aligned message, so the drawer's swipe can ask when it starts whether it's on the
/// row's left fifth. Asked once per swipe, so scrolling pays nothing. Takes no touches.
final class LeftRowMarkerView: UIView {
    private static let all = NSHashTable<LeftRowMarkerView>.weakObjects()
    override func didMoveToWindow() { if window != nil { Self.all.add(self) } else { Self.all.remove(self) } }

    static func startsBack(at p: CGPoint) -> Bool {
        all.allObjects.contains {
            let r = $0.convert($0.bounds, to: nil)
            return r.contains(p) && p.x < r.minX + r.width / 5
        }
    }
}

struct LeftRowMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> LeftRowMarkerView {
        let v = LeftRowMarkerView()
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: LeftRowMarkerView, context: Context) {}
}

// MARK: - Conversations

struct ConversationsView: View {
    let store: OttoStore
    @State private var query = ""
    @State private var results: [ConversationSearchResult]?
    @FocusState private var searching: Bool
    /// The keyboard is up under the search bar: taller than the home indicator's strip, which mid-open the drawer's scale
    /// still reports here.
    @State private var keyboard = false
    private enum New: Identifiable { case pip, group; var id: Self { self } }
    @State private var new: New?
    @State private var madeGroup: String?

    private var pips: PipStore { store.pips }
    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let results {
                    if results.isEmpty {
                        Text("No results").foregroundStyle(.secondary).padding(.top, 40)
                    }
                    ForEach(results) { r in
                        ConversationCell(row: r.conversation, match: r.matches.last, store: store)
                    }
                } else {
                    // Otto is a thread like the rest, pinned above them.
                    if let otto = pips.row("app") { ConversationCell(row: otto, match: nil, store: store, pinned: true) }
                    ForEach(pips.list) { row in
                        ConversationCell(row: row, match: nil, store: store)
                    }
                    newRow
                }
            }
            .padding(.top, 8)
        }
        .contentMargins(.bottom, 100, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if searchText.isEmpty && pips.list.isEmpty {
                ContentUnavailableView {
                    Text("No other conversations yet").font(.title2.bold())
                } description: {
                    Text("When a job needs its own pip or a group, Otto starts one and it shows up here.")
                }
            }
        }
        .background(Color(.systemBackground))
        .safeAreaBar(edge: .top, spacing: 0) { top }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .overlay(alignment: .bottom) { dock }
        .sheet(item: $new, onDismiss: {
            if let id = madeGroup { madeGroup = nil; pips.open(id) }
        }) {
            switch $0 {
            case .pip: PipEditSheet(store: store, pip: nil)
            case .group: NewGroupSheet(store: store) { madeGroup = $0 }
            }
        }
        #if DEBUG
        .task {
            if PipFixture.screen == "create-pip" || PipFixture.screen == "create-fail" { new = .pip }
            if PipFixture.screen == "create-group" { new = .group }
        }
        #endif
        .task(id: searchText) {
            guard !searchText.isEmpty else { results = nil; return }
            try? await Task.sleep(for: .milliseconds(250))   // not on every keystroke
            guard !Task.isCancelled else { return }
            let found = await pips.search(searchText)
            if !Task.isCancelled { results = found }
        }
    }

    /// Otto's face and name over the list. Also the way to Otto's thread, should the server not list it.
    private var top: some View {
        Button { UISelectionFeedbackGenerator().selectionChanged(); pips.open("app") } label: {
            // On the rows' column: the 40pt face centred over their 48pt faces, the name where theirs start.
            HStack(spacing: 16) {
                FaceView(look: pips.row("app")?.otto?.look ?? .otto, size: 40, live: true).frame(width: 40, height: 40)
                Text("Otto").font(size: 28, weight: .semibold, relativeTo: .title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 32).padding(.trailing, 16)
            .padding(.top, 6).padding(.bottom, 14)
            .contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityLabel("Otto")
        .accessibilityAddTraits(.isHeader)
    }

    /// Below the list: a pip of your own, or a group of them.
    private var newRow: some View {
        Menu {
            Button("New group", systemImage: "person.2") { new = .group }
            Button("New pip", systemImage: "face.smiling") { new = .pip }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus").font(size: 20, weight: .medium, relativeTo: .body)
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                Text("New pip or group").font(size: 17, relativeTo: .body)
                Spacer(minLength: 0)
            }
            .padding(.leading, 28).padding(.trailing, 20)
            .frame(minHeight: 64)
            .contentShape(.rect)
        }
        .tint(.primary)
    }

    private var dock: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(.systemBackground).opacity(0), Color(.systemBackground)], startPoint: .top, endPoint: .bottom)
                .frame(height: 104)
                .allowsHitTesting(false)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(size: 17, relativeTo: .body).foregroundStyle(.secondary)
                TextField("Search", text: $query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = ""; searching = false } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: 48)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.leading, searching ? 15 : 28).padding(.trailing, searching ? 15 : 20)   // on the rows' edges: faces at 28, times at 20
            // Closer only over a keyboard: focused with none (a hardware one), it stays where it was.
            .padding(.bottom, keyboard ? 8 : 28)
            .animation(.snappy, value: searching)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom > 100 } action: { keyboard = $0 }
    }
}

/// The face over the glass name capsule: every top bar in the app.
struct HeaderTitle<Face: View>: View {
    let name: String
    /// A line under the name, for something true of the whole conversation (the Mac out of reach).
    var status: String? = nil
    /// What Otto is doing, in a few words: in the name's place while it works, one line, cut at the end.
    var step: String? = nil
    @ViewBuilder let face: () -> Face
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: -6) {
            VStack(spacing: -6) {
                face()
                HStack(spacing: 4) {
                    // The same view, re-texted: name to step and step to step roll letter by letter, as the step
                    // line in the thinking bubble did. One line at the name's size, so the bar never changes height.
                    Text(step ?? name).font(size: 15, weight: .semibold, relativeTo: .subheadline).lineLimit(1)
                        .foregroundStyle(step == nil ? .primary : .secondary)
                        .contentTransition(still ? .opacity : .numericText())
                        .accessibilityLabel(name)
                        .accessibilityValue(step ?? "")
                    Image(systemName: "chevron.right").font(size: 11, weight: .semibold, relativeTo: .caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                .frame(maxWidth: 240)
                .animation(still ? .easeOut(duration: 0.2) : .snappy, value: step)
            }
            // The bar's buttons line up with the face and name, so a status line doesn't drag them down.
            .alignmentGuide(.headerRow) { $0[VerticalAlignment.center] }
            if let status { HeaderStatus(text: status) }
        }
        // Bar text, so it grows only so far (see ChatView's header).
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension VerticalAlignment {
    private enum HeaderRow: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    /// A conversation header's face-and-name row, which the bar's buttons center on.
    static let headerRow = VerticalAlignment(HeaderRow.self)
}

extension View {
    /// A conversation title pulled 7pt up the bar. The buttons stay at the middle of what's left, where
    /// they've always been, with or without a status line under the name.
    func liftedTitle() -> some View {
        padding(.top, -7).alignmentGuide(.headerRow) { $0[.headerRow] + 3.5 }
    }
}

/// The line under a header's name: small, quiet, one line, and in the header button's spoken name.
struct HeaderStatus: View {
    let text: String
    var body: some View {
        Text(text).font(size: 12, weight: .medium, relativeTo: .caption).foregroundStyle(.secondary)
            .lineLimit(1).padding(.top, 10)
            .transition(.opacity)
    }
}

private struct ConversationCell: View {
    let row: ConversationRow
    /// A search hit: the matching message in place of the preview.
    let match: ConversationMessage?
    let store: OttoStore
    var pinned = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var still

    private var pips: PipStore { store.pips }
    /// The thread on the card.
    private var selected: Bool { row.id == pips.current }

    var body: some View {
        // Long press peeks at the thread; tapping the peek opens it, as "Open" does.
        PeekRow(row: cell.environment(store), preview: ThreadPeek(row: row, store: store).environment(store)) {
            UISelectionFeedbackGenerator().selectionChanged(); pips.open(row.id, at: match)
        }
    }

    private var cell: some View {
        Button { UISelectionFeedbackGenerator().selectionChanged(); pips.open(row.id, at: match) } label: {
            HStack(spacing: 12) {
                picture
                VStack(alignment: .leading, spacing: 0) {
                    // At the accessibility sizes the time goes under the name, rather than leaving it a few letters.
                    let stacked = type.isAccessibilitySize
                    let line = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    line {
                        Text(row.name).font(size: 17, weight: .semibold, relativeTo: .headline).lineLimit(stacked ? 2 : 1)
                        if pinned { Image(systemName: "pin.fill").font(size: 11, relativeTo: .caption2).foregroundStyle(Color.quietInk).accessibilityLabel("Pinned") }
                        if !stacked { Spacer(minLength: 8) }
                        Text(row.lastMessage.flatMap { LiveBackend.date($0.ts) }.map(PipClock.listTime) ?? "")
                            .monospacedDigit().font(size: 15, relativeTo: .subheadline).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 22)
                    preview.font(size: 15, relativeTo: .subheadline).lineLimit(1).frame(minHeight: 20)
                }
            }
            .padding(.leading, 28).padding(.trailing, 20)
            .padding(.vertical, type.isAccessibilitySize ? 8 : 0)   // off the next row once text outgrows 64pt
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)   // stacked, nothing in the row fills it: it shrank to its text and centred
            .contentShape(.rect)
        }
        .buttonStyle(CellPress(selected: selected))
        // Grows in when news comes, shrinks away once read (a fade under Reduce Motion).
        .overlay(alignment: .leading) {
            if row.unread > 0 {
                Circle().fill(Color.otto).frame(width: 8, height: 8).padding(.leading, 14)
                    .transition(still ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0), value: row.unread > 0)
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.unread > 0 ? "Unread" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var picture: some View {
        if row.kind == "otto" {
            FaceView(look: row.otto?.look ?? .otto, size: 48, live: true).frame(width: 48, height: 48)
        } else if row.isGroup {
            GroupFace(id: row.id, members: row.pips.map(\.look), otto: row.otto?.look, size: 48)
        } else if let pip = row.pips.first {
            FaceView(look: pip.look, size: 48).frame(width: 48, height: 48)
        }
    }

    /// In order: a search hit, what it's doing right now, when a sleeper wakes, the last message.
    @ViewBuilder private var preview: some View {
        if let match {
            Text(match.text).foregroundStyle(.secondary)
        } else if row.kind == "otto", let ask = (store.shownApproval ?? store.waitingApproval)?.ask {
            // An approval is Otto's to raise and yours to answer: its row says so until you have.
            HStack(spacing: 6) { NeedsMark(); Text(ask).foregroundStyle(.primary) }
        } else if let doing = row.activity.first(where: { $0.activity?.isEmpty == false })?.activity {
            Text(doing).foregroundStyle(.secondary)
        } else if row.kind == "pip", row.pips.first?.state == .asleep, let wake = row.nextWakeAt {
            Text(PipClock.wake(wake)).foregroundStyle(.secondary)
        } else if let m = row.lastMessage {
            Text(line(m)).foregroundStyle(row.needsYou ? .primary : .secondary)
        } else if row.kind == "otto", let m = store.messages.last {
            Text(m.from == .me ? "You: \(m.text)" : m.text).foregroundStyle(.secondary)
        }
    }

    private func line(_ m: ConversationPreview) -> String {
        guard row.isGroup else { return m.text }
        if m.sender == "user" { return "You: \(m.text)" }
        return row.memberStates.first { $0.id == m.sender }.map { "\($0.name): \(m.text)" } ?? m.text
    }
}

/// The open conversation sits in a filled pill; a row held down gets the same pill, a shade lighter.
/// A drawer row with UIKit's long-press peek: SwiftUI's context menu can't open the thread when its preview
/// is tapped, UIContextMenuInteraction can. The row is SwiftUI, hosted here; iOS gives the peek its own tap.
private struct PeekRow<Row: View, Preview: View>: UIViewControllerRepresentable {
    let row: Row
    let preview: Preview
    let open: () -> Void

    func makeCoordinator() -> Peek { Peek() }
    func makeUIViewController(context: Context) -> UIHostingController<Row> {
        let host = UIHostingController(rootView: row)
        host.view.backgroundColor = .clear
        host.view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        return host
    }
    func updateUIViewController(_ host: UIHostingController<Row>, context: Context) {
        host.rootView = row
        let preview = preview
        context.coordinator.preview = {
            let vc = UIHostingController(rootView: preview)
            vc.sizingOptions = .preferredContentSize   // grows when a thread not loaded yet arrives
            return vc
        }
        context.coordinator.open = open
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController host: UIHostingController<Row>, context: Context) -> CGSize? {
        host.sizeThatFits(in: CGSize(width: proposal.width ?? 400, height: .greatestFiniteMagnitude))
    }

    final class Peek: NSObject, UIContextMenuInteractionDelegate {
        var preview: () -> UIViewController = { UIViewController() }
        var open: () -> Void = {}
        func contextMenuInteraction(_ i: UIContextMenuInteraction, configurationForMenuAtLocation _: CGPoint) -> UIContextMenuConfiguration? {
            UIContextMenuConfiguration(identifier: nil, previewProvider: { [preview] in preview() }) { [open] _ in
                UIMenu(children: [UIAction(title: "Open", image: UIImage(systemName: "arrow.up.forward.square")) { _ in open() }])
            }
        }
        func contextMenuInteraction(_ i: UIContextMenuInteraction, willPerformPreviewActionForMenuWith _: UIContextMenuConfiguration, animator: any UIContextMenuInteractionCommitAnimating) {
            animator.preferredCommitStyle = .dismiss
            animator.addCompletion { [open] in open() }
        }
    }
}

/// The peek: the thread's last few messages, as they read in it. Read-only; loaded if it wasn't yet.
private struct ThreadPeek: View {
    let row: ConversationRow
    let store: OttoStore
    private var thread: any ChatThread { row.id == "app" ? store : store.pips.thread(row.id) }

    var body: some View {
        let recent = Array(thread.messages.filter { $0.from != .terminal }.suffix(6))
        VStack(alignment: .leading, spacing: 6) {
            Text(row.name).font(.headline).padding(.bottom, 4)
            if recent.isEmpty { Text("No messages yet").foregroundStyle(.secondary) }
            ForEach(recent) { m in
                let mine = m.from == .me
                Text(m.text.isEmpty ? "Attachment" : m.text)
                    .font(.subheadline).lineLimit(4)
                    .foregroundStyle(mine ? .white : .primary)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(mine ? Color.outgoingBubble : Color.incomingBubble, in: .rect(cornerRadius: 17, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .topLeading)
        .frame(minHeight: 120, alignment: .top)
        .background(Color(.systemBackground))
        .task { if thread.messages.isEmpty, row.id != "app" { await store.pips.thread(row.id).load() } }
    }
}

private struct CellPress: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(selected ? Color(.secondarySystemFill) : configuration.isPressed ? Color(.quaternarySystemFill) : .clear)
                .padding(.horizontal, 8)
        }
    }
}

// MARK: - Thread pieces

/// A handoff, a model switch, or "Otto made Fares". The look of TerminalLine, with the time set the same way.
struct PipLine: View {
    let message: Message
    let afterLine: Bool
    var highlighted = false
    @Environment(OttoStore.self) private var store
    /// The icon's size inside the line's text, which only takes a Font.
    @ScaledMetric(relativeTo: .caption2) private var glyph: CGFloat = 9
    @Environment(\.dynamicTypeSize) private var type

    private var pips: PipStore { store.pips }
    private var handoff: PipHandoff? { message.handoffID.flatMap { pips.handoffs[$0] } }
    private var tappable: Bool { message.handoffID != nil || message.pipRef != nil }

    private var icon: String {
        if message.pipRef != nil { return "plus" }
        if message.handoffID != nil {
            switch handoff?.status {
            case "answered": return "checkmark"
            case "failed": return "exclamationmark.triangle"
            default: return "arrow.right"
            }
        }
        // No field says what a plain line is, and these are the only two the server writes.
        return message.text.localizedCaseInsensitiveContains("started") ? "checkmark" : "arrow.left.arrow.right"
    }

    private var label: some View {
        let t = message.date.formatted(date: .omitted, time: .shortened)
        return (Text(Image(systemName: icon)).font(.system(size: glyph, weight: .semibold)) + Text(" " + t).fontWeight(.semibold) + Text(" " + message.text))
            .font(size: 11, relativeTo: .caption2)
            .foregroundStyle(.secondary)
            .lineLimit(type.isAccessibilitySize ? 3 : 1).truncationMode(.tail)   // as TerminalLine
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.top, afterLine ? 0 : 14).padding(.bottom, 8)
            .contentShape(.rect)
    }

    /// Your own ask is already on screen as your message; its line only shows when the ask failed.
    private var yoursAndFine: Bool { handoff.map { $0.from == "user" && $0.status != "failed" } ?? false }

    var body: some View {
        Group {
            if yoursAndFine {
                EmptyView()
            } else if tappable {
                Button(action: open) { label }.buttonStyle(.plain)
            } else {
                label
            }
        }
        .background {
            Capsule().fill(Color(.systemFill)).opacity(highlighted ? 1 : 0)
                .animation(highlighted ? .easeOut(duration: 0.2) : .easeInOut(duration: 0.4), value: highlighted)
                .padding(.top, afterLine ? 0 : 14).padding(.bottom, 8).padding(.horizontal, 16)
        }
        .task(id: message.handoffID) {
            if let id = message.handoffID, pips.handoffs[id] == nil { await pips.loadHandoff(id) }
        }
    }

    private func open() {
        if let id = message.handoffID { pips.sheet = .handoff(id) } else if let id = message.pipRef { pips.sheet = .pip(id) }
    }
}

/// Otto's link to a group it made: the size of a link preview.
struct GroupLinkBubble: View {
    let group: GroupLink
    let open: () -> Void

    /// "Otto, Fares and Stays", as the mockup writes it. The server's own line has no "and".
    private var names: String {
        let list = group.memberList
        guard !list.contains(" and "), let last = list.range(of: ", ", options: .backwards) else { return list }
        return list.replacingCharacters(in: last, with: " and ")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                GroupFace(id: group.id, members: group.members.filter { !$0.isOtto }.map(\.look), otto: group.members.first(where: \.isOtto)?.look,
                          size: 44, ring: UIColor(Color.incomingBubble))
                VStack(alignment: .leading, spacing: 0) {
                    Text(group.name).font(size: 15, weight: .semibold, relativeTo: .subheadline).foregroundStyle(.primary).lineLimit(1)
                    Text(names).font(size: 13, relativeTo: .footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.leading, 10).padding(.trailing, 14).padding(.vertical, 8)
            .background(BubbleShape(mine: false, tail: true).fill(.incomingBubble))
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityLabel("Group \(group.name), \(names)")
    }
}

/// A member working on something, in the thread: face, dots, and the line it reported.
struct ActivityLine: View {
    let member: PipMember
    let withFace: Bool
    let press: (ActionButton) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if withFace {
                // One size for everyone down the side, Otto too, as Messages does.
                FaceView(look: member.look.with(.rest), size: 34)
                    .frame(width: 40, height: 34)
                    .padding(.bottom, -2)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TypingDots().frame(width: 29, height: 7)
                    Text(member.activity ?? "")
                        .font(size: 14, relativeTo: .subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(BubbleShape(mine: false, tail: true).fill(.incomingBubble))
                let buttons = Message.actionButtons(member.buttons)
                if !buttons.isEmpty { ActionPills(buttons: buttons, press: press) }
            }
            Spacer(minLength: 41)
        }
        .padding(.top, 10)
        .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: member.activity)
        .accessibilityElement(children: .combine)
    }
}

/// `@Fa` in a group's composer offers Fares, Stays and so on.
struct MentionBar: View {
    let members: [PipMember]
    let pick: (PipMember) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(members) { m in
                    Button { pick(m) } label: {
                        HStack(spacing: 4) {
                            FaceView(look: m.look.with(.rest), size: 24).frame(width: 24, height: 24)
                            Text(m.name).font(size: 15, weight: .semibold, relativeTo: .subheadline)
                        }
                        .padding(.leading, 6).padding(.trailing, 12).frame(minHeight: 36)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .tint(.primary)
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollClipDisabled()
    }
}

// MARK: - Handoff sheet

struct HandoffSheet: View {
    let store: OttoStore
    let id: String
    @Environment(\.dismiss) private var dismiss

    private var pips: PipStore { store.pips }
    private var h: PipHandoff? { pips.handoffs[id] }

    var body: some View {
        Group {
            if let h { content(h) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task { await pips.loadHandoff(id) }
        .presentationDetents([.fraction(0.5), .large])
        .presentationCornerRadius(38)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(sheetColour))
    }

    /// `user` is the owner, who has no pip record or face.
    private func member(_ who: String) -> PipMember {
        if who == "user" { return PipMember(id: who, name: String(localized: "You"), solid: .gem, colour: "#8E8E93", state: .rest) }
        return pips.member(who) ?? PipMember(id: who, name: who, solid: .gem, colour: "#6B97EC", state: .rest)
    }

    private func content(_ h: PipHandoff) -> some View {
        let from = member(h.from), to = member(h.to), failed = h.status == "failed"
        let fromLook = h.from == "user" ? nil : from.look.with(failed ? .failed : .rest)
        let toLook = to.look.with(failed ? .asleep : .rest)
        return VStack(spacing: 0) {
            Text("\(from.name) to \(to.name)")
                .font(size: 17, weight: .semibold, relativeTo: .headline)
                .lineLimit(1)
                .padding(.top, 26).padding(.horizontal, 56)
            ScrollView {
                VStack(spacing: 0) {
                    HandoffPath(from: fromLook, to: toLook, failed: failed).padding(.top, 20).padding(.bottom, 18)
                    VStack(spacing: 10) {
                        said(h.ask, by: fromLook, ring: from)
                        if let reply = h.reply, !failed { said(reply, by: toLook, ring: to) }
                        stamp(h)
                    }
                    .padding(.horizontal, 16)
                    Text(result(h, from: from, to: to))
                        .font(size: 15, relativeTo: .subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16).padding(.horizontal, 16)
                }
                .padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            actions(h, to: to)
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .overlay(alignment: .topTrailing) { CloseButton { dismiss() } }
    }

    private func said(_ text: String, by look: FaceLook?, ring: PipMember) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let look { FaceView(look: look, size: 34, ring: sheetColour).frame(width: 34, height: 34) } else { OwnerFace(size: 34) }
            Text(text)
                .font(size: 15, relativeTo: .subheadline)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color(.secondarySystemFill), in: .rect(cornerRadius: 17, style: .continuous))   // the thread's grey vanishes on a sheet
            Spacer(minLength: 10)   // the mockup’s 86% wide bubble
        }
        // The face says who on screen; VoiceOver hears the name.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ring.name): \(text)")
    }

    private func stamp(_ h: PipHandoff) -> some View {
        Group {
            if let d = LiveBackend.date(h.askedAt) {
                (Text(messageDay(d)).fontWeight(.semibold) + Text(" " + d.formatted(date: .omitted, time: .shortened)))
                    .font(size: 11, relativeTo: .caption2).foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    private func result(_ h: PipHandoff, from: PipMember, to: PipMember) -> String {
        if h.status == "failed" { return h.error ?? "Nothing was sent." }
        // One you started stays in its thread, so Otto is never told.
        if h.from == "user", h.status == "answered" { return h.endedAt.map { "\(to.name) answered at \(PipClock.time($0))." } ?? "\(to.name) answered." }
        guard let told = h.toldOttoAt, h.status == "answered" else { return "Waiting on \(to.name)." }
        let line = "\(to.name) told Otto at \(PipClock.time(told))"
        return h.toldUserAt != nil ? "\(line), and Otto told you." : "\(line)."
    }

    @ViewBuilder private func actions(_ h: PipHandoff, to: PipMember) -> some View {
        VStack(spacing: 8) {
            if h.status == "failed" {
                PillButton(title: "Try again", primary: true) { pips.act("retry", on: h.id) }
                PillButton(title: "Ask Otto to handle it") { pips.act("ask_otto", on: h.id) }
            } else {
                let target = to.isOtto ? "app" : to.id
                if pips.row(target) != nil {
                    PillButton(title: "Open \(to.name)") { pips.open(target) }
                }
            }
        }
    }
}

/// The owner, where a pip would have a solid.
private struct OwnerFace: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "person.fill").font(.system(size: size * 0.46)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(.systemGray2), in: .circle)
            .accessibilityHidden(true)
    }
}

/// The path between two faces. It lives only in this sheet, never in a thread.
private struct HandoffPath: View {
    /// nil is the owner.
    let from: FaceLook?
    let to: FaceLook
    let failed: Bool

    private struct Arc: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY + 30))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + 30), control: CGPoint(x: r.midX, y: r.minY - 14))
            return p
        }
    }

    /// One grey for the line between them: the faces carry the colour.
    private var line: Color { Color(.systemGray2) }
    private let style = StrokeStyle(lineWidth: 3, lineCap: .round)

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                if let from { FaceView(look: from, size: 72, live: true, ring: sheetColour).frame(width: 72, height: 72) } else { OwnerFace(size: 72) }
                Spacer(minLength: 0)
                FaceView(look: to, size: 72, live: true, ring: sheetColour).frame(width: 72, height: 72)
            }
            Group {
                if failed {
                    // A break under the tag: the handoff never got across.
                    ZStack {
                        Arc().trim(from: 0, to: 0.4).stroke(line, style: style)
                        Arc().trim(from: 0.56, to: 1).stroke(line, style: style)
                    }
                } else {
                    Arc().stroke(line, style: style)
                }
            }
            .frame(width: 176, height: 44)
            .padding(.top, 4)
            Image(systemName: failed ? "xmark" : "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(failed ? Color(red: 0.898, green: 0.282, blue: 0.302) : Color(red: 0.188, green: 0.631, blue: 0.306), in: .circle)
                .padding(.top, 2)
        }
        .frame(width: 300, height: 72)
        .accessibilityHidden(true)
    }
}

// MARK: - Pip details

struct PipDetailSheet: View {
    let store: OttoStore
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var deleting = false
    @State private var failure: String?

    private var pips: PipStore { store.pips }
    private var p: PipDetail? { pips.details[id] }

    var body: some View {
        Group {
            if let p { content(p) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .modifier(DetailChrome(action: p == nil ? nil : "Edit") { editing = true })
        .modifier(FailureLine(text: failure))
        .sheet(isPresented: $editing) { if let p { PipEditSheet(store: store, pip: p) } }
        .task {
            #if DEBUG
            if PipFixture.screen.hasPrefix("edit-") { editing = true }
            if PipFixture.screen == "pip-confirm" { deleting = true }
            #endif
            await pips.loadPip(id)
        }
    }

    private func content(_ p: PipDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    FaceView(look: p.look, size: 88, live: true, ring: UIColor.systemGroupedBackground).frame(width: 88, height: 88)
                    Text(p.name).font(size: 22, weight: .semibold, relativeTo: .title2).padding(.top, 4)
                    Text(p.job).font(size: 15, relativeTo: .subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)

                if !p.description.isEmpty {
                    card {
                        Text(p.description).font(size: 15, relativeTo: .subheadline).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                    }
                }
                if !p.schedules.isEmpty {
                    section("Schedules") {
                        ForEach(Array(p.schedules.enumerated()), id: \.element.id) { i, s in
                            line(divided: i > 0) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(s.name)
                                    // From the cron, in the phone's clock style; the stored label is how it was set.
                                    Text(humanCron(s.schedule) ?? s.label).font(size: 13, relativeTo: .footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !p.canReach.isEmpty {
                    section("Can reach") {
                        ForEach(Array(p.canReach.enumerated()), id: \.element.id) { i, r in
                            line(divided: i > 0) {
                                tile(Self.reach(r.name))
                                Text(r.name)
                                Spacer(minLength: 8)
                                if r.sharedWithOtto { Text("Shared with Otto").foregroundStyle(.secondary).lineLimit(1) }
                            }
                        }
                    }
                }
                section("Runs on", bottom: 16) {
                    line(divided: false) {
                        tile("arrow.left.arrow.right")
                        VStack(alignment: .leading, spacing: 0) {
                            Text(Self.model(p.runsOn))
                            if let note = Self.note(p.runsOn) { Text(note).font(size: 13, relativeTo: .footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                PillButton(title: p.paused ? "Resume pip" : "Pause pip", systemImage: p.paused ? "play" : "pause") {
                    pips.setPaused(!p.paused, pip: p.id)
                }
                .padding(.horizontal, 16)
                .sensoryFeedback(.impact(weight: .light), trigger: p.paused)

                PillButton(title: "Delete pip", destructive: true) { deleting = true }
                    // On the button itself, so the popover's arrow points at it and not at the gap above.
                    .confirmationDialog("Delete \(p.name)?", isPresented: $deleting, titleVisibility: .visible) {
                        Button("Delete pip", role: .destructive) {
                            Task {
                                failure = await pips.deletePip(p.id)
                                if failure == nil { dismiss() }
                            }
                        }
                    } message: {
                        Text("\(p.name) leaves your conversations and any groups it’s in.")
                    }
                    .padding(.horizontal, 16).padding(.top, 40)
            }
            .padding(.bottom, 32)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// The server names what a pip may touch; this picks its tile.
    private static func reach(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("calendar") { return "calendar" }
        if n.contains("place") || n.contains("route") { return "point.topleft.down.to.point.bottomright.curvepath" }
        if n.contains("web") { return "globe" }
        if n.contains("memory") { return "brain" }
        if n.contains("mail") || n.contains("inbox") { return "envelope" }
        return "square.grid.2x2"
    }

    /// Never claims a model that isn't running: nil means nothing is.
    private static func model(_ r: PipDetail.RunsOn) -> String {
        guard let m = r.model?.lowercased() else { return String(localized: "Not running") }
        if m.contains("gpt") { return "GPT" }
        if m.contains("claude") || m.contains("opus") || m.contains("sonnet") || m.contains("haiku") || m.contains("fable") { return "Claude" }
        return r.model ?? ""
    }

    private static func note(_ r: PipDetail.RunsOn) -> String? {
        var parts = [r.reason.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
        if let d = LiveBackend.date(r.claudeReturnsAt) { parts.append("Back on \(d.formatted(.dateTime.weekday(.wide))).") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// The page the detail screens sit on: grey, with close on the right and one action on the left.
private struct DetailChrome: ViewModifier {
    let action: String?
    let tap: () -> Void
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .tint(.primary)
                .accessibilityLabel("Close")
                .padding(.trailing, 16).padding(.top, -2)
            }
            .overlay(alignment: .topLeading) {
                if let action {
                    Button(LocalizedStringKey(action), action: tap)
                        .font(size: 17, weight: .medium, relativeTo: .body)
                        .frame(minWidth: 44, minHeight: 44).padding(.horizontal, 8)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .tint(.primary)
                        .padding(.leading, 16).padding(.top, -2)
                }
            }
    }
}

/// Why a change didn't take, where it can't be scrolled away.
private struct FailureLine: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectStyle(.soft, for: .bottom)   // the soft edge, never a ruled line through the rows
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if let text {
                    // Red on the warning glyph, the words at full strength: small red text on the bar is under 4.5:1.
                    Label { Text(text).foregroundStyle(.primary) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(.systemRed))
                    }
                    .font(size: 13, relativeTo: .footnote)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 32).padding(.vertical, 10)
                        .bottomBarFade()
                }
            }
            .onChange(of: text) { if let text { AccessibilityNotification.Announcement(text).post() } }
    }
}

// MARK: - Group details

struct GroupDetailSheet: View {
    let store: OttoStore
    let id: String
    @State private var renaming = false
    @State private var draft = ""
    @State private var deleting = false
    @State private var busy = false
    @State private var failure: String?
    @State private var opened: PipSheet?

    private var pips: PipStore { store.pips }
    private var row: ConversationRow? { pips.row(id) }

    var body: some View {
        Group {
            if let row { content(row) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .modifier(DetailChrome(action: row == nil ? nil : "Rename") { draft = row?.name ?? ""; renaming = true })
        .modifier(FailureLine(text: failure))
        .alert("Rename group", isPresented: $renaming) {
            TextField("Name", text: $draft)
            Button("Cancel", role: .cancel) {}
            Button("Save") { rename(draft) }
        }
        .onChange(of: draft) { if draft.count > 60 { draft = String(draft.prefix(60)) } }
        // Over this page, so closing a member's details comes back here.
        .fullScreenCover(item: $opened) { if case .pip(let id) = $0 { PipDetailSheet(store: store, id: id) } }
        .task {
            #if DEBUG
            if PipFixture.screen == "group-confirm" { deleting = true }
            if PipFixture.screen == "group-fail" { rename("Lisbon in April") }
            #endif
            await pips.loadAll()
        }
    }

    private func run(_ action: @escaping () async -> String?) {
        busy = true
        failure = nil
        Task {
            failure = await action()
            busy = false
        }
    }

    private func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != row?.name else { return }
        run { await pips.renameGroup(id, n) }
    }

    private func content(_ row: ConversationRow) -> some View {
        let others = pips.details.values.filter { !row.members.contains($0.id) }.sorted { $0.name < $1.name }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    GroupFace(id: row.id, members: row.pips.map(\.look), otto: row.otto?.look, size: 88, ring: UIColor.systemGroupedBackground)
                        .frame(width: 88, height: 88)
                    Text(row.name).font(size: 22, weight: .semibold, relativeTo: .title2).multilineTextAlignment(.center).padding(.top, 4).padding(.horizontal, 72)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)

                section("Members", bottom: 0) {
                    if let otto = row.otto { member(otto, divided: false) }
                    ForEach(row.pips) { member($0, divided: true) }
                    if !others.isEmpty {
                        Menu {
                            ForEach(others) { p in Button(p.name) { run { await pips.addMember(p.id, to: id) } } }
                        } label: {
                            line(divided: true) {
                                Image(systemName: "plus").frame(width: 40)
                                Text("Add pip")
                            }
                        }
                        .tint(.primary)
                    }
                }

                PillButton(title: "Delete group", destructive: true) { deleting = true }
                    // On the button itself, so the popover's arrow points at it and not at the gap above.
                    .confirmationDialog("Delete \(row.name)?", isPresented: $deleting, titleVisibility: .visible) {
                        Button("Delete group", role: .destructive) { run { await pips.deleteGroup(id) } }
                    } message: {
                        Text("\(row.name) leaves your conversations. Its pips stay.")
                    }
                    .padding(.horizontal, 16).padding(.top, 40)
            }
            .padding(.bottom, 32)
            .disabled(busy)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func member(_ m: PipMember, divided: Bool) -> some View {
        line(divided: divided) {
            Button { opened = .pip(m.id) } label: {
                HStack(spacing: 12) {
                    FaceView(look: m.look.with(.rest), size: 40).frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(m.name).lineLimit(1)
                        if let job = m.isOtto ? String(localized: "Always in the group") : pips.details[m.id]?.job {
                            Text(job).font(size: 13, relativeTo: .footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            // The face shows the state; VoiceOver hears it.
            .accessibilityValue(Self.state(m.state))
            .buttonStyle(.plain)
            .allowsHitTesting(!m.isOtto)   // Otto has no pip page
            if !m.isOtto {
                Button { run { await pips.removeMember(m.id, from: id) } } label: {
                    Image(systemName: "minus.circle").font(.system(size: 20)).foregroundStyle(.secondary)
                        .frame(width: 28, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(m.name) from the group")
            }
        }
    }

    private static func state(_ s: FaceState) -> String {
        switch s {
        case .working: String(localized: "Working")
        case .needs: String(localized: "Needs you")
        case .asleep: String(localized: "Asleep")
        case .gpt: String(localized: "On GPT")
        default: String(localized: "Idle")
        }
    }
}

// MARK: - Making and changing

private struct NewGroupSheet: View {
    let store: OttoStore
    let created: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked = Set<String>()
    @State private var saving = false
    @State private var failure: String?

    private var pips: PipStore { store.pips }
    private var everyone: [PipDetail] { pips.details.values.sorted { $0.name < $1.name } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name this group", text: $name).textInputAutocapitalization(.words)
                }
                Section {
                    HStack(spacing: 12) {
                        FaceView(look: .otto, size: 32).frame(width: 32, height: 32)
                        Text("Otto")
                        Spacer(minLength: 8)
                        Text("Always in the group").foregroundStyle(.secondary).lineLimit(1)
                    }
                    ForEach(everyone) { p in
                        Button {
                            if picked.remove(p.id) == nil { picked.insert(p.id) }
                        } label: {
                            HStack(spacing: 12) {
                                FaceView(look: p.look.with(.rest), size: 32).frame(width: 32, height: 32)
                                Text(p.name).lineLimit(1)
                                Spacer(minLength: 8)
                                if picked.contains(p.id) { Image(systemName: "checkmark").fontWeight(.semibold) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(picked.contains(p.id) ? .isSelected : [])
                    }
                } header: {
                    Text("Members")
                } footer: {
                    if everyone.isEmpty { Text("No pips yet. The group can start with Otto, and you can add pips later.") }
                }
            }
            .navigationTitle("New group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Create", action: save).disabled(trimmed.isEmpty) }
                }
            }
            .modifier(FailureLine(text: failure))
        }
        .tint(.primary)
        .interactiveDismissDisabled(!name.isEmpty || !picked.isEmpty)
        .onChange(of: name) { if name.count > 60 { name = String(name.prefix(60)) } }
        .task { await pips.loadAll() }
    }

    private func save() {
        saving = true
        failure = nil
        Task {
            failure = await pips.createGroup(name: trimmed, members: picked.sorted(), created: created)
            saving = false
            if failure == nil { dismiss() }
        }
    }
}

/// A new pip (`pip` nil) or changes to one. Nothing leaves the phone until Save, and then only what changed.
private struct PipEditSheet: View {
    let store: OttoStore
    let pip: PipDetail?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var job: String
    @State private var instructions: String
    @State private var solid: FaceSolid
    @State private var colour: String
    @State private var tools: Set<String>
    @State private var schedules: [PipSchedule]
    @State private var allTools: [PipTool]?
    @State private var toolsFailed = false
    @State private var path: [String] = []
    @State private var saving = false
    @State private var failure: String?

    /// Sphere is Otto's.
    private static let solids = FaceSolid.allCases.filter { $0 != .sphere }
    private static let colours: [(name: LocalizedStringKey, hex: String)] = [
        ("Blue", "#3B6FD4"), ("Teal", "#1A8E9C"), ("Green", "#5DBB3F"), ("Yellow", "#F2C230"),
        ("Pink", "#EE5F9E"), ("Purple", "#9656C4"), ("Slate", "#46526B"),
    ]

    init(store: OttoStore, pip: PipDetail?) {
        self.store = store
        self.pip = pip
        _name = State(initialValue: pip?.name ?? "")
        _job = State(initialValue: pip?.job ?? "")
        _instructions = State(initialValue: pip?.instructions ?? "")
        _solid = State(initialValue: pip?.solid ?? .gem)
        _colour = State(initialValue: pip?.colour ?? Self.colours[0].hex)
        _tools = State(initialValue: Set(pip?.tools ?? pip?.canReach.map(\.id) ?? []))
        _schedules = State(initialValue: pip?.schedules ?? [])
    }

    private var startTools: Set<String> { Set(pip?.tools ?? pip?.canReach.map(\.id) ?? []) }
    private static func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private static func incomplete(_ s: PipSchedule) -> Bool { blank(s.name) || blank(s.ask) }

    private var changed: Bool {
        guard let pip else { return !name.isEmpty || !job.isEmpty || !instructions.isEmpty }
        return name != pip.name || job != pip.job || instructions != (pip.instructions ?? "") || solid != pip.solid
            || colour != pip.colour || tools != startTools || schedules != pip.schedules
    }
    private var ready: Bool {
        // An older pip may have come without its instructions, and they aren't needed to change its name.
        changed && !Self.blank(name) && !Self.blank(job) && (pip != nil || !Self.blank(instructions))
            && !schedules.contains(where: Self.incomplete)
    }

    private var pickedColour: Binding<Color> {
        Binding {
            let c = FaceLook(solid: solid, colour: colour, state: .rest).rgb
            return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
        } set: {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            UIColor($0).getRed(&r, green: &g, blue: &b, alpha: nil)
            colour = String(format: "#%02X%02X%02X", Int(min(max(r, 0), 1) * 255), Int(min(max(g, 0), 1) * 255), Int(min(max(b, 0), 1) * 255))
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Name") {
                    TextField("Name", text: $name).textInputAutocapitalization(.words)
                }
                Section("Job") {
                    TextField("What this pip is for", text: $job, axis: .vertical)
                }
                Section("Instructions") {
                    TextField("How it should do that job", text: $instructions, axis: .vertical).lineLimit(3...10)
                }
                face
                reach
                if pip != nil { scheduleList }
            }
            .navigationTitle(pip.map { "Edit \($0.name)" } ?? String(localized: "New pip"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { id in
                if let i = schedules.firstIndex(where: { $0.id == id }) { ScheduleEditor(schedule: $schedules[i]) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button(pip == nil ? "Create" : "Save", action: save).disabled(!ready) }
                }
            }
            .modifier(FailureLine(text: failure))
        }
        .tint(.primary)
        .interactiveDismissDisabled(changed)
        .onChange(of: name) { if name.count > 60 { name = String(name.prefix(60)) } }
        .onChange(of: job) { if job.count > 200 { job = String(job.prefix(200)) } }
        .onChange(of: instructions) { if instructions.count > 8000 { instructions = String(instructions.prefix(8000)) } }
        // Backed out of a new schedule without filling anything in: it was never there.
        .onChange(of: path) { if path.isEmpty { schedules.removeAll { Self.blank($0.name) && Self.blank($0.ask) } } }
        .sensoryFeedback(.selection, trigger: solid)
        .task {
            allTools = await store.pips.tools()
            toolsFailed = allTools == nil
            #if DEBUG
            if PipFixture.screen == "edit-schedule", let s = schedules.first { path = [s.id] }
            if PipFixture.screen == "create-pip" { try? await Task.sleep(for: .seconds(2)); solid = .drum; colour = "#9656C4" }
            if PipFixture.screen == "create-fail" { name = "Scout"; job = "Finds things"; instructions = "Look first"; save() }
            #endif
        }
    }

    private var face: some View {
        Section("Face") {
            FaceView(look: FaceLook(solid: solid, colour: colour, state: .rest), size: 96, live: true)
                .frame(width: 96, height: 96).frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                ForEach(Self.solids, id: \.self) { s in
                    Button { solid = s } label: {
                        FaceView(look: FaceLook(solid: s, colour: colour, state: .rest), size: 40).frame(width: 40, height: 40)
                            .frame(width: 50, height: 50)
                            .overlay { if solid == s { Circle().strokeBorder(.primary, lineWidth: 2) } }
                            .frame(maxWidth: .infinity)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel(s.rawValue.replacing("-", with: " ").capitalized)
                    .accessibilityAddTraits(solid == s ? .isSelected : [])
                }
            }
            HStack(spacing: 0) {
                ForEach(Self.colours, id: \.hex) { c in
                    Button { colour = c.hex } label: {
                        Circle().fill(Color(FaceLook(solid: solid, colour: c.hex, state: .rest).tint)).frame(width: 28, height: 28)
                            .padding(4)
                            .overlay { if colour == c.hex { Circle().strokeBorder(.primary, lineWidth: 2) } }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(c.name))
                    .accessibilityAddTraits(colour == c.hex ? .isSelected : [])
                }
                ColorPicker("Any colour", selection: pickedColour, supportsOpacity: false)
                    .labelsHidden().frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var reach: some View {
        Section("Can reach") {
            if let allTools {
                ForEach(allTools) { t in
                    Button {
                        if tools.remove(t.id) == nil { tools.insert(t.id) }
                    } label: {
                        HStack {
                            Text(t.label)
                            Spacer(minLength: 8)
                            if tools.contains(t.id) { Image(systemName: "checkmark").fontWeight(.semibold) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tools.contains(t.id) ? .isSelected : [])
                }
            } else if toolsFailed {
                Text("Couldn’t load this list. This server may not have it yet.").foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    private var scheduleList: some View {
        Section("Schedules") {
            ForEach(schedules) { s in
                NavigationLink(value: s.id) {
                    HStack {
                        Text(s.name.isEmpty ? "New schedule" : s.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Self.incomplete(s) ? "Incomplete" : humanCron(s.schedule) ?? s.label).lineLimit(1)
                            .foregroundStyle(Self.incomplete(s) ? Color(.systemRed) : .secondary)
                    }
                }
            }
            .onDelete { schedules.remove(atOffsets: $0) }
            if schedules.count < 10 {
                Button("Add schedule", systemImage: "plus") {
                    let when = ScheduleWhen()
                    let s = PipSchedule(id: UUID().uuidString, name: "", label: when.label, schedule: when.cron, tz: TimeZone.current.identifier, ask: "")
                    schedules.append(s)
                    path = [s.id]
                }
            }
        }
    }

    private func save() {
        func set<T: Equatable>(_ new: T, _ old: T?) -> T? { new == old ? nil : new }
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let patch = PipPatch(
            name: set(clean(name), pip?.name), job: set(clean(job), pip?.job),
            instructions: set(instructions, pip?.instructions ?? (pip == nil ? nil : "")),
            solid: set(solid, pip?.solid), colour: set(colour, pip?.colour),
            tools: pip != nil && tools == startTools ? nil : tools.sorted(),
            schedules: pip != nil && schedules != pip?.schedules
                ? schedules.map { PipPatch.Schedule(name: $0.name, label: $0.label, schedule: $0.schedule, tz: $0.tz, ask: $0.ask) } : nil)
        saving = true
        failure = nil
        Task {
            if let pip { failure = await store.pips.update(pip: pip.id, patch) } else { failure = await store.pips.createPip(patch) }
            saving = false
            if failure == nil { dismiss() }
        }
    }
}

private struct ScheduleEditor: View {
    @Binding var schedule: PipSchedule
    @State private var when: ScheduleWhen
    /// A cron line too fancy for days and a time: left alone until the reader changes one.
    private let understood: Bool

    private let cal = Calendar.current
    private var week: [Int] { (0..<7).map { ($0 + cal.firstWeekday - 1) % 7 } }
    @ScaledMetric(relativeTo: .subheadline) private var disc: CGFloat = 36
    @Environment(\.dynamicTypeSize) private var type

    init(schedule: Binding<PipSchedule>) {
        _schedule = schedule
        let parsed = ScheduleWhen(cron: schedule.wrappedValue.schedule)
        _when = State(initialValue: parsed ?? ScheduleWhen())
        understood = parsed != nil
    }

    private var time: Binding<Date> {
        Binding {
            cal.date(bySettingHour: when.hour, minute: when.minute, second: 0, of: .now) ?? .now
        } set: {
            let c = cal.dateComponents([.hour, .minute], from: $0)
            when.hour = c.hour ?? when.hour
            when.minute = c.minute ?? when.minute
        }
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Morning route check", text: $schedule.name).textInputAutocapitalization(.sentences)
            }
            Section("What to do") {
                TextField("What the pip should do each time", text: $schedule.ask, axis: .vertical)
            }
            Section {
                // At accessibility sizes the days grow, so they take two rows.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: type.isAccessibilitySize ? 4 : 7), spacing: 4) {
                    ForEach(week, id: \.self, content: day)
                }
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
            } header: {
                Text("When")
            } footer: {
                if !understood { Text("Now: \(schedule.label). Picking a day or time replaces it.") }
            }
        }
        .navigationTitle(schedule.name.isEmpty ? "New schedule" : schedule.name)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: when.days)
        .onChange(of: when) { schedule.schedule = when.cron; schedule.label = when.label }
    }

    private func day(_ d: Int) -> some View {
        let on = when.days.contains(d)
        return Button {
            // A schedule that never runs is a deleted one, and that's the row's swipe.
            if !on { when.days.insert(d) } else if when.days.count > 1 { when.days.remove(d) }
        } label: {
            Text(cal.veryShortStandaloneWeekdaySymbols[d]).font(size: 15, weight: .medium, relativeTo: .subheadline)
                .foregroundStyle(on ? Color(.systemBackground) : .primary)
                .frame(width: disc, height: disc)
                .background(on ? Color.primary : Color(.secondarySystemFill), in: .circle)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
                .animation(.spring(duration: 0.25, bounce: 0), value: on)
        }
        .buttonStyle(.press)
        .sensoryFeedback(.selection, trigger: on)
        .accessibilityLabel(cal.standaloneWeekdaySymbols[d])
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Shared

private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
    VStack(spacing: 0) { c() }
        .background(Color(sheetColour), in: .rect(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
}

private func section<C: View>(_ title: String, bottom: CGFloat = 24, @ViewBuilder _ c: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        // The same header a List section draws (the edit sheet's, the contact card's): 17pt semibold.
        Text(title).font(size: 17, weight: .semibold, relativeTo: .headline).foregroundStyle(.secondary).padding(.horizontal, 32)
        VStack(spacing: 0) { c() }
            .background(Color(sheetColour), in: .rect(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 16)
    }
    .padding(.bottom, bottom)
}

private func line<C: View>(divided: Bool, @ViewBuilder _ c: () -> C) -> some View {
    HStack(spacing: 12) { c() }
        .font(size: 17, relativeTo: .body)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .overlay(alignment: .top) { if divided { Rectangle().fill(Color(.separator)).frame(height: 0.5).padding(.leading, 16) } }
}

/// A glyph in the text colour on a plain tile: what a pip can reach never gets a colour of its own.
private func tile(_ symbol: String) -> some View {
    Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
        .frame(width: 30, height: 30)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8, style: .continuous))
}


private struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(.secondaryLabel))
                .frame(width: 36, height: 36)
                .background(Color(.systemFill), in: .circle)
                .padding(4).contentShape(.circle)
        }
        .accessibilityLabel("Close")
        .padding(.top, 8).padding(.trailing, 12)
    }
}

private struct PillButton: View {
    let title: String
    var systemImage: String? = nil
    var primary = false
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(size: 17, weight: .semibold, relativeTo: .headline)
            .frame(maxWidth: .infinity).frame(minHeight: 50)
            // Primary is the app's one accent, as Pay, Copy code and Done are.
            .foregroundStyle(primary ? .white : destructive ? Color.redInk : .primary)
            .background(primary ? Color.accentColor : Color(.secondarySystemFill), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.press)
    }
}
