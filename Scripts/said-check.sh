#!/bin/bash
# Markdown in what Otto says: what's drawn, what never is a link, how a message looks while it's still being written, and
# the plain words it leaves for the clipboard, a quote, an alert and a voice. The same cases as the Mac app's
# scripts/markdown-check.mjs, where the two agree. Runs Said.swift as a plain program.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp Otto/Said.swift "$T/Said.swift"
cat > "$T/main.swift" <<'SWIFT'
import Foundation
var failed = 0
func eq(_ got: String, _ want: String, _ why: String = "") { if got != want { failed += 1; print("said: \(why.isEmpty ? want : why)\n   got \(got.debugDescription)\n  want \(want.debugDescription)") } }
func ok(_ c: Bool, _ why: String) { if !c { failed += 1; print("said:", why) } }

func ink(_ spans: [Said.Span]) -> String {
    spans.map { s in
        var t = s.text
        if s.code { t = "<code>\(t)</code>" }
        if s.italic { t = "<i>\(t)</i>" }
        if s.bold { t = "<b>\(t)</b>" }
        if s.strike { t = "<s>\(t)</s>" }
        if let l = s.link { t = "<a \(l)>\(t)</a>" }
        return t
    }.joined()
}
func mark(_ m: Said.Mark) -> String { switch m { case .bullet: "•"; case .number(let n): "\(n)."; case .task(let done): done ? "☑" : "☐" } }
func draw(_ blocks: [Said.Block]) -> String {
    blocks.map { b in
        switch b {
        case .words(let w): "<p>\(ink(w))</p>"
        case .heading(let w): "<h>\(ink(w))</h>"
        case .code(let c): "<pre>\(c)</pre>"
        case .quote(let q): "<q>\(draw(q))</q>"
        case .rule: "<hr>"
        case .list(let items): "<l>" + items.map { "{\(mark($0.mark)) \(ink($0.words))\(draw($0.blocks))}" }.joined() + "</l>"
        case .table(let rows): "<t>" + rows.map { $0.map(ink).joined(separator: "¦") }.joined(separator: "¶") + "</t>"
        }
    }.joined()
}
func draw(_ text: String) -> String { switch Said.read(text) { case .words(let w): ink(w); case .blocks(let b): draw(b) } }

// What Otto writes.
eq(draw("The build went **green** and *nobody* had to run `bun test`."), "The build went <b>green</b> and <i>nobody</i> had to run <code>bun test</code>.")
eq(draw("It’s in [the plan](https://example.com/plan?a=1&b=2)."), "It’s in <a https://example.com/plan?a=1&b=2>the plan</a>.")
eq(draw("Before you go:\n- keys\n- the *blue* bag\n  - its strap"), "<p>Before you go:</p><l>{• keys}{• the <i>blue</i> bag<l>{• its strap}</l>}</l>")
eq(draw("2. two\n3. three"), "<l>{2. two}{3. three}</l>")
eq(draw("- [x] paid\n- [ ] sent"), "<l>{☑ paid}{☐ sent}</l>")
eq(draw("Run\r\n```sh\r\nls *.md | wc -l\r\n```"), "<p>Run</p><pre>ls *.md | wc -l</pre>")
eq(draw("| a | b |\n|---|:-:|\n| **c** | d \\| e |\n| f |"), "<t>a¦b¶<b>c</b>¦d | e¶f¦</t>")
eq(draw("> so\n> - it\n\n---\n## Next ##"), "<q><p>so</p><l>{• it}</l></q><hr><h>Next</h>")
eq(draw("***both*** and **bold with *more* in it**"), "<b><i>both</i></b> and <b>bold with </b><b><i>more</i></b><b> in it</b>")
eq(draw("**_both_** **https://a.example/x** ~~no~~"), "<b><i>both</i></b> <a https://a.example/x><b>https://a.example/x</b></a> <s>no</s>")
eq(draw("**a *b***"), "<b>a </b><b><i>b</i></b>")
eq(draw("***a** b*"), "<b><i>a</i></b><i> b</i>")
eq(draw("See https://example.com/a_(b), www.example.com/x. And (https://example.com)."),
   "See <a https://example.com/a_(b)>https://example.com/a_(b)</a>, <a https://www.example.com/x>www.example.com/x</a>. And (<a https://example.com>https://example.com</a>).")

// Only words, and what only looks like markdown or HTML: as it was written, all of it.
for t in ["One\n\nTwo\n  three   spaced", "2 * 3 * 4 = 24, and 5*3*2 is 30", "a ** b ** c", "snake_case_name and __init__.py", "Costs 5* (*terms apply)", "#1 on the list",
          "-5 degrees", "~5 minutes", "Arrives 10.30", "a | b", "<script>alert(1)</script>", "<b onclick=\"x()\">hi</b>", "<!-- you never saw this -->", "[1]: https", "`", "[a]", "[a](", "\\",
          "C:\\dir\\file", "---", "```", "**", ""] {
    eq(draw(t), t); eq(Said.plain(t), t, "plain: \(t)"); eq(Said.plain(t, copy: true), t, "copied: \(t)")
}

// Only a web link is one to press.
for to in ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "data:text/html,hi", "file:///etc/passwd", "otto://pair?server=x", "mailto:you@example.com", "tel:123", "//example.com", "/etc/passwd",
           "https://bank.example@elsewhere.example/", "https://bank.example\\@elsewhere.example", "https:", "&#106;avascript:alert(1)", "\u{1}javascript:x"] {
    eq(draw("[a title](\(to))"), "[a title](\(to))")
}
eq(draw("![a](https://example.com/track.png)"), "<a https://example.com/track.png>a</a>", "a picture is a link: nothing is fetched by itself")
// A title that is an address shows the real one when it's another.
func shows(_ title: String, _ to: String) -> String { guard case .words(let w) = Said.read("[\(title)](\(to))") else { return "blocks" }; return w.map(\.text).joined() }
for t in ["https://bank.example", "www.bank.example", "bank.example", "bank.example/login", "bank.example:443", " bank.example ", "BANK.example", "**https://bank.example**", "\u{200B}https://bank.example",
          "help@bank.example", "https://bank.example@evil.example", "log in at https://bank.example/", " ", "\u{200B}"] { eq(shows(t, "https://evil.example/a"), "https://evil.example/a", "title: \(t)") }
eq(shows("bank.example", "https://www.bank.example/login"), "bank.example")
eq(shows("bank.example", "https://secure.bank.example/"), "bank.example")
eq(shows("bank.example", "https://notbank.example/"), "https://notbank.example/")
for t in ["README.md", "the docs", "Node.js", "v2.1", "report.pdf"] { eq(shows(t, "https://example.com/x"), t) }

// Letter by letter, as it's written: no mark shows and then goes, and what was drawn stays as it was.
let reply = "Two things for **Thursday**, both *small*:\n- Sign [the form](https://example.com/form?id=1) by `17:00`\n- Bring:\n  1. a **photo**\n  2. the _old_ card\n\nThen run\n```sh\nmake all\n# done\n```\nand that’s ***it***.\n\n| Day | Who |\n| --- | --- |\n| Fri | **Ada** |\n| Sat | Lin |\n\n> quoted ~~once~~\n\n## Later\n- [x] paid\n- [ ] sent\n\nMore at https://example.com/a_b_c"
func bare(_ text: String) -> String { draw(text).replacingOccurrences(of: "<a [^>]*>|<[^>]*>|[{}\n¦¶]", with: "", options: .regularExpression) }
for text in [reply, "Total\n- 20 EUR off\nand\n- 20 eggs\n- 30 € x\n\n- €5 y\n+ 3 z\n> 4 w\n> q\n> 5 r"] {
    let whole = bare(text)
    var had = ""
    for n in 1...text.count {
        let now = bare(Said.half(String(text.prefix(n))))
        ok(whole.hasPrefix(now) && now.hasPrefix(had), "it only grows: after \(String(text.prefix(n).suffix(20)).debugDescription), \(now.suffix(20).debugDescription)")
        had = now
    }
    eq(had, whole)
}
for (half, want) in [("a **bo", "a <b>bo</b>"), ("a *b", "a <i>b</i>"), ("a `b*", "a <code>b*</code>"), ("a [ti", "a ti"), ("a [title](htt", "a title"), ("a **b *c", "a <b>b </b><b><i>c</i></b>"),
                     ("x\n```js\nlet a", "<p>x</p><pre>let a</pre>"), ("a\n- ", "a"), ("- a\n- b **c", "<l>{• a}{• b <b>c</b>}</l>"), ("a\n| b | c |", "a")] { eq(draw(Said.half(half)), want, "half: \(half)") }
for t in [reply, "Done!", "See note [1]", "42", "Total:\n42", "2 * 3 * 4", "x < y", "Is it _that_?", "C:\\dir\\file", "Hi 👋", ""] { eq(Said.half(t), t, "whole: \(t)") }

// Plain words.
eq(Said.plain("**Two** things in [the plan](https://example.com/p):\n- `a_b`\n- *c*\n\n## Next\n> go\n```sh\nls *_*\n```\n1. x"), "Two things in the plan:\na_b\nc\n\nNext\ngo\nls *_*\n1. x")
eq(Said.plain("**Two** things in [the plan](https://example.com/p):\n- `a_b`\n  - [x] *c*\n1. x\n\n| a | b |\n|---|---|\n| **c** | d |\nhttps://example.com/x", copy: true),
   "Two things in the plan (https://example.com/p):\n• a_b\n  ☑ c\n1. x\n\na\tb\nc\td\nhttps://example.com/x")
// A sign is no mark, and an old price isn't a live one.
for t in ["+ 20 € delivery", "> 30 € is a lot", ">30 people", "- 20 € discount", "- €20 refund", "- 5 % off", "- 20 EUR off", "~~€30~~ €20", "from ~~€30~~"] {
    eq(Said.plain(t), t, "plain: \(t)"); eq(Said.plain(t, copy: true), t, "copied: \(t)")
    if !t.contains("~") { eq(draw(t), t) }
}
eq(Said.plain("~~**€30** each~~ and ~~gone~~"), "~~€30 each~~ and gone")
// A voice leaves the old price out, and VoiceOver says what it is.
eq(Said.plain("Now ~~€30~~ €20, was ~~**€40** each~~", struck: .dropped), "Now €20, was ")
eq(Said.plain("~~€30~~ €20", struck: .dropped), "€20")
eq(Said.plain("~~€30~~ €20, ~~gone~~", struck: .told), "(crossed out: €30) €20, gone")
eq(Said.plain("> ```\n> 30\n> ```"), "30")
eq(draw("- rent\n- 20 € fee\n- 3 eggs"), "<l>{• rent}{• 20 € fee}{• 3 eggs}</l>")
eq(draw("+ milk\n+ 2 eggs"), "<l>{• milk}{• 2 eggs}</l>")
eq(draw("> so\n> 30 in all"), "<q><p>so\n30 in all</p></q>")
eq(Said.plain("[https://bank.example](https://evil.example/)", copy: true), "https://evil.example/")
eq(Said.plain("[a **b** c](https://a.example/)", copy: true), "a b c (https://a.example/)")

// Words come from strangers through Otto: at their worst they hold nothing up. (Built without optimising, as here, it's many times slower than in the app.)
for bit in ["[", "![", "[![", "*", "**a ", "*a ", "_a ", "`", "``a", "` ``", "[a](", "(", "> ", "- ", "|", "| a ", "https://", "https://a.", "<https://", "\\", "~~a", "[a](https://a.b/(", "1. ", "***a", "a*", "www.",
            "\n- a\n", "```\n", "[a](b \"", "\n> - ", "*a **b ", "  - a\n", "[]", "[[a](https://a.example)", "https://a("] {
    let t = String(repeating: bit, count: 20_000 / bit.count), from = Date()
    _ = draw(t); _ = draw(Said.half(t)); _ = Said.plain(t, copy: true)
    let took = Date().timeIntervalSince(from)
    ok(took < 5, "\(bit.debugDescription) over and over: \(took) s")
}
_ = draw(Said.half(String(repeating: "[", count: 5000) + "a" + String(repeating: "](x", count: 5000)))   // deep, and it must not run out of stack
// Any soup of marks is read without a slip.
let bits = ["*", "**", "_", "`", "```", "\n", "- ", "1. ", "> ", "[", "]", "(", ")", "https://a.example", "a", " b", "|", "---", "#", " ", "\\", "~~", "!", "<", ">", "  "]
var seed: UInt64 = 7
func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
for _ in 0..<10_000 {
    let t = (0...roll(14)).map { _ in bits[roll(bits.count)] }.joined()
    _ = draw(t); _ = draw(Said.half(t)); _ = Said.plain(t); _ = Said.plain(t, copy: true)
}
if failed > 0 { print("said: \(failed) wrong"); exit(1) }
print("said ok")
SWIFT
swiftc -o "$T/check" "$T/Said.swift" "$T/main.swift"
"$T/check"
