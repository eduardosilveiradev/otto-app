#!/bin/bash
# The thread's scroll decisions (Otto/ThreadScroll.swift): every case the thread moves on its own, and the pairs
# of events that overlap in real use (a message under a finger, a reply mid-keyboard, thinking ending while a
# flick coasts), plus when the thinking bubble shows. Runs ThreadScroll.swift as a plain script; no simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
{
  cat Otto/ThreadScroll.swift
  cat <<'SWIFT'
var failed = 0, passed = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if ok { passed += 1 } else { failed += 1; print("FAIL line \(line): \(what)") }
}
typealias S = ThreadScroll
let otto = S.Row(id: "o1"), otto2 = S.Row(id: "o2"), otto3 = S.Row(id: "o3")
let mineElsewhere = S.Row(id: "m1", mine: true)
let sent = S.Row(id: "s1", mine: true, sentHere: true)
let far = 600.0, near = 10.0
func reading() -> S { var s = S(); _ = s.handle(.moved(distance: far)); return s }

// Pinned or not
do {
    var s = S()
    check(s.pinned && !s.showsUnread, "starts pinned")
    check(s.handle(.moved(distance: S.slack)) == .hold && s.pinned, "the slack itself counts as the end")
    _ = s.handle(.moved(distance: S.slack + 0.01))
    check(!s.pinned, "just past the slack isn't the end")
    _ = s.handle(.moved(distance: near))
    check(s.pinned, "scrolling back to the end pins again")
}

// A new message from Otto while pinned: one follow per arrival, animated; Reduce Motion lands without travel
do {
    var s = S()
    check(s.handle(.appended([otto])) == .follow(animated: true), "pinned reply follows, animated")
    check(s.handle(.appended([otto2])) == .follow(animated: true), "a second bubble a moment later carries on")
    check(s.handle(.appended([otto3])) == .follow(animated: true), "and a third")
    check(s.handle(.appended([otto, otto2])) == .follow(animated: true), "several in one update: one follow")
    check(s.handle(.appended([otto]), reduceMotion: true) == .follow(animated: false), "Reduce Motion: no travel")
    check(s.unread == nil, "nothing unread while pinned")
}

// A new message while not pinned: no movement; the control counts them and keeps the first
do {
    var s = reading()
    check(s.handle(.appended([otto])) == .hold, "reader up: nothing moves")
    check(s.unread == S.Unread(first: "o1", count: 1) && s.showsUnread, "control shows one")
    _ = s.handle(.appended([otto2, otto3]))
    check(s.unread == S.Unread(first: "o1", count: 3), "the first unread stays the first; the count adds up")
    check(s.handle(.appended([mineElsewhere])) == .hold && s.unread?.count == 3, "yours from another device: held, not counted")
    check(s.handle(.unreadTapped(atEnd: false)) == .jump("o1"), "tapping goes to the first unread")
    check(s.unread == nil && !s.showsUnread && !s.pinned, "then it clears, and the thread isn't pinned")
    check(s.handle(.unreadTapped(atEnd: false)) == .hold, "a second tap with nothing new does nothing")
    s = reading(); _ = s.handle(.appended([otto]))
    check(s.handle(.unreadTapped(atEnd: true)) == .follow(animated: true) && s.pinned && s.unread == nil,
          "all of it in view from the end: to the end, pinned, cleared")
    s = reading(); _ = s.handle(.appended([otto]))
    check(s.handle(.unreadTapped(atEnd: true), reduceMotion: true) == .follow(animated: false), "and without travel under Reduce Motion")
}

// When unread resets
do {
    var s = reading(); _ = s.handle(.appended([otto]))
    _ = s.handle(.moved(distance: 200))
    check(s.unread != nil, "moving closer but not to the end keeps the count")
    _ = s.handle(.moved(distance: 0))
    check(s.unread == nil, "reaching the end clears it")
    s = reading(); _ = s.handle(.appended([otto]))
    _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: 300)); _ = s.handle(.coastEnded(distance: 3))
    check(s.unread == nil && s.pinned, "a flick that comes to rest at the end clears it")
    s = reading(); _ = s.handle(.appended([otto]))
    _ = s.handle(.appended([sent]))
    check(s.unread == nil, "your own send clears it")
}

// Your own send: to the end from anywhere, in step with the send
do {
    var s = reading()
    check(s.handle(.appended([sent])) == .follow(animated: true) && s.pinned, "send from far up goes to the end")
    s = reading()
    check(s.handle(.appended([sent]), reduceMotion: true) == .follow(animated: false), "under Reduce Motion, without travel")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: far))
    check(s.handle(.appended([sent])) == .follow(animated: true) && s.touch == .none, "a send stops a coasting flick")
    s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.appended([sent])) == .hold, "a send under a held finger waits for it")
    check(s.handle(.touchEnded(coasting: false, distance: far)) == .follow(animated: true) && s.pinned, "and goes on release, wherever it let go")
}

// The thinking bubble: follows only if pinned
do {
    var s = S()
    check(s.handle(.endChanged) == .follow(animated: true), "thinking appears while pinned: follow")
    check(s.handle(.endChanged) == .follow(animated: true), "becomes the reply while pinned: follow")
    s = reading()
    check(s.handle(.endChanged) == .hold, "thinking appears while reading up: nothing moves")
    check(s.unread == nil, "and it isn't a message")
    var near = S(); _ = near.handle(.moved(distance: 250))
    check(near.handle(.endChanged) == .hold, "a reader 250 pt up isn't yanked down (A5)")
}

// Never fight the finger
do {
    var s = S()
    _ = s.handle(.touchBegan)
    check(s.handle(.appended([otto])) == .hold, "message under a held finger: nothing runs")
    check(s.handle(.endChanged) == .hold && s.handle(.layoutChanged) == .hold && s.handle(.coverChanged) == .hold, "nor anything else")
    check(s.handle(.touchEnded(coasting: false, distance: 2)) == .follow(animated: true), "released at the end: the owed follow runs")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.appended([otto]))
    check(s.handle(.touchEnded(coasting: false, distance: 300)) == .hold && !s.pinned, "released away from the end: it doesn't")
    check(s.unread == S.Unread(first: "o1", count: 1), "and the message is counted")
    s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.touchEnded(coasting: true, distance: 100)) == .hold && s.touch == .coasting, "a flick coasts")
    check(s.handle(.appended([otto])) == .hold, "message while coasting: nothing runs")
    check(s.handle(.coastEnded(distance: 0)) == .follow(animated: true), "coasted back to the end: the follow runs")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: 100)); _ = s.handle(.appended([otto]))
    check(s.handle(.coastEnded(distance: 800)) == .hold && !s.pinned && s.unread?.count == 1, "coasted away: no follow, counted")
    s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.moved(distance: far)) == .hold && s.pinned, "positions seen under a finger don't change pinned")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: false, distance: 0))
    check(s.owed == .none && s.touch == .none, "nothing owed after a plain tap")
}

// Overlapping pairs
do {
    // thinking ending while a flick coasts
    var s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: 40)); _ = s.handle(.endChanged)
    check(s.handle(.coastEnded(distance: 5)) == .follow(animated: true), "thinking ends mid-coast, rest at the end: follow after")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: 40)); _ = s.handle(.endChanged)
    check(s.handle(.coastEnded(distance: 400)) == .hold && s.unread == nil, "rest away: nothing, and nothing counted")
    // message during the keyboard's animation: the cover change keeps it pinned, the message follows on top
    s = S()
    check(s.handle(.coverChanged) == .follow(animated: false), "keyboard moves: pinned in the same frame")
    check(s.handle(.appended([otto])) == .follow(animated: true), "a reply mid-keyboard still follows")
    check(s.handle(.coverChanged) == .follow(animated: false), "and the keyboard finishing keeps it there")
    s = reading()
    check(s.handle(.coverChanged) == .hold, "reader up: the keyboard keeps their messages above it")
    // height change during a follow
    s = S(); _ = s.handle(.appended([otto]))
    check(s.handle(.endChanged) == .follow(animated: true), "the reply grows mid-follow (a preview loads): still following")
    check(s.handle(.layoutChanged) == .follow(animated: false), "something higher up changes mid-follow: still at the end")
    // a burst under the finger counts every row once
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.appended([otto])); _ = s.handle(.appended([otto2, mineElsewhere]))
    _ = s.handle(.touchEnded(coasting: false, distance: 200))
    check(s.unread == S.Unread(first: "o1", count: 2), "under a finger, then left up there: both of Otto's counted")
    // status-bar tap, then messages
    s = S()
    check(s.handle(.toTop) == .hold && !s.pinned, "status bar: unpinned at once")
    check(s.handle(.appended([otto])) == .hold && s.showsUnread, "a reply during the trip up doesn't pull back")
    // jump, then messages
    s = S()
    check(s.handle(.jump("q1")) == .jump("q1") && !s.pinned, "a quote or search result: to it, not pinned")
    check(s.handle(.appended([otto])) == .hold, "then a reply: no movement")
    // a jump cancels a follow owed to a finger
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.appended([otto])); _ = s.handle(.jump("q1"))
    check(s.owed == .none && s.touch == .none, "a jump drops what the finger owed")
}

// Older history, rotation, text size, safe area
do {
    var s = S()
    check(s.handle(.layoutChanged) == .follow(animated: false), "pinned: the end stays the end")
    s = reading()
    check(s.handle(.layoutChanged) == .hold, "reading: the row being read stays put")
    check(s.handle(.layoutChanged, reduceMotion: true) == .hold, "the same under Reduce Motion")
}

// Back from the background
do {
    var s = S()
    check(s.handle(.becameActive) == .follow(animated: false), "pinned before: the end")
    check(s.handle(.appended([otto, otto2])) == .follow(animated: true), "and the catch-up follows")
    s = reading()
    check(s.handle(.becameActive) == .hold, "reading before: kept")
    _ = s.handle(.appended([otto, otto2]))
    check(s.unread == S.Unread(first: "o1", count: 2) && s.showsUnread, "with the control and its count")
}

// Thinking bubble timing (A1, A2)
typealias T = ThinkingShow
func near(_ a: Double?, _ b: Double?) -> Bool { a == nil && b == nil || (a != nil && b != nil && abs(a! - b!) < 1e-9) }
do {
    var t = T()
    check(near(t.update(typing: true, reply: false, now: 0), 0.25) && !t.shown, "waits before showing")
    check(t.update(typing: false, reply: false, now: 0.12) == nil && !t.shown, "a flicker never shows (A1)")
    for i in 0..<5 {   // the audit's flicker: on 120 ms, every 370 ms
        let at = Double(i) * 0.37
        _ = t.update(typing: true, reply: false, now: at)
        _ = t.update(typing: false, reply: false, now: at + 0.12)
        check(!t.shown, "flicker \(i) stays hidden")
    }
}
do {
    var t = T()
    _ = t.update(typing: true, reply: false, now: 0)
    check(t.update(typing: true, reply: false, now: 0.25) == nil && t.shown, "shows after the delay")
    check(near(t.update(typing: false, reply: false, now: 0.5), 1.05) && t.shown, "ends early: stays its minimum")
    check(t.update(typing: true, reply: false, now: 0.7) == nil && t.shown, "back on inside the minimum: no bounce")
    check(t.update(typing: false, reply: false, now: 2) == nil && !t.shown, "off after the minimum: goes")
}
do {
    var t = T()
    _ = t.update(typing: true, reply: false, now: 0); _ = t.update(typing: true, reply: false, now: 0.25)
    check(near(t.update(typing: true, reply: true, now: 1.5), 2.1) && !t.shown, "a reply takes the bubble's place, even while Otto works on")
    check(t.update(typing: false, reply: false, now: 1.65) == nil && !t.shown, "typing off just after the reply: never back (A2)")
    check(t.update(typing: false, reply: false, now: 2.1) == nil && !t.shown, "still hidden at the wake")
}
do {
    var t = T()
    _ = t.update(typing: true, reply: false, now: 0); _ = t.update(typing: true, reply: false, now: 0.25)
    _ = t.update(typing: true, reply: true, now: 1.5)
    check(near(t.update(typing: true, reply: false, now: 1.8), 2.1) && !t.shown, "still working: waits for the reply to settle")
    check(t.update(typing: true, reply: false, now: 2.1) == nil && t.shown, "then comes back under it")
}
do {   // thinking, reply, thinking, reply
    var t = T(), shows = 0, hides = 0, was = false
    func step(_ typing: Bool, _ reply: Bool, _ at: Double) {
        _ = t.update(typing: typing, reply: reply, now: at)
        if t.shown != was { if t.shown { shows += 1 } else { hides += 1 }; was = t.shown }
    }
    step(true, false, 0); step(true, false, 0.25)
    step(false, true, 1.2)
    step(true, false, 1.6); step(true, false, 1.85)
    step(false, true, 2.8)
    check(shows == 2 && hides == 2 && !t.shown, "two rounds: shown twice, gone twice, nothing in between")
}
do {
    var t = T()
    _ = t.update(typing: true, reply: false, now: 0)
    check(t.update(typing: false, reply: true, now: 0.1) == nil && !t.shown, "reply inside the delay: no bubble at all")
    check(near(t.update(typing: true, reply: false, now: 0.3), 0.7), "thinking right after a reply waits for it to settle")
    _ = t.update(typing: false, reply: false, now: 0.5)
    check(near(t.update(typing: true, reply: false, now: 1), 1.25), "a later round waits the usual delay again")
}

// The keyboard or the composer moving the end under a finger: owed, like anything else landing then
do {
    var s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.coverChanged) == .hold && s.owed == .ifAtEnd, "keyboard under a finger: held, owed")
    check(s.handle(.touchEnded(coasting: false, distance: 0)) == .follow(animated: true), "let go at the end: the end it moved is followed")
    s = reading(); _ = s.handle(.touchBegan)
    check(s.handle(.layoutChanged) == .hold && s.owed == .none, "a reader's finger: nothing owed")
}

// A finger that lifts after something else took over (a quote's jump, your send): nothing to settle
do {
    var s = S(); _ = s.handle(.touchBegan)
    _ = s.handle(.jump("o1"))
    check(s.handle(.touchEnded(coasting: false, distance: 0)) == .hold && !s.pinned, "a lift after a jump leaves it not pinned")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: far))
    _ = s.handle(.toTop)
    check(s.touch == .none, "the status bar's scroll takes over from a flick")
    check(s.handle(.coastEnded(distance: 0)) == .hold && !s.pinned, "and a late end of that flick settles nothing")
}

// A lift past the end (its room kept under the finger after the end came up): back to the end, owed or not
do {
    var s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.touchEnded(coasting: false, distance: -40)) == .follow(animated: true) && s.pinned, "a lift past the end goes back to it")
    s = reading(); _ = s.handle(.touchBegan)
    check(s.handle(.touchEnded(coasting: false, distance: -40)) == .follow(animated: true) && s.pinned, "from a reader too")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: -40))
    check(s.handle(.coastEnded(distance: -40), reduceMotion: true) == .follow(animated: false), "a coast that stops past it, without travel under Reduce Motion")
    s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.touchEnded(coasting: false, distance: 0)) == .hold && s.pinned, "a lift right at the end, nothing owed: nothing to do")
}

// A finger landing on a coasting flick owns the thread: the coast's late end settles nothing
do {
    var s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: far))
    _ = s.handle(.touchBegan)
    check(s.handle(.coastEnded(distance: 0)) == .hold && s.touch == .touching, "a coast's late end under a new finger: still the finger's")
    check(s.handle(.appended([otto])) == .hold, "and what lands waits for it")
}

// The way-back button, and where a jump leaves the reader
do {
    var s = reading(); _ = s.handle(.appended([otto]))
    check(s.handle(.endTapped) == .follow(animated: true) && s.pinned && s.unread == nil, "way back: to the end, pinned, count gone")
    s = reading()
    check(s.handle(.endTapped, reduceMotion: true) == .follow(animated: false), "way back under Reduce Motion: without travel")
    s = S(); _ = s.handle(.touchBegan); _ = s.handle(.touchEnded(coasting: true, distance: far))
    check(s.handle(.endTapped) == .follow(animated: true) && s.touch == .none, "way back stops a coasting flick")
    s = S()
    check(s.handle(.jump("o1")) == .jump("o1") && !s.pinned, "a jump unpins, wherever it lands")
    _ = s.handle(.moved(distance: 0))
    check(s.pinned, "scrolling back to the end after a jump pins again")
    s = S(); _ = s.handle(.jump("o1")); _ = s.handle(.moved(distance: far))
    check(!s.pinned && s.handle(.appended([otto2])) == .hold, "one that lands up the thread holds what lands next")
}

// An answer taller than the screen: the thread stops with your message at the top instead of following, not pinned
do {
    var s = S(); _ = s.handle(.appended([otto]))
    check(s.handle(.answerOverflowed("m1")) == .park("m1") && !s.pinned, "a long answer parks, not pinned")
    check(s.handle(.appended([otto2])) == .hold && s.unread?.count == 1, "what lands next waits below, counted")
    check(s.handle(.endTapped) == .follow(animated: true) && s.pinned, "the way back pins again")
    s = reading()
    check(s.handle(.answerOverflowed("m1")) == .hold, "a reader up the thread isn't moved")
    s = S(); _ = s.handle(.touchBegan)
    check(s.handle(.answerOverflowed("m1")) == .hold && s.touch == .touching, "nor one with a finger down")
}

// Every sequence of three events, from every alphabet entry: the rules that must hold whatever came before.
do {
    let alphabet: [S.Event] = [
        .appended([otto]), .appended([mineElsewhere]), .appended([sent]), .endChanged, .layoutChanged, .coverChanged,
        .touchBegan, .touchEnded(coasting: false, distance: near), .touchEnded(coasting: false, distance: far),
        .touchEnded(coasting: true, distance: far), .coastEnded(distance: near), .coastEnded(distance: far),
        .moved(distance: near), .moved(distance: far), .toTop, .jump("o2"), .unreadTapped(atEnd: false), .unreadTapped(atEnd: true), .endTapped, .becameActive,
        .answerOverflowed("m1"),
    ]
    let automatic: (S.Event) -> Bool = {
        switch $0 {
        case .appended(let rows): return !rows.contains(where: \.sentHere)
        case .endChanged, .layoutChanged, .coverChanged, .becameActive, .answerOverflowed: return true
        default: return false
        }
    }
    var bad = 0, runs = 0
    for a in alphabet { for b in alphabet { for c in alphabet {
        var s = S()
        for e in [a, b, c] {
            let before = s
            let d = s.handle(e)
            runs += 1
            // A finger on the glass or a flick still coasting: nothing automatic moves the thread.
            if before.touch != .none, automatic(e), d != .hold { bad += 1; print("FAIL moved under a finger: \(before) \(e) -> \(d)") }
            // Not pinned and nothing touching: nothing automatic moves it either.
            if before.touch == .none, !before.pinned, automatic(e), d != .hold { bad += 1; print("FAIL moved a reader: \(before) \(e) -> \(d)") }
            // Pinned and still: what lands is followed.
            if before.touch == .none, before.pinned, case .appended = e, d != .follow(animated: true) { bad += 1; print("FAIL didn't follow: \(before) \(e) -> \(d)") }
            // The count shows only away from the end, and never counts your own.
            if s.showsUnread && s.pinned { bad += 1; print("FAIL count while pinned: \(s)") }
            if case .appended(let rows) = e, rows.allSatisfy(\.mine), s.unread?.count != before.unread?.count, !rows.contains(where: \.sentHere) {
                bad += 1; print("FAIL counted yours: \(before) \(e) -> \(s)")
            }
            // A jump always leaves the thread not pinned; your send always pins it.
            if case .jump = d, s.pinned { bad += 1; print("FAIL jump left it pinned: \(before) \(e)") }
            if case .park = d, s.pinned || !before.pinned || before.touch != .none { bad += 1; print("FAIL park: \(before) \(e) -> \(s)") }
            if case .appended(let rows) = e, rows.contains(where: \.sentHere), !s.pinned { bad += 1; print("FAIL send left it unpinned: \(before)") }
            // Nothing owed once the thread is at rest with no finger.
            if s.touch == .none, s.owed != .none { bad += 1; print("FAIL owed at rest: \(before) \(e) -> \(s)") }
        }
    } } }
    check(bad == 0, "\(runs) steps over every three-event sequence keep the rules")
}

print("\(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
SWIFT
} > "$T/check.swift"
swift "$T/check.swift"
