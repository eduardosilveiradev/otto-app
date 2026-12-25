#!/bin/bash
# The thread's day stamps: the word a day gets, and that a stamp already on screen is written again when the day turns
# or the time zone changes, but not for each new message. Runs messageDay and Stamp from ChatView.swift in a real
# SwiftUI view on the Mac (no simulator), with the clock in the check's hands.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
{ cat <<'SWIFT'
import SwiftUI
enum UIApplication {
    static let significantTimeChangeNotification = Notification.Name("day turned"), didBecomeActiveNotification = Notification.Name("came back")
}
extension View { func font(size: CGFloat, relativeTo: Font.TextStyle) -> some View { font(.system(size: size)) } }
extension Color { static let quietInk = Color.secondary }
func ok(_ c: Bool, _ why: String) { if !c { print("day stamps:", why); exit(1) } }
func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}
/// What the app's code reads for `.now`, and each day word a stamp wrote.
var theTime = at(2020, 6, 1, 12), written: [String] = []
func messageDay(_ d: Date, now: Date = theTime) -> String { written.append(dayWord(d, now: now)); return written.last! }
SWIFT
  sed -n '/^func messageDay/,/^}/p; /^struct Stamp: View/,/^}/p' Otto/ChatView.swift | sed 's/^func messageDay/func dayWord/; s/\.now\([^A-Za-z]\)/theTime\1/g'
  cat <<'SWIFT'
// Counted from the day it's given, the year too, never from the clock.
ok(dayWord(at(2031, 3, 10, 23, 55), now: at(2031, 3, 10, 0)) == "Today", "the same day, from its first minute")
ok(dayWord(at(2030, 12, 31, 23, 55), now: at(2031, 1, 1, 0, 5)) == "Yesterday", "ten minutes ago, across midnight and New Year")
let day = at(2031, 3, 10, 12), date = day.formatted(.dateTime.month(.abbreviated).day())
ok(dayWord(day, now: at(2031, 3, 16, 0)) == day.formatted(.dateTime.weekday(.wide)), "six days on, its weekday")
ok(dayWord(day, now: at(2031, 3, 17, 0)) == date, "a week on, its date")
ok(dayWord(day, now: at(2032, 1, 2, 9)) == day.formatted(.dateTime.month(.abbreviated).day().year()), "next year, with the year")

let sent = at(2031, 3, 10, 22)
struct Page: View {
    let messages: Int
    var body: some View { VStack { Stamp(date: sent); Text("\(messages)") } }
}
@MainActor func onScreen() {
    theTime = at(2031, 3, 10, 23)
    let host = NSHostingView(rootView: Page(messages: 1))
    /// The words written while `change` settles.
    @MainActor func after(_ change: () -> Void) -> [String] {
        written = []; change()
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        return written
    }
    func post(_ n: Notification.Name) { NotificationCenter.default.post(name: n, object: nil) }
    var w = after {}
    ok(w == ["Today"], "first written: \(w)")
    // SwiftUI writes a view that's the only one of its kind once more the first time it compares it: one message goes by.
    _ = after { host.rootView = Page(messages: 0) }
    w = after { theTime = at(2031, 3, 10, 23, 5); host.rootView = Page(messages: 2) }
    ok(w == [], "a new message wrote the stamp above it again: \(w)")
    w = after { theTime = at(2031, 3, 10, 23, 10); post(UIApplication.didBecomeActiveNotification) }
    ok(w == [], "coming back the same day wrote it again: \(w)")
    w = after { theTime = at(2031, 3, 11, 0); post(UIApplication.significantTimeChangeNotification) }
    ok(w == ["Yesterday"], "midnight with the thread open: \(w)")
    w = after { theTime = at(2031, 3, 12, 12); post(UIApplication.didBecomeActiveNotification) }
    ok(w == [day.formatted(.dateTime.weekday(.wide))], "back after a day away: \(w)")
    w = after {
        NSTimeZone.default = TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT(for: theTime) + 3600)!
        post(UIApplication.didBecomeActiveNotification)
    }
    ok(w.count == 1, "back in another time zone: \(w)")
    w = after { host.rootView = Page(messages: 4) }
    ok(w == [], "a new message, days later: \(w)")
    print("day stamps ok")
}
MainActor.assumeIsolated { onScreen() }
SWIFT
} > "$T/main.swift"
xcrun swiftc -swift-version 5 "$T/main.swift" -o "$T/check" 2> "$T/log" || { grep error: "$T/log"; exit 1; }
"$T/check"
