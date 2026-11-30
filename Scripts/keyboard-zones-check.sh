#!/bin/bash
# The keyboard's tap zones (Layout.hit): every point of the board types a key, the nearest one; a touch in a key's
# core is that key whatever the lean; the lean toward likely letters takes up to Layout.reach of an unlikely
# neighbour, never its core; and off-centre taps (edge keys, between rows, between neighbours with a likely next
# letter) replay to the key meant. Runs OttoKeyboard/Layout.swift as a plain Swift script (no simulator).
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)/check.swift
{ cat OttoKeyboard/Layout.swift
  cat <<'SWIFT'
// The letters page on a 402pt-wide board, laid out the way KeyboardView.layoutSubviews does it.
let W: CGFloat = 402, H: CGFloat = 216, gap: CGFloat = 6, rowGap: CGFloat = 11, side: CGFloat = 3, top: CGFloat = 8
let defs = Layout.rows(.letters, showGlobe: false)
let rowH = (H - top - 4 - rowGap * CGFloat(defs.count - 1)) / CGFloat(defs.count)
let unit = (W - 2 * side - 9 * gap) / 10
func isChar(_ d: KeyDef) -> Bool { if case .char = d.kind { true } else { false } }
var rows: [[CGRect]] = []
for (r, row) in defs.enumerated() {
    let y = top + CGFloat(r) * (rowH + rowGap)
    let charW = row.filter(isChar).reduce(0) { $0 + $1.width * unit }
    let specials = row.filter { !isChar($0) }
    let free = W - 2 * side - gap * CGFloat(row.count - 1) - charW
    let specialUnits = specials.reduce(0) { $0 + $1.width }
    var x = specials.isEmpty ? (W - charW - gap * CGFloat(row.count - 1)) / 2 : side
    rows.append(row.map { d in
        let w = isChar(d) ? d.width * unit : free * d.width / specialUnits
        defer { x += w + gap }
        return CGRect(x: x, y: y, width: w, height: rowH).integral
    })
}
func name(_ h: (row: Int, key: Int)?) -> String {
    guard let h else { return "nil" }
    switch defs[h.row][h.key].kind { case .char(let s): return s; case .page: return "123"; case let k: return "\(k)" }
}
func at(_ x: CGFloat, _ y: CGFloat, _ likely: [[CGFloat]] = []) -> String { name(Layout.hit(CGPoint(x: x, y: y), rows: rows, likely: likely)) }
func lean(_ letters: [String: CGFloat]) -> [[CGFloat]] {
    defs.map { $0.map { if case .char(let s) = $0.kind { letters[s] ?? 0 } else { -1 } } }
}
func expect(_ got: String, _ want: String, _ why: String) { precondition(got == want, "\(why): got \(got), want \(want)") }

// Every point resolves, edges and the strips above and below included.
for y in stride(from: CGFloat(0), through: H, by: 1) { for x in stride(from: CGFloat(0), through: W, by: 1) {
    precondition(Layout.hit(CGPoint(x: x, y: y), rows: rows) != nil, "dead point \(x),\(y)")
} }

// Layer 1: the nearest key.
let q = rows[0][0], w = rows[0][1], a = rows[1][0], l = rows[1][8]
expect(at((q.maxX + w.minX) / 2 - 0.5, q.midY), "q", "the q|w gap splits at its middle (left half)")
expect(at((q.maxX + w.minX) / 2 + 0.5, q.midY), "w", "the q|w gap splits at its middle (right half)")
expect(at(0, q.midY), "q", "left screen edge")
expect(at(W, q.midY), "p", "right screen edge")
expect(at(1, a.midY), "a", "the a-l row's left margin belongs to a")
expect(at(W - 1, l.midY), "l", "the a-l row's right margin belongs to l")
expect(at(1, (q.maxY + a.minY) / 2 + 1), "a", "a's margin, just under the row boundary, is still a's")
expect(at(w.midX, 0), "w", "above the top row")
expect(at(W / 2, H), "space", "below the bottom row")
expect(at(1, rows[2][0].midY), "shift", "shift reaches the left edge")
expect(at(W - 1, rows[2].last!.midY), "delete", "delete reaches the right edge")
expect(at(0, H), "123", "123 reaches the bottom-left corner")
expect(at(W, H), "ret", "return reaches the bottom-right corner")
expect(at(w.midX, (w.maxY + rows[1][1].minY) / 2 - 0.5), "w", "the row gap splits at its middle (upper half)")

// Layer 2: the lean.
let toE = lean(["e": 1])
let e = rows[0][2]
let we = (w.maxX + e.minX) / 2
expect(at(we - 2, w.midY), "w", "no lean: left of the w|e middle is w")
expect(at(we - 2, w.midY, toE), "e", "a likely e takes the w|e gap past its middle")
expect(at(Layout.core(w).maxX + 0.5, w.midY, toE), "e", "a likely e takes w's outer 30%")
expect(at(Layout.core(w, reach: Layout.reach(for: toE)).maxX - 0.5, w.midY, toE), "w", "w's core stays w, however likely e is")

// Off-centre taps replayed: where a finger lands when it misses, and the key it meant.
struct Tap { let x: CGFloat, y: CGFloat; let likely: [String: CGFloat]; let want: String; let why: String }
let r1 = rows[1], r2 = rows[2]
let taps: [Tap] = [
    // "th|": e is likely, w and r aren't. A thumb lands 7pt inside w, or inside r.
    Tap(x: w.maxX - 7, y: e.midY, likely: ["e": 1, "a": 0.4, "i": 0.3, "r": 0.1], want: "e", why: "th|e, 7pt into w"),
    Tap(x: rows[0][3].minX + 7, y: e.midY, likely: ["e": 1, "a": 0.4, "i": 0.3, "r": 0.1], want: "e", why: "th|e, 7pt into r"),
    // "q|": u is all but certain; a tap on y's right side.
    Tap(x: rows[0][5].maxX - 7, y: rows[0][6].midY, likely: ["u": 1], want: "u", why: "q|u, 7pt into y"),
    // "al|": l (all) far ahead of s, w, m, r; a tap 6pt up into the row above, over o.
    Tap(x: r1[8].midX, y: rows[0][8].maxY - 6, likely: ["l": 1, "s": 0.5, "w": 0.3, "m": 0.3, "r": 0.3], want: "l", why: "al|l, 6pt up into o"),
    // Between rows, no lean: the row gap splits at its middle.
    Tap(x: r1[4].midX, y: (rows[0][4].maxY + r1[4].minY) / 2 + 1, likely: [:], want: "g", why: "row gap, lower half"),
    Tap(x: r1[4].midX, y: (rows[0][4].maxY + r1[4].minY) / 2 - 1, likely: [:], want: "t", why: "row gap, upper half"),
    // Edge keys, past the drawn key.
    Tap(x: 0.5, y: q.midY, likely: ["w": 1], want: "q", why: "q at the screen edge, w likely"),
    Tap(x: W - 0.5, y: rows[0][9].midY, likely: ["o": 1], want: "p", why: "p at the screen edge, o likely"),
    Tap(x: 0.5, y: a.midY, likely: [:], want: "a", why: "a's margin"),
    // Space, shift and delete never lose to the lean: a tap on space's top edge under a likely b is a space.
    Tap(x: rows[3][2].midX, y: rows[3][2].minY + 2, likely: ["b": 1, "n": 1, "v": 1], want: "space", why: "space's top edge, b/n/v likely"),
    Tap(x: rows[2][0].maxX - 2, y: rows[2][0].midY, likely: ["z": 1], want: "shift", why: "shift's right edge, z likely"),
    // Sure of the next letter (q → u, nothing else): the reach rises to 40%, so 12pt into y is still u.
    Tap(x: rows[0][5].maxX - 12, y: rows[0][6].midY, likely: ["u": 1], want: "u", why: "q|u (sure), 12pt into y"),
    // Unsure (three letters as likely as each other): 12pt into w stays w.
    Tap(x: w.maxX - 12, y: e.midY, likely: ["e": 1, "a": 1, "i": 1], want: "w", why: "unsure lean, 12pt into w"),
    // An unlikely letter typed on purpose: a tap in its middle still types it.
    Tap(x: w.midX, y: w.midY, likely: ["e": 1], want: "w", why: "w on purpose"),
]
for t in taps { expect(at(t.x, t.y, lean(t.likely)), t.want, t.why) }

// The bound: with any lean, a boundary moves at most half the gap plus `reach` of the neighbour, and never into a core.
var seed: UInt64 = 1
func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
for _ in 0..<200 {
    let likely = defs.map { $0.map { _ in rnd() } }
    for (r, row) in rows.enumerated() {
        for (k, f) in row.enumerated() {
            let c = Layout.core(f)
            let p = CGPoint(x: c.minX + rnd() * c.width, y: c.minY + rnd() * c.height)
            precondition(Layout.hit(p, rows: rows, likely: likely)! == (r, k), "a point in a key's core moved")
            if k + 1 < row.count {
                let n = row[k + 1]
                precondition(Layout.hit(CGPoint(x: Layout.core(f).maxX - 0.01, y: f.midY), rows: rows, likely: likely)! == (r, k), "lean reached a core")
                precondition(Layout.hit(CGPoint(x: Layout.core(n).minX + 0.01, y: n.midY), rows: rows, likely: likely)! == (r, k + 1), "lean reached a core")
            }
        }
    }
}
// The reach: 30% of a neighbour, 40% only when the likeliest letter carries 90% of the odds.
precondition(Layout.reach(for: lean(["e": 1, "a": 1, "i": 1])) == Layout.reach, "three-way tie: base reach")
precondition(Layout.reach(for: lean(["u": 1])) == Layout.sureReach, "one letter certain: the sure reach")
precondition(Layout.reach(for: lean([:])) == Layout.reach, "no lean: base reach")
// Sure lean never takes a neighbour's 40% core either.
let sure = lean(["e": 1])
precondition(Layout.hit(CGPoint(x: Layout.core(w, reach: Layout.sureReach).maxX - 0.01, y: w.midY), rows: rows, likely: sure)! == (0, 1), "sure lean reached w's core")
print("keyboard zones ok")
SWIFT
} > "$T"
swift "$T"
