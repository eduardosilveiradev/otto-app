import Foundation

// What the server writes by itself (a code, a limit, a week, a rule nobody uses) comes with a `component` beside its
// text: { kind, ...fields }. The app draws that instead of the bubble and the card; a kind this build doesn't know, or
// one whose fields don't read, falls back to the text, the card and the buttons, which every message still carries.
// Every string in it is somebody's words, not ours: shown as they are, never as markup, and only http(s) links open.

/// A value of a frame the app only half knows. Kept whole, so a component from a newer server survives being saved and
/// is drawn by the build that knows it.
enum JSON: Codable, Hashable {
    case string(String), number(Double), bool(Bool), array([JSON]), object([String: JSON]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    /// Words, trimmed and never empty. A number counts too: `n` and a figure's value come as either.
    var text: String? { words(2000) }
    func words(_ most: Int) -> String? {
        switch self {
        case .string(let s):
            // Somebody else's words: the marks that turn text round could make a name or a code read as another.
            let t = String(String.UnicodeScalarView(s.unicodeScalars.filter { !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) }))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : String(t.prefix(most))
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : n.formatted(.number.precision(.fractionLength(0...2)))
        default: return nil
        }
    }
    /// As it was sent, marks and all: to give back, never to show.
    var asSent: String? { if case .string(let s) = self { s } else { text } }
    var number: Double? { switch self { case .number(let n): n.isFinite ? n : nil; case .string(let s): Double(s).flatMap { $0.isFinite ? $0 : nil }; default: nil } }
    var flag: Bool? { switch self { case .bool(let b): b; case .number(let n): n != 0; default: nil } }
    var list: [JSON]? { if case .array(let a) = self { a } else { nil } }
    var fields: [String: JSON]? { if case .object(let o) = self { o } else { nil } }
}

private extension [String: JSON] {
    func text(_ k: String) -> String? { self[k]?.text }
    func count(_ k: String) -> Int? { self[k]?.number.flatMap { $0 >= 0 && $0 < 1e9 ? Int($0) : nil } }
    func date(_ k: String) -> Date? { LiveBackend.date(text(k)) }
    func texts(_ k: String) -> [String] { (self[k]?.list ?? self[k].map { [$0] } ?? []).compactMap(\.text) }
    func rows(_ k: String) -> [[String: JSON]] { (self[k]?.list ?? []).compactMap(\.fields) }
}

struct Component: Codable, Equatable {
    let raw: [String: JSON]
    /// What to draw, or nil for one this build doesn't know or can't read. Read once: a row asks on every pass of the thread.
    let kind: Kind?
    init(_ raw: [String: JSON]) { self.raw = raw; kind = Self.read(raw) }
    /// Never throws: one that can't be read costs itself, not the message.
    init(from decoder: Decoder) throws { self.init((try? decoder.singleValueContainer().decode([String: JSON].self)) ?? [:]) }
    /// A login code is never written down: after a restart the message is its words again, until history says whether the code is still good.
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if raw["kind"] == .string("code") { try c.encode([String: JSON]()) } else { try c.encode(raw) }
    }
    static func == (a: Component, b: Component) -> Bool { a.raw == b.raw }

    /// A sign-in link, and when it stops working. By what it was sent as, not by `kind`: one whose fields can't be read is
    /// drawn as its words, and its button is a link all the same.
    var isSignInLink: Bool { raw["kind"] == .string("login") }
    var linkEnds: Date? { raw.date("expiresAt") }

    /// A link somebody else wrote: only a web page.
    static func safe(_ s: String) -> URL? { URL(string: s).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) && $0.host() != nil ? $0 : nil } }

    enum Down { case limit, error, offline }
    /// How the thing a note tells of went.
    enum Tone { case info, good, bad }
    struct Rule: Equatable, Identifiable { let id: String; let title: String; let scope: String?; let lastUsed: Date? }
    struct Pull: Equatable, Identifiable {
        let repo: String; let n: Int; let title: String; let days: Int?; let state: String?
        /// Which of the message's buttons is this one's, by its data; the others wait behind a menu.
        let action: String?
        var id: String { "\(repo)#\(n)" }
    }
    struct Advisory: Equatable, Identifiable { let id: Int; let package: String; let version: String?; let severity: String; let summary: String?; let url: URL? }
    struct Merchant: Equatable, Identifiable {
        let id: Int; let name: String; let count: Int; let category: String?
        /// The name exactly as it came, for the answer: the server matches it letter for letter.
        let key: String
    }
    struct Figure: Equatable, Identifiable { let id: Int; let value: String; let label: String }
    struct Highlight: Equatable, Identifiable { let id: Int; let title: String; let detail: String?; let value: String? }
    /// Minutes of the day, from and to; past midnight when `to` is the smaller.
    struct Span: Equatable {
        let from: Int, to: Int
        init?(_ v: JSON?) {
            func minute(_ s: Substring?) -> Int? {
                guard let p = s?.split(separator: ":"), p.count >= 2, let h = Int(p[0].suffix(2)), let m = Int(p[1].prefix(2)), (0...24).contains(h), (0..<60).contains(m) else { return nil }
                return (h * 60 + m) % 1440
            }
            let ends: [Substring]
            if let o = v?.fields { ends = [o.text("from") ?? o.text("start"), o.text("to") ?? o.text("end")].compactMap { $0.map { Substring($0) } } }
            else { ends = (v?.text ?? "").split { "–—-".contains($0) || $0 == " " }.filter { $0.contains(":") } }
            guard ends.count == 2, let a = minute(ends[0]), let b = minute(ends[1]), a != b else { return nil }
            from = a; to = b
        }
        /// "01:00 to 10:30", in the phone's own clock.
        var words: String { "\(Self.clock(from)) to \(Self.clock(to))" }
        static func clock(_ m: Int) -> String {
            Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: .now)?.formatted(date: .omitted, time: .shortened) ?? String(format: "%02d:%02d", m / 60, m % 60)
        }
    }

    enum Kind: Equatable {
        case code(from: String?, code: String, expires: Date?)
        case login(from: String?, opens: String, expires: Date)
        case masked(from: String?)
        case limit(provider: String?, window: String?, left: Double, resets: Date?)
        case down(Down, resets: Date?, kept: Bool, detail: String?)
        case back(from: Date, to: Date, late: [String])
        case tidy(merged: Int, rewritten: Int, removed: Int, date: Date?)
        case rules(total: Int?, unused: [Rule])
        case prs(count: Int, items: [Pull])
        case restart(steps: [String])
        case update(why: [String])
        case advisory([Advisory])
        case service(name: String, up: Bool, since: Date?, detail: String?)
        case browsers(count: Int, gb: Double?)
        case charges(filed: [Merchant], open: [Merchant], categories: [String])
        case week(from: Date?, stats: [Figure], items: [Highlight])
        case due(title: String, when: Date, timed: Bool, place: String?, amount: String?)
        case chapters(subject: String, type: String?, date: Date, says: String?)
        case slower(title: String, quietRuns: Int?, options: [String])
        case quiet(now: Span, suggested: Span)
        case pair(code: String, app: String?, access: String?, expires: Date?)
        case done(String)
        case note(about: String, topic: String, tone: Tone, text: String)
    }

    private static func read(_ r: [String: JSON]) -> Kind? {
        func item<T>(_ k: String, _ make: (Int, [String: JSON]) -> T?) -> [T] { r.rows(k).enumerated().compactMap { make($0.offset, $0.element) } }
        func merchants(_ k: String) -> [Merchant] {
            item(k) { i, o in o.text("merchant").map { Merchant(id: i, name: $0, count: o.count("count") ?? 1, category: o.text("category"), key: o["merchant"]?.asSent ?? $0) } }
        }
        switch r.text("kind") {
        case "code":
            guard let code = r.text("code"), code.count <= 24 else { return nil }
            return .code(from: r.text("from"), code: code, expires: r.date("expiresAt"))
        case "login":
            guard let opens = r.text("opens"), let ends = r.date("expiresAt") else { return nil }
            return .login(from: r.text("from"), opens: opens, expires: ends)
        case "masked": return .masked(from: r.text("from"))
        case "limit":
            guard let left = r["left"]?.number, (0...1).contains(left) else { return nil }
            return .limit(provider: r.text("provider"), window: r.text("window"), left: left, resets: r.date("resetsAt"))
        case "down":
            let why: Down? = switch r.text("reason") { case "limit": .limit; case "error": .error; case "offline": .offline; default: nil }
            return why.map { .down($0, resets: r.date("resetsAt"), kept: r["kept"]?.flag ?? false, detail: r.text("detail")) }
        case "back":
            guard let a = r.date("from"), let b = r.date("to"), b >= a else { return nil }
            return .back(from: a, to: b, late: r.texts("late"))
        case "tidy":
            guard let m = r.count("merged"), let w = r.count("rewritten"), let d = r.count("removed") else { return nil }
            return .tidy(merged: m, rewritten: w, removed: d, date: r.date("date"))
        case "rules":
            let unused = item("unused") { _, o -> Rule? in
                guard let id = o.text("id"), let title = o.text("title") else { return nil }
                return Rule(id: id, title: title, scope: o.text("scope"), lastUsed: o.date("lastUsed"))
            }
            return unused.isEmpty ? nil : .rules(total: r.count("total"), unused: unused)
        case "prs":
            let items = item("items") { _, o -> Pull? in
                guard let repo = o.text("repo"), let n = o.count("n"), let title = o.text("title") else { return nil }
                return Pull(repo: repo, n: n, title: title, days: o.count("days"), state: o.text("state"), action: o.text("action"))
            }
            return items.isEmpty ? nil : .prs(count: max(r.count("count") ?? 0, items.count), items: items)
        case "restart":
            let steps = r.texts("steps")
            return steps.isEmpty ? nil : .restart(steps: steps)
        case "update": return r.text("state") == "failed" ? .update(why: r.texts("why")) : nil
        case "advisory":
            let items = item("items") { i, o -> Advisory? in
                guard let p = o.text("package"), let s = o.text("severity") else { return nil }
                return Advisory(id: i, package: p, version: o.text("version"), severity: s, summary: o.text("summary"), url: o.text("url").flatMap(safe))
            }
            return items.isEmpty ? nil : .advisory(items)
        case "service":
            guard let name = r.text("name"), let state = r.text("state"), ["up", "down"].contains(state) else { return nil }
            return .service(name: name, up: state == "up", since: r.date("since"), detail: r.text("detail"))
        case "browsers": return r.count("count").map { .browsers(count: $0, gb: r["gb"]?.number) }
        case "charges":
            let open = merchants("open"), filed = merchants("filed")
            return open.isEmpty && filed.isEmpty ? nil : .charges(filed: filed, open: open, categories: r.texts("categories"))
        case "week":
            let stats = item("stats") { i, o -> Figure? in
                guard let v = o.text("value"), let l = o.text("label") else { return nil }
                return Figure(id: i, value: v, label: l)
            }
            let items = (r["items"]?.list ?? []).enumerated().compactMap { i, v -> Highlight? in
                if let t = v.text { return Highlight(id: i, title: t, detail: nil, value: nil) }
                guard let o = v.fields, let t = o.text("title") ?? o.text("text") else { return nil }
                return Highlight(id: i, title: t, detail: o.text("detail"), value: o.text("trailing") ?? o.text("value"))
            }
            return stats.isEmpty && items.isEmpty ? nil : .week(from: r.date("from"), stats: stats, items: items)
        case "due":
            guard let title = r.text("title"), let when = r.text("when"), let d = LiveBackend.date(when) else { return nil }
            return .due(title: title, when: d, timed: when.count > 10, place: r.text("place"), amount: r.text("amount"))
        case "chapters":
            guard let s = r.text("subject"), let d = r.date("date") else { return nil }
            return .chapters(subject: s, type: r.text("type"), date: d, says: r.text("says"))
        case "slower":
            guard let title = r.text("title") else { return nil }
            let options = (r["options"]?.list ?? []).compactMap { $0.text ?? $0.fields?.text("label") }
            return .slower(title: title, quietRuns: r.count("quietRuns"), options: options)
        case "quiet":
            guard let now = Span(r["now"]), let new = Span(r["suggested"]) else { return nil }
            return .quiet(now: now, suggested: new)
        case "pair":
            guard let code = r.text("code"), code.count <= 24 else { return nil }
            return .pair(code: code, app: r.text("app"), access: r.text("access"), expires: r.date("expiresAt"))
        case "done": return r.text("what").map { .done($0) }
        case "note":
            let tone: Tone? = switch r.text("tone") { case "info": .info; case "good": .good; case "bad": .bad; default: nil }
            guard let about = r.text("about"), let topic = r.text("topic"), let tone else { return nil }
            // The whole message, which nothing else shows: as long as the server lets it be.
            guard let text = r["text"]?.words(10_000) else { return nil }
            return .note(about: about, topic: topic, tone: tone, text: text)
        default: return nil
        }
    }
}

extension Component {
    /// What a note is about, as a symbol. A topic this build doesn't know gets the plain one.
    static func symbol(_ topic: String) -> String {
        switch topic {
        case "otto": "face.smiling"
        case "calendar": "calendar"
        case "travel": "airplane"
        case "people": "person.2"
        case "money": "creditcard"
        case "mail": "envelope"
        case "parcel": "shippingbox"
        case "print": "printer"
        case "memory": "brain"
        case "saved": "bookmark"
        case "computer": "macbook"
        case "app": "iphone"
        default: "text.bubble"
        }
    }
    /// Whether words are long enough to fold: past eight lines of about `perLine` letters. Counted, not measured, so a row
    /// has its height the first time it's drawn.
    static func folds(_ text: String, perLine: Int) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + perLine - 1) / perLine) } > 8
    }

    /// The row a button belongs to, when it's one row's (a rule, a pull request): using it leaves the other rows theirs.
    func row(of data: String) -> String? { rows.first { ActionButton.names($0, in: data) } }
    /// The row the server means by "rule:<id>" or "pr:<repo>#<n>", its name for a row in a tap and in history.
    func row(named key: String) -> String? {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, ["rule", "pr"].contains(parts[0]) else { return nil }
        return rows.first { $0 == parts[1] }
    }
    private var rows: [String] {
        switch kind {
        case .rules(_, let unused): unused.map(\.id)
        case .prs(_, let items): items.map(\.id)
        default: []
        }
    }
}

extension ActionButton {
    /// The label as a button says it: "send ✓" is "Send".
    var words: String {
        let s = label.trimmingCharacters(in: .symbols.union(.whitespaces))
        return s.isEmpty ? label : s.prefix(1).uppercased() + s.dropFirst()
    }
    /// The same on a row that already says what it's about: "delete: Homework goes in…" is "Delete", "merge garden#47" is "Merge". A
    /// stack keeps how far it goes: "Merge the stack garden#3..#7".
    var verb: String {
        let s = words.prefix { $0 != ":" }.split(separator: " ").filter { !$0.contains("#") || $0.contains("..") }.joined(separator: " ")
        return s.isEmpty ? words : s
    }
    /// Whether its data names a row by its whole id, as the server tells them apart: garden#4 isn't in "merge PR garden#47",
    /// and is in "merge stack garden#4..#6".
    static func names(_ id: String, in data: String) -> Bool {
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || "_#-".contains(c) }
        var from = data.startIndex
        while !id.isEmpty, let r = data.range(of: id, range: from..<data.endIndex) {
            let before = r.lowerBound == data.startIndex ? nil : data[data.index(before: r.lowerBound)]
            let after = r.upperBound == data.endIndex ? nil : data[r.upperBound]
            if before.map({ word($0) || $0 == "." }) != true, after.map(word) != true { return true }
            from = data.index(after: r.lowerBound)
        }
        return false
    }
}

extension [ActionButton] {
    /// The ones about one row of a component.
    func about(_ id: String) -> [ActionButton] { filter { ActionButton.names(id, in: $0.data ?? "") } }
}

// MARK: - Held

/// A message Otto kept back until you were free, and why it did: a small label over it, where the text used to say
/// "(held while …)". The words stay in the text for the channels that have only that.
struct Held: Codable, Equatable {
    let reason: String?

    /// `held` is a flag with the reason beside it, or carries the reason itself. False, or nothing, is nil.
    init?(_ v: JSON?, reason: String?) {
        switch v {
        case .bool(let on)?: guard on else { return nil }; self.reason = reason
        case .string(let s)?: self.reason = s
        case .object(let o)?: guard o["held"]?.flag != false else { return nil }; self.reason = o.text("reason") ?? reason
        default: return nil
        }
    }
    init(reason: String) { self.reason = reason }

    var words: String {
        switch reason {
        case "talking": String(localized: "Held while we talked")
        case "away": String(localized: "Held while you were away")
        case "busy": String(localized: "Held while you were busy")
        default: String(localized: "Held for a while")
        }
    }
    /// The message without the words the label now says.
    static func strip(_ text: String) -> String {
        guard let r = text.range(of: #"\s*\(held while [^()]*\)\s*$"#, options: [.regularExpression, .caseInsensitive]) else { return text }
        let rest = String(text[..<r.lowerBound])
        return rest.isEmpty ? text : rest
    }
}
