import SwiftUI

// Otto's own browser, on the machine Otto runs on (otto-core's docs/app-api.md: "Otto's own browser", "Taking control",
// "Logins and codes"). Not the tile of your Mac's Chrome (BrowserTile): both can be up at once. What it shows and what
// you type into it are only ever in memory.

/// The page it has open, as the server last said it. The address, the title and the icon are the site's own.
struct OwnPage: Equatable {
    var working = false
    /// "otto", "user" (you, on one of your devices) or nobody.
    var driver: String?
    let url: String
    let icon: Data?
    /// Only while this phone looks (`browser.look`), and nil until there is one.
    let image: Data?
    /// The page's window in its own pixels, whatever size the picture has: taps are in these.
    let width: Double
    let height: Double

    /// Where it is, as the card says it.
    var host: String { URLComponents(string: url)?.host.flatMap { $0.isEmpty ? nil : $0 } ?? (url.isEmpty ? "New page" : url) }
}

/// Something the browser asks that isn't in the picture. Its words are the page's, never Otto's.
struct PageQuestion: Equatable, Identifiable {
    enum Kind: String { case alert, confirm, prompt, leave, choice }
    let id: Int
    let kind: Kind
    let text: String
    var value: String? = nil
    var options: [String] = []
    var picked: Int? = nil
}

/// The page's question as it's on screen. The server says it again with each frame until it's answered, so one that crossed
/// the answer on its way isn't shown twice. Until an answer is known to have gone, the page waits for one.
struct PageAsk: Equatable {
    private(set) var now: PageQuestion?
    private var answered: Int?

    mutating func hear(_ q: PageQuestion?) {
        if q == nil { answered = nil }
        now = q?.id == answered ? nil : q
    }
    mutating func answer(_ q: PageQuestion) { answered = q.id; now = nil }
    /// The answer didn't go: the question is still there.
    mutating func unsent(_ q: PageQuestion) {
        guard now == nil, answered == q.id else { return }
        answered = nil; now = q
    }
    /// Another connection: what was answered on the last one may never have arrived. Asked again, it's still open.
    mutating func connected() { answered = nil }
}

/// A login or a code Otto needs for the page. It never sees what goes in: the server types it straight into the page.
struct LoginForm: Equatable, Identifiable {
    struct Field: Equatable, Identifiable {
        enum Kind: String { case username, email, phone, password, code, text }
        let id: String
        let kind: Kind
        /// The page's own word for it, which can be empty.
        let label: String
        /// How many characters a code has, when the page says.
        let length: Int?
        /// The server hands the form back without these.
        var needed: Bool { kind == .password || kind == .code }
    }
    let id: String
    let code: Bool
    /// Where the page really is, from the browser and not from the page: always shown whole.
    let address: String
    let fields: [Field]
    /// One of your devices has answered.
    let filling: Bool
    let ends: Date

    func ready(_ values: [String: String]) -> Bool {
        fields.contains { values[$0.id]?.isEmpty == false } && fields.allSatisfy { !$0.needed || values[$0.id]?.isEmpty == false }
    }
}

/// One thing the server says about it, or about the connection it says it on.
enum OwnBrowserEvent: Equatable {
    /// A new connection, before anything on it; all of its state has come, but for the page; and it dropped.
    case connected, settled, lost
    case page(OwnPage), closed
    /// This phone has control: whole each time, so a field that isn't there is over.
    case control(ends: Date?, question: PageQuestion?)
    /// It ended, on any of your devices (`seconds` it lasted), or with no `seconds` this phone's ask was refused.
    case ended(why: String, seconds: Int?)
    case form(LoginForm)
    case formOver(id: String, why: String, sent: Bool, still: Bool)

    /// Nil when the data isn't one of its frames.
    init?(json data: Data) {
        struct Q: Decodable { let id: Int; let kind: String; let text: String?; let value: String?; let options: [String]?; let picked: Int? }
        struct Row: Decodable { let id: String; let kind: String; let label: String?; let length: Int? }
        struct F: Decodable {
            let type: String, source: String?, done: Bool?
            let state: String?, driver: String?, url: String?, icon: String?, image: String?, width: Double?, height: Double?
            let on: Bool?, ends: Double?, question: Q?, why: String?, seconds: Double?
            let id: String?, kind: String?, address: String?, fields: [Row]?, sent: Bool?, still: Bool?
        }
        guard let f = try? JSONDecoder().decode(F.self, from: data) else { return nil }
        let ends = f.ends.map { Date(timeIntervalSince1970: $0 / 1000) }
        switch f.type {
        case "browser" where f.source == "server":
            if f.done == true { self = .closed; return }
            guard let url = f.url else { return nil }
            self = .page(OwnPage(working: f.state == "working", driver: f.driver, url: url, icon: Self.picture(f.icon), image: Self.picture(f.image),
                                 width: max(1, f.width ?? 1280), height: max(1, f.height ?? 800)))
        case "browser.control":
            guard f.on == true else { self = .ended(why: f.why ?? "", seconds: f.seconds.map { Int($0) }); return }
            // A kind this build doesn't know is left out: the page is still in your hands.
            let question = f.question.flatMap { q in
                PageQuestion.Kind(rawValue: q.kind).map { PageQuestion(id: q.id, kind: $0, text: q.text ?? "", value: q.value, options: q.options ?? [], picked: q.picked) }
            }
            self = .control(ends: ends, question: question)
        case "browser.login":
            guard let id = f.id else { return nil }
            if f.done == true { self = .formOver(id: id, why: f.why ?? "", sent: f.sent == true, still: f.still == true); return }
            guard let address = f.address, let rows = f.fields, !rows.isEmpty, let ends else { return nil }
            self = .form(LoginForm(id: id, code: f.kind == "code", address: address,
                                   fields: rows.map { .init(id: $0.id, kind: .init(rawValue: $0.kind) ?? .text, label: $0.label ?? "", length: $0.length) },
                                   filling: f.state == "filling", ends: ends))
        default: return nil
        }
    }

    /// "data:image/jpeg;base64,<data>"
    private static func picture(_ s: String?) -> Data? {
        guard let s, s.hasPrefix("data:image/"), let comma = s.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(s[s.index(after: comma)...]))
    }
}

/// What it comes to in words.
enum OwnBrowserWords {
    /// The quiet line in the thread once control is over, on whichever device it was.
    static func line(_ seconds: Int?) -> String {
        guard let seconds else { return "You took control of the browser" }
        let m = max(1, Int((Double(seconds) / 60).rounded()))
        return "You took control of the browser, " + (m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min")
    }

    /// Why control ended, or wasn't given.
    static func over(_ why: String) -> String {
        switch why {
        case "handback": "Otto can use the browser again."
        case "quiet": "Control ended after 10 quiet minutes."
        case "away": "Control ended: the page was off your screen for 2 minutes."
        case "revoked": "This phone isn’t paired any more."
        case "closed": "The browser closed."
        case "other": "You’re in control on another device."
        case "busy": "Otto couldn’t stop what it was doing. Try again."
        default: "Control ended."
        }
    }

    /// How a login or a code went. Nil when there's nothing to add to what you did.
    static func form(_ why: String, code: Bool, sent: Bool, still: Bool) -> String? {
        switch why {
        case "filled" where still: code ? "The page still asks for the code, so it may be wrong." : "The page still asks for the login, so it may be wrong."
        case "filled": sent ? "Filled in and sent." : "Filled in."
        case "declined": "Turned down on another device."
        case "expired": code ? "The field for the code ran out." : "The login form ran out."
        case "changed": "The page changed first, so nothing was filled in."
        case "address": "The page isn’t at that address any more, so nothing was filled in."
        case "insecure": "The page isn’t safe to send that to, so nothing was filled in."
        case "refused": "The page didn’t take it."
        case "closed": "The browser closed, so nothing was filled in."
        case "gone": "That form had already closed, so nothing was filled in."
        default: nil   // you took control, or Otto asked for something else
        }
    }

    /// A clipboard in pieces a frame can hold (64 KB, and JSON makes text longer).
    static func pieces(_ s: String, bytes: Int = 8000) -> [String] {
        var out: [String] = [], piece = "", size = 0
        for c in s {
            let n = String(c).utf8.count
            if size + n > bytes, !piece.isEmpty { out.append(piece); piece = ""; size = 0 }
            piece.append(c); size += n
        }
        return piece.isEmpty ? out : out + [piece]
    }
}

/// Where a finger on the picture lands on the page, and how far a drag scrolls it.
enum PageMath {
    /// The page's own pixels under `at`, a point of a frame of `size` that shows the whole page, undoing the zoom (about
    /// the centre) and the drag. Never past an edge: the server takes nothing at or beyond the page's width.
    static func spot(_ at: CGPoint, in size: CGSize, zoom: CGFloat, pan: CGSize, page: CGSize) -> CGPoint {
        func along(_ v: CGFloat, _ side: CGFloat, _ by: CGFloat, _ full: CGFloat) -> CGFloat {
            let f = ((v - side / 2 - by) / zoom + side / 2) / max(side, 1)
            return min(max(f * full, 0), full - 1).rounded(.down)
        }
        return CGPoint(x: along(at.x, size.width, pan.width, page.width), y: along(at.y, size.height, pan.height, page.height))
    }

    /// A drag of the picture: as far as it goes while the zoomed picture still fills its frame, and what's left over.
    static func drag(_ pan: CGSize, by d: CGSize, in size: CGSize, zoom: CGFloat) -> (pan: CGSize, left: CGSize) {
        let w = (zoom - 1) * size.width / 2, h = (zoom - 1) * size.height / 2
        let to = CGSize(width: min(max(pan.width + d.width, -w), w), height: min(max(pan.height + d.height, -h), h))
        return (to, CGSize(width: pan.width + d.width - to.width, height: pan.height + d.height - to.height))
    }
}

/// The page, who has it and what it asks, for the card, the full screen and the form.
@MainActor @Observable final class OwnBrowser {
    enum Hold { case none, asking, on }

    private(set) var page: OwnPage?
    private(set) var shot: UIImage?
    private(set) var icon: UIImage?
    /// This phone's: another device of yours in control shows in `page.driver`.
    private(set) var hold = Hold.none
    /// Handed back, and the server hasn't said it is.
    private(set) var handing = false
    /// When control ends unless you do something: only near the end, or while the page is off the screen.
    private(set) var ends: Date?
    var question: PageQuestion? { ask.now }
    private var ask = PageAsk()
    private(set) var form: LoginForm?
    /// The form's answer went out, and the server hasn't said it has it.
    private(set) var answering = false
    /// A line on what just happened, for a few seconds.
    private(set) var note: String?
    private(set) var formNote: String?
    private(set) var offline = false

    /// The page is on the whole screen; its card is in the part of the thread you see; the app is in front.
    var full = false { didSet { look() } }
    var cardShows = false { didSet { look() } }
    var front = true { didSet { look() } }

    @ObservationIgnored private let send: ([String: Any]) -> Bool
    @ObservationIgnored private let said: (Int?) -> Void
    /// What this connection was last told we look at.
    @ObservationIgnored private var looking: String?
    /// What was there before this connection and hasn't come on it.
    @ObservationIgnored private var unheard = (page: false, control: false, form: false)
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]

    /// `said`: control was over after so many seconds, for the line in the thread.
    init(send: @escaping ([String: Any]) -> Bool, said: @escaping (Int?) -> Void) { self.send = send; self.said = said }

    /// This phone may ask for it: nobody of yours has it.
    var free: Bool { page != nil && hold == .none && page?.driver != "user" }

    // MARK: What the server says

    func hear(_ e: OwnBrowserEvent) async {
        switch e {
        case .connected:
            offline = false; looking = nil; ask.connected()
            unheard = (page != nil, hold == .on, form != nil)
            if hold == .asking { hold = .none; say("The connection dropped. Try again.") }
            // The page's own frame can come a moment after the rest.
            after(10, "page") { $0.unheard.page ? $0.close() : () }
            look()
        case .settled:
            if unheard.control { release(); say("Control ended while you were offline."); said(nil) }
            if unheard.form { drop(form: nil) }
            unheard.control = false; unheard.form = false
        case .lost: offline = true
        case .page(let p):
            unheard.page = false
            let new = await Self.picture(p.image)
            if p.icon != page?.icon { icon = await Self.picture(p.icon) }
            // No picture in this one: the last stays, unless the page has moved on from it.
            shot = new ?? (p.url == page?.url ? shot : nil)
            page = p
            look()
        case .closed: close()
        case .control(let ends, let q):
            unheard.control = false
            if hold != .on { hold = .on; note = nil; announce("You’re in control") }
            handing = false
            self.ends = ends
            ask.hear(q)
        case .ended(let why, let seconds):
            if let seconds {
                if seconds > 0 { said(seconds) }
                if hold == .on { release(); say(OwnBrowserWords.over(why)) }
            } else if hold == .asking { release(); say(OwnBrowserWords.over(why)) }
        case .form(let f):
            // Back open after it was answered: the answer never arrived, and it isn't kept to send again.
            if answering, f.id == form?.id, !f.filling { say(form: "That didn’t arrive. Type it again.") } else if f.id != form?.id { formNote = nil }
            unheard.form = false; answering = false
            if f.id != form?.id { announce(f.code ? "Otto needs a code for \(f.address)" : "Otto needs a login for \(f.address)") }
            form = f
        case .formOver(let id, let why, let sent, let still):
            guard let f = form, f.id == id else { return }
            drop(form: OwnBrowserWords.form(why, code: f.code, sent: sent, still: still))
        }
    }

    /// Decoded here, off the main thread: they come up to seven a second.
    nonisolated private static func picture(_ data: Data?) async -> UIImage? {
        guard let image = data.flatMap(UIImage.init(data:)) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    private func close() {
        page = nil; shot = nil; icon = nil; unheard.page = false
        if hold == .asking { hold = .none }
        look()
    }
    private func release() { hold = .none; handing = false; ends = nil; ask = PageAsk() }
    private func drop(form words: String?) {
        form = nil; answering = false
        if let words { say(form: words) }
    }

    // MARK: What you do

    func take() {
        guard hold != .asking else { return }
        guard send(["type": "browser.take"]) else { return say("You’re offline. Try again in a moment.") }
        guard hold == .none else { return }   // "Still here": the frame that answers it has the new end
        note = nil; hold = .asking
        announce("Taking control")
        // Ending Otto's step can take four seconds. A yes that comes later than this still counts (`hear`).
        after(15, "take") { if $0.hold == .asking { $0.hold = .none; $0.say("Otto’s computer didn’t answer. Try again.") } }
    }

    func handBack() {
        guard hold != .none, !handing else { return }
        guard send(["type": "browser.handback"]) else { return say("You’re offline. Try again in a moment.") }
        if hold == .on { handing = true } else { hold = .none }
    }

    func tap(_ p: CGPoint) { act(["do": "tap", "x": Double(p.x), "y": Double(p.y)]) }
    func scroll(at p: CGPoint, by d: CGSize) { act(["do": "scroll", "x": Double(p.x), "y": Double(p.y), "dx": Double(d.width), "dy": Double(d.height)]) }
    func write(_ s: String) { act(["do": "type", "text": s]) }
    func key(_ name: String) { act(["do": "key", "key": name]) }
    func paste(_ s: String) { for p in OwnBrowserWords.pieces(s) { act(["do": "paste", "text": p]) } }
    func back() { act(["do": "back"]) }

    func answer(_ q: PageQuestion, yes: Bool, text: String? = nil, pick: Int? = nil) {
        guard question?.id == q.id else { return }
        ask.answer(q)
        var f: [String: Any] = ["do": "answer", "id": q.id, "yes": yes]
        if let text { f["text"] = text }
        if let pick { f["pick"] = pick }
        // Back up once the first one has gone from the screen: until it's answered, the page takes nothing else.
        if !act(f) { after(1, "question") { $0.ask.unsent(q) } }
    }

    /// False when it didn't go.
    @discardableResult private func act(_ what: [String: Any]) -> Bool {
        guard hold == .on, !handing else { return false }
        // Not sent again later: by then the page may be another.
        guard send(what.merging(["type": "browser.input"]) { a, _ in a }) else { say("You’re offline, so that didn’t reach the page."); return false }
        return true
    }

    /// True once it's on its way: from then on the phone has no copy of it.
    func fill(_ values: [String: String]) -> Bool {
        guard let form, !answering, !form.filling, form.ready(values) else { return false }
        let ids = Set(form.fields.map(\.id))
        guard send(["type": "browser.login.fill", "id": form.id, "values": values.filter { ids.contains($0.key) && !$0.value.isEmpty }]) else {
            say(form: "You’re offline. Try again in a moment."); return false
        }
        formNote = nil; answering = true
        return true
    }

    func declineForm() {
        guard let form, !answering, !form.filling else { return }
        guard send(["type": "browser.login.cancel", "id": form.id]) else { return say(form: "You’re offline. Try again in a moment.") }
        formNote = nil; self.form = nil
    }

    // MARK: The rest

    /// Pictures only come while the page is really on this screen.
    private func look() {
        let now = page == nil || !front ? nil : full ? "full" : cardShows ? "card" : nil
        guard now != looking else { return }
        var f: [String: Any] = ["type": "browser.look", "on": now != nil]
        if let now { f["size"] = now }
        if send(f) { looking = now }
    }

    private func say(_ words: String) {
        note = words; announce(words)
        after(6, "note") { $0.note = nil }
    }
    private func say(form words: String) {
        formNote = words; announce(words)
        after(8, "formNote") { $0.formNote = nil }
    }
    private func announce(_ words: String) { AccessibilityNotification.Announcement(words).post() }

    private func after(_ seconds: Double, _ name: String, _ then: @escaping @MainActor (OwnBrowser) -> Void) {
        timers[name]?.cancel()
        timers[name] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, let self { then(self) }
        }
    }

    #if DEBUG
    /// `-ownBrowser <working|idle|taking|control|warning|ask|other>` and `-loginForm <login|code>`, for screenshots: no server answers.
    func demo(_ args: [String], shot picture: UIImage) {
        func kind(_ flag: String) -> String? { args.firstIndex(of: flag).map { $0 + 1 < args.count ? args[$0 + 1] : "" } }
        if let k = kind("-ownBrowser") {
            page = OwnPage(working: k == "working", driver: k == "working" ? "otto" : ["idle", "taking"].contains(k) ? nil : "user",
                           url: "https://boilercare.example.com/book", icon: nil, image: nil, width: 1280, height: 800)
            shot = picture
            if k == "taking" { hold = .asking } else if ["control", "warning", "ask"].contains(k) { hold = .on }
            if k == "warning" { ends = .now.addingTimeInterval(48) }
            if k == "ask" { ask.hear(PageQuestion(id: 1, kind: .choice, text: "Visit", options: ["Morning, 8 to 12", "Afternoon, 12 to 5", "Evening, 5 to 8"], picked: 0)) }
            full = args.contains("-ownBrowserOpen")
        }
        if let k = kind("-loginForm") {
            form = LoginForm(id: "1", code: k == "code", address: "https://accounts.example.com",
                             fields: k == "code" ? [.init(id: "f1", kind: .code, label: "", length: 6)]
                                 : [.init(id: "f1", kind: .email, label: "Email address", length: nil), .init(id: "f2", kind: .password, label: "", length: nil)],
                             filling: false, ends: .now.addingTimeInterval(540))
        }
    }
    #endif
}
