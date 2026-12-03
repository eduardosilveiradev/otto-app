#!/bin/bash
# Slide-to-type (Lexicon.decode/rank/revise) on the real EN and IT word lists: swipes through everyday Italian and English
# phrases, each word traced along a wobbly, corner-cutting path from several fixed seeds, must decode to the word meant;
# a revision case and its negatives; and Portuguese stays out of Italian. Prints the accuracy over the whole set.
# Runs as a plain Swift script on the Mac (no simulator): UITextChecker is stood in for by NSSpellChecker.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
cp OttoKeyboard/words-*.txt OttoKeyboard/pairs-*.txt "$T/" 2>/dev/null || cp OttoKeyboard/words-*.txt "$T/"
LEXICON=${LEXICON:-OttoKeyboard/Lexicon.swift}
{ echo 'import AppKit'
  echo 'import NaturalLanguage'
  cat <<'SWIFT'
final class UITextChecker {
    func rangeOfMisspelledWord(in s: String, range: NSRange, startingAt: Int, wrap: Bool, language: String) -> NSRange {
        NSSpellChecker.shared.checkSpelling(of: s, startingAt: startingAt, language: language, wrap: wrap, inSpellDocumentWithTag: 0, wordCount: nil)
    }
    func guesses(forWordRange range: NSRange, in s: String, language: String) -> [String]? {
        NSSpellChecker.shared.guesses(forWordRange: range, in: s, language: language, inSpellDocumentWithTag: 0)
    }
}
SWIFT
  awk '/^enum Lang/,/^}/' OttoKeyboard/Style.swift
  grep -v '^import' OttoKeyboard/Layout.swift
  grep -v '^import' "$LEXICON"
  echo "let bundle = Bundle(path: \"$T\")!"
  cat <<'SWIFT'
// The letters page on a 402pt-wide board, laid out the way KeyboardView.layoutSubviews does it.
let W: CGFloat = 402, H: CGFloat = 216, gap: CGFloat = 6, rowGap: CGFloat = 11, side: CGFloat = 3, top: CGFloat = 8
let defs = Layout.rows(.letters, showGlobe: false)
let rowH = (H - top - 4 - rowGap * CGFloat(defs.count - 1)) / CGFloat(defs.count)
let unit = (W - 2 * side - 9 * gap) / 10
var centers: [Character: CGPoint] = [:]
for (r, row) in defs.enumerated() {
    let y = top + CGFloat(r) * (rowH + rowGap)
    func isChar(_ d: KeyDef) -> Bool { if case .char = d.kind { true } else { false } }
    let charW = row.filter(isChar).reduce(0) { $0 + $1.width * unit }
    let specials = row.filter { !isChar($0) }
    let free = W - 2 * side - gap * CGFloat(row.count - 1) - charW
    let specialUnits = specials.reduce(0) { $0 + $1.width }
    var x = specials.isEmpty ? (W - charW - gap * CGFloat(row.count - 1)) / 2 : side
    for d in row {
        let w = isChar(d) ? d.width * unit : free * d.width / specialUnits
        if case .char(let s) = d.kind { centers[Character(s)] = CGRect(x: x, y: y, width: w, height: rowH).integral.center }
        x += w + gap
    }
}
extension CGRect { var center: CGPoint { CGPoint(x: midX, y: midY) } }

// A finger's path through a word's keys: each key aimed at with an offset (σ of a key, at most twice σ), every
// turn rounded off from 0.6 of a key before it to 0.6 after, and sampled every 4pt, the way touchesMoved delivers it.
// Deterministic per seed.
var hastyRun = false
func trace(_ word: String, seed s: UInt64, sigma: CGFloat, hasty: Bool = hastyRun) -> [CGPoint] {
    var seed = s &* 2862933555777941757 &+ 3037000493
    func gauss() -> CGFloat {
        func u() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (CGFloat(seed >> 11) + 1) / CGFloat(1 << 53) }
        return sqrt(-2 * log(u())) * cos(2 * .pi * u())
    }
    func off() -> CGFloat { max(-2 * sigma, min(2 * sigma, gauss() * sigma)) * unit }
    let aim = Lexicon.keys(word).map { centers[$0]! }.map { CGPoint(x: $0.x + off(), y: $0.y + off()) }
    // Hasty: the corners cut by a quarter of each stroke, twice (Chaikin), so long zigzags miss their middle keys.
    if hasty {
        var pts = aim
        for _ in 0..<2 where pts.count > 2 {
            var cut = [pts[0]]
            for i in 0..<(pts.count - 1) { cut += [pts[i].lerp(pts[i + 1], 0.25), pts[i].lerp(pts[i + 1], 0.75)] }
            pts = cut + [pts.last!]
        }
        return Lexicon.densify(pts, step: 4)
    }
    var pts = [aim[0]]
    for i in 1..<aim.count {
        guard i + 1 < aim.count else { pts.append(aim[i]); break }
        let c = aim[i], a = c.lerp(aim[i - 1], min(0.5, 0.6 * unit / max(1, c.distance(to: aim[i - 1])))),
            b = c.lerp(aim[i + 1], min(0.5, 0.6 * unit / max(1, c.distance(to: aim[i + 1]))))
        for t in stride(from: CGFloat(0), through: 1, by: 0.25) {   // the quadratic curve a → (c) → b
            pts.append(CGPoint(x: (1 - t) * (1 - t) * a.x + 2 * (1 - t) * t * c.x + t * t * b.x,
                               y: (1 - t) * (1 - t) * a.y + 2 * (1 - t) * t * c.y + t * t * b.y))
        }
    }
    return Lexicon.densify(pts, step: 4)
}

let both = Lexicon(langs: [.en, .it], bundle: bundle), itpt = Lexicon(langs: [.it, .pt], bundle: bundle)
precondition(!both.byWord.isEmpty, "the word lists load")
SWIFT
  if [ -n "${ADAPTER:-}" ]; then cat "$ADAPTER"; else cat <<'SWIFT'
/// A phrase swiped a word at a time the way KeyboardViewController.swiped does it: each word read after the text so
/// far, and the word before it revised once when the new one makes another reading of it clearly likelier.
/// One-letter words are tapped. Returns each word as it first landed, and the text once the phrase is done.
func type(_ lex: Lexicon, _ words: [String], seed: UInt64, sigma: CGFloat) -> (first: [String], final: [String]) {
    var out: [String] = [], first: [String] = []
    var last: (at: Int, readings: [Lexicon.Reading], before: String)?
    for w in words {
        let before = out.isEmpty ? "" : out.joined(separator: " ") + " "
        guard Lexicon.keys(w).count >= 2 else { out.append(w); first.append(w); last = nil; continue }
        let swipe = lex.decode(path: trace(w, seed: seed, sigma: sigma), centers: centers, unit: unit)
        var r = lex.rank(swipe, before: before)
        if let l = last, let rev = lex.revise(previous: l.readings, before: l.before, swipe: swipe) {
            out[l.at] = rev.previous
            r = rev.readings
        }
        let got = r.first?.word ?? "–"
        last = (out.count, r, before)
        out.append(got); first.append(got)
    }
    return (first, out)
}
SWIFT
  fi
  cat <<'SWIFT'
// Everyday phrases. Accuracy counts the swiped words (two keys or more), as they first land and once the phrase is done.
let it = [
    "ciao come stai", "sto bene grazie", "dove sei adesso", "perché non vieni", "ci vediamo domani", "va bene a dopo",
    "che fai stasera", "buongiorno amore", "non lo so", "tutto bene", "arrivo tra poco", "ho fame", "andiamo al mare",
    "grazie mille", "quando torni", "mi manchi", "sono a casa", "buona notte", "hai visto il messaggio", "ti chiamo dopo",
]
let en = [
    "where are you", "see you later", "what are you doing", "thank you so much", "how was your day", "the best thing",
    "on my way", "let me know", "good morning", "call me when you can", "what time is it", "love you too",
    "are you coming tonight", "sounds good", "no problem", "be there soon", "have a nice day", "did you see the message",
]
let ptOnly: Set<String> = {
    func list(_ l: String) -> Set<String> { Set(try! String(contentsOfFile: bundle.path(forResource: "words-\(l)", ofType: "txt")!, encoding: .utf8).split(separator: "\n").map(String.init)) }
    return list("pt").subtracting(list("it")).subtracting(list("en"))
}()
let seeds: [UInt64] = Array(1...8)
func run(_ lex: Lexicon, _ phrases: [String], sigma: CGFloat) -> (first: Double, final: Double, pt: Int, fixed: Int, broke: Int, misses: [String]) {
    var firstHits = 0, finalHits = 0, total = 0, pt = 0, fixed = 0, broke = 0
    var misses: [String] = []
    for p in phrases {
        let words = p.split(separator: " ").map(String.init)
        for s in seeds {
            let got = type(lex, words, seed: s, sigma: sigma)
            for (i, w) in words.enumerated() where Lexicon.keys(w).count >= 2 {
                total += 1
                if got.first[i] == w { firstHits += 1 }
                if got.final[i] == w { finalHits += 1 } else { misses.append("\(w)→\(got.final[i])") }
                if ptOnly.contains(got.final[i]) { pt += 1 }
                if got.first[i] != got.final[i] { if got.final[i] == w { fixed += 1 } else if got.first[i] == w { broke += 1 } }
            }
        }
    }
    return (100 * Double(firstHits) / Double(total), 100 * Double(finalHits) / Double(total), pt, fixed, broke, misses)
}
var accuracy: [String: (final: Double, pt: Int)] = [:]
for (sigma, name, hasty) in [(CGFloat(0.2), "careful", false), (0.35, "sloppy", false), (0.25, "hasty", true)] {
    hastyRun = hasty
    let r = run(both, it + en, sigma: sigma), p = run(itpt, it, sigma: sigma)
    accuracy[name] = (r.final, p.pt)
    print(String(format: "%@ swipes (σ %.2f key), EN+IT board: %.1f%% as they land, %.1f%% after revisions (%d fixed, %d broken); IT+PT board, Italian: %.1f%%, %d Portuguese-only words",
                 name, sigma, r.first, r.final, r.fixed, r.broke, p.final, p.pt))
    if ProcessInfo.processInfo.environment["MISSES"] != nil {
        for (m, n) in Dictionary(grouping: r.misses + p.misses, by: { $0 }).mapValues(\.count).sorted(by: { $0.value > $1.value }) { print("  \(m) ×\(n)") }
    }
}
SWIFT
  [ -z "${ADAPTER:-}" ] && cat <<'SWIFT'
hastyRun = false
// Floors a few points under what this decoder gets (98.1, 97.2, 88.1%; main: 91.4, 85.5, 53.8%).
for (name, floor) in [("careful", 96.0), ("sloppy", 95.0), ("hasty", 84.0)] {
    precondition(accuracy[name]!.final >= floor, "\(name) swipes: \(accuracy[name]!.final)% under \(floor)%")
}
precondition(accuracy["careful"]!.pt + accuracy["sloppy"]!.pt <= 5, "Portuguese-only words in Italian on an IT+PT board")
if ProcessInfo.processInfo.environment["MISSES"] != nil {   // a miss is either dropped by decode's filters or outscored
    for (sigma, hasty) in [(CGFloat(0.35), false), (0.25, true)] {
        var dropped: [String] = [], total = 0
        for p in it + en { for w in p.split(separator: " ").map(String.init) where Lexicon.keys(w).count >= 2 { for s in seeds {
            total += 1
            if !both.decode(path: trace(w, seed: s, sigma: sigma, hasty: hasty), centers: centers, unit: unit).contains(where: { $0.entry.word == w }) { dropped.append(w) }
        } } }
        print("σ \(sigma)\(hasty ? " hasty" : ""): \(dropped.count)/\(total) never candidates:", Dictionary(grouping: dropped, by: { $0 }).mapValues(\.count).sorted { $0.value > $1.value }.prefix(15).map { "\($0.key)×\($0.value)" }.joined(separator: " "))
    }
}
func expect(_ got: String?, _ want: String?, _ why: String) { precondition(got == want, "\(why): got \(got ?? "nil"), want \(want ?? "nil")") }
func decode(_ lex: Lexicon, _ w: String, sigma: CGFloat = 0.05, extra: [String] = []) -> Lexicon.Swipe {
    lex.decode(path: trace(w, seed: 1, sigma: sigma), centers: centers, unit: unit, extra: extra)
}
// The six the owner named, on a steady path after a likely word before them.
for (w, before) in [("ciao", ""), ("come", "ciao "), ("stai", "ciao come "), ("the", "what is "), ("where", "hey "), ("perché", "ma ")] {
    expect(both.rank(decode(both, w), before: before).first?.word, w, "\(w) after \"\(before)\"")
}
// The spell checker splits the same path: "perche" is in the Italian list, but it's "perché".
expect(both.rank(decode(both, "perche"), before: "").first?.word, "perché", "perche's path reads perché")
// Rarer words still win on a clean path: frequency doesn't drown the shape.
for w in ["gelato", "tramonto", "keyboard", "jazz", "spaghetti", "wizard", "zucchero"] {
    expect(both.rank(decode(both, w), before: "").first?.word, w, "\(w) on a clean path")
}
// Revision: "se" at a message's start (s-e is "se" and "see"), then "you": "se" becomes "see", once.
let se = both.rank(decode(both, "see"), before: "")
expect(se.first?.word, "se", "s-e alone reads se")
let you = decode(both, "you")
expect(both.revise(previous: se, before: "", swipe: you)?.previous, "see", "se + you → see you")
expect(both.revise(previous: se, before: "", swipe: you)?.readings.first?.word, "you", "and you stays you")
// Not revised: a right word ("come" before "stai"), or a word whose other readings don't fit the next any better.
let come = both.rank(decode(both, "come"), before: "ciao ")
expect(both.revise(previous: come, before: "ciao ", swipe: decode(both, "stai")).map(\.previous), nil, "come stai stays")
let thank = both.rank(decode(both, "thank"), before: "")
expect(both.revise(previous: thank, before: "", swipe: decode(both, "you")).map(\.previous), nil, "thank you stays")
let ciao = both.rank(decode(both, "ciao"), before: "")
expect(both.revise(previous: ciao, before: "", swipe: decode(both, "come")).map(\.previous), nil, "ciao come stays")
// The language being written: on an IT+PT board, Italian text keeps Portuguese words out.
precondition(itpt.languageOdds("ciao, come stai? tutto bene ")[1] < 0.5, "Italian text: Portuguese is the long shot")
precondition(both.languageOdds("ciao").allSatisfy { $0 == 1 }, "too little text: no lean either way")
// The bar's alternatives: junk from the lists stays off it, common words and the user's own don't need the checker.
precondition(!both.knows("yöu") && both.knows("see") && both.knows("Zorvak"), "the bar's word check")
// The user's own words: a name the lists don't have.
expect(both.rank(decode(both, "zorvak", extra: ["Zorvak"]), before: "ciao ").first?.word, "Zorvak", "a name from the user's card")
print("keyboard swipe ok")
SWIFT
} > "$T/check.swift"
swift "$T/check.swift"
