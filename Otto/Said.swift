import Foundation

/// What Otto says, read as markdown: links with a title, lists, code, emphasis, and the headings, quotes and tables it
/// also writes. Read the way the Mac app reads it, so a message looks the same on both. Only words come out of here:
/// HTML is text like any other, nothing is fetched, and nothing a message holds is hidden. Drawn by SaidView; checked by
/// Scripts/said-check.sh, so nothing here needs more than Foundation.
///
/// The words come from strangers too, through Otto. Every search for the other end of a mark gives up once and for all when
/// there's none, so a message written to be slow isn't.
enum Said {
    /// Words with one look.
    struct Span: Equatable {
        var text: String
        var bold = false, italic = false, strike = false, code = false
        /// The web address it opens, as it was written.
        var link: String? = nil

        fileprivate func looks(like o: Span) -> Bool {
            bold == o.bold && italic == o.italic && strike == o.strike && code == o.code && link == o.link
        }
    }
    enum Mark: Equatable { case bullet, number(Int), task(done: Bool) }
    struct Item: Equatable { let mark: Mark; let words: [Span]; let blocks: [Block] }
    enum Block: Equatable {
        case words([Span]), heading([Span]), code(String), quote([Block]), rule, list([Item])
        /// Rows of cells, the head first, each row as long as the head.
        case table([[[Span]]])

        var isHeading: Bool { if case .heading = self { true } else { false } }
        /// It has something to read.
        fileprivate var shows: Bool {
            func any(_ words: [Span]) -> Bool { words.contains { $0.text.contains { !$0.isWhitespace } } }
            return switch self {
            case .words(let w), .heading(let w): any(w)
            case .code(let c): c.contains { !$0.isWhitespace }
            case .quote(let inner): inner.contains(where: \.shows)
            case .rule: false
            case .list(let items): items.contains { any($0.words) || $0.blocks.contains(where: \.shows) }
            case .table(let rows): rows.contains { $0.contains(where: any) }
            }
        }
    }
    /// A whole message: only words, with its spaces and line breaks as they were written, or blocks.
    enum Message: Equatable { case words([Span]), blocks([Block]) }

    static func read(_ text: String) -> Message {
        let text = lines(text)
        let all = blocks(text)
        if all.allSatisfy({ if case .words = $0 { true } else { false } }) { return .words(inline(text.joined(separator: "\n"))) }
        // Marks round nothing ("---", an empty fence) are the message: shown as they are, not as an empty bubble.
        return all.contains(where: \.shows) ? .blocks(all) : .words([Span(text: text.joined(separator: "\n"))])
    }

    /// Every stretch of words in it, in reading order. Code isn't one: nothing in it is a link.
    static func words(_ blocks: [Block]) -> [[Span]] {
        blocks.flatMap { b -> [[Span]] in
            switch b {
            case .words(let w), .heading(let w): [w]
            case .quote(let inner): words(inner)
            case .list(let items): items.flatMap { [$0.words] + words($0.blocks) }
            case .table(let rows): rows.flatMap { $0 }
            case .code, .rule: []
            }
        }
    }
    /// How many pieces it takes to draw.
    static func count(_ blocks: [Block]) -> Int {
        blocks.reduce(0) { n, b in
            switch b {
            case .quote(let inner): n + 1 + count(inner)
            case .list(let items): items.reduce(n) { $0 + 1 + count($1.blocks) }
            case .table(let rows): n + rows.reduce(0) { $0 + $1.count }
            default: n + 1
            }
        }
    }

    private static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }

    // MARK: Links

    /// The site an address opens, or nil for one that isn't to press: not the web, or one that hides its site behind a
    /// name (https://bank.example@elsewhere.example).
    static func site(_ address: String) -> String? {
        let low = address.prefix(8).lowercased()
        guard low.hasPrefix("https://") || low.hasPrefix("http://"),
              !address.unicodeScalars.contains(where: { $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }),
              let u = URL(string: address), u.user == nil, u.password == nil,
              let host = u.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        return host
    }
    private static func bare(_ site: String?) -> String? { site.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } }

    private static let files: Set<String> = ["c", "cc", "cpp", "css", "csv", "doc", "docx", "go", "h", "html", "htm", "java", "jpg", "jpeg", "js", "jsx",
                                             "json", "kt", "lock", "log", "md", "mdx", "mjs", "pdf", "php", "png", "ppt", "pptx", "py", "rb", "rs", "sh",
                                             "sql", "svg", "swift", "toml", "ts", "tsx", "txt", "xls", "xlsx", "yml", "yaml"]
    /// "README.md" and "Node.js": a file's name, though it could be a site's.
    static func isFileName(_ s: String) -> Bool {
        !s.contains("/") && !s.contains("@") && s.split(separator: ".").last.map { files.contains($0.lowercased()) } == true
    }

    /// A title that is an address, of another site than the one it opens, or that shows nothing at all.
    static func misleads(_ title: String, _ address: String) -> Bool {
        let seen = String(String.UnicodeScalarView(title.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        let words = seen.split(whereSeparator: \.isWhitespace).map(String.init), real = bare(site(address)) ?? ""
        guard let first = words.first else { return true }
        var said = false
        for w in words {
            let low = w.lowercased(), whole = low.hasPrefix("https://") || low.hasPrefix("http://")
            guard whole || low.hasPrefix("www.") else { continue }
            said = true
            let named = String(w.prefix { $0 != "…" })
            if bare(site(whole ? named : "https://" + named)) != real { return true }
        }
        guard !said, words.count == 1, !isFileName(first) else { return false }
        let mail = first.split(separator: "@", omittingEmptySubsequences: false)
        let host = (mail.count == 2 ? mail[1] : Substring(first)).prefix { !"/?#:".contains($0) }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }),
              let end = parts.last, end.count > 1, end.allSatisfy(\.isLetter) else { return false }
        guard let named = bare(site("https://" + host)) else { return true }
        return !(real == named || real.hasSuffix("." + named))
    }

    // MARK: Inside a line

    static func inline(_ text: String) -> [Span] {
        let r = Reader(Array(text))
        return r.spans(0, r.s.count)
    }

    /// Emphasis, code and links in a stretch of text. No mark reaches over a line break.
    fileprivate final class Reader {
        let s: [Character]
        /// For each "[", its "]" on the same line, or -1.
        let close: [Int]

        init(_ s: [Character]) {
            self.s = s
            var close = [Int](repeating: -1, count: s.count), open: [Int] = [], i = 0
            while i < s.count {
                switch s[i] {
                case "\\": i += 1
                case "\n": open.removeAll()
                case "[": open.append(i)
                case "]": if let o = open.popLast() { close[o] = i }
                default: break
                }
                i += 1
            }
            self.close = close
        }

        private static let escapable = Set("\\`*_{}[]()#+-.!~|>")
        /// What ends a sentence and not the address in it.
        private static let trailing = Set(".,;:!?'\"`*~”’»…")
        static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

        func at(_ i: Int, _ t: String) -> Bool {
            guard i >= 0, i + t.count <= s.count else { return false }
            return zip(s[i...], t).allSatisfy { $0 == $1 || $0.lowercased() == String($1) }
        }
        func web(_ i: Int) -> Bool { i < s.count && (s[i] == "h" || s[i] == "H") && (at(i, "http://") || at(i, "https://")) }

        /// The address in the round brackets that open at `i`, and where they end. A title in quotes after it is dropped.
        func address(_ i: Int, _ hi: Int) -> (raw: String, end: Int)? {
            var j = i + 1, inner = false
            loop: while j < hi {
                switch s[j] {
                case "(": if inner { return nil }; inner = true
                case ")": if !inner { break loop }; inner = false
                case let c where c.isWhitespace: break loop
                default: break
                }
                j += 1
            }
            guard !inner, j > i + 1, j < hi else { return nil }
            let raw = String(s[(i + 1)..<j])
            if s[j].isWhitespace {
                while j < hi, s[j].isWhitespace, s[j] != "\n" { j += 1 }
                guard j < hi, s[j] == "\"" else { return nil }
                j += 1
                while j < hi, s[j] != "\"", s[j] != "\n" { j += 1 }
                guard j < hi, s[j] == "\"" else { return nil }
                j += 1
            }
            return j < hi && s[j] == ")" ? (raw, j + 1) : nil
        }

        /// Where a bare address that starts at `i` ends: brackets are part of it when they close (…/Mercury_(planet)).
        private func addressEnd(_ i: Int, _ hi: Int) -> Int {
            var j = i, square = false
            while j < hi, !s[j].isWhitespace, !"<>)".contains(s[j]) {
                if s[j] == "(" {
                    var k = j + 1
                    while k < hi, !s[k].isWhitespace, !"<>()".contains(s[k]) { k += 1 }
                    guard k < hi, s[k] == ")" else { break }
                    j = k + 1
                    continue
                }
                if s[j] == "[" { square = true }
                j += 1
            }
            while j > i, Self.trailing.contains(s[j - 1]) || (s[j - 1] == "]" && !square) || (s[j - 1] == "_" && i > 0 && s[i - 1] == "_") { j -= 1 }
            return j
        }

        /// Whether a run of marks can open or close: they hug their words ("2 * 3 * 4" keeps its signs), and one star or an
        /// underscore stays out of the middle of a word (snake_case, __init__.py).
        func flanks(_ i: Int, _ n: Int, _ lo: Int, _ hi: Int) -> (open: Bool, shut: Bool) {
            guard n <= 3, s[i] != "~" || n == 2 else { return (false, false) }
            let before = i > lo ? s[i - 1] : nil, after = i + n < hi ? s[i + n] : nil
            let lone = s[i] == "_" || n == 1
            let open = after.map { !$0.isWhitespace } == true && !(lone && before.map(Self.isWord) == true)
            let shut = before.map { !$0.isWhitespace } == true && !(lone && after.map(Self.isWord) == true)
                && !(s[i] == "_" && after == "." && i + n + 1 < hi && Self.isWord(s[i + n + 1]))
            return (open, shut)
        }

        func run(_ i: Int, _ hi: Int) -> Int {
            var n = 1
            while i + n < hi, s[i + n] == s[i] { n += 1 }
            return n
        }

        private enum Kind: Hashable { case bold, italic, strike }
        /// A run of marks, and what's found to start and end at it. What pairs with nothing is written as it is.
        private struct Run { let mark: Character; var left: Int; var open: Bool, shut: Bool; var starts: [Kind] = [], ends: [Kind] = [] }
        private enum Node { case span(Span), run(Int) }

        /// `links` off inside a link's title, where another link is only its words.
        func spans(_ lo: Int, _ hi: Int, links: Bool = true, depth: Int = 0) -> [Span] {
            var nodes: [Node] = [], runs: [Run] = [], first = 0, text = ""
            /// The lengths of backtick runs with no equal further on in this line.
            var lonely = Set<Int>()
            func flush() { if !text.isEmpty { nodes.append(.span(Span(text: text))); text = "" } }
            func link(_ raw: String, _ kids: [Span]) {
                flush()
                guard links else { for k in kids { nodes.append(.span(k)) }; return }
                if misleads(kids.map(\.text).joined(), raw) {
                    let real = URL(string: raw)?.absoluteString ?? raw
                    nodes.append(.span(Span(text: real, link: raw)))
                } else {
                    for var k in kids { k.link = raw; nodes.append(.span(k)) }
                }
            }
            /// Pairs up the marks of the line that ends here.
            func settle() {
                var floor: [String: Int] = [:]
                for c in first..<runs.count {
                    while runs[c].shut, runs[c].left > 0 {
                        let key = "\(runs[c].mark)\(runs[c].left)", least = floor[key] ?? first
                        var o = c - 1
                        while o >= least, !(runs[o].open && runs[o].left > 0 && runs[o].mark == runs[c].mark
                                            && (runs[o].left == runs[c].left || runs[o].left == 3 || runs[c].left == 3)) { o -= 1 }
                        guard o >= least else { floor[key] = c; break }
                        let n = min(runs[o].left, runs[c].left, 2)
                        let kind: Kind = runs[c].mark == "~" ? .strike : n == 2 ? .bold : .italic
                        for k in (o + 1)..<c { runs[k].open = false; runs[k].shut = false }
                        runs[o].starts.append(kind); runs[o].left -= n
                        runs[c].ends.append(kind); runs[c].left -= n
                    }
                }
                first = runs.count
            }

            var i = lo
            while i < hi {
                let c = s[i]
                switch c {
                case "\n":
                    text.append(c); flush(); settle(); lonely.removeAll(); i += 1
                    continue
                case "\\" where i + 1 < hi && Self.escapable.contains(s[i + 1]):
                    text.append(s[i + 1]); i += 2
                    continue
                case "`":
                    let n = run(i, hi)
                    var end: Int?
                    if !lonely.contains(n) {
                        var j = i + n
                        while j < hi, s[j] != "\n" {
                            guard s[j] == "`" else { j += 1; continue }
                            let m = run(j, hi)
                            if m == n { end = j; break }
                            j += m
                        }
                        if end == nil { lonely.insert(n) }
                    }
                    guard let end else { text += String(repeating: "`", count: n); i += n; continue }
                    var a = i + n, b = end
                    if n > 1, b - a > 2, s[a] == " ", s[b - 1] == " " { a += 1; b -= 1 }
                    flush()
                    nodes.append(.span(Span(text: String(s[a..<b]), code: true)))
                    i = end + n
                    continue
                case "[", "!":
                    // A picture is a link to it: nothing in a message fetches one by itself.
                    let picture = c == "!", from = picture ? i + 1 : i
                    guard from < hi, s[from] == "[" else { break }
                    let j = close[from]
                    guard j > 0, j + 1 < hi, s[j + 1] == "(", picture || j > from + 1, let to = address(j + 1, hi) else { break }
                    if site(to.raw) == nil {
                        text += String(s[i..<to.end])   // any other kind of link stays as it was written
                    } else {
                        let title = String(s[(from + 1)..<j])
                        link(to.raw, picture ? [Span(text: title.isEmpty ? "image" : title)] : depth < 8 ? spans(from + 1, j, links: false, depth: depth + 1) : [Span(text: title)])
                    }
                    i = to.end
                    continue
                case "<" where web(i + 1):
                    var j = i + 1
                    while j < hi, !s[j].isWhitespace, s[j] != ">", s[j] != "<" { j += 1 }
                    let raw = String(s[(i + 1)..<j])
                    guard j < hi, s[j] == ">", site(raw) != nil else { break }
                    link(raw, [Span(text: raw)])
                    i = j + 1
                    continue
                case "h" where web(i), "H" where web(i):
                    let j = max(addressEnd(i, hi), i + 1), raw = String(s[i..<j])
                    if site(raw) != nil { link(raw, [Span(text: raw)]) } else { text += raw }
                    i = j
                    continue
                case "w" where at(i, "www.") && starts(i, lo), "W" where at(i, "www.") && starts(i, lo):
                    let j = max(addressEnd(i, hi), i + 1), raw = String(s[i..<j])
                    // With a name and an ending: "www.example" alone is no address.
                    if raw.prefix(while: { $0 != "/" }).split(separator: ".").count > 2, site("https://" + raw) != nil { link("https://" + raw, [Span(text: raw)]) } else { text += raw }
                    i = j
                    continue
                case "*", "_", "~":
                    let n = run(i, hi), f = flanks(i, n, lo, hi)
                    if f.open || f.shut {
                        flush()
                        nodes.append(.run(runs.count))
                        runs.append(Run(mark: c, left: n, open: f.open, shut: f.shut))
                    } else { text += String(repeating: c, count: n) }
                    i += n
                    continue
                default: break
                }
                text.append(c); i += 1
            }
            flush(); settle()

            var on: [Kind: Int] = [:], out: [Span] = []
            func put(_ span: Span) {
                guard !span.text.isEmpty else { return }
                var p = span
                p.bold = p.bold || on[.bold, default: 0] > 0
                p.italic = p.italic || on[.italic, default: 0] > 0
                p.strike = p.strike || on[.strike, default: 0] > 0
                if let last = out.last, last.looks(like: p) { out[out.count - 1].text += p.text } else { out.append(p) }
            }
            for n in nodes {
                switch n {
                case .span(let p): put(p)
                case .run(let r):
                    for k in runs[r].ends { on[k, default: 0] -= 1 }
                    put(Span(text: String(repeating: runs[r].mark, count: runs[r].left)))
                    for k in runs[r].starts { on[k, default: 0] += 1 }
                }
            }
            return out
        }
        /// Not inside a word or another address.
        private func starts(_ i: Int, _ lo: Int) -> Bool { i <= lo || s[i - 1] == "_" || !(Self.isWord(s[i - 1]) || "/@.-".contains(s[i - 1])) }
    }

    // MARK: Lines

    private static func isBlank(_ l: String) -> Bool { l.allSatisfy(\.isWhitespace) }
    private static func trimmed(_ l: String) -> Substring { l.drop(while: \.isWhitespace) }
    private static func spaces(_ l: String) -> Int { l.prefix(while: \.isWhitespace).count }
    /// How far in it starts, a tab as four.
    private static func indent(_ l: String) -> Int { l.prefix(while: \.isWhitespace).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    private struct ListLine { let indent: Int; let marker: String; let rest: String; var ordered: Bool { marker.count > 1 } }
    private static let codes = ["EUR", "USD", "GBP", "CHF"]
    private static func isAmountStart(_ c: Character?) -> Bool { c.map { $0.isCurrencySymbol || ($0.isASCII && $0.isNumber) } == true }
    /// Whether it starts with an amount a minus could stand before ("20 €", "$5", "5 %"), or nil while that can't be told yet.
    private static func amount(_ t: Substring) -> Bool? {
        guard let c = t.first, isAmountStart(c) else { return false }
        if c.isCurrencySymbol { return true }
        let unit = t.drop { ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }.drop(while: \.isWhitespace)
        guard let u = unit.first else { return nil }
        if u.isCurrencySymbol || u == "%" || u == "°" || codes.contains(where: { unit.hasPrefix($0) }) { return true }
        return codes.contains { $0.hasPrefix(unit) } ? nil : false
    }
    /// The item a line starts, unless its mark is a sign: "+ 20 €" and "- 5 %" keep theirs. `inside` a list it's an item
    /// all the same.
    private static func listLine(_ l: String, inside: Bool = false) -> ListLine? {
        let t = trimmed(l)
        guard let c = t.first else { return nil }
        let marker: Substring
        if "-*+".contains(c) { marker = t.prefix(1) } else {
            let n = t.prefix { $0.isASCII && $0.isNumber }.count
            guard (1...9).contains(n), let dot = t.dropFirst(n).first, dot == "." || dot == ")" else { return nil }
            marker = t.prefix(n + 1)
        }
        let rest = t.dropFirst(marker.count)
        guard rest.first?.isWhitespace == true else { return nil }
        let words = rest.drop(while: \.isWhitespace)
        if !inside, (c == "+" && isAmountStart(words.first)) || (c == "-" && amount(words) == true) { return nil }
        return ListLine(indent: indent(l), marker: String(marker), rest: String(words))
    }
    /// "[x] paid": whether it's done, and the words.
    private static func task(_ t: String) -> (done: Bool?, words: String) {
        for (box, done) in [("[ ]", false), ("[x]", true), ("[X]", true)] where t.hasPrefix(box) && t.dropFirst(3).first?.isWhitespace == true {
            return (done, String(t.dropFirst(3).drop(while: \.isWhitespace)))
        }
        return (nil, t)
    }
    private static func heading(_ l: String) -> String? {
        let t = trimmed(l), n = t.prefix { $0 == "#" }.count
        guard spaces(l) < 4, (1...6).contains(n), t.dropFirst(n).first?.isWhitespace == true else { return nil }
        var words = t.dropFirst(n).trimmingCharacters(in: .whitespaces)
        // "## Later ##" is the same heading.
        let end = words.reversed().prefix { $0 == "#" }.count
        if end > 0, end == words.count || words.dropLast(end).last?.isWhitespace == true { words = words.dropLast(end).trimmingCharacters(in: .whitespaces) }
        return words
    }
    /// A quoted line without its mark. "> 30 €" is more than 30, not a quote, unless it's `inside` one.
    private static func quoted(_ l: String, inside: Bool = false) -> String? {
        let t = trimmed(l)
        guard spaces(l) < 4, t.first == ">", inside || !isAmountStart(t.dropFirst().first { !$0.isWhitespace }) else { return nil }
        return String(t.dropFirst().first == " " ? t.dropFirst(2) : t.dropFirst())
    }
    private static func isRule(_ l: String) -> Bool {
        let t = l.filter { !$0.isWhitespace }
        guard spaces(l) < 4, t.count > 2, let c = t.first, "-*_".contains(c) else { return false }
        return t.allSatisfy { $0 == c }
    }
    private struct Fence {
        let mark: Character, count: Int
        func shuts(_ l: String) -> Bool { let t = l.trimmingCharacters(in: .whitespaces); return t.count >= count && t.allSatisfy { $0 == mark } }
    }
    private static func fence(_ l: String) -> Fence? {
        let t = trimmed(l)
        guard let c = t.first, c == "`" || c == "~" else { return nil }
        let n = t.prefix { $0 == c }.count
        return n > 2 && !t.dropFirst(n).contains("`") ? Fence(mark: c, count: n) : nil
    }
    private static func cells(_ row: String) -> [String] {
        var r = Substring(row.trimmingCharacters(in: .whitespaces))
        if r.first == "|" { r = r.dropFirst() }
        var out = [""], escaped = false
        for c in r {
            if escaped { out[out.count - 1] += c == "|" ? "|" : "\\\(c)"; escaped = false }
            else if c == "\\" { escaped = true }
            else if c == "|" { out.append("") }
            else { out[out.count - 1].append(c) }
        }
        if escaped { out[out.count - 1] += "\\" }
        if out.count > 1, r.last == "|", out[out.count - 1].isEmpty { out.removeLast() }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }
    private static func isTable(_ ls: [String], _ i: Int) -> Bool {
        guard ls[i].contains("|"), i + 1 < ls.count else { return false }
        let l = ls[i + 1]
        return l.contains("|") && l.contains("-") && l.allSatisfy { "|:- \t".contains($0) } && cells(l).allSatisfy { cell in
            var c = Substring(cell)
            if c.first == ":" { c = c.dropFirst() }
            if c.last == ":" { c = c.dropLast() }
            return !c.isEmpty && c.allSatisfy { $0 == "-" }
        }
    }
    private static func startsBlock(_ ls: [String], _ i: Int) -> Bool {
        fence(ls[i]) != nil || heading(ls[i]) != nil || quoted(ls[i]) != nil || isRule(ls[i]) || listLine(ls[i]) != nil || isTable(ls, i)
    }

    private static func blocks(_ ls: [String], depth: Int = 0) -> [Block] {
        var out: [Block] = [], i = 0
        while i < ls.count {
            let l = ls[i]
            if let f = fence(l) {
                var code: [String] = []
                i += 1
                while i < ls.count, !f.shuts(ls[i]) { code.append(ls[i]); i += 1 }
                i += 1
                out.append(.code(code.joined(separator: "\n")))
            } else if isRule(l) {
                out.append(.rule); i += 1
            } else if let h = heading(l) {
                out.append(.heading(inline(h))); i += 1
            } else if depth < 8, quoted(l) != nil {
                var inner: [String] = []
                while i < ls.count, let q = quoted(ls[i], inside: true) { inner.append(q); i += 1 }
                out.append(.quote(blocks(inner, depth: depth + 1)))
            } else if isTable(ls, i) {
                let head = cells(l)
                var rows = [head]
                i += 2
                while i < ls.count, !isBlank(ls[i]), ls[i].contains("|") { rows.append(cells(ls[i])); i += 1 }
                out.append(.table(rows.map { r in head.indices.map { $0 < r.count ? inline(r[$0]) : [] } }))
            } else if depth < 8, let top = listLine(l) {
                out.append(.list(items(ls, &i, top, depth)))
            } else if isBlank(l) {
                i += 1
            } else {
                var words: [String] = []
                repeat { words.append(ls[i]); i += 1 } while i < ls.count && !isBlank(ls[i]) && !startsBlock(ls, i)
                out.append(.words(inline(words.joined(separator: "\n"))))
            }
        }
        return out
    }

    /// The items of the list that starts at `i` with `top`, and what's indented under each.
    private static func items(_ ls: [String], _ i: inout Int, _ top: ListLine, _ depth: Int) -> [Item] {
        var items: [Item] = []
        let from = Int(top.marker.dropLast()) ?? 1
        while i < ls.count, let m = listLine(ls[i], inside: true), !isRule(ls[i]), m.indent == top.indent, m.ordered == top.ordered {
            let pad = m.indent + m.marker.count + 1, (done, words) = task(m.rest)
            var text = [words], under: [String] = []
            i += 1
            while i < ls.count {
                let x = ls[i], n = indent(x)
                if isBlank(x) {
                    // An empty line ends the item, unless what's next is indented under it.
                    guard i + 1 < ls.count, !isBlank(ls[i + 1]), indent(ls[i + 1]) >= pad else { break }
                    under.append("")
                } else if n >= pad || (n > m.indent && listLine(x, inside: true) != nil) {
                    under.append(String(x.dropFirst(min(pad, spaces(x)))))
                } else if under.isEmpty, !startsBlock(ls, i), listLine(x, inside: true) == nil {
                    text.append(x.trimmingCharacters(in: .whitespaces))
                } else { break }
                i += 1
            }
            let mark: Mark = top.ordered ? .number(from + items.count) : done.map { Mark.task(done: $0) } ?? .bullet
            items.append(Item(mark: mark, words: inline(text.joined(separator: "\n")), blocks: blocks(under, depth: depth + 1)))
            var j = i
            while j < ls.count, isBlank(ls[j]) { j += 1 }
            if j > i, j < ls.count, listLine(ls[j], inside: true)?.indent == top.indent { i = j }
        }
        return items
    }

    // MARK: In plain words

    /// What becomes of a struck number in plain words, where "€30 €20" would be two prices: it keeps its marks to read,
    /// VoiceOver says it's crossed out, and a voice leaves it out.
    enum Struck: String {
        case marked, told, dropped
        fileprivate var marks: (before: String, after: String) {
            switch self { case .marked: ("~~", "~~"); case .told: ("(crossed out: ", ")"); case .dropped: ("", "") }
        }
    }

    /// Its words without the marks, for whatever can't draw them: a quote, an alert, a voice, VoiceOver, search. A numbered
    /// list keeps its numbers, since an answer can name one. `copy`, for the clipboard, also keeps bullets, and puts a link's
    /// address after its title.
    static func plain(_ text: String, copy: Bool = false, struck: Struck = .marked) -> String {
        guard text.contains(where: { "*_~`#>[|\\-+.)\r".contains($0) }) else { return text }
        func say(_ line: String) -> String {
            let all = inline(line)
            var out = "", title = "", old = false
            for (n, p) in all.enumerated() {
                var words = p.text
                if old, !p.strike {
                    out += struck.marks.after
                    old = false
                    // One space where the number was, not two.
                    if struck == .dropped, words.first?.isWhitespace == true, out.last?.isWhitespace ?? true { words.removeFirst() }
                }
                if p.strike, n == 0 || !all[n - 1].strike {
                    old = all[n...].prefix(while: \.strike).contains { $0.text.contains(where: \.isNumber) }
                    if old { out += struck.marks.before }
                }
                if old, struck == .dropped { continue }
                out += words
                guard copy, let to = p.link else { continue }
                title += p.text
                if n + 1 < all.count, all[n + 1].link == to { continue }
                if title != to, "https://" + title != to, title != URL(string: to)?.absoluteString { out += " (\(to))" }
                title = ""
            }
            return old ? out + struck.marks.after : out
        }
        func row(_ l: String) -> String { cells(l).map(say).joined(separator: copy ? "\t" : ", ") }
        let ls = lines(text)
        var out: [String] = [], code: Fence?, inQuote = false, table = false, i = 0
        while i < ls.count {
            defer { i += 1 }
            var l = ls[i]
            if let f = code {
                if inQuote, let q = quoted(l, inside: true) { l = q }
                if f.shuts(l) { code = nil } else { out.append(l) }
                continue
            }
            if table, !isBlank(l), l.contains("|") { out.append(row(l)); continue }
            table = isTable(ls, i)
            if table { out.append(row(l)); i += 1; continue }
            inQuote = false
            for _ in 0..<8 { guard let q = quoted(l) else { break }; l = q; inQuote = true }
            code = fence(l)
            if code != nil || isRule(l) { continue }
            if let h = heading(l) { out.append(say(h)) }
            else if let m = listLine(l) {
                let (done, words) = task(m.rest)
                let mark = m.ordered ? m.marker + " " : done.map { $0 ? "☑ " : "☐ " } ?? (copy ? "• " : "")
                out.append((copy ? String(l.prefix(while: \.isWhitespace)) : "") + mark + say(words))
            } else { out.append(say(l)) }
        }
        let words = out.joined(separator: "\n")
        return isBlank(words) ? text : words
    }

    // MARK: Still being written

    /// A message that's still being added to, as it can be drawn now: a mark that has opened is closed, and one that can't
    /// be told yet (the start of a list, a table or a link) waits for the rest. So nothing shows as symbols first and turns
    /// into something else a moment later. Only the last line can be half there.
    static func half(_ text: String) -> String {
        let ls = lines(text), last = ls.count - 1, l = ls[last]
        var open: Fence?, from = 0
        for (i, x) in ls.enumerated() {
            if let f = open { if f.shuts(x) { open = nil } } else { open = fence(x); from = i }
        }
        func upTo(_ n: Int, _ tail: String? = nil) -> String { (ls[..<max(0, n)] + (tail.map { [$0] } ?? [])).joined(separator: "\n") }
        if let f = open {
            // All of it is code, once the line that opens it is whole; the fence that closes it comes a letter at a time.
            let t = l.trimmingCharacters(in: .whitespaces)
            return upTo(last, from == last || (!t.isEmpty && t.allSatisfy { $0 == f.mark }) ? nil : l)
        }
        func isRow(_ i: Int) -> Bool { i >= 0 && trimmed(ls[i]).first == "|" }
        if isRow(last) ? !isRow(last - 1) || (!isRow(last - 2) && !isTable(ls, last - 1)) : l.isEmpty && isRow(last - 1) && !isRow(last - 2) {
            return upTo(isRow(last) && !isRow(last - 1) ? last : last - 1)
        }
        if waits(l) { return upTo(last) }
        // "- 20" could be an item or take 20 off.
        if trimmed(l).first == "-", listLine(l) != nil, amount(trimmed(l).dropFirst().drop(while: \.isWhitespace)) == nil,
           last == 0 || listLine(ls[last - 1], inside: true) == nil { return upTo(last) }
        if last > 0, l.count - spaces(l) < 10, !isBlank(l), trimmed(l).allSatisfy({ $0.isASCII && $0.isNumber }),
           l.first?.isWhitespace == true || l == "1" || listLine(ls[last - 1])?.ordered == true { return upTo(last) }
        return upTo(last, closed(Array(l)))
    }

    /// Only what starts a list, a quote, a heading, a rule or code, so far.
    private static func waits(_ l: String) -> Bool {
        var t = Substring(l.trimmingCharacters(in: .whitespaces))
        while t.first == ">" { t = t.dropFirst().drop(while: \.isWhitespace) }
        guard let c = t.first else { return true }
        if t.count == 1, "-*+`~".contains(c) { return true }
        if t.count == 2, t == "``" || t == "~~" { return true }
        if t.count > 1, t.allSatisfy({ "-*_".contains($0) }) { return true }
        if t.count < 7, t.allSatisfy({ $0 == "#" }) { return true }
        if let end = t.last, end == "." || end == ")", (2...10).contains(t.count), t.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        // "- [x" could be a box to tick.
        guard "-*+".contains(c), t.dropFirst().first?.isWhitespace == true else { return false }
        return ["[", "[ ", "[x", "[X", "[ ]", "[x]", "[X]"].contains(t.dropFirst().drop(while: \.isWhitespace))
    }

    /// A line with what's open in it closed.
    private static func closed(_ s: [Character], depth: Int = 0) -> String {
        guard depth < 8 else { return String(s) }
        let r = Reader(s), hi = s.count
        let square = s.lastIndex { $0 == "[" || $0 == "]" } ?? -1, round = s.lastIndex(of: ")") ?? -1
        var out = "", open: [String] = [], i = 0
        while i < hi {
            let c = s[i]
            if c == "\\" {
                guard i + 1 < hi else { break }
                out += String(s[i...(i + 1)]); i += 2
                continue
            }
            if c == "`" {
                let n = r.run(i, hi)
                if n == 1, let j = s[(i + 1)...].firstIndex(of: "`") { out += String(s[i...j]); i = j + 1; continue }
                if i + n == hi { break }
                if n > 1 { out += String(s[i..<(i + n)]); i += n; continue }
                let rest = String(s[i...])
                out += rest.trimmingCharacters(in: .whitespaces) + "`"
                break
            }
            let angled = c == "<" && r.web(i + 1)
            if angled || r.web(i) {
                var j = angled ? i + 1 : i
                while j < hi, !s[j].isWhitespace, !"<>()*".contains(s[j]) { j += 1 }
                if angled { if j < hi, s[j] == ">" { j += 1 } else { i += 1 } }
                out += String(s[i..<j]); i = j
                continue
            }
            let picture = c == "!" && i + 1 < hi && s[i + 1] == "["
            if c == "[" || picture {
                let from = picture ? i + 1 : i, j = r.close[from]
                if j > from, j + 1 < hi, s[j + 1] == "(", let to = r.address(j + 1, hi) { out += String(s[i..<to.end]); i = to.end; continue }
                if from + 1 == hi { break }
                // A link shows its title until its address is all there. "[1]" is a note's number and stays.
                if j < 0, square == from { out += closed(Array(s[(from + 1)...]), depth: depth + 1); break }
                if j > from + 1, (j == hi - 1 && !s[(from + 1)..<j].allSatisfy(\.isNumber)) || (j + 1 < hi && s[j + 1] == "(" && round < j) {
                    out += closed(Array(s[(from + 1)..<j]), depth: depth + 1); break
                }
            }
            if c == "*" || c == "_" || c == "~" {
                let n = r.run(i, hi), run = String(repeating: c, count: n), f = r.flanks(i, n, 0, hi)
                let marks = n == 3 ? [String(repeating: c, count: 2), String(c)] : [run]
                if !open.isEmpty, f.shut, marks.allSatisfy(open.contains) {
                    for m in marks { open.remove(at: open.lastIndex(of: m)!) }
                } else if i + n == hi, !open.isEmpty || i == 0 || !Reader.isWord(s[i - 1]) {
                    break   // the first half of what closes, or opens, something
                } else if f.open { open += marks }
                out += run; i += n
                continue
            }
            out.append(c); i += 1
        }
        let tail = String(out.reversed().prefix(while: \.isWhitespace).reversed())
        return String(out.dropLast(tail.count)) + open.reversed().joined() + tail
    }
}
