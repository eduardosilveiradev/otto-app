import NaturalLanguage
import UIKit

/// The words of the active languages, by frequency. Each list is the top 30k of the
/// OpenSubtitles 2018 counts (hermitdave/FrequencyWords, CC BY-SA 4.0), so rank stands in
/// for probability. Two languages at once is the bilingual board: every lookup searches
/// both, and a word belongs to whichever ranks it higher. Swipes also read which word follows
/// which, counted in sentences by Tatoeba's contributors (tatoeba.org, CC BY 2.0 FR; see Scripts/keyboard-pairs.ts).
final class Lexicon {
    struct Entry {
        let word: String
        let rank: Int          // 0 = most common, across the languages it appears in
        let keys: [Character]  // the letter keys a swipe passes, repeats collapsed: "hello" → h e l o
        var langs: UInt8       // a bit per language of `Lexicon.langs` whose list has it; all bits for the user's own words
    }

    let langs: [Lang]
    private(set) var byWord: [String: Entry] = [:]          // folded form ("dont", "perche") → entry
    private var byEnds: [String: [Entry]] = [:]             // first+last key → entries, for swipes
    private var ranks: [String: [Int]] = [:]                // a word in several lists: its rank in each, as in `langs`
    private var sorted: [String] = []                       // every word, for prefix completions
    private var sortedRanks: [Int] = []                     // each sorted word's rank
    private var short: [String: [Character: CGFloat]] = [:] // nextLetters for prefixes up to two letters, worked out once
    private var exact = Set<String>()                       // every word as spelled, marks included
    private var pairs: [Int: UInt16] = [:]                  // hash of "come stai" → P(stai | come), in ten-thousandths (as strings: +4 MB)
    private var firsts = Set<String>()                      // words `pairs` knows what follows
    private var zipf: Double = 1                            // Σ 1/(rank+10): turns a rank into a probability
    private let checker = UITextChecker()
    private var spelled: [String: Bool] = [:]               // the spell checker's verdicts so far
    private let recognizer = NLLanguageRecognizer()
    private var odds: (text: String, p: [Double])?          // the language odds of the last text asked about

    init(langs: [Lang], bundle: Bundle = .main) {
        self.langs = langs
        for (i, lang) in langs.enumerated() {
            guard let url = bundle.url(forResource: "words-\(lang.rawValue)", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var rank = 0
            for line in text.split(separator: "\n") {
                let w = String(line)
                let key = Self.fold(w)
                exact.insert(w)
                if var old = byWord[key] {
                    if old.langs & (1 << i) == 0 {
                        let had = old
                        ranks[key, default: langs.indices.map { had.langs & (1 << $0) != 0 ? had.rank : .max }][i] = rank
                    }
                    if rank < old.rank { old = Entry(word: w, rank: rank, keys: Self.keys(w), langs: old.langs) }
                    old.langs |= 1 << i
                    byWord[key] = old
                } else {
                    byWord[key] = Entry(word: w, rank: rank, keys: Self.keys(w), langs: 1 << i)
                }
                rank += 1
            }
            if let url = bundle.url(forResource: "pairs-\(lang.rawValue)", withExtension: "txt"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    guard let cut = line.lastIndex(of: " "), let p = UInt16(line[line.index(after: cut)...]),
                          let first = line.firstIndex(of: " ") else { continue }
                    let k = String(line[..<cut]).hashValue
                    pairs[k] = max(pairs[k] ?? 0, p)
                    firsts.insert(String(line[..<first]))
                }
            }
        }
        zipf = byWord.values.reduce(0) { $0 + 1 / Double($1.rank + 10) }
        for e in byWord.values where e.keys.count >= 2 {
            byEnds[String([e.keys.first!, e.keys.last!]), default: []].append(e)
        }
        let all = byWord.values.sorted { $0.word < $1.word }
        sorted = all.map(\.word)
        sortedRanks = all.map(\.rank)
        // The long scans, a word's first two letters, read thousands of words: done here, off the main thread, not per key.
        for p in Set(sorted.flatMap { ["", String($0.prefix(1)), String($0.prefix(2))] }) { short[p] = scanNext(p) }
        // The spell checker and the language recognizer load their data on first use, 10–50 ms each in the simulator:
        // here, off the main thread, not on the first swipe.
        for i in langs.indices { _ = spellsRight("ok", in: 1 << i) }
        _ = languageOdds("warming up the recognizer")
    }

    /// How likely each letter key is to come next after `prefix`, the word typed so far, weighing the words that
    /// continue it by how common they are; the likeliest is 1. Empty when no known word continues it, so a name or a
    /// word the lists don't have gets no lean at all.
    func nextLetters(after prefix: String) -> [Character: CGFloat] {
        let p = prefix.lowercased()
        let out = short[p] ?? scanNext(p)
        // Italian elides: "l'a", "dell'e", "un'i" start a new word after the apostrophe, and the lists hardly have them whole.
        if out.isEmpty, let cut = p.lastIndex(of: "'") { return nextLetters(after: String(p[p.index(after: cut)...])) }
        return out
    }

    private func scanNext(_ p: String) -> [Character: CGFloat] {
        var w: [Character: CGFloat] = [:]
        var i = lowerBound(p)
        while i < sorted.count, sorted[i].hasPrefix(p) {
            // Rank stands in for frequency (Zipf); +10 keeps the top few words from drowning the rest.
            if let c = sorted[i].dropFirst(p.count).first, c != "'" { w[Layout.base(c), default: 0] += 1 / CGFloat(sortedRanks[i] + 10) }
            i += 1
        }
        let top = w.values.max() ?? 0
        return top > 0 ? w.mapValues { $0 / top } : [:]
    }

    private func lowerBound(_ p: String) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi { let mid = (lo + hi) / 2; if sorted[mid] < p { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    /// Lowercased, apostrophes dropped: what a word looks like typed without them.
    static func fold(_ w: String) -> String { w.lowercased().replacingOccurrences(of: "'", with: "") }

    static func keys(_ w: String) -> [Character] {
        var out: [Character] = []
        for ch in w.lowercased() where ch != "'" {
            let b = Layout.base(ch)
            if out.last != b { out.append(b) }
        }
        return out
    }

    func isKnown(_ word: String) -> Bool {
        let lower = word.lowercased()
        return exact.contains(lower) || spellsRight(lower)
    }

    /// The system spell checker's word, in any active language of `mask` (a bit per `langs`): the lists have names,
    /// typos and dropped accents ("perche") that it doesn't. Each check takes milliseconds (simulator), so verdicts are kept.
    private func spellsRight(_ lower: String, in mask: UInt8 = .max) -> Bool {
        let key = "\(mask) \(lower)"
        if let known = spelled[key] { return known }
        let ok = langs.indices.contains { i in
            mask & (1 << i) != 0 && checker.rangeOfMisspelledWord(in: lower, range: NSRange(location: 0, length: (lower as NSString).length),
                                                                  startingAt: 0, wrap: false, language: langs[i].checker).location == NSNotFound
        }
        if spelled.count > 2_000 { spelled = [:] }
        spelled[key] = ok
        return ok
    }

    /// A swipe reading the spell checker knows, in the languages whose list has it; the user's own words always.
    private func knows(_ e: Entry) -> Bool { e.langs == .max || spellsRight(e.word.lowercased(), in: e.langs) }

    /// A word for the bar: a common one, or one the spell checker knows (the lists hold junk like "yöu").
    func knows(_ word: String) -> Bool {
        guard let e = byWord[Self.fold(word.lowercased())] else { return true }   // the user's own
        return e.rank < 3_000 || knows(e)
    }

    /// Whether a word swiped after `text` goes right on from it, with no space: at the start, after an opening mark or a sign
    /// that belongs to the next word, and after an Italian elision ("l'" + "amico"). A word cut short ends in a vowel ("po'
    /// di") and keeps its space.
    func joins(_ text: String) -> Bool {
        guard let c = text.last, !c.isWhitespace, !"(\"“«@#/_".contains(c) else { return true }
        guard c == "'" || c == "’" else { return false }
        guard let prev = text.dropLast().last, prev.isLetter else { return true }   // an opening quote
        return langs.contains(.it) && !"aeiou".contains(Layout.base(prev))
    }

    /// Up to `limit` common words starting with `prefix`.
    func completions(_ prefix: String, limit: Int = 3) -> [String] {
        let p = prefix.lowercased()
        guard !p.isEmpty else { return [] }
        var found: [Entry] = []
        var i = lowerBound(p)
        while i < sorted.count, sorted[i].hasPrefix(p), found.count < 400 {
            if sorted[i] != p, let e = byWord[Self.fold(sorted[i])] { found.append(e) }
            i += 1
        }
        // Only words common enough to be meant: "hey" shouldn't offer "heywood".
        return found.filter { $0.rank < 8_000 }.sorted { $0.rank < $1.rank }.prefix(limit).map(\.word)
    }

    /// The word they most likely meant, or nil when what they typed is fine. `before`: the text up to and with that word.
    /// Conservative on purpose: a wrong autocorrect costs more than a missed one.
    func correction(for typed: String, before: String = "") -> String? {
        let lower = typed.lowercased()
        guard lower.count >= 1, lower.allSatisfy({ $0.isLetter || $0 == "'" }) else { return nil }
        if langs.contains(.en), lower == "i" { return italianArticle(before) ? nil : "I" }
        // An apostrophe is typed on purpose, and the lists have no word with one ("don't", "l'amico", "po'"): looked up,
        // each came back as its nearest word without it ("dont", "amico", "po").
        if lower.contains("'") { return nil }
        // "dont" → "don't", "perche" → "perché": the same letters, only marks missing.
        if let e = byWord[Self.fold(lower)], e.word != lower, !exact.contains(lower) { return e.word }
        if lower.count < 2 { return nil }
        if isKnown(lower) {
            // Valid but rare ("helo") next to something far more common ("hello"): iOS corrects these too.
            let mine = byWord[Self.fold(lower)].map { $0.word == lower ? $0.rank : Int.max } ?? Int.max
            guard let near = neighbors(lower, limit: 1).first, let e = byWord[Self.fold(near)],
                  e.rank < 3_000, mine > 15_000 else { return nil }
            return e.word
        }
        var best: Entry?
        if let near = neighbors(lower, limit: 1).first { best = byWord[Self.fold(near)] }
        if best == nil {
            for lang in langs {
                let guesses = checker.guesses(forWordRange: NSRange(location: 0, length: (lower as NSString).length),
                                              in: lower, language: lang.checker) ?? []
                if let g = guesses.first(where: { !$0.contains(" ") }), let e = byWord[Self.fold(g)], e.rank < 10_000 {
                    if best == nil || e.rank < best!.rank { best = e }
                }
            }
        }
        // A word cut short: "tonig" means "tonight" more than one edit's "toni".
        if lower.count >= 4, let done = completions(lower, limit: 1).first, let e = byWord[Self.fold(done)],
           e.rank < 5_000, best == nil || e.rank < best!.rank { best = e }
        return best?.word
    }

    /// Whether a lone "i" at the end of `text` is Italian's article ("vedo i bambini") and not English's "I". The word
    /// before it says, when only one of the two lists has it, or it's far commoner in one ("con", "per", "sono" are in the
    /// English list too, thousands of places down); else the text so far.
    private func italianArticle(_ text: String) -> Bool {
        guard let en = langs.firstIndex(of: .en), let it = langs.firstIndex(of: .it) else { return false }
        if let prev = word(before: String(text.dropLast())), let e = byWord[prev] {
            let inEn = e.langs & (1 << en) != 0, inIt = e.langs & (1 << it) != 0
            if inEn != inIt { return inIt }
            if inEn, let r = ranks[prev] {
                let times = Double(r[en] + 10) / Double(r[it] + 10)   // how much commoner in Italian
                if times >= 4 { return true }
                if times <= 0.25 { return false }
            }
        }
        let odds = languageOdds(text)
        return odds[it] > odds[en]
    }

    /// Common words one edit away, best first: fills the suggestion slots.
    func neighbors(_ word: String, limit: Int = 2) -> [String] {
        let lower = word.lowercased()
        // A missed double letter ("helo" → "hello") is the commonest slip there is; weigh it 5×.
        func score(_ e: Entry) -> Double {
            let doubled = e.word.count == lower.count + 1 && zip(e.word, e.word.dropFirst()).contains { $0 == $1 }
                && Self.fold(String(e.word)).replacingOccurrences(of: "(.)\\1", with: "$1", options: .regularExpression)
                    == lower.replacingOccurrences(of: "(.)\\1", with: "$1", options: .regularExpression)
            return Double(e.rank) / (doubled ? 5 : 1)
        }
        return edits(lower).compactMap { byWord[$0] }.filter { $0.word != lower && $0.rank < 12_000 }
            .sorted { score($0) < score($1) }.prefix(limit).map(\.word)
    }

    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyzàáâãçèéêìíîòóôõùúü")

    /// Everything one edit away (delete, swap, replace, insert), folded.
    private func edits(_ w: String) -> Set<String> {
        let c = Array(w)
        var out = Set<String>()
        for i in 0...c.count {
            if i < c.count { out.insert(String(c[..<i] + c[(i + 1)...])) }
            if i + 1 < c.count { var s = c; s.swapAt(i, i + 1); out.insert(String(s)) }
            for a in Self.alphabet {
                if i < c.count, a != c[i] { var s = c; s[i] = a; out.insert(String(s)) }
                var s = c; s.insert(a, at: i); out.insert(String(s))
            }
        }
        return Set(out.map(Self.fold))
    }

    // MARK: swipe

    /// A swipe's candidate words, each with how far the path strays from the line through its keys (in key widths),
    /// before any context: `rank` weighs them by what's being written.
    typealias Swipe = [(entry: Entry, shape: CGFloat)]

    /// A word a swipe may mean, and its cost: lower is likelier, in log10 units (1 = ten times less likely).
    struct Reading: Equatable { let word: String; let cost: Double }

    /// The words a swipe across the board may mean. `centers` maps each letter key to its middle; `unit` is a key's
    /// width; `extra` is the user's own words (names from their card, from UILexicon). A simplified SHARK²:
    /// candidates must start and end near the path's ends and pass each of their letters in order.
    func decode(path raw: [CGPoint], centers: [Character: CGPoint], unit: CGFloat, extra: [String] = []) -> Swipe {
        guard raw.count >= 2, unit > 0 else { return [] }
        let path = Self.densify(raw, step: unit / 4)
        let near = unit * 1.15
        func around(_ p: CGPoint) -> [Character] {
            centers.filter { $0.value.distance(to: p) < unit * 1.3 }.sorted { $0.value.distance(to: p) < $1.value.distance(to: p) }
                .prefix(3).map(\.key)
        }
        let starts = around(path.first!), ends = around(path.last!)
        let user = extra.map { Entry(word: $0, rank: 1_000, keys: Self.keys($0), langs: .max) }
            .filter { $0.keys.count >= 2 && starts.contains($0.keys.first!) && ends.contains($0.keys.last!) }
        var out: Swipe = []
        let userShape = Self.resample(path, n: 32)
        for cand in starts.flatMap({ s in ends.flatMap { byEnds[String([s, $0])] ?? [] } }) + user {
            let pts = cand.keys.compactMap { centers[$0] }
            guard pts.count == cand.keys.count, Self.passes(path, pts, within: near, inner: unit * Self.innerReach) else { continue }
            let ideal = Self.resample(pts, n: 32)
            var d: CGFloat = 0
            for i in 0..<32 { d += userShape[i].distance(to: ideal[i]) }
            out.append((cand, d / 32 / unit))
        }
        return out
    }

    /// A swipe's readings after `before`, the text it follows, best first: how well the path fits each word, how
    /// common the word is after the one before it, whether it's in the language being written, and, for the best,
    /// whether the spell checker knows it. The best always; the alternatives only when they're words people use
    /// (the bar asks `knows` of them, after the word has landed).
    func rank(_ swipe: Swipe, before: String) -> [Reading] {
        let prev = word(before: before), odds = languageOdds(before)
        var scored = swipe.map { c in (c.entry, Double(c.shape) * Self.shapeWeight + cost(of: c.entry, after: prev, odds: odds)) }
        scored.sort { $0.1 < $1.1 }
        // The spell checker (up to ~10 ms a word in the simulator) only where it can change the outcome: a rare best,
        // or a best that shares its path with another reading ("perche", "perché"). One it doesn't know drops back.
        var doubted = Set<String>()
        while let b = scored.first?.0, doubted.count < 3, !doubted.contains(b.word),
              b.rank > 3_000 || scored.prefix(3).contains(where: { $0.0.word != b.word && $0.0.keys == b.keys }) {
            doubted.insert(b.word)
            if knows(b) { break }
            scored[0].1 += 1
            scored.sort { $0.1 < $1.1 }
        }
        guard let best = scored.first else { return [] }
        return ([best] + scored.dropFirst().filter { $0.0.rank < 10_000 }.prefix(5)).map { Reading(word: $0.0.word, cost: $0.1) }
    }

    /// QuickPath's second look. `previous` is the last swipe's readings, `before` the text ahead of that word, and
    /// `swipe` the one just made. When the new word makes another reading of the previous one clearly likelier
    /// together ("se" + "you" → "see you"), that reading and the new word's readings; nil to leave it be.
    func revise(previous: [Reading], before: String, swipe: Swipe) -> (previous: String, readings: [Reading])? {
        var best: (word: String, readings: [Reading], cost: Double)?
        var kept = Double.infinity
        for a in previous.prefix(4) {
            let r = rank(swipe, before: before + a.word + " ")
            guard let top = r.first else { return nil }
            let joint = a.cost + top.cost
            if a == previous.first { kept = joint }
            if joint < best?.cost ?? .infinity { best = (a.word, r, joint) }
        }
        guard let best, best.word != previous.first?.word, best.cost + Self.reviseMargin < kept else { return nil }
        return (best.word, best.readings)
    }

    static let shapeWeight = 4.0
    static let innerReach: CGFloat = 1.8   // in key widths; 1.15 dropped a third of the words in hasty swipes
    static let reviseMargin = 0.5     // the other reading must be ~3× likelier together before a word changes
    static let pairWeight = 0.5       // how much the word before counts against how common a word is overall

    /// How unlikely `e` is after `prev` in a text in these language odds, in log10 units: how common the word is
    /// (its rank, Zipf), mixed with how often it follows `prev`, plus a cost when it's from a language not being written.
    private func cost(of e: Entry, after prev: String?, odds: [Double]) -> Double {
        let uni = 1 / (Double(e.rank + 10) * zipf)
        var p = uni
        if let prev, firsts.contains(prev) {
            p = Self.pairWeight * Double(pairs[(prev + " " + Self.fold(e.word)).hashValue] ?? 0) / 10_000 + (1 - Self.pairWeight) * uni
        }
        let lang = e.langs == .max ? 1 : odds.indices.filter { e.langs & (1 << $0) != 0 }.map { odds[$0] }.max() ?? 1
        return -log10(p) - log10(lang)
    }

    /// The word just before the cursor, as the pairs table spells it, or nil at a sentence's start.
    func word(before text: String) -> String? {
        var t = Substring(text)
        while let c = t.last, c.isWhitespace || c == "," { t = t.dropLast() }
        let tok = String(t.reversed().prefix { $0.isLetter || $0 == "'" }.reversed())
        guard !tok.isEmpty else { return nil }
        if byWord[Self.fold(tok)] != nil { return Self.fold(tok) }
        // An Italian elision ("l'amico") is the word after it.
        return tok.lastIndex(of: "'").map { Self.fold(String(tok[tok.index(after: $0)...])) }
    }

    /// Each active language's odds of being the one `text` is written in, relative to the likeliest (which is 1);
    /// all 1 when there's too little text to tell. Floored at 0.1: a word from the other language can still win.
    /// Read up to the last word: `revise` asks once per reading of that word, and one word barely moves the odds.
    func languageOdds(_ text: String) -> [Double] {
        var t = Substring(text)
        while t.last?.isWhitespace == true { t = t.dropLast() }
        while let c = t.last, !c.isWhitespace { t = t.dropLast() }
        let recent = String(t.suffix(160))
        if let o = odds, o.text == recent { return o.p }
        var p = langs.map { _ in 1.0 }
        if langs.count > 1, recent.filter(\.isLetter).count >= 6 {
            recognizer.reset()
            recognizer.languageConstraints = langs.map(\.nl)
            recognizer.processString(recent)
            let h = recognizer.languageHypotheses(withMaximum: langs.count)
            let top = h.values.max() ?? 0
            if top > 0 { p = langs.map { max(0.1, (h[$0.nl] ?? 0) / top) } }
        }
        odds = (recent, p)
        return p
    }

    /// Every key visited in order, each within `r` of some later point of the path; the middle keys within `inner`,
    /// since a quick swipe rounds its turns well short of them ("bene" barely reaches the top row).
    private static func passes(_ path: [CGPoint], _ keys: [CGPoint], within r: CGFloat, inner: CGFloat) -> Bool {
        var j = 0
        for (i, k) in keys.enumerated() {
            let reach = i == 0 || i == keys.count - 1 ? r : inner
            while j < path.count, path[j].distance(to: k) > reach { j += 1 }
            if j == path.count { return false }
        }
        return true
    }

    static func densify(_ pts: [CGPoint], step: CGFloat) -> [CGPoint] {
        var out = [pts[0]]
        for p in pts.dropFirst() {
            let a = out.last!, d = a.distance(to: p)
            if d > step {
                let n = Int(d / step)
                for i in 1...n { out.append(a.lerp(p, CGFloat(i) / CGFloat(n + 1))) }
            }
            out.append(p)
        }
        return out
    }

    /// `n` points evenly spaced along the polyline.
    static func resample(_ pts: [CGPoint], n: Int) -> [CGPoint] {
        if pts.count == 1 { return Array(repeating: pts[0], count: n) }
        var lengths: [CGFloat] = [0]
        for i in 1..<pts.count { lengths.append(lengths[i - 1] + pts[i - 1].distance(to: pts[i])) }
        let total = lengths.last!
        guard total > 0 else { return Array(repeating: pts[0], count: n) }
        var out: [CGPoint] = []
        var seg = 1
        for i in 0..<n {
            let t = total * CGFloat(i) / CGFloat(n - 1)
            while seg < pts.count - 1, lengths[seg] < t { seg += 1 }
            let span = lengths[seg] - lengths[seg - 1]
            out.append(pts[seg - 1].lerp(pts[seg], span > 0 ? (t - lengths[seg - 1]) / span : 0))
        }
        return out
    }
}

extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
    func lerp(_ p: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: x + (p.x - x) * t, y: y + (p.y - y) * t) }
}

extension Lang {
    var nl: NLLanguage { switch self { case .en: .english; case .it: .italian; case .pt: .portuguese } }
}
