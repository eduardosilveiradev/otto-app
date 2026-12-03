import Foundation

/// Where the thread sits, decided in one place. Plain values in, one decision out, no UI: the scroll view
/// (ThreadScroller) reports what happened and carries out the answer, and nothing else moves the thread.
///
/// Pinned is the whole idea: at the end of the thread (within `slack`), it follows whatever lands; anywhere
/// else, nothing moves it on its own. A finger on the glass, or a flick still coasting, beats both: what
/// should happen waits until the thread comes to rest, and happens then only if it still makes sense.
struct ThreadScroll: Equatable {
    /// "At the end": this close to it counts. One threshold for everything (two, 4 and 400 pt, was a bug).
    static let slack = 24.0

    enum Touch: Equatable { case none, touching, coasting }

    struct Row: Equatable {
        let id: String
        /// Written by you (here or on another device): never counted as new.
        var mine = false
        /// Sent from this screen just now: always goes to the end, from wherever the reader is.
        var sentHere = false
    }

    /// Messages that landed below a reader who isn't at the end: the first of them, and how many.
    struct Unread: Equatable { var first: String; var count: Int }

    enum Event: Equatable {
        /// New rows at the end of the thread.
        case appended([Row])
        /// The end of the thread moved with no new row: the thinking bubble came or went, a row near the end grew.
        case endChanged
        /// Something moved the content without touching the end: older history, a preview or edit higher up,
        /// rotation, the text size, the safe area.
        case layoutChanged
        /// The keyboard, the composer or a tray changed what covers the bottom of the thread.
        case coverChanged
        case touchBegan
        /// The finger lifted; `coasting` when a flick carries on, `distance` from the end where it let go.
        case touchEnded(coasting: Bool, distance: Double)
        /// A flick (or the bounce at an edge) came to rest.
        case coastEnded(distance: Double)
        /// The position changed with no finger involved and nothing of ours moving it: VoiceOver, a hardware
        /// keyboard, the system's scroll to the top.
        case moved(distance: Double)
        /// The status bar was tapped: the system takes the thread to the top.
        case toTop
        /// A search result, a quote, a pin or a notification: to that row.
        case jump(String)
        /// The new-messages control was tapped. `atEnd`: the first new message is in view from the end (or gone),
        /// so going to it is going to the end.
        case unreadTapped(atEnd: Bool)
        /// The way-back button: to the end, whatever is unread.
        case endTapped
        /// The app came back to the front.
        case becameActive
        /// Otto's answer, followed to the end, would take the message it answers (that row) up out of view: the
        /// thread stops with that message at the top and the answer under it instead (Claude, ChatGPT).
        case answerOverflowed(String)
    }

    enum Decision: Equatable {
        /// Keep the row being read where it is on screen. With nothing changed above it, that is no movement at all.
        case hold
        /// To the end. Animated, it carries the motion already under way; not animated, it lands in this frame.
        case follow(animated: Bool)
        /// To that row; the thread is no longer pinned.
        case jump(String)
        /// That row to the top of what's visible; the thread is no longer pinned.
        case park(String)
    }

    private(set) var pinned = true
    private(set) var touch = Touch.none
    /// A follow that waited for the finger: run when the thread comes to rest, if it's still at the end
    /// (`ifAtEnd`), or wherever it is (`always`: your own send, which goes to the end from anywhere).
    enum Owed: Equatable { case none, ifAtEnd, always }
    private(set) var owed = Owed.none
    private(set) var unread: Unread?

    /// The new-messages control: shown while there's something new below and the reader is away from it.
    var showsUnread: Bool { unread != nil && !pinned }

    mutating func handle(_ event: Event, reduceMotion: Bool = false) -> Decision {
        let animated = !reduceMotion
        switch event {
        case .appended(let rows):
            if rows.contains(where: \.sentHere) {
                // Your own send: to the end, like Messages, even from far up. A finger still on the glass wins
                // (it's being held, not coasting); the send goes as soon as it lets go.
                unread = nil
                pinned = true
                if touch == .touching { owed = .always; return .hold }
                touch = .none
                owed = .none
                return .follow(animated: animated)
            }
            if touch == .none, pinned { return .follow(animated: animated) }
            if touch != .none, pinned, owed == .none { owed = .ifAtEnd }
            let others = rows.filter { !$0.mine }
            if !pinned || touch != .none, let first = others.first {
                unread = Unread(first: unread?.first ?? first.id, count: (unread?.count ?? 0) + others.count)
            }
            return .hold

        case .endChanged:
            if touch != .none { if pinned, owed == .none { owed = .ifAtEnd }; return .hold }
            return pinned ? .follow(animated: animated) : .hold

        case .layoutChanged, .coverChanged:
            // Pinned stays pinned in the same frame (inside the keyboard's own animation for the cover); a reader
            // keeps their row. A finger on the glass keeps its row too (holding is never a scroll), and the end it
            // moved is owed for when the finger lets go.
            if touch != .none { if pinned, owed == .none { owed = .ifAtEnd }; return .hold }
            return pinned ? .follow(animated: false) : .hold

        case .touchBegan:
            touch = .touching
            return .hold

        case .touchEnded(let coasting, let distance):
            // A jump, your send or the way-back button already took over from the finger: nothing to settle (the
            // thread is on its way somewhere; where it is now says nothing about pinned).
            guard touch != .none else { return .hold }
            if coasting { touch = .coasting; return .hold }
            return settle(distance, animated)

        case .coastEnded(let distance):
            // Only the coast still under way: a finger that landed since owns the thread until it lifts.
            guard touch == .coasting else { return .hold }
            return settle(distance, animated)

        case .moved(let distance):
            guard touch == .none else { return .hold }
            pinned = distance <= Self.slack
            if pinned { unread = nil }
            return .hold

        case .toTop:
            // The system's scroll takes over from any flick.
            pinned = false
            owed = .none
            touch = .none
            return .hold

        case .jump(let id):
            pinned = false
            owed = .none
            touch = .none
            return .jump(id)

        case .unreadTapped(let atEnd):
            guard let first = unread?.first else { return .hold }
            // All of what's new shows from the end: that's the way back, pinned, so what lands next is followed.
            if atEnd { return handle(.endTapped, reduceMotion: reduceMotion) }
            unread = nil
            pinned = false
            owed = .none
            touch = .none
            return .jump(first)

        case .endTapped:
            unread = nil
            pinned = true
            owed = .none
            touch = .none
            return .follow(animated: animated)

        case .becameActive:
            return pinned && touch == .none ? .follow(animated: false) : .hold

        case .answerOverflowed(let id):
            // Only instead of a follow: a finger on the glass, or a reader up the thread, was never going there.
            guard pinned, touch == .none else { return .hold }
            pinned = false
            owed = .none
            return .park(id)
        }
    }

    /// The thread has come to rest where the reader left it: that decides pinned, and any follow that waited.
    private mutating func settle(_ distance: Double, _ animated: Bool) -> Decision {
        touch = .none
        pinned = owed == .always || distance <= Self.slack
        if pinned { unread = nil }
        defer { owed = .none }
        // Past the end (the end came up under the finger, and its room was kept so nothing moved): back to it.
        return pinned && (owed != .none || distance < -0.5) ? .follow(animated: animated) : .hold
    }
}

/// When the thinking bubble is on screen. Not for a flicker (it waits `delay` before showing), never for less
/// than `minimum` once it has shown, and when a reply lands it becomes that reply rather than staying under it.
/// After a reply it comes back no sooner than `again`, so the reply has settled first, and a "typing off" that
/// trails the reply by a moment (the server's order) never brings it back at all.
struct ThinkingShow: Equatable {
    static let delay = 0.25, minimum = 0.8, again = 0.6

    private(set) var shown = false
    private var since: Double?
    private var wanted: Double?
    private var replied: Double?

    /// `typing`: what the store says now. `reply`: one of Otto's messages just landed.
    /// Returns when to ask again (`now` is seconds on any steady clock), or nil when nothing is pending.
    mutating func update(typing: Bool, reply: Bool, now: Double) -> Double? {
        let eps = 1e-9
        if reply { shown = false; since = nil; replied = now; wanted = nil }
        guard typing else {
            wanted = nil
            guard shown, let since else { return nil }
            if now - since >= Self.minimum - eps { shown = false; self.since = nil; return nil }
            return since + Self.minimum
        }
        if shown { return nil }
        let from = wanted ?? now
        wanted = from
        let at = max(from + Self.delay, (replied ?? -.infinity) + Self.again)
        if now >= at - eps { shown = true; since = now; wanted = nil; return nil }
        return at
    }
}
