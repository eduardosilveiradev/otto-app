import SwiftUI

// Otto's own browser on screen (OwnBrowser.swift): its card at the end of the thread, the page filling the screen with you
// in control of it or not, and the form for a login or a code.

/// Always in the thread, usually with nothing in it: the full screen hangs here, not on a card that can go under it.
struct OwnBrowserRows: View {
    @Environment(OttoStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var still
    let own: OwnBrowser
    let scroller: ThreadScroller

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Out of the server's reach a card would show what may be long over, as with the Chrome tile.
            if store.connected, let page = own.page {
                OwnBrowserCard(own: own, page: page)
                    .padding(.top, 10).threadRow(ThreadScroller.browserCard, scroller).transition(comes)
            }
            // The form stays through a dropped connection: what you've typed in it is nowhere else.
            if let form = own.form {
                LoginFormCard(own: own, form: form).id(form.id)
                    .padding(.top, 10).threadRow(LoginFormCard.row, scroller).transition(comes)
            } else if let note = own.formNote {
                Text(note).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 8).transition(.opacity)
            }
        }
        // Here and not in the thread's own body: a new picture every second mustn't draw the whole thread again.
        .animation(scroller.pinned ? (still ? .easeOut(duration: 0.2) : ThreadScroller.follow) : nil,
                   value: [store.connected && own.page != nil, own.form != nil, own.formNote != nil])
        .fullScreenCover(isPresented: Binding(get: { own.full }, set: { own.full = $0 })) {
            OwnBrowserFullScreen(own: own).presentationBackground(.clear)
        }
        .onChange(of: store.foreground, initial: true) { _, on in own.front = on }
        // Talk and a call cover the thread; the card under them isn't being looked at.
        .onChange(of: scroller.browserCardVisible && !TalkLauncher.shared.open && !CallLauncher.shared.open, initial: true) { _, on in own.cardShows = on }
    }

    private var comes: AnyTransition {
        .asymmetric(insertion: still ? .opacity : .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity), removal: .opacity)
    }
}

extension OwnBrowser {
    /// Who has the page, in a line.
    var status: String {
        if page == nil { return "Closed" }
        if hold == .on { return handing ? "Handing back" : "You’re in control" }
        if hold == .asking { return "Taking control" }
        if page?.driver == "user" { return "You’re in control on another device" }
        return page?.working == true ? "Working" : "Not in use right now"
    }
}

/// The site's icon, its address and who has the page.
private struct PageHead: View {
    let own: OwnBrowser
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(spacing: 12) {
            if !type.isAccessibilitySize {
                if let icon = own.icon {
                    Image(uiImage: icon).resizable().scaledToFit().frame(width: 22, height: 22)
                        .frame(width: 36, height: 36).background(Color.raised, in: .rect(cornerRadius: 10.8, style: .continuous))
                        .accessibilityHidden(true)
                } else { GlyphTile(symbol: "globe") }
            }
            VStack(alignment: .leading, spacing: 2) {
                // Cut at the front: the end of an address says whose site it is.
                Text(verbatim: own.page?.host ?? "Otto’s browser").font(size: 16, weight: .semibold, relativeTo: .callout).foregroundStyle(.primary)
                    .lineLimit(type.isAccessibilitySize ? 3 : 1).truncationMode(.head)
                HStack(spacing: 6) {
                    if own.hold == .on { Circle().fill(Color.otto).frame(width: 7, height: 7).accessibilityHidden(true) }
                    Text(own.offline ? "Reconnecting" : own.status).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                        .lineLimit(type.isAccessibilitySize ? nil : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The page as it is now, or a globe until there's a picture. Not while the app is on its way out of sight: iOS keeps a
/// picture of the screen for the app switcher, and the page has no place in it.
private struct LivePage: View {
    let own: OwnBrowser
    /// On the card: always one shape, whatever screen the page is drawn for, so the thread doesn't move. It shows the top of the page.
    var card = false
    var body: some View {
        Color.panel
            .overlay(alignment: .top) {
                if own.front, let shot = own.shot {
                    if card { Image(uiImage: shot).resizable().aspectRatio(contentMode: .fill).allowsHitTesting(false) } else { PageNow(own: own, shot: shot) }
                } else { globe }
            }
            .aspectRatio(shape, contentMode: .fit)
            .accessibilityHidden(true)
    }
    private var shape: CGFloat {
        guard !card, let page = own.page else { return 1.6 }
        return CGFloat(page.width / page.height)
    }
    private var globe: some View {
        Image(systemName: "globe").font(.system(size: 24, weight: .regular)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The picture with what you've just done to the page, before the server has it: moved as far as you scrolled, with the letters you
/// typed where the page's cursor stands. The sharp picture fades in over the quick one.
private struct PageNow: View {
    let own: OwnBrowser
    let shot: UIImage

    var body: some View {
        GeometryReader { g in
            let k = Double(g.size.width) / max(own.page?.width ?? 1280, 1)
            ZStack(alignment: .topLeading) {
                if let under = own.under { Image(uiImage: under).resizable() }
                Image(uiImage: shot).resizable().id(own.fades).transition(.opacity)
                if let caret = own.early.caret { letters(caret, k) }
            }
            .animation(.easeOut(duration: 0.16), value: own.fades)
            .offset(x: CGFloat(Double(own.early.move.width) * k), y: CGFloat(Double(own.early.move.height) * k))
        }
    }

    private func letters(_ c: PageCaret, _ k: Double) -> some View {
        let high = c.size * 1.25 * k
        return Text(verbatim: own.early.text).font(font(c, c.size * k)).foregroundStyle(paint(c.color)).lineLimit(1).fixedSize()
            .frame(width: CGFloat(max(0, c.right - c.x) * k), height: CGFloat(high), alignment: .leading)
            .background(c.paper.map { paint($0) } ?? Color.clear)
            .clipped()
            .offset(x: CGFloat(c.x * k), y: CGFloat(c.y * k - high / 2))
    }
    private func paint(_ p: PageCaret.Paint) -> Color { Color(red: p.red, green: p.green, blue: p.blue, opacity: p.alpha) }
    /// As near to the page's own as the phone has it, and its size: the letters are on the page, so they don't grow with the system's.
    private func font(_ c: PageCaret, _ size: Double) -> Font {
        let name = c.kind == .mono ? "Menlo" : c.kind == .serif ? "Times New Roman" : "Helvetica"
        return Font.custom(name, fixedSize: CGFloat(size)).weight(c.weight >= 600 ? .bold : .regular)
    }
}

private struct OwnBrowserCard: View {
    let own: OwnBrowser
    let page: OwnPage
    /// Where the card's picture is on the screen: the full screen grows out of it.
    @State private var frame = CGRect.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHead(own: own)
            Button { open() } label: {
                LivePage(own: own, card: true)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    // A hairline, so a white page doesn't melt into a light card.
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
            }
            .buttonStyle(.press)
            .accessibilityHidden(true)   // Open says the same
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            if let ends = own.ends { EndsLine(ends: ends) }
            ButtonRow {
                if own.hold == .on {
                    Button { open() } label: { Text("Open").frame(maxWidth: .infinity) }.mainButton()
                    Button { own.handBack() } label: { Text("Hand back").frame(maxWidth: .infinity) }.quietButton().disabled(own.handing)
                } else {
                    Button { open() } label: { Text("Open").frame(maxWidth: .infinity) }.quietButton().accessibilityHint("Shows the page full screen")
                    if own.free {
                        Button { open(); own.take() } label: { Text("Take control").frame(maxWidth: .infinity) }.mainButton()
                            .accessibilityHint("Otto stops, and you tap and type on the page")
                    }
                }
            }
            .font(size: 16, weight: .semibold, relativeTo: .callout).controlSize(.large)
        }
        .padding(16)
        .ottoCard(width: nil)
        .accessibilityElement(children: .contain)
    }

    /// With no slide up from the bottom: it grows from the card by itself (OwnBrowserFullScreen).
    private func open() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        OwnBrowserFullScreen.from = frame
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { own.full = true }
    }
}

/// Control is about to end by itself.
private struct EndsLine: View {
    let ends: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { c in
            let left = max(0, Int(ends.timeIntervalSince(c.date).rounded(.up)))
            Text("Control ends in \(left / 60):\(left % 60 < 10 ? "0" : "")\(left % 60)")
        }
        .font(size: 14, weight: .medium, relativeTo: .subheadline).monospacedDigit().foregroundStyle(Color.ottoInk)
    }
}

/// The page as big as it fits. Watching, a touch on it offers control; in control, touches and keys are the page's.
private struct OwnBrowserFullScreen: View {
    let own: OwnBrowser
    /// The card's picture on the screen, for the way in and out.
    @MainActor static var from = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var up = false
    /// The page was touched while Otto had it.
    @State private var asked = false
    @State private var keys = false
    @Environment(\.displayScale) private var scale
    /// What's above and under the page: the server draws it for the room between them.
    private static let around: CGFloat = 144

    var body: some View {
        GeometryReader { g in
            let at = place(in: g)
            VStack(spacing: 0) {
                head
                PageSurface(own: own) { withAnimation(.easeOut(duration: 0.2)) { asked = true } }
                    .padding(.vertical, 12)
                foot
            }
            .scaleEffect(at.scale).offset(at.offset)
        }
        .background { Color.black.ignoresSafeArea() }
        // Without the keyboard in it: the page keeps its shape when that comes up.
        .background {
            Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { all in
                own.room = PageRoom(size: CGSize(width: all.width.rounded(), height: max(240, all.height - Self.around).rounded()), scale: scale)
            }
            .ignoresSafeArea(.keyboard)
        }
        .opacity(up ? 1 : 0)
        .background { PageKeys(up: $keys, own: own).frame(width: 1, height: 1).accessibilityHidden(true) }
        .environment(\.colorScheme, .dark)
        .accessibilityAction(.escape) { close() }
        .onAppear { withAnimation(still ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.1)) { up = true } }
        .onChange(of: own.hold) { _, now in
            if now != .none { asked = false }
            if now != .on { keys = false }
        }
        .sensoryFeedback(.success, trigger: own.hold) { _, now in now == .on }
        .modifier(PageQuestions(own: own))
    }

    /// Over the card's picture until it's up.
    private func place(in g: GeometryProxy) -> (scale: CGFloat, offset: CGSize) {
        let from = Self.from
        guard !up, !still, !from.isEmpty else { return (1, .zero) }
        let all = g.frame(in: .global)
        return (max(0.2, from.width / max(all.width, 1)), CGSize(width: from.midX - all.midX, height: from.midY - all.midY))
    }

    private var head: some View {
        HStack(spacing: 12) {
            Button { close() } label: { Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44) }
                .glassEffect(.regular.interactive(), in: .circle).tint(.white)
                .accessibilityLabel("Close")
                .accessibilityHint(own.hold == .on ? "You stay in control for two minutes" : "")
            PageHead(own: own)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var foot: some View {
        VStack(spacing: 12) {
            if let note = own.note { said(note) }
            if own.page == nil {
                if own.note == nil { said("The browser closed.") }
                big("Close") { close() }
            } else if own.hold == .on {
                if let ends = own.ends {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { EndsLine(ends: ends); stay }
                        VStack(spacing: 8) { EndsLine(ends: ends); stay }
                    }
                }
                bar
            } else {
                if own.form != nil {
                    // The form is one card, in the thread.
                    Button("Otto needs a \(own.form?.code == true ? "code" : "login"). Open the chat") { close() }.quietButton().font(size: 15, weight: .medium, relativeTo: .subheadline)
                }
                if own.free || own.hold == .asking {
                    if asked { said("Want to tap or type here?").transition(.opacity) }
                    big(own.hold == .asking ? "Taking control…" : "Take control") { own.take() }.disabled(own.hold == .asking)
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .animation(.easeOut(duration: 0.2), value: own.note)
        .animation(.easeOut(duration: 0.2), value: own.hold)
    }

    private func said(_ words: String) -> some View {
        Text(words).font(size: 15, relativeTo: .subheadline).foregroundStyle(Color.quietInk).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
    private func big(_ words: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(words).frame(maxWidth: .infinity) }
            .mainButton().controlSize(.extraLarge).font(size: 17, weight: .semibold, relativeTo: .headline)
    }
    private var stay: some View {
        Button("Still here") { own.take() }.quietButton().font(size: 15, weight: .medium, relativeTo: .subheadline)
    }

    /// The keyboard, the clipboard, back, and the way out: on its own row where they don't fit in one.
    private var bar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { tools; Spacer(minLength: 0); out }
            VStack(spacing: 10) {
                HStack(spacing: 10) { tools; Spacer(minLength: 0) }
                out.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .disabled(own.handing || own.offline)
    }
    @ViewBuilder private var tools: some View {
        tool(keys ? "Hide keyboard" : "Keyboard", keys ? "keyboard.chevron.compact.down" : "keyboard") { keys.toggle() }
        tool("Back", "chevron.left") { own.back() }
        // The system's own button, so the clipboard is read only when you press it, and with no question.
        PasteButton(payloadType: String.self) { strings in
            Task { @MainActor in if let s = strings.first { own.paste(s) } }
        }
        .labelStyle(.iconOnly).buttonBorderShape(.circle).tint(Color(white: 0.28)).controlSize(.large)
    }
    private func tool(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 34, height: 34) }   // 44pt with the border's padding
            .buttonStyle(.bordered).buttonBorderShape(.circle).tint(.white).accessibilityLabel(name)
    }
    private var out: some View {
        Button { own.handBack() } label: { Text(own.handing ? "Handing back…" : "Hand back") }
            .mainButton().controlSize(.large).font(size: 16, weight: .semibold, relativeTo: .callout)
    }

    /// Closing doesn't hand the page back: it stays yours for two minutes, for a look at the chat. One still being asked for is let go.
    private func close() {
        keys = false
        if own.hold == .asking { own.handBack() }
        withAnimation(still ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)) { up = false } completion: {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { own.full = false }
        }
    }
}

/// What the page asks that isn't in its picture: a dialog of its own, or a drop-down's options.
private struct PageQuestions: ViewModifier {
    let own: OwnBrowser
    @State private var line = ""

    func body(content: Content) -> some View {
        content
        .alert(title, isPresented: Binding(get: { dialog != nil }, set: { _ in }), presenting: dialog) { q in
            switch q.kind {
            case .alert: Button("OK") { own.answer(q, yes: true) }
            case .leave:
                Button("Leave", role: .destructive) { own.answer(q, yes: true) }
                Button("Stay", role: .cancel) { own.answer(q, yes: false) }
            case .prompt:
                TextField("Answer", text: $line).autocorrectionDisabled()
                Button("OK") { own.answer(q, yes: true, text: line); line = "" }
                Button("Cancel", role: .cancel) { own.answer(q, yes: false); line = "" }
            default:
                Button("OK") { own.answer(q, yes: true) }
                Button("Cancel", role: .cancel) { own.answer(q, yes: false) }
            }
        } message: { q in Text(verbatim: q.kind == .leave ? "What you’ve done on it may not be saved." : q.text) }
        .onChange(of: dialog?.id, initial: true) { line = dialog?.value ?? "" }   // also one that was asked with the full screen closed
        // Put away without a choice, it's a no. Gone from the page, there is nothing left to answer.
        .sheet(item: Binding(get: { choice }, set: { if $0 == nil, let q = choice { own.answer(q, yes: false) } })) { q in
            ChoiceSheet(question: q, host: own.page?.host ?? "") { own.answer(q, yes: true, pick: $0) }
        }
    }

    /// The page's words are shown as the page's, under its address.
    private var title: String { dialog?.kind == .leave ? "Leave this page?" : "\(own.page?.host ?? "The page") says" }
    private var dialog: PageQuestion? { own.question.flatMap { $0.kind == .choice ? nil : $0 } }
    private var choice: PageQuestion? { own.question.flatMap { $0.kind == .choice ? $0 : nil } }
}

/// The picture and what your fingers do to it. Pinched in, a drag moves the picture first, and scrolls the page from its edge on.
private struct PageSurface: View {
    let own: OwnBrowser
    /// Touched while it isn't yours.
    let touched: () -> Void
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan = CGSize.zero
    /// The drag under way: where it began, and how much of it is done.
    @State private var dragFrom: CGPoint?
    @State private var dragged = CGSize.zero
    @State private var pinching = false
    @State private var wheel = Wheel()
    /// Where the last tap landed: a ring there, since the page itself answers a moment later.
    @State private var ring: CGPoint?

    private var mine: Bool { own.hold == .on && !own.handing }
    private var pageSize: CGSize { CGSize(width: own.page?.width ?? 1280, height: own.page?.height ?? 800) }

    var body: some View {
        LivePage(own: own)
            .scaleEffect(zoom).offset(pan)
            .blur(radius: own.hold == .asking ? 14 : 0)
            .overlay {
                GeometryReader { g in
                    // On the frame, not on the zoomed picture, so nothing outside it is ever hit.
                    Color.clear.contentShape(.rect)
                        .onTapGesture(coordinateSpace: .local) { at in
                            guard mine else { if own.free { touched() }; return }
                            own.tap(PageMath.spot(at, in: g.size, zoom: zoom, pan: pan, page: pageSize))
                            ring = at
                        }
                        .gesture(MagnifyGesture()
                            .onChanged {
                                pinching = true
                                zoom = min(max(zoomBase * $0.magnification, 1), 5)
                                pan = PageMath.drag(pan, by: .zero, in: g.size, zoom: zoom).pan
                            }
                            .onEnded { _ in
                                withAnimation(.snappy) { if zoom <= 1.02 { zoom = 1; pan = .zero } }
                                zoomBase = zoom; pinching = false
                            })
                        .simultaneousGesture(DragGesture(minimumDistance: 10)
                            .onChanged { d in
                                if dragFrom != d.startLocation { dragFrom = d.startLocation; dragged = .zero }   // one cut short never said it ended
                                let by = CGSize(width: d.translation.width - dragged.width, height: d.translation.height - dragged.height)
                                dragged = d.translation
                                guard !pinching else { return }
                                let moved = PageMath.drag(pan, by: by, in: g.size, zoom: zoom)
                                pan = moved.pan
                                guard mine, moved.left != .zero else { return }
                                // Up with the finger is down the page.
                                let k = pageSize.width / max(g.size.width, 1) / zoom
                                wheel.turn(CGSize(width: -moved.left.width * k, height: -moved.left.height * k),
                                           at: PageMath.spot(d.startLocation, in: g.size, zoom: zoom, pan: pan, page: pageSize), own.scroll)
                            }
                            .onEnded { _ in dragFrom = nil; wheel.stop(own.scroll) })
                    if let ring {
                        Circle().strokeBorder(.white, lineWidth: 2).background { Circle().strokeBorder(.black.opacity(0.4), lineWidth: 3) }
                            .frame(width: 28, height: 28).position(ring).allowsHitTesting(false).transition(.opacity)
                            .task(id: ring) {
                                try? await Task.sleep(for: .seconds(0.6))
                                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { self.ring = nil } }
                            }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .overlay {
                if own.hold == .asking {
                    VStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("Taking control").font(size: 17, weight: .semibold, relativeTo: .headline)
                        Text("Otto finishes what it’s doing first").font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                    }
                    .multilineTextAlignment(.center).padding(16).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: own.hold)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(mine ? "The page Otto has open. You’re in control." : "The page Otto has open")
            .accessibilityHint(mine ? "Touch the page directly to tap it, drag to scroll." : "")
            .accessibilityDirectTouch(mine)
            .accessibilityActions {
                if mine {
                    Button("Scroll down") { page(1) }
                    Button("Scroll up") { page(-1) }
                }
            }
    }

    private func page(_ way: CGFloat) {
        own.scroll(at: CGPoint(x: (pageSize.width / 2).rounded(), y: (pageSize.height / 2).rounded()), by: CGSize(width: 0, height: way * pageSize.height * 0.8))
    }
}

/// A drag makes a change every frame of the screen, up to 120 a second; the page gets them sixty times, none of it lost. The picture
/// moves with each that goes out, so it has to keep up with the finger.
@MainActor private final class Wheel {
    private var owed = CGSize.zero, at = CGPoint.zero, last = Date.distantPast
    func turn(_ d: CGSize, at p: CGPoint, _ send: @MainActor (CGPoint, CGSize) -> Void) {
        owed.width += d.width; owed.height += d.height; at = p
        if Date.now.timeIntervalSince(last) >= 0.015 { stop(send) }
    }
    func stop(_ send: @MainActor (CGPoint, CGSize) -> Void) {
        guard owed != .zero else { return }
        send(at, owed)
        owed = .zero; last = .now
    }
}

/// A drop-down of the page: its options in order, the one it has now ticked.
private struct ChoiceSheet: View {
    let question: PageQuestion
    let host: String
    let pick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(Array(question.options.enumerated()), id: \.offset) { i, option in
                Button { pick(i) } label: {
                    HStack {
                        Text(verbatim: option).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                        if i == question.picked { Image(systemName: "checkmark").fontWeight(.semibold) }
                    }
                    .contentShape(.rect)
                }
                .tint(.primary)
                .accessibilityAddTraits(i == question.picked ? .isSelected : [])
            }
            .navigationTitle(Text(verbatim: question.text.isEmpty ? host : question.text)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - The keyboard

/// The keyboard for the page: each key goes out as it's pressed, and there is no text anywhere on the phone.
private struct PageKeys: UIViewRepresentable {
    @Binding var up: Bool
    let own: OwnBrowser
    func makeUIView(context: Context) -> PageKeysView { PageKeysView() }
    func updateUIView(_ v: PageKeysView, context: Context) {
        v.own = own
        v.gone = { up = false }
        guard up != v.isFirstResponder else { return }
        // After this update: the keyboard coming up changes the layout it's in.
        Task { @MainActor in
            if up, !v.isFirstResponder { v.becomeFirstResponder() } else if !up, v.isFirstResponder { v.resignFirstResponder() }
        }
    }
}

private final class PageKeysView: UIView, UIKeyInput {
    weak var own: OwnBrowser?
    var gone: () -> Void = {}

    // As a password's field has it, whatever is typed: no suggestions, nothing learned, and only Apple's own keyboard,
    // which can't pass the keys on.
    var isSecureTextEntry = true
    var autocorrectionType = UITextAutocorrectionType.no
    var spellCheckingType = UITextSpellCheckingType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var keyboardAppearance = UIKeyboardAppearance.dark
    var returnKeyType = UIReturnKeyType.go

    override var canBecomeFirstResponder: Bool { true }
    @discardableResult override func resignFirstResponder() -> Bool {
        let did = super.resignFirstResponder()
        if did { gone() }
        return did
    }

    var hasText: Bool { true }   // or Delete is off: only the page knows whether there's something to delete
    func insertText(_ text: String) {
        switch text {
        case "\n": own?.key("Enter")
        case "\t": own?.key("Tab")
        default: own?.write(text)
        }
    }
    func deleteBackward() { own?.key("Backspace") }

    // A keyboard that's plugged in or paired has more keys than the one on the screen.
    private static let more: [(String, String)] = [
        ("\t", "Tab"), (UIKeyCommand.inputEscape, "Escape"), (UIKeyCommand.inputUpArrow, "ArrowUp"), (UIKeyCommand.inputDownArrow, "ArrowDown"),
        (UIKeyCommand.inputLeftArrow, "ArrowLeft"), (UIKeyCommand.inputRightArrow, "ArrowRight"), (UIKeyCommand.inputPageUp, "PageUp"),
        (UIKeyCommand.inputPageDown, "PageDown"), (UIKeyCommand.inputHome, "Home"), (UIKeyCommand.inputEnd, "End"), (UIKeyCommand.inputDelete, "Delete")]
    override var keyCommands: [UIKeyCommand]? {
        Self.more.map { input, _ in
            let c = UIKeyCommand(input: input, modifierFlags: [], action: #selector(pressed(_:)))
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }
    @objc private func pressed(_ c: UIKeyCommand) {
        if let name = Self.more.first(where: { $0.0 == c.input })?.1 { own?.key(name) }
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(paste(_:)) ? UIPasteboard.general.hasStrings : super.canPerformAction(action, withSender: sender)
    }
    override func paste(_ sender: Any?) { if let s = UIPasteboard.general.string { own?.paste(s) } }
}

// MARK: - A login or a code

/// What Otto needs for the page, from you straight into the page. What's typed is in this view and nowhere else, and gone
/// from it the moment it's sent.
private struct LoginFormCard: View {
    static let row = "login-form"
    let own: OwnBrowser
    let form: LoginForm
    @Environment(\.threadScroller) private var scroller
    @Environment(ComposerUI.self) private var ui: ComposerUI?
    @State private var values: [String: String] = [:]
    @FocusState private var typing: String?
    private var busy: Bool { own.answering || form.filling }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHead(symbol: form.code ? "number" : "key", title: form.code ? "Otto needs a code" : "Otto needs a login") {
                // Whole, however long: it's what says whose page this goes to.
                Text(verbatim: form.address).font(size: 14, weight: .medium, relativeTo: .subheadline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("For \(form.address)")
            }
            if busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Filling it in").font(size: 15, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                }
                .frame(minHeight: 44)
            } else {
                VStack(spacing: 8) { ForEach(form.fields) { field($0) } }
                    // Out of the picture iOS keeps for the app switcher. Over the fields, so they keep the keyboard and a password being filled in.
                    .overlay { if !own.front { Color.card } }
                VStack(alignment: .leading, spacing: 2) {
                    if let note = own.formNote { Text(note).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.redInk) }
                    Text("It goes straight into the page. Otto doesn’t see it.").font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                    TimeLeft(end: form.ends)
                }
                ButtonRow {
                    Button { fill() } label: { Text("Fill in").frame(maxWidth: .infinity) }.mainButton().disabled(!form.ready(values) || own.offline)
                    Button { typing = nil; values = [:]; own.declineForm() } label: { Text("Not now").frame(maxWidth: .infinity) }.quietButton().disabled(own.offline)
                }
                .font(size: 16, weight: .semibold, relativeTo: .callout).controlSize(.large)
            }
        }
        .padding(16)
        .ottoCard(width: nil)
        .accessibilityElement(children: .contain)
        // The keyboard comes up over the thread: the card is brought clear of it.
        .onChange(of: typing) { _, now in
            ui?.cardField = now != nil
            if now != nil { scroller?.jump(to: Self.row) }
        }
        // Answered on another device.
        .onChange(of: form.filling) { _, on in if on { typing = nil; values = [:] } }
        .onDisappear { values = [:]; ui?.cardField = false }
    }

    private func field(_ f: LoginForm.Field) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name(f)).font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(2).accessibilityHidden(true)
            input(f)
                .font(size: 17, relativeTo: .body)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($typing, equals: f.id)
                .submitLabel(f.id == form.fields.last?.id ? .go : .next)
                .onSubmit { next(after: f) }
                .accessibilityLabel(name(f))
        }
        .padding(.horizontal, 14).padding(.vertical, 9).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Color.raised, in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect).onTapGesture { typing = f.id }
    }

    @ViewBuilder private func input(_ f: LoginForm.Field) -> some View {
        let text = Binding(get: { values[f.id] ?? "" }, set: { values[f.id] = String($0.prefix(1000)) })
        switch f.kind {
        case .password: SecureField("", text: text).textContentType(.password)
        // Digits first, letters a key away: some codes have both.
        case .code: TextField("", text: text, prompt: f.length.map { Text(verbatim: String(repeating: "•", count: min(max($0, 1), 12))) })
            .textContentType(.oneTimeCode).keyboardType(.numbersAndPunctuation).monospacedDigit()
        // As a user name too, so the password manager offers it with its password.
        case .email: TextField("", text: text).textContentType(.username).keyboardType(.emailAddress)
        case .phone: TextField("", text: text).textContentType(.telephoneNumber).keyboardType(.phonePad)
        case .username: TextField("", text: text).textContentType(.username)
        case .text: TextField("", text: text)
        }
    }

    /// The page's own word, or a plain one.
    private func name(_ f: LoginForm.Field) -> String {
        let label = f.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty { return String(label.prefix(80)) }
        return switch f.kind {
        case .username: "User name"
        case .email: "Email"
        case .phone: "Phone number"
        case .password: "Password"
        case .code: "Code"
        case .text: "Answer"
        }
    }

    private func next(after f: LoginForm.Field) {
        guard let i = form.fields.firstIndex(of: f), i + 1 < form.fields.count else { return fill() }
        typing = form.fields[i + 1].id
    }
    private func fill() {
        guard form.ready(values), own.fill(values) else { return }
        typing = nil; values = [:]
    }
}
