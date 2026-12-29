#!/bin/bash
# The live browser tile's frame (otto-core's browsertile.ts) decodes as the server sends it: a numeric
# ts, a JPEG data URL or null, and {"done":true}. A picture that won't decode keeps the caption;
# anything else is no browser frame at all. Then the frames of Otto's own browser (docs/app-api.md there: "Otto's own
# browser", "Taking control", "Logins and codes"), the words made of them, where a finger lands on the page, and what shows of
# what you do before the server has it: never a letter of a password or a code. And what it makes of a connection that drops.
# Runs BrowserFrame from Backend.swift and OwnBrowser.swift's types as a script.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)/check.swift
# CoreGraphics by name: with Foundation alone, CGSize has no `zero` and CGPoint can't be compared.
{ printf 'import CoreGraphics\nimport Foundation\n'
  sed -n '/^struct BrowserTile:/,/^}/p' Otto/Backend.swift
  sed -n '/^enum BrowserFrame:/,/^}/p' Otto/Backend.swift
  for t in 'struct PageTold:' 'struct PageScrolled:' 'struct PageCaret:' 'struct PageAhead ' 'struct OwnPage:' 'struct PageQuestion:' 'struct PageAsk:' 'struct LoginForm:' 'enum OwnBrowserEvent:' 'enum OwnBrowserWords ' 'enum PageMath '; do
    sed -n "/^$t/,/^}/p" Otto/OwnBrowser.swift
  done
  # Its observation is only for drawing it, and so are its pictures. A page that doesn't come back is given up on sooner here.
  sed -n '/^struct PageRoom:/p; /^@MainActor @Observable final class OwnBrowser /,/^}/p' Otto/OwnBrowser.swift | sed 's/^@MainActor @Observable/@MainActor/; s/@ObservationIgnored //; s/after(10, "page")/after(0.1, "page")/'
  echo 'final class UIImage: @unchecked Sendable { init?(data: Data) {}; func byPreparingForDisplay() async -> UIImage? { self } }'
  echo 'enum AccessibilityNotification { struct Announcement { init(_ s: String) {}; func post() {} } }'
  cat <<'SWIFT'
func f(_ s: String) -> BrowserFrame? { BrowserFrame(json: Data(s.utf8)) }
// a tiny JPEG's first bytes, as the server would send them
let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
let full = f(#"{"type":"browser","image":"data:image/jpeg;base64,\#(jpeg.base64EncodedString())","caption":"example.com · clicks Generate","url":"https://example.com/studio","ts":1794500000000}"#)
assert(full?.tile == BrowserTile(image: jpeg, caption: "example.com · clicks Generate", url: "https://example.com/studio", ts: 1794500000000))
// no picture: caption only, nothing kept from before
let bare = f(#"{"type":"browser","image":null,"caption":"accounts.example.com · signing in","url":"https://accounts.example.com/login","ts":1}"#)?.tile
assert(bare?.image == nil && bare?.caption == "accounts.example.com · signing in")
// a broken or non-image data URL still shows the caption
assert(f(#"{"type":"browser","image":"data:image/jpeg;base64,!!!not base64","caption":"a · b","url":"","ts":2}"#)?.tile?.image == nil)
assert(f(#"{"type":"browser","image":"https://example.com/x.jpg","caption":"a · b","url":"","ts":2}"#)?.tile?.caption == "a · b")
assert(f(#"{"type":"browser","image":"data:image/jpeg;base64,\#(jpeg.base64EncodedString())","caption":"a · b"}"#)?.tile?.ts == 0)
// the end of the tile
assert(f(#"{"type":"browser","done":true}"#) == .done)
assert(f(#"{"type":"browser","done":true}"#)?.tile == nil)
// not a tile: another frame, no caption, garbage
assert(f(#"{"type":"todos","items":[]}"#) == nil)
assert(f(#"{"type":"browser","image":null,"ts":1}"#) == nil)
assert(f(#"{"type":"browser","caption":7}"#) == nil)
assert(f("garbage") == nil)
print("browser frame decode ok")

// Otto's own browser: a card of its own, never the tile
func own(_ s: String) -> OwnBrowserEvent? { OwnBrowserEvent(json: Data(s.utf8)) }
let working = #"{"type":"browser","source":"server","state":"working","driver":"otto","url":"https://shop.example.com/a","title":"Shop","caption":"shop.example.com · reading","image":"data:image/jpeg;base64,\#(jpeg.base64EncodedString())","width":1280,"height":800,"ts":1794500000000}"#
assert(f(working) == nil)
guard case .page(let p)? = own(working) else { fatalError("no page") }
assert(p.working && p.driver == "otto" && p.host == "shop.example.com" && p.image == jpeg && p.icon == nil && p.width == 1280 && p.height == 800)
guard case .page(let q)? = own(#"{"type":"browser","source":"server","state":"idle","driver":null,"url":"about:blank","title":"","caption":"browser","image":null,"width":1280,"height":800,"ts":1}"#) else { fatalError("no idle page") }
assert(!q.working && q.driver == nil && q.image == nil && q.host == "about:blank")
assert(own(#"{"type":"browser","source":"server","done":true}"#) == .closed)
// the Chrome tile and a simulator's stay the tile's
assert(own(#"{"type":"browser","caption":"a · b","url":"","ts":1}"#) == nil && own(#"{"type":"browser","source":"device","caption":"a","url":"","ts":1}"#) == nil)
assert(f(#"{"type":"browser","source":"device","caption":"a","url":"","ts":1}"#)?.tile?.caption == "a")

// control: whole each time, and a question it doesn't know doesn't lose it
assert(own(#"{"type":"browser.control","on":true,"since":1794500000000}"#) == .control(ends: nil, question: nil))
assert(own(#"{"type":"browser.control","on":true,"since":1,"ends":1794500060000,"question":{"id":3,"kind":"choice","text":"Size","options":["Small","Large"],"picked":1}}"#)
    == .control(ends: Date(timeIntervalSince1970: 1794500060), question: PageQuestion(id: 3, kind: .choice, text: "Size", options: ["Small", "Large"], picked: 1)))
assert(own(#"{"type":"browser.control","on":true,"since":1,"question":{"id":4,"kind":"colour","text":""}}"#) == .control(ends: nil, question: nil))
assert(own(#"{"type":"browser.control","on":false,"why":"handback","seconds":74}"#) == .ended(why: "handback", seconds: 74))
assert(own(#"{"type":"browser.control","on":false,"why":"other"}"#) == .ended(why: "other", seconds: nil))

// a question: gone once answered, also when a frame crossed the answer; there again when the answer never arrived
let leave = PageQuestion(id: 5, kind: .leave, text: ""), next = PageQuestion(id: 6, kind: .alert, text: "Saved")
var ask = PageAsk()
ask.hear(leave); assert(ask.now == leave)
ask.answer(leave); assert(ask.now == nil)
ask.hear(leave); assert(ask.now == nil, "the same frame crossed the answer")
ask.connected(); ask.hear(leave); assert(ask.now == leave, "the connection dropped with the answer: asked again")
ask.answer(leave); ask.unsent(leave); assert(ask.now == leave, "the answer didn't go")
ask.hear(leave); assert(ask.now == leave)
ask.answer(leave); ask.hear(next); assert(ask.now == next, "the next question isn't the last one's")
ask.unsent(leave); assert(ask.now == next, "an old one doesn't come over a new one")
ask.answer(next); ask.hear(nil); ask.hear(next); assert(ask.now == next, "over, then asked afresh")

// the form: ready only with what the server insists on, and never without its address
let login = #"{"type":"browser.login","id":"x","kind":"login","address":"https://accounts.example.com","fields":[{"id":"f1","kind":"email","label":"Email"},{"id":"f2","kind":"password","label":""},{"id":"f3","kind":"captcha","label":"?"}],"state":"open","ends":1794500000000}"#
guard case .form(let form)? = own(login) else { fatalError("no form") }
assert(!form.code && !form.filling && form.address == "https://accounts.example.com" && form.fields.map(\.kind) == [.email, .password, .text])
assert(!form.ready([:]) && !form.ready(["f1": "a"]) && form.ready(["f2": "b"]) && !form.ready(["f1": "a", "f2": ""]))
assert(own(login.replacingOccurrences(of: #""address":"https://accounts.example.com","#, with: "")) == nil)
assert(own(#"{"type":"browser.login","id":"x","done":true,"why":"filled","sent":true,"still":false}"#) == .formOver(id: "x", why: "filled", sent: true, still: false))
assert(own(#"{"type":"browser.look","on":true}"#) == nil && own("garbage") == nil)

// the words
assert(OwnBrowserWords.line(74) == "You took control of the browser, 1 min" && OwnBrowserWords.line(8).hasSuffix(", 1 min") && OwnBrowserWords.line(3900).hasSuffix(", 1 hr 5 min"))
assert(OwnBrowserWords.line(nil) == "You took control of the browser")
let long = String(repeating: "aé🙂", count: 4000), parts = OwnBrowserWords.pieces(long)
assert(parts.joined() == long && parts.allSatisfy { $0.utf8.count <= 8000 } && OwnBrowserWords.pieces("").isEmpty)

// a finger on the picture: 1280 by 800 drawn 320 wide, then twice as large and dragged
let page = CGSize(width: 1280, height: 800), size = CGSize(width: 320, height: 200)
func spot(_ x: CGFloat, _ y: CGFloat, _ zoom: CGFloat = 1, _ pan: CGSize = .zero) -> CGPoint { PageMath.spot(CGPoint(x: x, y: y), in: size, zoom: zoom, pan: pan, page: page) }
assert(spot(160, 100) == CGPoint(x: 640, y: 400) && spot(0, 0) == .zero && spot(320, 200) == CGPoint(x: 1279, y: 799) && spot(-5, 900) == CGPoint(x: 0, y: 799))
assert(spot(160, 100, 2) == CGPoint(x: 640, y: 400) && spot(0, 0, 2) == CGPoint(x: 320, y: 200) && spot(0, 0, 2, CGSize(width: 160, height: 100)) == .zero)
// a drag moves a zoomed picture to its edge, and scrolls with the rest
assert(PageMath.drag(.zero, by: CGSize(width: 0, height: -30), in: size, zoom: 1) == (.zero, CGSize(width: 0, height: -30)))
assert(PageMath.drag(CGSize(width: 150, height: 0), by: CGSize(width: 30, height: 10), in: size, zoom: 2) == (CGSize(width: 160, height: 10), CGSize(width: 20, height: 0)))
print("own browser ok")

// what comes with a picture: whole, or not at all
let told = #"{"type":"browser","source":"server","state":"idle","driver":"user","url":"https://a.example","image":null,"width":390,"height":700,"sharp":false,"after":1794500000001,"scroll":{"x":0,"y":40,"maxX":0,"maxY":900},"caret":{"x":10.5,"y":20,"right":200,"size":16,"weight":400,"color":"rgb(0, 0, 0)","kind":"mono","paper":"rgba(255, 255, 255, 0.5)"},"ts":1}"#
guard case .page(let t)? = own(told), let mark = t.told.caret else { fatalError("nothing told") }
assert(!t.sharp && t.told.after == 1794500000001)
assert(t.told.scroll == PageScrolled(x: 0, y: 40, maxX: 0, maxY: 900))
assert(mark.x == 10.5 && mark.kind == PageCaret.Kind.mono)
assert(mark.paper?.alpha == 0.5)
guard case .page(let odd)? = own(told.replacingOccurrences(of: #""rgb(0, 0, 0)""#, with: #""url(x)""#)) else { fatalError("no page") }
assert(odd.told.caret == nil && p.sharp && p.told == PageTold())
for bad in ["", "red", "rgb(1, 2)", "rgb(1, 2, 300)", "rgb(a, b, c)", "rgb(1, 2, 3", "#fff"] { assert(PageCaret.Paint(bad) == nil, bad) }

// scrolling: the picture goes along, less so once a picture has some of it, and no further than the page goes
var ahead = PageAhead(), now = 1000.0, n = 0
let shape = CGSize(width: 390, height: 700), mid = CGPoint(x: 100, y: 300)
func at(_ y: Double) -> PageScrolled { PageScrolled(x: 0, y: y, maxX: 0, maxY: 2000) }
@discardableResult func does(_ a: PageAhead.Act) -> Int { n = ahead.next(now); ahead.did(a, n, now); return n }
func drags(_ y: Double, _ p: CGPoint = mid) -> Int { does(.scroll(at: p, by: CGSize(width: 0, height: y))) }
func shows(_ y: Double?, after: Int? = nil, _ caret: PageCaret? = nil, sharp: Bool = false, url: String = "a") {
    ahead.shown(url: url, size: shape, sharp: sharp, PageTold(after: after, scroll: y.map(at), caret: caret))
}
assert(drags(50) >= 1000 && ahead.view == PageAhead.View(), "nothing moves that it knows nothing of")
shows(100, after: n); _ = drags(50); let last = drags(30)
assert(ahead.view.move.height == -80)
shows(150, after: last - 1); assert(ahead.view.move.height == -30)
shows(170); assert(ahead.view.move.height == -10, "a picture that only says where the page is")
shows(170, after: last); assert(ahead.view.move.height == -10, "one that says it a moment too soon")
shows(180, after: last); assert(ahead.view.move == .zero)
_ = drags(5000); assert(ahead.view.move.height == -1820); _ = drags(-9000); assert(ahead.view.move.height == 180)
now += 1600; assert(!ahead.tidy(now) && ahead.view.move == .zero, "what never came isn't waited for")
// a list of the page's own scrolled there, so the picture stays; somewhere else it goes along again
ahead = PageAhead(); shows(100, after: 1, sharp: true); shows(100, after: drags(50), sharp: true)
_ = drags(50); assert(ahead.view.move == .zero); _ = drags(50, CGPoint(x: 100, y: 600)); assert(ahead.view.move.height == -50)
shows(0, after: 1, url: "b"); assert(ahead.view.move == .zero, "another page starts afresh")

// letters: only where the server says the next one goes, and none kept from before it did
ahead = PageAhead(); shows(0, after: 1); does(.type("s")); assert(ahead.view == PageAhead.View())
shows(0, after: 1, mark); assert(ahead.view.text.isEmpty, "not kept for when there is a place")
does(.type("t")); assert(ahead.view.text.isEmpty, "nor one after it, whose place isn't known either")
shows(0, after: does(.type("u")), mark); does(.type("a")); let two = does(.type("b")); does(.type("🙂")); does(.delete)
assert(ahead.view.text == "ab" && ahead.view.caret == mark, "one it drew by itself it can take back")
shows(0, after: two - 1, mark); assert(ahead.view.text == "b")
shows(40); assert(ahead.view.text.isEmpty, "the page moved, and the cursor with it")
for act in [PageAhead.Act.other, .type("a\nb"), .type("\t")] {
    shows(0, after: does(.other), mark); does(.type("z")); assert(ahead.view.text == "z")
    let then = does(act), late = does(.type("q")); assert(ahead.view == PageAhead.View(), "after that the cursor can be in a password")
    shows(0, after: then - 1, mark); does(.type("q")); assert(ahead.view.text.isEmpty, "and until a picture has that")
    shows(0, after: late + 1, sharp: true); does(.type("q")); assert(ahead.view.text.isEmpty, "with no place in it, as for a password")
}
shows(0, after: does(.other), mark); does(.type("z")); now += 1600; assert(!ahead.tidy(now)); does(.type("z")); assert(ahead.view.text.isEmpty, "a letter that never came back: nobody knows where the cursor is")
shows(0, after: does(.other), mark); does(.type("z")); ahead.clear(); assert(ahead.view == PageAhead.View() && ahead.next(0) > n)
print("ahead of the server ok")

// The connection drops while you have control.
Task { @MainActor in
    @MainActor func check(_ ok: Bool, _ what: String) { if !ok { print("FAILED: \(what)"); exit(1) } }
    var lines: [Int?] = []
    let shown = OwnPage(url: "https://a.example", icon: nil, image: jpeg, width: 390, height: 700)
    @MainActor func inControl() async -> OwnBrowser {
        lines = []
        let b = OwnBrowser(send: { _ in true }, said: { lines.append($0) })
        for e in [OwnBrowserEvent.connected, .page(shown), .settled] { await b.hear(e) }
        b.take(); await b.hear(.control(ends: nil, question: nil))
        check(b.hold == .on && lines.isEmpty, "in control")
        await b.hear(.lost); await b.hear(.connected)
        return b
    }
    var b = await inControl(); await b.hear(.settled); await b.hear(.settled)
    check(b.hold == .none && lines == [nil], "it ended while the phone was away: said once")
    b = await inControl(); await b.hear(.ended(why: "away", seconds: 120)); await b.hear(.settled)
    check(b.hold == .none && lines == [120], "it says so itself on the way back: not a second time \(lines)")
    b = await inControl(); await b.hear(.lost); try? await Task.sleep(for: .milliseconds(300))
    check(b.page != nil && b.offline, "dropped again before the page came: it's the connection that's gone, not the page")
    await b.hear(.connected); try? await Task.sleep(for: .milliseconds(300)); check(b.page == nil, "back for good, and still no page")
    print("own browser's connection ok")
    exit(0)
}
dispatchMain()
SWIFT
} > "$T"
swift "$T"
