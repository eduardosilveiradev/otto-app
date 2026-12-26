import SwiftUI

/// The thread's scroll view, and the only code that sets where it sits. ThreadScroll (pure) decides; this
/// measures what happened, tells it, and carries out the answer.
///
/// A UIKit scroll view, not SwiftUI's ScrollView. Apple documents ScrollPosition as semantic: a point position
/// isn't kept when the content size changes, a view-identity one only "when events occur that might cause it to
/// be scrolled out of view", a programmatic update stops a scroll in flight, and the automatic adjustments can
/// only be switched off one transaction at a time. Here the offset and the insets are plain values set in the
/// same pass that lays the rows out, whether a finger is down is known at once, and a change made inside the
/// keyboard's animation rides that animation. The rows stay SwiftUI, unchanged, in a hosting controller.
@MainActor @Observable final class ThreadScroller: NSObject {
    /// What the overlays read; each changes rarely, so the thread's body isn't run per scroll frame.
    private(set) var pinned = true
    private(set) var unread: ThreadScroll.Unread?
    /// Well up the thread (a screen or so): the way-back button and the thinking line over the composer show.
    private(set) var farFromEnd = false
    /// The row `watch` names is on screen (the newest of Otto's, for the read receipt).
    private(set) var watchedVisible = false
    /// The card of Otto's own browser is on screen: only then does the server make pictures of the page (OwnBrowser.swift).
    private(set) var browserCardVisible = false
    static let browserCard = "own-browser"

    @ObservationIgnored let view = ThreadScrollView()
    /// The thread pulled left to show when each message was sent (TimeReveal). Sideways only: never moves the scroll.
    @ObservationIgnored let reveal = TimeReveal()
    @ObservationIgnored private(set) var brain = ThreadScroll()
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored var watch: String? { didSet { if watch != oldValue { updateVisibility() } } }
    /// The thread is near its top: lay out another page of older messages.
    @ObservationIgnored var onNearTop: () -> Void = {}
    /// Pulled down past the top and let go: search.
    @ObservationIgnored var onPullDown: () -> Void = {}
    /// A drag that begins with the keyboard up is putting it away, not pulling the thread down past its top.
    @ObservationIgnored var keyboardUp: () -> Bool = { false }
    @ObservationIgnored private var dragFromKeyboard = false
    /// A jump has arrived at its row (to light it up).
    @ObservationIgnored var onLanded: (String) -> Void = { _ in }

    @ObservationIgnored private var contentHeight: CGFloat = 0
    @ObservationIgnored private var cover: CGFloat = 0
    /// Rows by id, in the content's coordinates, as SwiftUI last laid them out.
    @ObservationIgnored private var rows: [String: CGRect] = [:]
    /// The row being read when the thread isn't pinned: its top in the content, held where it is on screen.
    @ObservationIgnored private var anchor: (id: String, top: CGFloat, share: CGFloat)?
    /// Our own offset change is in progress (so didScroll doesn't read it as the reader's).
    @ObservationIgnored private var moving = false
    @ObservationIgnored private var pagingPaused = false
    /// The status bar's scroll to the top is under way: its frames aren't the reader's (they'd pin on the way).
    @ObservationIgnored private var toTop = false
    /// Within 600 pt of the top: another page goes in each time the thread comes into this zone, not every frame.
    @ObservationIgnored private var nearTop = false
    @ObservationIgnored private var touches = 0
    @ObservationIgnored private let blankTap = UITapGestureRecognizer()
    @objc private func blankTapped() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// The one motion this class makes: a critically damped spring on the distance left to a target. Toward the
    /// end of the thread the target is re-read every frame, so rows landing mid-flight just extend it.
    private enum Target { case end, row(String), top(String) }
    @ObservationIgnored private var target: Target?
    @ObservationIgnored private var left: CGFloat = 0
    @ObservationIgnored private var speed: CGFloat = 0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    private static let response: CGFloat = 0.35
    /// The same spring in SwiftUI's terms, for the rows' own growth while pinned (so they move with the thread).
    static let follow = Animation.spring(response: 0.35, dampingFraction: 1)

    override init() {
        super.init()
        view.delegate = self
        view.owner = self
        view.alwaysBounceVertical = true
        view.contentInsetAdjustmentBehavior = .never
        view.automaticallyAdjustsScrollIndicatorInsets = false   // the insets below are the whole of it
        view.keyboardDismissMode = .interactive
        view.topEdgeEffect.style = .soft
        let watcher = TouchWatcher(target: nil, action: nil)
        watcher.delegate = self
        watcher.began = { [weak self] in self?.touchDown() }
        watcher.ended = { [weak self] in self?.touchUp() }
        view.addGestureRecognizer(watcher)
        // A short thread's blank below the rows puts the keyboard away too, as the whole thread did before.
        blankTap.addTarget(self, action: #selector(blankTapped))
        blankTap.cancelsTouchesInView = false
        blankTap.delegate = self
        view.addGestureRecognizer(blankTap)
        reveal.attach(to: view)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: ThreadScrollView, _: UITraitCollection) in
            self?.reflowing = CACurrentMediaTime() + 0.5
            self?.handle(.layoutChanged)
        }
    }

    // MARK: Where things are

    private var minOffset: CGFloat { -view.contentInset.top }
    private var maxOffset: CGFloat { max(minOffset, contentHeight + cover - view.bounds.height) }
    /// From the end of the thread to the bottom of what's visible, in points; 0 at the end.
    var distance: CGFloat { maxOffset - view.contentOffset.y }
    /// Pinned with no finger on the glass: what lands now is followed.
    var following: Bool { brain.pinned && brain.touch == .none }
    /// The spring is moving the thread.
    var springing: Bool { link != nil }
    /// The end of the thread when the finger landed. What arrived or opened under the finger since moved the end,
    /// not the reader: a finger resting at the end lifts at the end, whatever landed below it meanwhile.
    @ObservationIgnored private var endAtTouch: CGFloat?
    /// Only for a follow owed to the finger: a reader who drags down to where the end was, with a reply landed
    /// below it meanwhile, isn't at the end.
    private var settleDistance: CGFloat {
        brain.owed == .none ? distance : min(distance, (endAtTouch ?? maxOffset) - view.contentOffset.y)
    }

    /// Rows grow on the follow spring right now: following, and not just opened or reflowing (then they change at
    /// once and the end is kept in the same frame). Read when a change is made, so a finger that landed since counts.
    var springsRows: Bool { following && CACurrentMediaTime() >= reflowing }

    /// `holding`: keeping the row being read still (allowed under a finger: nothing moves for the reader).
    private func set(_ y: CGFloat, holding: Bool = false) {
        slack()
        guard abs(view.contentOffset.y - y) > 0.01 else { return }
        #if DEBUG || SCROLLLAB
        if !holding, touches > 0 || brain.touch != .none { fought += 1 }
        #endif
        moving = true
        view.contentOffset.y = y
        moving = false
    }

    /// While the end springs down to a thread that just got shorter (the thinking bubble gone, a reply shorter
    /// than it), the offset sits past the new end for a moment. UIKit pulls an offset like that straight back
    /// inside the content, which was a one-frame jump, so the room is lent as extra inset until the spring lands.
    private func slack() {
        let want = cover + max(isEnd ? max(0, -left) : 0, heldRoom)
        guard abs(view.contentInset.bottom - want) > 0.01 else { return }
        moving = true   // UIKit may pull the offset back inside: ours, not the reader's
        view.contentInset.bottom = want
        moving = false
    }

    // MARK: Reports from the content (SwiftUI) and the dock (UIKit)

    /// Set by the thread's body for the change it is about to lay out: a catch-up landing all at once, or the
    /// first history before the thread animates. Then a pinned thread goes to the end in that frame.
    @ObservationIgnored var instant = false
    /// Set by the thread just before it drops the pages above a pinned reader (back at the end): that change is
    /// rows going off the top, so the end stays exactly where it is on screen, mid-follow included.
    @ObservationIgnored var trimming = false
    /// Pinned and at rest at the end, after a follow: a good moment to drop pages read on the way up.
    @ObservationIgnored var onRest: () -> Void = {}
    /// Until then the content is reflowing (a new text size, a rotation): every row moves at once, so a pinned
    /// thread stays at the end in each frame rather than springing there, and a reader's row is held.
    @ObservationIgnored private var reflowing: CFTimeInterval = 0
    /// Room past the end kept while a finger is down: the end came up under it (the bubble gone, a reply shorter
    /// than it), or a collapse was still springing when it landed. Taken back when the finger lets go.
    @ObservationIgnored private var heldRoom: CGFloat = 0
    /// Your message Otto is answering, and the first row of the answer, until the thread's new height has come in
    /// (see `parkGoal`).
    @ObservationIgnored private var answering: String?
    @ObservationIgnored private var answer: String?
    /// Stopped for a long answer: the way back shows however little is left below.
    @ObservationIgnored private var parked = false
    /// Between the header and your message, parked: 8 pt, or less when following had already taken it closer (a park
    /// never takes the thread back down).
    private static let parkGap: CGFloat = 8
    @ObservationIgnored private var parkedGap = parkGap

    /// The hosting view's height: taller than any thread, and fixed. A hosting controller centres its root, so a
    /// host resized with every message slid the rows by half of it, and sprang them back, whenever something laid
    /// them out between the two changes (an accessibility client does). A host that never resizes can't.
    private static let room: CGFloat = 1_000_000

    /// The whole thread's height. SwiftUI reports it once per change (in a hosting controller the rows' own
    /// animations don't show up here), so a pinned thread doesn't jump to the new end: the rows stay where they
    /// are this frame and the spring carries the end into place. The rows animate their own growth on the same
    /// spring (`follow`), so a bubble that grows stays glued to the bottom while the thread above it rises.
    func contentHeightChanged(_ h: CGFloat) {
        guard abs(h - contentHeight) > 0.01 else { return }
        let first = contentHeight == 0
        let before = maxOffset, y0 = view.contentOffset.y
        // Pinned with a finger down: the end moved (a card loading, the bubble going), owed for when it lets go.
        if brain.pinned, brain.touch != .none { _ = brain.handle(.endChanged) }
        contentHeight = h
        // Under a finger, nothing moves: an end that came up past it keeps its room until the finger lets go.
        if brain.touch != .none { heldRoom = max(heldRoom, min(y0, before) - maxOffset) }
        // Just opened: rows that lay out late (a photo, a link's card) land at once, with the end kept.
        if first { reflowing = CACurrentMediaTime() + 0.5 }
        let follows = brain.pinned && brain.touch == .none
        let glues = first || instant || trimming || reduceMotion || CACurrentMediaTime() < reflowing
        var springs = false
        // Otto's answer would take your message up out of view: the thread stops with it at the top instead (under
        // Reduce Motion too, landing there without travel).
        var park: (id: String, goal: CGFloat)?
        if follows, !first, !instant, !trimming, CACurrentMediaTime() >= reflowing {
            // Your message in view decides, once; out of view already (a tall thinking bubble pushed it up), the
            // answer's own start does, when it's laid out (here, or in `row`).
            if let id = answering, let r = rows[id], r.minY >= y0 + view.contentInset.top - 0.5 {
                park = parkGoal(r, from: y0).map { (id, $0) }
                answer = nil
            } else if let id = answer, let r = rows[id] {
                park = parkGoal(r, from: y0).map { (id, $0) }
                answer = nil
            }
            answering = nil
        } else if !follows, brain.touch == .none { answering = nil; answer = nil }   // read from up the thread: no stop
        if let park { parkedGap = rows[park.id].map { $0.minY - view.contentInset.top - park.goal } ?? Self.parkGap }
        if park == nil, follows, !glues, abs(maxOffset - before) > 0.01 {
            // The end moved: what's on screen stays put this frame, and the spring takes it from there. It's linear,
            // so a second bubble landing mid-flight just adds its distance: one continuous motion. From rest, it
            // starts where the thread is (pinned allows up to `slack` short of the old end).
            if target == nil { target = .end; left = before - y0; speed = 0 }
            if isEnd { left += maxOffset - before; springs = true }
        } else if !follows, brain.touch == .none, link == nil, !reduceMotion, y0 > maxOffset + 0.5 {
            // Just short of the end and not pinned, the end came up past the reader (the thinking bubble went):
            // it glides there rather than being pulled in. Under Reduce Motion UIKit pulls it in, with no travel.
            // Either way it ends at the end, so it's pinned from there (`land`, or the scroll UIKit reports).
            target = .end; left = maxOffset - y0; speed = 0; springs = true
        }
        // The room a shorter thread needs is lent before UIKit sees the new size: it pulls an offset past the end
        // straight back in, which drew the whole thread a bubble's height away for a frame.
        slack()
        view.contentSize = CGSize(width: view.bounds.width, height: h)
        view.host?.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(h, Self.room))
        // The first layout with a jump already asked for (a cold open from a notification): there, no travel.
        if first, case .row? = target, let t = target, goal(t) != nil { land() }
        if park == nil, follows, glues {
            glue()
            if !trimming { rest() }   // a catch-up or a history load: at rest at the end already
        }
        if springs { set(y0); run() }
        if let park { handle(.answerOverflowed(park.id)) }
        trimming = false
        instant = false
        updateVisibility()
        publish()
    }

    /// The stop an answer that came in under a finger still owes: your message in view decides, else the answer's start.
    private func owedPark() -> (id: String, gap: CGFloat)? {
        for id in [answering, answer] {
            if let id, let r = rows[id], let g = parkGoal(r, from: view.contentOffset.y) { return (id, r.minY - view.contentInset.top - g) }
        }
        return nil
    }

    /// Where the thread would stop for your message `r` at the top, when following to the end would take it up out
    /// of view. Nil when the end shows it anyway, or it wasn't all in view to begin with (nothing to keep there).
    private func parkGoal(_ r: CGRect, from y0: CGFloat) -> CGFloat? {
        guard r.minY >= y0 + view.contentInset.top - 0.5 else { return nil }
        let g = max(minOffset, y0, r.minY - view.contentInset.top - Self.parkGap)
        return g < maxOffset - ThreadScroll.slack ? g : nil
    }

    /// What the thread shows between the header and the composer.
    var visibleHeight: CGFloat { view.bounds.height - view.contentInset.top - cover }

    /// A row's laid-out height (the thinking bubble's, for the reply that takes its place).
    func height(of id: String) -> CGFloat? { rows[id]?.height }

    /// A row's frame in the content. When the reader isn't pinned, the row they're reading is held where it is.
    func row(_ id: String, _ frame: CGRect) {
        let old = rows[id]
        rows[id] = frame
        // The answer laid out after the thread's new height came in, with your message already out of view.
        if id == answer, old == nil, brain.touch == .none {
            answer = nil
            if following, isEnd, let g = parkGoal(frame, from: view.contentOffset.y) {
                parkedGap = frame.minY - view.contentInset.top - g
                handle(.answerOverflowed(id))
            }
        }
        if let a = anchor, a.id == id, !(brain.pinned && brain.touch == .none), abs(frame.minY - a.top) > 0.01 {
            set(view.contentOffset.y + frame.minY - a.top, holding: true)
            anchor = (id, frame.minY, a.share)
        }
        // A jump under way re-aims from where the thread is now: its row moved (a card loading between), or the row
        // being read did and was held. Otherwise that change would land in one frame.
        if aimsAtRow, link != nil, let t = target, let g = goal(t) { left = g - view.contentOffset.y }
        // A jump waiting for its row (not before the thread has a height: its goal would be clamped to the top).
        if case .row(let t) = target, t == id, old == nil, contentHeight > 0 { follow(.row(id)) }
        if id == watch || id == Self.browserCard { updateVisibility() }
    }

    func rowGone(_ id: String) {
        rows[id] = nil
        if id == Self.browserCard { updateVisibility() }
        if anchor?.id == id { anchor = nil; pickAnchor() }
    }

    /// What the composer, keyboard and trays cover at the bottom. Called from inside their animation when they
    /// animate, so the offset change below rides the same curve, frame for frame.
    /// `resized`: the composer itself changed height (a pill coming or going), not the keyboard.
    func setCover(_ c: CGFloat, resized: Bool = false) {
        guard abs(c - cover) > 0.01 else { return }
        // Where the thread was: taking in the inset below can make UIKit pull a reader near the end in first.
        let old = cover, y0 = view.contentOffset.y, end0 = maxOffset
        cover = c
        // The keyboard going under a finger (dismissed by dragging): the end comes up past it, room kept.
        if brain.touch != .none { heldRoom = max(heldRoom, min(y0, end0) - maxOffset) }
        slack()
        view.verticalScrollIndicatorInsets.bottom = c
        switch brain.handle(.coverChanged) {
        // The composer's own height changing while the spring carries the thread to the end (the helpers capsule back
        // as Otto's to-do bubble goes): the spring takes that on too. Glued, the thread stepped by it mid-flight.
        case .follow where resized && link != nil && isEnd: left += c - old
        case .follow: glue()
        default:
            // Not pinned: the same messages stay above the composer. A jump under way re-aims from there.
            if brain.touch == .none { set(min(maxOffset, max(minOffset, y0 + c - old)), holding: true) }
            if aimsAtRow, link != nil, let t = target, let g = goal(t) { left = g - view.contentOffset.y }
        }
        updateVisibility()
    }

    /// Where the header ends, in window points: the thread scrolls under it, and starts below it.
    func setTop(_ t: CGFloat) {
        guard abs(view.contentInset.top - t) > 0.01 else { return }
        moving = true
        view.contentInset.top = t
        moving = false
        view.verticalScrollIndicatorInsets.top = t
        handle(.layoutChanged)
    }

    // MARK: Events

    /// `answering`: your message Otto's new rows answer (your last, sent from here, with only Otto's after it);
    /// `answer`: the first of them.
    func appended(_ rows: [ThreadScroll.Row], answering: String?, answer: String?) {
        self.answering = answering
        self.answer = answering == nil ? nil : answer
        handle(.appended(rows))
    }
    func endChanged() { handle(.endChanged) }
    func layoutChanged() { handle(.layoutChanged) }
    func becameActive() { handle(.becameActive) }
    func jump(to id: String) { handle(.jump(id)) }
    /// The way-back button: to the end.
    func endTapped() { handle(.endTapped) }
    /// To the first new message (the machine makes it the end if that's where the message shows, or it's gone).
    func unreadTapped() {
        guard let first = brain.unread?.first else { return }
        handle(.unreadTapped(atEnd: goal(.row(first)).map { $0 >= maxOffset - ThreadScroll.slack } ?? true))
    }

    private func handle(_ e: ThreadScroll.Event) {
        let d = brain.handle(e, reduceMotion: reduceMotion)
        // The follow a finger held back while Otto's answer came in under it: the stop under your message it would
        // have been then, if it still is. Whatever the lift decides, that answer is settled.
        var settles = false
        if case .touchEnded = e { settles = true } else if case .coastEnded = e { settles = true }
        if settles, case .follow = d, let owed = owedPark() {
            answering = nil; answer = nil; parkedGap = owed.gap
            return handle(.answerOverflowed(owed.id))
        }
        if settles, brain.touch == .none { answering = nil; answer = nil }
        if d != .hold, view.isDecelerating {   // your send, a jump or the way-back button during a flick
            moving = true
            view.setContentOffset(view.contentOffset, animated: false)
            moving = false
        }
        if brain.touch == .none { endAtTouch = nil; heldRoom = 0 }
        switch d {
        case .hold: break
        case .follow(let animated):
            if animated { follow(.end) } else if isEnd, link != nil { glue() } else { stop(); glue(); rest() }
        case .jump(let id): follow(.row(id))
        case .park(let id): parked = true; follow(.top(id))
        }
        publish()
    }

    private func publish() {
        if pinned != brain.pinned { pinned = brain.pinned }
        if unread != brain.unread { unread = brain.unread }
        if brain.pinned { parked = false }
        let far = distance > 400 || (parked && distance > ThreadScroll.slack)
        if farFromEnd != far { farFromEnd = far }
        if following { anchor = nil } else if anchor == nil { pickAnchor() }
    }

    /// Pinned and still: the end of the thread sits at the bottom of what's visible (minus a follow under way).
    private func glue() {
        guard target == nil || isEnd else { return }
        set(maxOffset - (target == nil ? 0 : left))
    }
    private var isEnd: Bool { if case .end = target { true } else { false } }
    /// Under way to a row (a jump, or a park): re-aimed from where the thread is when that row or the cover moves.
    private var aimsAtRow: Bool { switch target { case .row?, .top?: true; default: false } }

    // MARK: The spring

    private func goal(_ t: Target) -> CGFloat? {
        switch t {
        case .end: return maxOffset
        case .row(let id):
            guard let r = rows[id] else { return nil }
            let visible = view.bounds.height - view.contentInset.top - cover
            return min(maxOffset, max(minOffset, r.midY - view.contentInset.top - visible / 2))
        case .top(let id):
            return rows[id].map { min(maxOffset, max(minOffset, $0.minY - view.contentInset.top - parkedGap)) }
        }
    }

    private func follow(_ t: Target) {
        target = t
        // A row not laid out yet: the motion under way stops, and the row is picked up when it is (see `row`).
        guard let g = goal(t) else { link?.invalidate(); link = nil; speed = 0; return }
        left = g - view.contentOffset.y
        // Just opened (a notification's message) or reflowing: there at once, no travel.
        if reduceMotion || abs(left) < 0.5 || CACurrentMediaTime() < reflowing { land(); return }
        run()
    }

    /// Ticks only while something moves: nothing runs at rest (Low Power Mode included).
    private func run() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        last = 0
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let t = target, let g = goal(t) else { stop(); return }
        // The first frame is one frame long, not the time since the decision (which drew a double step). After a
        // slow frame it catches up by the time that passed, as SwiftUI's own animations do: a row growing on the
        // same spring stays in step with the thread, so a reply taking the bubble's place keeps its bottom edge.
        let dt = CGFloat(min(0.25, max(0, last == 0 ? l.targetTimestamp - l.timestamp : l.targetTimestamp - last)))
        last = l.targetTimestamp
        // Critically damped, solved exactly for the step: no overshoot past the end, velocity carried over.
        let w = 2 * .pi / Self.response, e = exp(-w * dt)
        let x = left, v = speed
        left = (x + (v + w * x) * dt) * e
        speed = (v - w * (v + w * x) * dt) * e
        // Settled, or past the target: one that moved toward the thread mid-flight (the end came up) is stopped
        // where it's crossed, not overshot and brought back.
        if (abs(left) < 0.5 && abs(speed) < 20) || (x != 0 && (left > 0) != (x > 0)) { land(); return }
        set(g - left)
    }

    private func land() {
        let t = target
        stop()
        if let t, let g = goal(t) { set(g) }
        if case .row(let id)? = t {
            onLanded(id)
            // The row held from here is the one landed on, by the frame the landing used. Picked from all the rows,
            // a jump landing mid-layout (Reduce Motion, just opened) could hold one whose frame hadn't caught up
            // yet, and holding it moved the thread by everything that went in above.
            if let r = rows[id] {
                let visible = max(1, view.bounds.height - view.contentInset.top - cover)
                anchor = (id, r.minY, (r.minY - view.contentOffset.y - view.contentInset.top) / visible)
            } else { pickAnchor() }
        } else {
            // Carried to the end without being pinned (a reader just short of it when the end came up): the machine
            // hears where the thread is now, as it would from a scroll.
            if !brain.pinned { _ = brain.handle(.moved(distance: distance)) }
            rest()
        }
        updateVisibility()
        publish()
    }

    /// At rest at the end: once this turn's layout has run (a follow that just started may still be about to move),
    /// and only if it's still still.
    private func rest() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.link == nil, self.target == nil, self.following else { return }
            self.onRest()
        }
    }

    /// The thread went away: nothing more to move.
    func closed() { stop(); onNearTop = {}; onPullDown = {}; onLanded = { _ in }; onRest = {} }

    private func stop() {
        link?.invalidate(); link = nil
        target = nil; left = 0; speed = 0
        slack()
    }

    // MARK: The reader's row

    /// The row in the middle of what's visible: the one held still when content changes while reading. The middle
    /// rather than the top, so a reflow (a new text size, a rotation) keeps the reader's place, not the screen's edge.
    /// Whenever the thread isn't simply following: reading up, or a finger or a flick on it (one that started at the
    /// end can still reach the top, where older pages go in above it).
    private func pickAnchor() {
        guard !following else { anchor = nil; return }
        let mid = view.contentOffset.y + view.contentInset.top + (view.bounds.height - view.contentInset.top - cover) / 2
        var best: (id: String, top: CGFloat, off: CGFloat)?
        for (id, r) in rows {
            let off = r.minY > mid ? r.minY - mid : r.maxY < mid ? mid - r.maxY : 0
            if off < (best?.off ?? .infinity) { best = (id, r.minY, off) }
        }
        let visible = max(1, view.bounds.height - view.contentInset.top - cover)
        anchor = best.map { ($0.id, $0.top, ($0.top - view.contentOffset.y - view.contentInset.top) / visible) }
    }

    private func updateVisibility() {
        let top = view.contentOffset.y + view.contentInset.top, bottom = view.contentOffset.y + view.bounds.height - cover
        func shows(_ id: String?) -> Bool { id.flatMap { rows[$0] }.map { $0.maxY > top && $0.minY < bottom } ?? false }
        let on = shows(watch), card = shows(Self.browserCard)
        if watchedVisible != on { watchedVisible = on }
        if browserCardVisible != card { browserCardVisible = card }
    }

    // MARK: Touches

    private func touchDown() {
        touches += 1
        guard touches == 1 else { return }
        // Caught mid-follow: where the thread was is "the end" for the finger, and the follow is owed for after.
        let following = isEnd && link != nil
        heldRoom = following ? max(0, -left) : 0   // a collapse caught mid-spring keeps its room; a pull doesn't
        stop()
        toTop = false; pagingPaused = false   // a finger takes over from the status bar's scroll
        if brain.touch == .none { endAtTouch = following ? view.contentOffset.y : maxOffset }
        handle(.touchBegan)
        if following { handle(.endChanged) }
    }

    private func touchUp() {
        touches = max(0, touches - 1)
        guard touches == 0, !view.isDragging else { return }   // a drag reports through the delegate
        handle(.touchEnded(coasting: view.isDecelerating, distance: settleDistance))
    }

    // MARK: Layout

    fileprivate func laidOut(_ old: CGSize) {
        view.host?.frame.size.width = view.bounds.width
        if abs(view.contentSize.width - view.bounds.width) > 0.5 { view.contentSize.width = view.bounds.width }
        guard abs(old.width - view.bounds.width) > 0.5 || abs(old.height - view.bounds.height) > 0.5 else { return }
        if abs(old.width - view.bounds.width) > 0.5 { reflowing = CACurrentMediaTime() + 0.5 }
        // A real change of size, not the first layout (a share of nothing would put a waiting jump at the end).
        if old.height > 0, abs(old.height - view.bounds.height) > 0.5 { keepShare() }
        handle(.layoutChanged)
    }

    /// The screen's height changed (a rotation): the row being read keeps its place as a share of what's visible,
    /// not its distance from the top, which a shorter screen would leave under the composer.
    private func keepShare() {
        guard !following, let a = anchor, let r = rows[a.id] else { return }
        let visible = view.bounds.height - view.contentInset.top - cover
        set(min(maxOffset, max(minOffset, r.minY - view.contentInset.top - a.share * visible)), holding: true)
        anchor = (a.id, r.minY, a.share)
    }

    #if DEBUG || SCROLLLAB
    /// Offset changes this class made to follow while a finger was down: the lab asserts there are none.
    @ObservationIgnored var fought = 0
    /// What the lab's frame log checks against.
    var labState: (touch: Bool, springing: Bool, cover: CGFloat) { (brain.touch != .none, link != nil, cover) }

    /// The lab's own moves (a stand-in reader scrolling), so its checks don't count them against the thread.
    @ObservationIgnored var labMoves = 0

    /// The lab's stand-in for a reader scrolling there: as a scroll without a finger reports it.
    func labScroll(by dy: CGFloat) {
        labMoves += 1
        view.contentOffset.y = min(maxOffset, max(minOffset, view.contentOffset.y + dy))
        handle(.moved(distance: distance))
    }
    func labScroll(toOffset y: CGFloat) { labScroll(by: y - view.contentOffset.y) }
    /// The row held still while reading.
    var labAnchor: String? { anchor?.id }
    /// A row's top on screen, from the top of the scroll view.
    func labTop(_ id: String) -> CGFloat? { rows[id].map { $0.minY - view.contentOffset.y } }
    /// A row's frame in the content, as SwiftUI last laid it out.
    func labFrame(_ id: String) -> CGRect? { rows[id] }
    /// A finger resting on the thread, as the touch watcher reports one (no drag).
    @ObservationIgnored private(set) var labPressed = false
    func labPress(_ down: Bool) {
        labPressed = down
        if down { touchDown() } else { touchUp() }
    }
    /// Whether that row is on screen, between the header and the composer.
    func labVisible(_ id: String) -> Bool {
        guard let r = rows[id] else { return false }
        return r.maxY > view.contentOffset.y + view.contentInset.top && r.minY < view.contentOffset.y + view.bounds.height - cover
    }
    #endif
}

extension ThreadScroller: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    func scrollViewDidScroll(_ v: UIScrollView) {
        guard !moving else { return }
        // The reader's own scroll (or the system's): the row at the top is the one to hold from now on. Not while
        // a jump waits for its row: that's UIKit placing a thread that has no content yet, which would read as
        // "at the end" and undo the jump (a cold open from a notification).
        if brain.touch == .none, link == nil, target == nil, !toTop { _ = brain.handle(.moved(distance: distance)) }
        pickAnchor()
        updateVisibility()
        publish()
        nearTopCheck()
    }

    private func nearTopCheck() {
        let near = view.contentOffset.y + view.contentInset.top < 600 && contentHeight > view.bounds.height
        defer { nearTop = near }
        if near, !nearTop, !pagingPaused { onNearTop() }
    }

    /// The page asked for near the top didn't come, and the zone only speaks up on the way in: it does once more, if the
    /// thread is still there.
    func nearTopAgain() {
        nearTop = false
        nearTopCheck()
    }

    func scrollViewWillBeginDragging(_ v: UIScrollView) { dragFromKeyboard = keyboardUp() }

    func scrollViewWillEndDragging(_ v: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        if v.contentOffset.y + v.contentInset.top < -50, !dragFromKeyboard { onPullDown() }
    }

    func scrollViewDidEndDragging(_ v: UIScrollView, willDecelerate: Bool) {
        // A drag cut short with the finger still down (a reply swipe turns scrolling off): the lift reports it.
        guard touches == 0 else { return }
        handle(.touchEnded(coasting: willDecelerate, distance: settleDistance))
    }

    func scrollViewDidEndDecelerating(_ v: UIScrollView) {
        guard brain.touch != .none else { return }   // a coast we stopped ourselves
        handle(.coastEnded(distance: settleDistance))
    }

    func scrollViewShouldScrollToTop(_ v: UIScrollView) -> Bool {
        stop()
        // Already there, UIKit may never say it arrived: then there's nothing to wait for.
        guard view.contentOffset.y > minOffset + 0.5 else { return true }
        pagingPaused = true
        toTop = true
        handle(.toTop)
        return true
    }

    func scrollViewDidScrollToTop(_ v: UIScrollView) {
        pagingPaused = false
        toTop = false
        handle(.moved(distance: distance))
        nearTopAgain()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g !== blankTap || g.location(in: view).y > contentHeight
    }
}

/// The scroll view, telling its owner when its size changes (rotation, split view, text size).
final class ThreadScrollView: UIScrollView {
    weak var owner: ThreadScroller?
    weak var host: UIView?
    private var laid: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laid else { return }
        let old = laid
        laid = bounds.size
        owner?.laidOut(old)
    }
}

/// Says when a finger lands on the thread and when the last one lifts, without taking part: it never
/// recognizes, so taps, long presses, row swipes and the scroll itself all go on as before.
private final class TouchWatcher: UIGestureRecognizer {
    var began: () -> Void = {}
    var ended: () -> Void = {}
    private var down = 0
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent) { for _ in t { down += 1; began() } }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent) { lift(t.count) }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent) { lift(t.count) }
    private func lift(_ n: Int) {
        for _ in 0..<min(n, down) { down -= 1; ended() }
        if down == 0 { state = .failed }
    }
    override func reset() { for _ in 0..<down { ended() }; down = 0 }
}

/// The thread pulled left shows when each message was sent, as in Messages (the rows read `x`: SendTime, in
/// ChatView.swift). The pull follows the finger to the width of a time, then resists; let go, it springs back from
/// wherever it is, so a grab on the way back holds it there. Its own pan, which the thread's scroll waits on: a
/// mostly sideways drag to the left pulls, anything else scrolls, never both. It never touches the scroll view's
/// offset or insets. Under Reduce Motion nothing slides: the rows step aside at once and the times fade in, then
/// out on release before the rows step back.
@MainActor @Observable final class TimeReveal: NSObject, UIGestureRecognizerDelegate {
    /// How far the rows are pulled left, in points; 0 at rest.
    private(set) var x: CGFloat = 0
    /// Reduce Motion: the times are showing (they fade rather than slide).
    private(set) var shown = false
    /// The pull that brings every time fully in: the widest time at the current text size, and the gap before it.
    @ObservationIgnored private(set) var width: CGFloat = 60
    /// The times' size: the reader's text size, until the column would need more than the room beside a bubble.
    @ObservationIgnored private(set) var fontSize: CGFloat = 12
    @ObservationIgnored var reduceMotion = false
    /// Between a time and the bubble it slid in beside.
    static let gap: CGFloat = 10
    /// The empty space beside a bubble at its widest (Row's inset). Your bubbles slide over by the column's width,
    /// so a column wider than this would push them off the left edge: past it, the times stop growing.
    static let room: CGFloat = 89
    @ObservationIgnored private weak var scroll: UIScrollView?
    /// The pull when the finger landed, before resistance (a grab on the way back starts there).
    @ObservationIgnored private var from: CGFloat = 0
    @ObservationIgnored private var speed: CGFloat = 0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    @ObservationIgnored private var back: Task<Void, Never>?

    func attach(to v: UIScrollView) {
        scroll = v
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.delegate = self
        v.addGestureRecognizer(pan)
        v.panGestureRecognizer.require(toFail: pan)
        #if DEBUG
        // `-revealTimes`: the times held out, as if pulled, for screenshots.
        if ProcessInfo.processInfo.arguments.contains("-revealTimes") {
            Task { try? await Task.sleep(for: .seconds(2)); grab(); pull(width) }
        }
        if ProcessInfo.processInfo.arguments.contains("-revealCheck") { Task { await check() } }
        #endif
    }

    #if DEBUG
    /// `-revealCheck`: a pull, its resistance, a grab on the way back and the return, driven without a finger.
    private func check() async {
        try? await Task.sleep(for: .seconds(3))
        let y = scroll?.contentOffset.y
        var fails: [String] = []
        func expect(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { fails.append(what()) } }
        grab(); pull(20)
        expect(reduceMotion ? x == width && shown : x == 20, "followed to \(x)")
        pull(width + 200)
        expect(reduceMotion || (x > width && x < width + 40), "past the mark at \(x) of \(width)")
        release(velocity: 0)
        try? await Task.sleep(for: .milliseconds(80))
        let mid = x
        expect(reduceMotion || (mid > 0 && mid < width + 40), "not on its way back: \(mid)")
        grab(); pull(0)
        expect(reduceMotion || abs(x - mid) < 0.5, "a grab at \(mid) held it at \(x)")
        release(velocity: 0)
        try? await Task.sleep(for: .seconds(1))
        expect(x == 0 && !shown && link == nil, "not back at rest: \(x)")
        expect(scroll?.contentOffset.y == y, "the thread scrolled")
        print("REVEALCHECK \(fails.isEmpty ? "PASS" : "FAIL: " + fails.joined(separator: "; ")) width=\(width) reduceMotion=\(reduceMotion)")
    }
    #endif

    /// Leftward and mostly sideways, decided on the first move (a reply swipe goes right).
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer else { return false }
        let v = pan.velocity(in: pan.view)
        return v.x < 0 && -v.x > abs(v.y)
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let dx = -g.translation(in: g.view).x
        switch g.state {
        case .began: grab(); pull(dx)
        case .changed: pull(dx)
        default: release(velocity: -g.velocity(in: g.view).x)
        }
    }

    func grab() {
        stop()
        back?.cancel()
        width = measure()   // the text size may have changed since the last pull
        // Caught past the mark on the way back: undo the resistance, so the rows don't jump under the finger.
        from = x <= width ? max(0, x) : width - 80 * log(1 - min(0.99, (x - width) / 40))
        if reduceMotion { x = width; shown = true }
    }

    func pull(_ dx: CGFloat) {
        guard !reduceMotion else { return }
        // To the mark with the finger, then resisting and easing to a stop 40pt on (the reply swipe's rubber band).
        let t = max(0, from + dx)
        x = t <= width ? t : width + 40 * (1 - exp(-(t - width) / 80))
    }

    /// `velocity`: the finger's, leftward positive. Only a motion back toward rest carries on into the spring.
    func release(velocity v: CGFloat) {
        guard !reduceMotion else {
            shown = false   // the times fade out (SendTime), then the rows step back
            back = Task { try? await Task.sleep(for: .seconds(0.2)); if !Task.isCancelled { x = 0 } }
            return
        }
        speed = min(0, v)
        guard link == nil else { return }
        last = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(step))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// Critically damped, response 0.35 s: the thread's own spring (ThreadScroller.follow).
    @objc private func step(_ l: CADisplayLink) {
        let dt = min(1.0 / 30, l.targetTimestamp - last)
        last = l.targetTimestamp
        let w = 2 * .pi / 0.35
        speed += (-w * w * x - 2 * w * speed) * dt
        x += speed * dt
        if abs(x) < 0.5, abs(speed) < 5 { x = 0; stop() }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        speed = 0
    }

    /// The widest time this phone writes (a two-digit hour, morning and evening), as SendTime draws it; sets `fontSize`.
    private func measure() -> CGFloat {
        let size = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 12, compatibleWith: scroll?.traitCollection)
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let day = Calendar.current.startOfDay(for: .now)
        let widest = [10, 22].map { h in
            (day.addingTimeInterval(Double(h * 3600 + 58 * 60)).formatted(date: .omitted, time: .shortened) as NSString)
                .size(withAttributes: [.font: font]).width
        }.max() ?? 50
        // Width scales with the size, so the cap is one step (floored, so it never rounds up past the room).
        let fit = min(1, (Self.room - Self.gap) / ceil(widest))
        fontSize = (size * fit * 2).rounded(.down) / 2
        return min(Self.room, ceil(widest * fit) + Self.gap)
    }
}

/// The scroll view in SwiftUI, with the thread's rows (SwiftUI, unchanged) hosted inside it.
struct ThreadScrollContainer<Content: View>: UIViewControllerRepresentable {
    let scroller: ThreadScroller
    let store: OttoStore
    var scrollEnabled = true
    @ViewBuilder let content: () -> Content

    func makeUIViewController(context: Context) -> Controller {
        let c = Controller(scroller: scroller)
        c.rows.view = root
        return c
    }
    /// This container's rows let go (the host's graph too, of what it last drew). If it still has the scroller, the
    /// thread closed: the rows' callbacks hold the scroller, and the scroller holds the rows' host. A newer container
    /// that already took the scroller (SwiftUI can make one before it lets go of the old) keeps it as it is.
    static func dismantleUIViewController(_ c: Controller, coordinator: ()) {
        c.rows.view = AnyView(EmptyView())
        c.host.rootView = Hosted(rows: Rows())
        guard c.scroller.view.superview === c.view else { return }
        c.scroller.closed()
        c.host.view.removeFromSuperview()
    }
    func updateUIViewController(_ c: Controller, context: Context) {
        c.rows.view = root
        scroller.view.isScrollEnabled = scrollEnabled
        scroller.reduceMotion = context.environment.accessibilityReduceMotion
        scroller.reveal.reduceMotion = context.environment.accessibilityReduceMotion
    }
    private var root: AnyView {
        // At its own height and pinned to the host's top. A hosting controller centres its root, so the root is
        // always exactly the host's size (minHeight 0: never the content's), or a host resized before the rows'
        // animated growth caught up would slide every row by half the difference and spring it back.
        AnyView(content()
            .fixedSize(horizontal: false, vertical: true)
            .coordinateSpace(.named(ThreadScroller.space))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [scroller] in scroller.contentHeightChanged($0) }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .environment(store))
    }

    /// The rows reach the host through an observed box, not as a new `rootView`. A new root lands in the host
    /// outside any SwiftUI transaction: part of it was laid out before the host's next transaction and the rest
    /// inside it, so a change's animation was used up by the first half and the frames jumped (the thinking
    /// step stopped rolling, the bubble popped in). Through observation the change lands in one transaction.
    @MainActor @Observable final class Rows { var view = AnyView(EmptyView()) }
    struct Hosted: View {
        let rows: Rows
        var body: some View { rows.view }
    }

    final class Controller: UIViewController {
        let scroller: ThreadScroller
        let rows = Rows()
        let host: UIHostingController<Hosted>
        init(scroller: ThreadScroller) {
            self.scroller = scroller
            host = UIHostingController(rootView: Hosted(rows: rows))
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError() }
        /// A view of its own with the scroller's inside it, not the scroller's as its view: SwiftUI can make a second
        /// container for the same thread before it lets go of the first, and
        /// a view belongs to one controller at most (UIKit raised, and the app went down).
        override func loadView() { view = UIView() }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            let v = scroller.view
            v.removeFromSuperview()
            v.frame = view.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(v)
            host.view.backgroundColor = .clear
            host.safeAreaRegions = []
            addChild(host)
            v.host?.removeFromSuperview()
            v.addSubview(host.view)
            v.host = host.view
            host.didMove(toParent: self)
        }
    }
}

extension ThreadScroller {
    /// The content's coordinate space, for the rows' frames.
    static let space = "thread"
}

extension EnvironmentValues {
    /// The thread's scroller, for a row whose height changes late: it asks `springsRows` at that moment.
    @Entry var threadScroller: ThreadScroller? = nil
}

extension View {
    /// Tells the thread's scroller where this row is in the content, so the row being read can be held still
    /// and a jump can find it.
    func threadRow(_ id: String, _ scroller: ThreadScroller) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ThreadScroller.space)) } action: { scroller.row(id, $0) }
            .onDisappear { scroller.rowGone(id) }
    }
}

/// The thinking bubble's timing (ThinkingShow, in ThreadScroll.swift), asked from the thread's body so that the
/// bubble going and the reply that takes its place are one update, never two.
@MainActor @Observable final class ThinkingBubble {
    /// Bumped when a wait runs out, so the body asks again.
    private var tick = 0
    @ObservationIgnored private var show = ThinkingShow()
    @ObservationIgnored private var newest: (id: UUID, date: Date)?
    @ObservationIgnored private var primed = false
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var dots = false
    /// The reply that came out of the dots, and the height of the rows it replaced (the dots', and the bubble's
    /// when Otto stops working in the same update): it grows out of the dots with its bottom edge where theirs was.
    /// With another on its way the dots stay, in front, and the same start carries it up from behind them to its place.
    @ObservationIgnored private(set) var morph: (id: UUID, from: CGFloat)?
    /// The message the bubble shows under: the newest when it came up. What lands while it shows goes below it, so
    /// the bubble (and the to-dos in it) stays where it is while the dots and the replies come in under it.
    @ObservationIgnored private(set) var anchor: UUID?

    /// Whether the bubble is on screen. `newest`: Otto's newest message; a newer one is a reply landing (the one
    /// before a deleted message isn't). `last`: the thread's last message. `height`: the bubble's laid-out height,
    /// while it shows. `composing` and `dotsHeight`: the dots, and their row's height.
    func visible(typing: Bool, composing: Bool, newest m: Message?, last: UUID?, height: CGFloat?, dotsHeight: CGFloat?,
                 fits: (Message) -> Bool) -> Bool {
        _ = tick
        let reply = primed && m.map { $0.id != newest?.id && $0.date >= newest?.date ?? .distantPast } == true
        let was = show.shown
        let now = CACurrentMediaTime()
        if let at = show.update(typing: typing, now: now) {
            wake?.cancel()
            wake = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, at - now)))
                guard !Task.isCancelled else { return }
                self?.tick += 1
            }
        }
        // Only an answer that fits grows out of the dots: a taller one stops the thread with your message at the top
        // (ThreadScroller.parkGoal) and fades in under it, as in ChatGPT.
        if reply, dots, let m, fits(m), let dotsHeight {
            morph = (m.id, dotsHeight + (was && !show.shown ? height ?? 0 : 0))   // the bubble goes too only if Otto stopped at once
        }
        if show.shown, !was { anchor = last }
        if !show.shown { anchor = nil }
        dots = composing
        newest = m.map { ($0.id, $0.date) }
        primed = true
        return show.shown
    }
}
