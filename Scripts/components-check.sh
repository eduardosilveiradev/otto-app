#!/bin/bash
# The components the server writes (Otto/Components.swift) and the notes line (Otto/Recorded.swift): every kind of the
# spec reads, an unknown kind or a bad field is nil so the text shows, one survives the thread file's save, a tap is
# matched to its row, the held label takes the words it says out of the text, and notes are worded as the owner asked.
# Runs the real models as a plain script (no simulator).
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
{
  echo 'import Foundation'
  echo '#if canImport(AppKit)'; echo 'import AppKit'; echo '#endif'
  sed -n '/^enum Sender:/,/^struct CalEvent:/p' Otto/Backend.swift | sed '$d'
  sed -n '/^struct Card: Codable/,/MARK: - Views/p' Otto/Cards.swift
  sed -n '/^struct RecordedCard/,/^}/p' Otto/Recorded.swift
  sed -n '/^\/\/ MARK: - Notes/,$p' Otto/Recorded.swift
  sed '/^import/d' Otto/Components.swift
  echo 'enum LiveBackend {'; sed -n '/static func date(_ s: String?)/,/^    }/p' Otto/LiveBackend.swift
  sed -n '/static let isoFormatters/,/^    }()/p' Otto/LiveBackend.swift; echo '}'
  cat <<'SWIFT'
struct CallRecord: Codable, Equatable {}
struct DashTrigger: Codable, Equatable {}
struct OTPCode: Codable, Equatable {}
enum ImageStore { static func data(_ id: UUID) -> Data? { nil } }
func day(_ s: String) -> String { s }

func read(_ json: String) -> Component { try! JSONDecoder().decode(Component.self, from: Data(json.utf8)) }
let when = "2026-12-24T10:00:00.000Z"
let good = [
    #"{"kind":"code","from":"Northside","code":"482915","expiresAt":"\#(when)"}"#,
    #"{"kind":"limit","provider":"Claude","window":"weekly","left":0.2,"resetsAt":"\#(when)"}"#,
    #"{"kind":"down","reason":"offline","kept":true,"detail":"d"}"#,
    #"{"kind":"back","from":"2026-12-24T08:00:00Z","to":"\#(when)","late":["a"]}"#,
    #"{"kind":"tidy","merged":1,"rewritten":4,"removed":0,"date":"2026-12-24"}"#,
    #"{"kind":"rules","total":9,"unused":[{"id":"r1","title":"A rule","scope":"school","lastUsed":null}]}"#,
    #"{"kind":"prs","count":2,"items":[{"repo":"garden","n":47,"title":"T","days":3,"state":"conflicts","action":"close PR garden#47"}]}"#,
    #"{"kind":"restart","steps":["/mcp"]}"#,
    #"{"kind":"update","state":"failed","why":"the tests"}"#,
    #"{"kind":"advisory","items":[{"package":"p","version":"1.0","severity":"high","summary":"s","url":"https://example.com/a"}]}"#,
    #"{"kind":"service","name":"Coding jobs","state":"down","since":"\#(when)"}"#,
    #"{"kind":"browsers","count":3,"gb":0.7}"#,
    #"{"kind":"charges","filed":[],"open":[{"merchant":"kiosk","count":1}],"categories":["food"]}"#,
    #"{"kind":"week","from":"2026-12-14","stats":[{"value":"12","label":"merged","delta":"2 more"}],"items":["one"]}"#,
    #"{"kind":"due","title":"T","when":"2026-12-24","loop":"n1"}"#,
    #"{"kind":"chapters","subject":"Geography","type":"written","date":"2026-12-24","says":"s"}"#,
    #"{"kind":"slower","trigger":"t1","title":"T","quietRuns":6,"options":["backoff t1 daily"]}"#,
    #"{"kind":"quiet","now":"00:00–07:00","suggested":{"from":"01:00","to":"10:30"}}"#,
    #"{"kind":"pair","code":"ABCD-EFGH","app":"An app","access":"full","expiresAt":"\#(when)"}"#,
    #"{"kind":"done","what":"Kept as it is"}"#,
    #"{"kind":"note","about":"Your flight","topic":"travel","tone":"info","text":"it leaves from gate 12"}"#,
    #"{"kind":"login","from":"Shop","opens":"shop.example","expiresAt":"\#(when)"}"#,
    #"{"kind":"masked","from":"Shop"}"#,
]
assert(good.count == 23)
for g in good {
    let c = read(g)
    assert(c.kind != nil, g)
    let back = try JSONDecoder().decode(Component.self, from: JSONEncoder().encode(c))
    if case .code? = c.kind { assert(back.kind == nil, "a code is never written down"); continue }
    assert(back == c && back.kind == c.kind, "saved with the thread: \(g)")
}
// Unknown, or a field that doesn't read: nothing to draw, never a throw.
for bad in [#"{"kind":"parcel-map"}"#, #"{"kind":"limit","left":"a fifth"}"#, #"{"kind":"limit","left":7}"#, #"{"kind":"code"}"#, #"{"kind":"rules","unused":[]}"#,
            #"{"kind":"quiet","now":"soon","suggested":"01:00-02:00"}"#, #"{"kind":"back","from":"x","to":"y"}"#, #"{"kind":"service","name":"n","state":"maybe"}"#,
            #"{"kind":"note","about":"a","topic":"otto","tone":"info"}"#, #"{"kind":"note","about":"a","topic":"otto","tone":"info","text":" "}"#,
            #"{"kind":"note","topic":"otto","tone":"info","text":"t"}"#, #"{"kind":"note","about":"a","tone":"info","text":"t"}"#,
            #"{"kind":"note","about":"a","topic":"otto","tone":"loud","text":"t"}"#, #"{"kind":"note","about":"a","topic":"otto","text":"t"}"#,
            #"{"kind":"login","from":"Shop","expiresAt":"\#(when)"}"#, #"{"kind":"login","from":"Shop","opens":" ","expiresAt":"\#(when)"}"#,
            #"{"kind":"login","from":"Shop","opens":"shop.example"}"#, #"{"kind":"login","from":"Shop","opens":"shop.example","expiresAt":"soon"}"#,
            #"{"kind":7}"#, "{}", "[]", "\"text\"", "3"] { assert(read(bad).kind == nil, bad) }
struct Row: Decodable { let text: String; let component: Component? }
assert(try! JSONDecoder().decode(Row.self, from: Data(#"{"text":"old server"}"#.utf8)).component == nil)
assert(try! JSONDecoder().decode(Row.self, from: Data(#"{"text":"t","component":"garbage"}"#.utf8)).component?.kind == nil)
// Somebody else's words: only web links, and no marks that turn text round.
if case .advisory(let a)? = read(#"{"kind":"advisory","items":[{"package":"p","severity":"low","url":"javascript:alert(1)"}]}"#).kind { assert(a[0].url == nil) } else { fatalError() }
if case .pair(_, let app, _, _)? = read("{\"kind\":\"pair\",\"code\":\"A\",\"app\":\"\u{202E}ottO\"}").kind { assert(app == "ottO") } else { fatalError() }

// A merchant goes back exactly as it came, whatever was left out to show it; a code too long to read isn't saved either.
if case .charges(_, let open, _)? = read("{\"kind\":\"charges\",\"open\":[{\"merchant\":\" \u{202E}kiosk\",\"count\":1}]}").kind { assert(open[0].name == "kiosk" && open[0].key == " \u{202E}kiosk") } else { fatalError() }
assert(String(decoding: try! JSONEncoder().encode(read(#"{"kind":"code","code":"0000-0000-0000-0000-0000-0000"}"#)), as: UTF8.self) == "{}")

// A tap goes to its own row, by its whole id, wherever it was made: r1 is not r12, garden#4 not garden#47.
func b(_ l: String, _ d: String) -> ActionButton { ActionButton(label: l, data: d) }
let rules = Message(from: .otto, text: "rules", buttons: [b("delete: A", "delete rule r1"), b("keep: A", "keep rule r1"), b("delete: B", "delete rule r12"), b("review", "review rulebook")],
                    component: read(#"{"kind":"rules","unused":[{"id":"r1","title":"A"},{"id":"r12","title":"B"}]}"#))
var m = rules
assert(m.buttons.about("r1").count == 2 && m.buttons.about("r12").count == 1 && m.buttons[0].verb == "Delete")
m.use("delete rule r1", label: "delete: A")
assert(m.used == ["r1": "delete: A"] && m.buttons.count == 4, "the other rows keep theirs")
m.use("keep rule r1", label: "keep: A")
assert(m.used == ["r1": "delete: A"], "the first answer stands")
m.use("delete rule r12", label: "delete: B", card: "rule:r12")
assert(m.used?["r12"] == "delete: B" && m.buttons.count == 4, "another device's tap names the row")
m.use("review rulebook", label: "review")
assert(m.buttons.isEmpty, "a button for all of them is one-shot, as before")
m = rules
m.spend("r1", ""); assert(m.used == ["r1": ""], "history knows only that it was answered")
m.spend("r1", "keep: A"); m.spend("r1", ""); assert(m.used == ["r1": "keep: A"], "and never takes the words away")
let pulls = read(#"{"kind":"prs","count":3,"items":[{"repo":"garden","n":4,"title":"A"},{"repo":"garden","n":47,"title":"B"},{"repo":"my-garden","n":4,"title":"C"}]}"#)
assert(pulls.row(of: "merge PR garden#47 @abc") == "garden#47" && pulls.row(of: "merge stack garden#4..#6 @a,b") == "garden#4" && pulls.row(of: "close PR my-garden#4") == "my-garden#4")
assert(pulls.row(of: "merge PR garden#470") == nil && pulls.row(named: "pr:garden#47") == "garden#47" && pulls.row(named: "pr:garden#5") == nil && pulls.row(named: "a4") == nil)
assert(b("merge the stack garden#4..#6", "x").verb == "Merge the stack garden#4..#6" && b("merge garden#4", "x").verb == "Merge" && b("send ✓", "x").verb == "Send")
// What the charges were, answered for all of them at once, is kept to say so.
m = Message(from: .otto, text: "charges", buttons: [b("all food", "money category c 0"), b("skip", "money category c skip")], component: read(#"{"kind":"charges","open":[{"merchant":"kiosk","count":1}],"categories":["food"]}"#))
m.use("money category c 0", label: "all food")
assert(m.used == ["charges": "all food"] && m.buttons.isEmpty)
// Rewritten with no component, a code that ran out stops being drawn; an edit that says nothing of the buttons leaves them.
m = Message(from: .otto, text: "code", buttons: [b("a", "a")], component: read(good[0]))
m.rewrite(Rewrite(id: "", text: "the code ran out"))
assert(m.component == nil && m.text == "the code ran out" && m.buttons.count == 1)
m.rewrite(Rewrite(id: "", text: "back", component: read(good[10]), buttons: []))
assert(m.component?.kind != nil && m.buttons.isEmpty)
// The edit a code gets when it runs out: the masked card takes its place, whether or not it says whose it was.
m = Message(from: .otto, text: "Northside: ••••••", buttons: [b("a", "a")], component: read(good[0]))
m.rewrite(Rewrite(id: "", text: "Northside: ••••••", component: read(#"{"kind":"masked","from":"Northside"}"#), buttons: []))
assert(m.component?.kind == .masked(from: "Northside") && m.buttons.isEmpty)
assert(read(#"{"kind":"masked","from":""}"#).kind == .masked(from: nil))
// A sign-in link: the site, both of them when it passes on, and when it ends.
if case .login("Shop", "click.example → shop.example", let ends)? = read(#"{"kind":"login","from":"Shop","opens":"click.example → shop.example","expiresAt":"\#(when)"}"#).kind { assert(ends == LiveBackend.date(when)) } else { fatalError() }
if case .login(nil, "shop.example", _)? = read(#"{"kind":"login","from":"","opens":"\u202eshop.example","expiresAt":"\#(when)"}"#).kind {} else { fatalError() }

// A note: every topic of the contract has a symbol of its own, one from a newer server a plain one, and all of them exist.
let topics = ["otto", "calendar", "travel", "people", "money", "mail", "parcel", "print", "memory", "saved", "computer", "app"]
let plain = Component.symbol("a topic from next year")
assert(Set(topics.map(Component.symbol)).union([plain]).count == 13)
#if canImport(AppKit)
for s in topics.map(Component.symbol) + [plain] { assert(NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil, s) }
#endif
if case .note(_, let topic, _, _)? = read(#"{"kind":"note","about":"a","topic":"a topic from next year","tone":"bad","text":"t"}"#).kind { assert(Component.symbol(topic) == plain) } else { fatalError() }
// All of its words, as long as the contract lets them be (10,000), less the marks that turn text round.
let longest = String(repeating: "all of it ", count: 1000)
if case .note(_, _, .good, let text)? = read("{\"kind\":\"note\",\"about\":\"a\",\"topic\":\"otto\",\"tone\":\"good\",\"text\":\"\u{202E}\(longest)\"}").kind { assert(text == longest.trimmingCharacters(in: .whitespaces)) } else { fatalError() }
// What folds is what runs past eight lines, by its length or by its own lines.
assert(!Component.folds("ok", perLine: 36) && !Component.folds(String(repeating: "a", count: 288), perLine: 36) && Component.folds(String(repeating: "a", count: 289), perLine: 36))
assert(Component.folds(String(repeating: "a\n", count: 8), perLine: 36) && Component.folds(String(repeating: "a", count: 113), perLine: 14))
// A tap uses its buttons as a set, "delete rule" too: it has no rows.
m = Message(from: .otto, text: "t", buttons: [b("delete: A", "delete rule r1"), b("keep: A", "keep rule r1")], component: read(good[20]))
m.use("delete rule r1", label: "delete: A")
assert(m.buttons.isEmpty && m.used == nil)

// Held: a flag with its reason beside it, or a reason on its own; the text loses only what the label says.
assert(Held(.bool(true), reason: "talking")?.words == "Held while we talked" && Held(.string("away"), reason: nil)?.reason == "away")
assert(Held(.bool(false), reason: "away") == nil && Held(nil, reason: "away") == nil && Held(.bool(true), reason: nil) != nil)
assert(Held.strip("done.\n\n(held while you were talking to me)") == "done." && Held.strip("(held while you were away)") == "(held while you were away)")
assert(Held.strip("he held while you were away") == "he held while you were away")

// Notes: the owner's words, one line for several, an older row's long title as the note itself.
func n(_ kind: String, _ title: String, _ detail: String? = nil, _ body: String? = nil, done: String? = nil, data: String = "x") -> RecordedCard {
    RecordedCard(kind: kind, id: title, title: title, detail: detail, body: body, action: .init(label: "x", data: data), done: done)
}
assert(RecordedCard.line([n("loop", "Opened a loop", nil, "the whole note")]) == "Opened a loop")
assert(RecordedCard.line([n("loop", "Opened a loop", "Due 2026-12-30")]) == "Opened a loop, due 2026-12-30")
assert(RecordedCard.line([n("loop", "Opened a loop"), n("fact", "Saved a memory")]) == "Opened a loop, saved a memory")
assert(RecordedCard.line([n("fact", "Saved a memory"), n("fact", "Saved a memory"), n("write", "Added to your calendar")]) == "Saved 2 memories, added to your calendar")
let old = n("loop", "Ask the landlord about the boiler, and everything else you said")
assert(old.noteTitle == "Opened a loop" && old.noteBody == old.title)
assert(n("loop", "Old one", done: "Done").noteTitle == "Closed a loop" && n("memory", "Old", done: "Forget it", data: "forget note x").noteTitle == "Asked to forget a memory")
assert(n("memory", "Old", done: "Forget it", data: "forget note x").noteOutcome == nil, "said once")
assert(n("write", "Bread course", "Calendar").noteTitle == "Added to your calendar" && !n("money", "€4").isNote && n("fact", "Saved a memory").isNote)
print("component checks passed")
SWIFT
} > "$T/check.swift"
swift -enable-bare-slash-regex "$T/check.swift"
