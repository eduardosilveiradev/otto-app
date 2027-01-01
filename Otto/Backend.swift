import Foundation

// MARK: - Models

/// `terminal` is a prompt you typed into Otto's terminal on the Mac: a system line in the
/// thread (its first few words), not a bubble, and nothing to notify, answer or react to.
enum Sender: String, Codable { case me, otto, terminal }

/// One line of the list Otto keeps while it works, shown inside the thinking bubble.
struct TodoItem: Codable, Hashable {
    enum Status: String, Codable { case pending, in_progress, completed }
    let text: String
    let status: Status
}

/// What Otto is doing in Chrome right now: the latest screenshot (a JPEG; nil when there's none or
/// the page is one not to mirror) and a line like "example.com · clicks Generate". Live only, never saved.
struct BrowserTile: Equatable {
    let image: Data?
    let caption: String
    let url: String
    /// Epoch ms.
    let ts: Double
    /// The Mac will hand this page over to you (a sign-in, a CAPTCHA) and take taps and typing from the app.
    var control = false
    /// It's in your hands now: Otto is waiting.
    var held = false
}

/// What you do to the page while you hold it. Fractions for a tap, so it lands wherever the picture is drawn.
enum BrowserInput: Equatable {
    case tap(x: Double, y: Double), text(String), key(String), scroll(Double)
    var body: [String: Any] {
        switch self {
        case .tap(let x, let y): ["tap": ["x": x, "y": y]]
        case .text(let s): ["text": s]
        case .key(let k): ["key": k]
        case .scroll(let pages): ["scroll": pages]
        }
    }
}

/// A "browser" frame: the whole tile to show now, or `done` when it goes away. One of Otto's own browser isn't this tile's
/// (OwnBrowserEvent).
enum BrowserFrame: Equatable {
    case show(BrowserTile)
    case done

    /// Nil when the data isn't a browser frame. A picture that won't decode leaves the caption alone.
    init?(json data: Data) {
        struct F: Decodable { let type: String; let source: String?; let done: Bool?; let image: String?; let caption: String?; let url: String?; let ts: Double?; let control: Bool?; let held: Bool? }
        guard let f = try? JSONDecoder().decode(F.self, from: data), f.type == "browser", f.source != "server" else { return nil }
        if f.done == true { self = .done; return }
        guard let caption = f.caption else { return nil }
        // "data:image/jpeg;base64,<data>"
        let b64 = f.image.flatMap { $0.hasPrefix("data:image/") ? $0.split(separator: ",", maxSplits: 1).dropFirst().first : nil }
        self = .show(BrowserTile(image: b64.flatMap { Data(base64Encoded: String($0)) }, caption: caption, url: f.url ?? "", ts: f.ts ?? 0,
                                 control: f.control == true, held: f.held == true))
    }

    var tile: BrowserTile? { if case .show(let t) = self { t } else { nil } }
}

struct ActionButton: Identifiable, Hashable, Codable {
    var id: String { data ?? url ?? copy ?? label }
    let label: String
    /// Self-contained instruction, same contract as Telegram button data. Nil on a link button.
    let data: String?
    /// A link button opens this page and never comes back as an event.
    var url: String? = nil
    /// Copy button: tapping puts this on the clipboard and never comes back as an event.
    var copy: String? = nil
    /// The one action the app answers itself: open What's new (docs/app-api.md, "Changelog").
    static let openChangelog = "open changelog"
}

struct Message: Identifiable, Codable, Equatable {
    var id = UUID()
    let from: Sender
    var text: String
    var date = Date()
    var buttons: [ActionButton] = []
    var isVoice = false
    /// A photo you sent, as the JPEG that went up. Kept small (see `OttoStore.sendPhoto`). Only in
    /// memory once saved: the thread file keeps `photo` and the JPEG lives in ImageStore, so the
    /// file (decoded whole at every launch) doesn't grow with every photo ever sent.
    var image: Data? = nil
    /// Yours, written but not yet handed to the server. Saved with the thread, so a
    /// restart resends it. Optional so threads saved before it existed still decode.
    var pending: Bool? = nil
    /// Came in through the share sheet: the server treats it as someone else's words, not a request.
    var shared: Bool? = nil
    /// Emoji reaction shown on the bubble's corner (Otto reacting to yours, or yours to Otto's).
    var reaction: String? = nil
    /// Otto's id for its own messages; yours go up under `id`. See `wireID`.
    var serverID: String? = nil
    /// Yours, once Otto has actually taken it in (it may sit queued while Otto is busy).
    var read: Bool? = nil
    /// The wireID of the message this one answers (a swipe-reply, either way).
    var replyTo: String? = nil
    /// Where a voice note of yours was said, for the Mac ("talk": a talk turn that went as a note).
    var via: String? = nil
    /// The message it answers was deleted: its quote reads "Message deleted" (see `drop`).
    var replyGone: Bool? = nil
    /// Photos and files Otto sent, fetched on demand with `OttoBackend.file`.
    var files: [RemoteFile]? = nil
    /// Otto's spoken version of `text`, or the server's copy of a voice note of yours sent from another device.
    var audio: RemoteFile? = nil
    /// Which notification stack it belongs to ("chat", or the topic of something Otto raised
    /// on its own), and "timeSensitive" when it shouldn't wait. See `Notifier.post`.
    var thread: String? = nil
    var level: String? = nil
    /// Where an unprompted message of Otto's came from, as the server states it ("trigger:<id>",
    /// "email-scan", "nudge:loops", …) and in plain words. Nil on replies: no "Why this?" for those.
    var src: String? = nil
    var why: String? = nil
    var failed: Bool? = nil
    /// What Otto armed while writing this, shown as a chip in the bubble (Schedules.swift).
    var scheduled: [DashTrigger]? = nil
    /// What Otto wrote down while writing this (money, memories, loops…), as cards (Recorded.swift).
    var recorded: [RecordedCard]? = nil
    /// Data Otto drew for this message (generative UI), shown under the bubble (Cards.swift).
    var card: Card? = nil
    /// What the server wrote by itself, as data: drawn instead of the bubble and the card (Components.swift).
    var component: Component? = nil
    /// Kept back until you were free, and why: a small label over the message.
    var held: Held? = nil
    /// Rows of its component that are answered, by row: the button's label or your own words, empty when it was another
    /// device's and history says only that it was.
    var used: [String: String]? = nil
    /// Coding jobs this message started, by id: each draws as a card under the bubble (Jobs.swift).
    var jobs: [String]? = nil
    /// The task it's about, as that stood when it was said: a line over the bubble that opens it (OwnTaskViews.swift).
    var task: TaskRef? = nil
    /// A call with Otto that ended here: this message is its line in the thread (CallView.swift).
    var call: CallRecord? = nil
    /// A verification code to show in the drawer (OTP.swift). Cleared when the server edits the message after it expires.
    var otp: OTPCode? = nil
    /// A desktop was focused when it went out (server's desktop-focus quiet): in the thread, but no banner.
    var quiet: Bool? = nil
    /// The Mac's own push already rang this phone for it, so catching up on it posts no banner.
    var pushed: Bool? = nil
    /// Yours, a button tap: the data that goes up (the bubble shows the label). Pending until the server has it.
    var tap: String? = nil
    /// Source wire ID, saved with a pending tap so every retry names the same button set.
    var tapOf: String? = nil
    /// Yours, a Wallet payment (amount, merchant, card) for money tracking, when it couldn't go up at once.
    var wallet: [String: String]? = nil
    /// Yours, a photo from Snap to Otto: filed, not discussed, so a retry goes up as a snap too.
    var snap: Bool? = nil
    /// Its photo is in ImageStore under `id` (see `image`).
    var photo: Bool? = nil
    var isPhoto: Bool { image != nil || photo == true }
    /// The JPEG, from memory or from disk.
    var imageData: Data? { image ?? (photo == true ? ImageStore.data(id) : nil) }
    /// Only from history: not a message but an "edit", "reaction" or "delete" for one older than the page,
    /// applied to the message it names and never shown on its own.
    var patch: String? = nil

    /// Yours, and more than the server takes in one frame: 64 KB, as JSON makes it, with its id and the rest beside the words.
    var tooLong: Bool {
        guard from == .me, !isVoice, !isPhoto, text.utf8.count > 10_000 else { return false }   // JSON makes no character more than six
        return (try? JSONSerialization.data(withJSONObject: [text]).count).map { $0 > 63 * 1024 } ?? false
    }

    /// The id both ends use for this message.
    var wireID: String { serverID ?? id.uuidString }
    /// A server id as `wireID` spells it: a UUID's case isn't significant, but string compares are.
    /// Your words as another device sent them. With a photo or a voice note that had none, the server writes "(photo)",
    /// "(3 photos)" or "(voice message)": what's in the bubble says that already.
    static func typed(_ text: String, files: [RemoteFile]?, voice: RemoteFile?) -> String {
        if voice != nil, text == "(voice message)" { return "" }
        if files?.isEmpty == false, text.range(of: #"^\((photo|[0-9]+ photos)\)$"#, options: .regularExpression) != nil { return "" }
        return text
    }

    static func wire(_ id: String) -> String { UUID(uuidString: id)?.uuidString ?? id }
}

extension Message {
    /// An action of this message was used, here or on another device. Its buttons are one-shot as a set; a recorded
    /// card's action only on its own (`card`), so the buttons and the other cards stay. A server from before cards
    /// had keys of their own names none: the card is then the one whose action it was.
    mutating func use(_ data: String, label: String, card id: String? = nil) {
        // One row of a component (a rule, a pull request): the other rows keep their buttons.
        if let row = id.map({ component?.row(named: $0) }) ?? component?.row(of: data) { return spend(row, label) }
        if let i = recorded?.firstIndex(where: { c in id.map { $0 == c.id } ?? (c.action?.data == data) }), recorded?[i].done == nil { recorded?[i].done = label }
        guard id == nil else { return }
        if case .charges? = component?.kind, !label.isEmpty { spend("charges", label) }
        buttons = []
        card?.actions = []
    }
    /// The first answer stands; one this phone knows the words of is worth more than history's bare "it was".
    mutating func spend(_ row: String, _ label: String) {
        if used?[row]?.isEmpty ?? true { used = (used ?? [:]).merging([row: label]) { _, new in new } }
    }

    /// Otto rewrote it: its words, and the component and buttons that go with them. One without a component takes it off,
    /// so a code that ran out, or a state that's only words now, never stays drawn as it was.
    mutating func rewrite(_ e: Rewrite) {
        text = e.text; become(e.component); otp = nil
        if let b = e.buttons { buttons = b }
    }

    /// Its component as it is now. A sign-in link's button is the link, so it goes with its card.
    mutating func become(_ c: Component?) {
        if component?.isSignInLink == true, c != component { buttons = [] }
        component = c
    }

    /// As the thread's file may have it. A login code and a sign-in link are only ever in memory: one that's still good
    /// comes back from the server on connect.
    var kept: Message {
        var m = self
        m.otp = nil
        if component?.isSignInLink == true { m.buttons = [] }
        return m
    }

    /// It still holds a sign-in link that no longer works.
    var holdsDeadLink: Bool { !buttons.isEmpty && component?.isSignInLink == true && (component?.linkEnds ?? .distantPast) <= .now }

    /// Takes over which cards history says were used. Never the other way: a tap still on its way isn't in history yet.
    mutating func heal(_ theirs: [RecordedCard]?) {
        for c in theirs ?? [] where c.done != nil {
            if let i = recorded?.firstIndex(where: { $0.id == c.id && $0.kind == c.kind }), recorded?[i].done == nil { recorded?[i].done = c.done }
        }
    }
}

extension [Message] {
    /// Takes out the messages Otto deleted, by wireID, and everything they carried (card, buttons, job cards).
    /// A reply to one stays and is marked, so its quote can say so. False when nothing here changed.
    mutating func drop(_ gone: Set<String>) -> Bool {
        var changed = false
        for i in indices where self[i].replyGone != true && self[i].replyTo.map(gone.contains) == true {
            self[i].replyGone = true
            changed = true
        }
        let before = count
        removeAll { gone.contains($0.wireID) }
        return changed || count != before
    }
}

/// What an edit says a message is now. `buttons` is nil when the edit leaves them alone.
struct Rewrite { let id: String; let text: String; var component: Component? = nil; var buttons: [ActionButton]? = nil }

/// A message of Otto's thread kept at hand, the same on every device (otto-core's pins.ts). `id` is the
/// message's wireID; `message` is the Mac's copy of it as it read when pinned, which outlives history.
struct Pin: Identifiable {
    let id: String
    let pinnedAt: Date
    let message: Message
}

/// Which of the tasks Otto works on a message is about, and how it stood then (OwnTasks.swift).
struct TaskRef: Codable, Hashable, Identifiable { let id: String; let title: String; let state: String? }

struct RemoteFile: Codable, Hashable {
    let id: String
    let name: String
    /// "image", "video", "audio" or "file".
    let kind: String
}

/// A list's rows, off the wire or off the disk, read one by one: a row that doesn't read costs only itself, not the page.
/// What hangs off a message (a card, a file, its buttons) costs less still: the words stay without it.
enum RowByRow {
    private static let extras: Set = ["files", "audio", "voice", "buttons", "scheduled", "recorded", "card", "component", "componentUsed", "used", "held", "jobs", "job", "task", "otp", "call"]

    /// One row, without the extras that don't read. Nil when it doesn't read without them either.
    static func one<T: Decodable>(_ data: Data) -> T? {
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            guard let key = field(error), extras.contains(key),
                  var row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], row[key] != nil else { return nil }
            if key == "buttons" { row[key] = [Any]() } else { row[key] = nil }   // a saved message always has its buttons, if only none
            return (try? JSONSerialization.data(withJSONObject: row)).flatMap { one($0) }
        }
    }

    /// Every row of a list (the one under `key`, when it isn't the whole body), nil in the place of each that doesn't
    /// read. Nil altogether only when there's no list.
    static func list<T: Decodable>(_ data: Data, in key: String? = nil) -> [T?]? {
        if key == nil, let all = try? JSONDecoder().decode([T].self, from: data) { return all }
        var body = try? JSONSerialization.jsonObject(with: data)
        if let key { body = (body as? [String: Any])?[key] }
        return (body as? [Any])?.map { row in
            (row as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { one($0) }
        }
    }

    /// The field of the row that didn't read.
    private static func field(_ error: Error) -> String? {
        switch error as? DecodingError {
        case .typeMismatch(_, let at)?, .valueNotFound(_, let at)?, .keyNotFound(_, let at)?, .dataCorrupted(let at)?: at.codingPath.first?.stringValue
        default: nil
        }
    }
}

struct CalEvent: Identifiable { let id = UUID(); let title: String; let start: Date; let minutes: Int }
struct MailItem: Identifiable { let id = UUID(); let from: String; let subject: String }
/// `id` is the server's note id, which closing one needs.
struct Loop: Identifiable { var id = UUID().uuidString; let title: String; let due: Date? }
struct Trigger: Identifiable { let id = UUID(); let title: String; let next: Date }

/// The hold on Otto's non-urgent messages (`/app/snooze`). `until` is nil when there's none.
struct Snooze: Decodable {
    struct Held: Decodable, Hashable { let text: String; let at: Date }
    var until: Date?
    var since: Date?
    var held: [Held]

    /// The server's dates are ISO 8601 with milliseconds, which `.iso8601` won't read.
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let date = (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601)) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "not a date: \(s)"))
        }
        return d
    }()
}

enum SnoozeChange { case minutes(Int), clear }

/// A build the Mac is offering (`GET /app/update`). `ipa` is a public link SideStore can fetch.
struct Release: Decodable {
    let version: String
    let build: String
    let ipa: String
    let source: String
}

struct Brief {
    var asOf: Date
    var events: [CalEvent]
    var inbox: [MailItem]
    var bulk: Int
    var loops: [Loop]
    var triggers: [Trigger]
}

/// A call with Otto inside the app, once it's over: how long it ran and what was said. Kept with its line in
/// the thread on this phone; the Mac's history has no such row, so other devices don't show it.
struct CallRecord: Codable, Hashable {
    struct Line: Codable, Hashable { let otto: Bool; let text: String }
    var seconds: Int
    var lines: [Line] = []
    /// It ended on an error once live, not on a hang-up. Optional: lines saved before this had none.
    var dropped: Bool? = nil
    /// "3:12", or "1:02:07" past the hour.
    var length: String { Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
}

/// What became of an approval decision: the Mac has it; there was nothing left to decide (it
/// expired, or a restart dropped it), so nothing was done; it went out and no answer came, so either may be
/// true; or it never left the phone (no connection), so nothing was decided and either answer is still open.
enum ApprovalOutcome { case done, gone, unknown, notSent }

// MARK: - The backend seam

/// Everything the app knows about the server goes through here.
/// The real one is a websocket to otto/server.ts over Tailscale, carrying the
/// same events the Telegram transport does. Swap it in at `OttoApp`.
protocol OttoBackend: AnyObject {
    var name: String { get }
    var isLive: Bool { get }
    /// Bumps on every successful (re)connect, so a drop too brief to see still triggers a catch-up.
    var connections: Int { get }
    /// Messages Otto sends, whenever it sends them (replies and proactive).
    var incoming: AsyncStream<Message> { get }
    /// Otto's tapbacks: (wireID of the message, emoji).
    /// A message's id and the emoji on it now; empty when yours was taken off on another device.
    var reactions: AsyncStream<(String, String)> { get }
    /// What Otto is doing right now ("Reading ChatView.swift"), while a reply is on its way.
    /// `short` is the same step in at most four words, for the header; nil from an older server.
    var statuses: AsyncStream<(String, String?)> { get }
    /// Otto's to-do list for the reply on its way, whole each time; empty when it's over.
    var todoLists: AsyncStream<[TodoItem]> { get }
    /// Otto's open to-dos (pending, in progress) between turns too, whole each time; empty when none.
    var openTodoLists: AsyncStream<[TodoItem]> { get }
    /// What Otto is doing in Chrome, whole each time; nil when the tile goes away.
    var browserTiles: AsyncStream<BrowserTile?> { get }
    /// Otto's own browser (OwnBrowser.swift): its page, who has control of it, and the logins and codes it needs.
    var ownBrowser: AsyncStream<OwnBrowserEvent> { get }
    /// A "browser.…" frame for it, now or never: false when there's no connection. Never kept, sent again or logged, since
    /// what you type is in some of them.
    func tell(browser frame: [String: Any]) -> Bool
    /// wireIDs of your messages Otto has just taken in.
    var reads: AsyncStream<[String]> { get }
    var desktopSync: DesktopSync? { get }
    /// Whether Otto is working on something you sent, as the server sees it.
    var typing: AsyncStream<Bool> { get }
    /// Otto's reply tool is writing a message for the app (one span for several bubbles): the typing dots.
    var composing: AsyncStream<Bool> { get }
    /// Approval screens the server raised, and ones it settled or dropped.
    var approvalUpdates: AsyncStream<ApprovalUpdate> { get }
    /// A reply's voice, landing after its text: (wireID, the clip, or nil when none is coming).
    var voices: AsyncStream<(String, RemoteFile?)> { get }
    /// Otto rewriting a message it already sent.
    var edits: AsyncStream<Rewrite> { get }
    /// Otto deleting a message it already sent, by wireID.
    var deletes: AsyncStream<String> { get }
    /// The one banner for what a focused desktop held, once it lets go: (newest held id, text). No bubble.
    var notifies: AsyncStream<(String, String)> { get }
    /// `scope` rides along only when it's wider than once: a server that never offered one never sees the field.
    func decide(approval id: String, approve: Bool, scope: ApprovalScope) async -> ApprovalOutcome
    /// GET /app/approvals: every approval the Mac still holds. Nil when it couldn't be asked or has no
    /// such route, which is not "none": the caller then leaves what it has alone.
    func pendingApprovals(background: Bool) async -> [ApprovalRequest]?
    /// The Mac leaves the alert for an approval to the app while it's connected (its hello says so), as long
    /// as the app tells it each time that it did alert (`alerted`). Untold, the Mac sends its own push.
    var alertsApprovals: Bool { get }
    func alerted(approval id: String) async
    /// Back in front: find out now whether the connection is still there.
    func probe() async
    /// In the background (or back from it): what only matters on screen needn't come meanwhile.
    func away(_ on: Bool)
    /// The Mac can end the turn Otto is on when asked (its hello says so), and the asking.
    var canStop: Bool { get }
    func stopTurn() async -> Bool
    /// A voice note is starting: its sound goes along as it's recorded, and `show` gets everything said so far each time
    /// more is heard. nil when the server can't, or isn't there: the note records all the same.
    func hearWords(_ show: @escaping @MainActor @Sendable (String) -> Void) -> WordStream?
    /// Why the last read of a card page failed: its HTTP status, 0 when no answer came, nil when it didn't fail.
    func dashFailure(_ path: String) -> Int?
    /// The last answer a card page got, kept on the phone, and when it was read.
    func dashKept(_ path: String, query: [URLQueryItem]) -> (data: Data, at: Date)?
    /// Drop every kept page (a forget, however it's asked for).
    func dropKept()
    /// Take the page Otto has open, or hand it back (POST /app/browser/hold). True once the Mac says it is as asked.
    func holdBrowser(_ hold: Bool) async -> Bool
    /// A tap, typing or a key on the held page (POST /app/browser/input). True once the Mac says it did it.
    func browserInput(_ input: BrowserInput) async -> Bool
    /// The newest `limit` messages of the thread on the server, or with `since`, every one after it.
    /// Nil when the server couldn't be reached or answered with an error.
    func history(background: Bool, limit: Int, since: Date?) async -> [Message]?
    /// The page of the thread before `date`, oldest first; empty when there's nothing further back. Nil as for `history`.
    func olderHistory(than date: Date) async -> [Message]?
    /// The messages that hold `words`, from the whole thread on the server: newest first, ThreadSearch.most at most.
    /// Nil when it couldn't be reached, or is too old to search.
    func searchHistory(_ words: String) async -> [Message]?
    /// True once the server has the message; false means try again later.
    func send(_ text: String, id: String, replyTo: String?, shared: Bool) async -> Bool
    /// Same contract as `send`, for a button tap under its bubble's id.
    func tap(_ button: ActionButton, id: String, source: String?) async -> Bool
    func react(to id: String, emoji: String) async
    /// Your emoji came off this message, whichever it was. A server too old to know this takes it and does nothing.
    func unreact(_ id: String) async
    /// Same contract as `send`.
    func sendPhoto(_ jpeg: Data, caption: String, id: String, replyTo: String?, shared: Bool) async -> Bool
    /// Same contract as `send`: a Wallet payment (amount, merchant, card) for money tracking.
    func wallet(_ fields: [String: String], id: String) async -> Bool
    /// Uploads an m4a voice note and returns its transcript ("" when there is none),
    /// or nil when the upload didn't make it, so the note stays pending and is retried.
    func sendVoice(_ m4a: Data, id: String, replyTo: String?, via: String?) async -> String?
    /// A file Otto sent (RemoteFile.id). Nil only when the server says it's gone (a 404); throws when
    /// it couldn't be asked or didn't hand it over (offline, a timeout, a 5xx), which a later try can fix.
    func file(_ id: String) async throws -> Data?
    func brief() async -> Brief
    func release() async -> Release?
    /// Reads the snooze (nil), snoozes or extends it by `.minutes`, or ends it and delivers what it held.
    func snooze(_ change: SnoozeChange?) async -> Snooze?
    /// Closes an open loop, or reopens it. False when the Mac didn't take it.
    func setLoop(_ id: String, done: Bool) async -> Bool
    /// "Speak replies when I speak", which lives on the Mac. `set` nil just reads it.
    func speakReplies(set: Bool?) async -> Bool?
    /// The Mac's /settings switches. `flip` nil just reads them.
    func settings(flip id: String?) async -> SettingsPage?
    /// One call to the dashboard API (`/app/dash/<path>`), the body of a 2xx or nil.
    func dashData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async -> Data?
    /// A one-time pass for the web call about to start (CallPass); nil without one.
    func callPass() async -> String?
    /// The flight-day card (`/app/gate`); nil when the Mac didn't answer.
    func gate() async -> GateReply?
    /// The passport page (`/app/stamps`); nil when the Mac didn't answer.
    func stamps() async -> StampsReply?
    /// Coding jobs, whole each time (the socket's "jobs" frame).
    var jobLists: AsyncStream<[CodeJob]> { get }
    /// GET /app/jobs; nil when the Mac didn't answer or has no such route.
    func jobs() async -> [CodeJob]?
    /// POST /app/jobs/<verb> {id, text}: the job as it now is, or the server's words for why not.
    func jobAction(_ verb: JobVerb, id: String, text: String?) async -> JobOutcome
    /// The tasks Otto works on by himself, every open one each time (the socket's "tasks" frame); never sent by an older server.
    var taskLists: AsyncStream<OwnTasksFrame> { get }
    /// GET /app/tasks/<id>, POST /app/tasks/<id>/<verb>, or with no id POST /app/tasks: a new one.
    func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer
    /// A file a task made, which the Mac only ever gives as plain text.
    func taskFile(_ name: String, of id: String) async -> TaskAnswer
    /// GET /app/<list>/<id>, or POST /app/<list>/<id>/<verb>: what he suggests ("suggested") and what he does on a schedule ("scheduled").
    func ask(_ list: String, _ id: String, _ verb: String?) async -> TaskAnswer
    /// Which task's page is in front of you, or none. Now or never: a new connection is told again.
    func look(task id: String?)
    /// Otto's helpers, whole each time (the socket's "helpers" frame); never sent by an older server.
    var helperLists: AsyncStream<[Helper]> { get }
    /// A stopped helper has been seen: the Mac lets it go.
    func seen(helper id: String) async
    /// Pinned messages, oldest first, whole each time: the socket's "pins" frame, on every connect and after
    /// every change from any device (the Mac's too).
    var pinLists: AsyncStream<[Pin]> { get }
    /// `id` nil reads the list (GET /app/pins); otherwise pins (`on`) or unpins that message.
    /// The list as the Mac now has it, or why not.
    func pins(_ id: String?, on: Bool) async -> PinOutcome
    /// "Ring my phone" as the Mac says it, on every connect and every change; nil once the socket drops.
    /// A server from before the switch never says, so its row never shows.
    var ringPhones: AsyncStream<RingPhone?> { get }
    /// Turns it on or off: the Mac's value once it has said, or why not.
    func ringPhone(_ on: Bool) async -> RingOutcome
}

/// While on, Otto rings this phone for every message, even with the Mac app open (otto-core docs/app-api.md,
/// "Ring my phone"). The Mac turns it off at the first real input there, and by `until` at the latest.
struct RingPhone: Equatable {
    let on: Bool
    let until: Date?
}

enum RingOutcome {
    case done(RingPhone)
    /// Reached, but it has never said: a server from before the switch.
    case unknown
    /// No socket, or no answer.
    case unreachable
}

enum PinOutcome {
    case done([Pin])
    /// The Mac's history has no such message (a 404): it never reached the Mac, or is too old to pin.
    case unknown
    /// No answer, or one that can't be read.
    case failed
}

extension OttoBackend {
    var desktopSync: DesktopSync? { nil }
    var voices: AsyncStream<(String, RemoteFile?)> { AsyncStream { _ in } }
    var edits: AsyncStream<Rewrite> { AsyncStream { _ in } }
    var deletes: AsyncStream<String> { AsyncStream { _ in } }
    var notifies: AsyncStream<(String, String)> { AsyncStream { _ in } }
    var openTodoLists: AsyncStream<[TodoItem]> { AsyncStream { _ in } }
    var browserTiles: AsyncStream<BrowserTile?> { AsyncStream { _ in } }
    var ownBrowser: AsyncStream<OwnBrowserEvent> { AsyncStream { _ in } }
    func tell(browser frame: [String: Any]) -> Bool { !isLive }
    func olderHistory(than date: Date) async -> [Message]? { nil }
    func searchHistory(_ words: String) async -> [Message]? { nil }
    func release() async -> Release? { nil }
    func snooze(_ change: SnoozeChange?) async -> Snooze? { nil }
    func setLoop(_ id: String, done: Bool) async -> Bool { !isLive }
    func speakReplies(set: Bool?) async -> Bool? { nil }
    func settings(flip id: String?) async -> SettingsPage? { nil }
    func dashData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async -> Data? { nil }
    func callPass() async -> String? { nil }
    func gate() async -> GateReply? { nil }
    func stamps() async -> StampsReply? { nil }
    var typing: AsyncStream<Bool> { AsyncStream { _ in } }
    var composing: AsyncStream<Bool> { AsyncStream { _ in } }
    var approvalUpdates: AsyncStream<ApprovalUpdate> { AsyncStream { _ in } }
    func decide(approval id: String, approve: Bool, scope: ApprovalScope) async -> ApprovalOutcome { .done }
    func pendingApprovals(background: Bool) async -> [ApprovalRequest]? { nil }
    var alertsApprovals: Bool { false }
    func alerted(approval id: String) async {}
    var canStop: Bool { false }
    func stopTurn() async -> Bool { false }
    func hearWords(_ show: @escaping @MainActor @Sendable (String) -> Void) -> WordStream? { nil }
    func dashFailure(_ path: String) -> Int? { nil }
    func dashKept(_ path: String, query: [URLQueryItem]) -> (data: Data, at: Date)? { nil }
    func dropKept() {}
    func probe() async {}
    func away(_ on: Bool) {}
    func holdBrowser(_ hold: Bool) async -> Bool { !isLive }   // sample data: there's no page to hold, so it just plays along
    func browserInput(_ input: BrowserInput) async -> Bool { !isLive }
    func wallet(_ fields: [String: String], id: String) async -> Bool { true }
    var jobLists: AsyncStream<[CodeJob]> { AsyncStream { _ in } }
    func jobs() async -> [CodeJob]? { nil }
    var taskLists: AsyncStream<OwnTasksFrame> { AsyncStream { _ in } }
    func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer { MockDash.task(id, verb, body: body) }
    func taskFile(_ name: String, of id: String) async -> TaskAnswer { MockDash.taskFile(name) }
    func ask(_ list: String, _ id: String, _ verb: String?) async -> TaskAnswer { MockDash.ask(list, id, verb) }
    func look(task id: String?) {}
    var helperLists: AsyncStream<[Helper]> { AsyncStream { _ in } }
    func seen(helper id: String) async {}
    var pinLists: AsyncStream<[Pin]> { AsyncStream { _ in } }
    func pins(_ id: String?, on: Bool) async -> PinOutcome { .failed }
    var ringPhones: AsyncStream<RingPhone?> { AsyncStream { _ in } }
    func ringPhone(_ on: Bool) async -> RingOutcome { .unknown }
    func jobAction(_ verb: JobVerb, id: String, text: String?) async -> JobOutcome { .failed(String(localized: "This is sample data: there’s no Mac to tell.")) }
}

/// One switch on the Mac's settings page; `section` is otto, recurring or connectors.
struct SettingToggle: Decodable, Identifiable, Hashable {
    let id: String
    let label: String
    let on: Bool
    let section: String
}

struct SettingsPage: Decodable {
    let toggles: [SettingToggle]
    /// Set after a flip; starts with "couldn't" when the Mac refused it.
    let note: String?
}

// MARK: - Mock

final class MockBackend: OttoBackend {
    let name = "Mock data"
    let isLive = false
    let connections = 0
    let incoming: AsyncStream<Message>
    let reactions = AsyncStream<(String, String)> { _ in }
    let statuses = AsyncStream<(String, String?)> { _ in }
    let todoLists = AsyncStream<[TodoItem]> { _ in }
    let reads = AsyncStream<[String]> { _ in }
    private let out: AsyncStream<Message>.Continuation
    #if DEBUG || SCROLLLAB
    let edits: AsyncStream<Rewrite>
    let deletes: AsyncStream<String>
    private let editOut: AsyncStream<Rewrite>.Continuation
    private let deleteOut: AsyncStream<String>.Continuation
    #endif

    init() {
        (incoming, out) = AsyncStream.makeStream()
        #if DEBUG || SCROLLLAB
        (edits, editOut) = AsyncStream.makeStream()
        (deletes, deleteOut) = AsyncStream.makeStream()
        #endif
        (ringPhones, ringOut) = AsyncStream.makeStream()
        #if DEBUG
        // `-ringPhone on|off`: the Mac says "ring my phone" is on or off; `-ringPhone later` on, then turned off
        // 8 s in, as the Mac does when it's used again. Without it the Mac never says: a server from before the switch.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ringPhone"), i + 1 < args.count {
            let on = RingPhone(on: true, until: .now.addingTimeInterval(12 * 3600))
            ringOut.yield(args[i + 1] == "off" ? RingPhone(on: false, until: nil) : on)
            if args[i + 1] == "later" {
                Task { [ringOut] in try? await Task.sleep(for: .seconds(8)); ringOut.yield(RingPhone(on: false, until: nil)) }
            }
        }
        #endif
    }

    let ringPhones: AsyncStream<RingPhone?>
    private let ringOut: AsyncStream<RingPhone?>.Continuation
    /// Plays along as the Mac would, but only where a fixture has said it has the switch.
    func ringPhone(_ on: Bool) async -> RingOutcome {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-ringPhone") else { return .unknown }
        let r = RingPhone(on: on, until: on ? .now.addingTimeInterval(12 * 3600) : nil)
        try? await Task.sleep(for: .milliseconds(300))
        ringOut.yield(r)
        return .done(r)
        #else
        return .unknown
        #endif
    }

    #if DEBUG || SCROLLLAB
    /// The scroll lab: messages of Otto's into the live loop all at once, a burst it takes one at a time.
    func labSay(_ texts: [String]) { labSay(texts.map { Message(from: .otto, text: $0) }) }
    func labSay(_ ms: [Message]) { for m in ms { out.yield(m) } }
    /// The server editing or deleting one of Otto's messages.
    func labEdit(_ id: String, _ text: String, _ component: Component? = nil) { editOut.yield(Rewrite(id: id, text: text, component: component)) }
    func labDelete(_ id: String) { deleteOut.yield(id) }
    #endif

    func react(to id: String, emoji: String) async {}
    func unreact(_ id: String) async {}
    func file(_ id: String) async -> Data? {
        #if DEBUG
        if id == "demo-study" { return try? JSONEncoder().encode(StudySet.demo) }
        if id.hasPrefix("demo-voice") { return Self.demoClip(id) }
        #endif
        return nil
    }
    #if DEBUG
    /// The sample threads' voice notes: a few seconds of a very quiet hum that swells like speech, as WAV, so the
    /// notes show a length and bars the way real ones do (with no clip they drew a dotted line and no length).
    private static func demoClip(_ id: String) -> Data {
        let rate = 8000, n = rate * (id.hasSuffix("me") ? 7 : 5), phase = Double(id.count)
        var d = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(UInt32(36 + n * 2)); d.append(contentsOf: "WAVEfmt ".utf8); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16)); d.append(contentsOf: "data".utf8); put(UInt32(n * 2))
        for i in 0..<n {
            let t = Double(i) / Double(n) * 22
            put(Int16(200 * (0.2 + 0.8 * abs(sin(t * 1.9 + phase) * sin(t * 0.43 + phase * 2))) * sin(Double(i) * 0.17)))
        }
        return d
    }
    #endif

    static let triggers: [DashTrigger] = {
        let h: Double = 3_600_000, now = Date().timeIntervalSince1970 * 1000
        return [
            DashTrigger(id: "a1", type: "cron", schedule: nil, gist: "overnight voice fix", repeating: false, enabled: true, nextRun: now + 14 * h, lastFired: nil),
            DashTrigger(id: "a2", type: "cron", schedule: "57 8 * * *", gist: "morning brief", repeating: true, enabled: true, nextRun: now + 20 * h, lastFired: nil),
            DashTrigger(id: "a3", type: "cron", schedule: "0 18 * * 1-5", gist: "homework run", repeating: true, enabled: true, nextRun: now + 5 * h, lastFired: nil),
            DashTrigger(id: "a4", type: "email", schedule: nil, gist: "tell me when the landlord replies", repeating: false, enabled: true, nextRun: nil, lastFired: nil),
            DashTrigger(id: "a5", type: "cron", schedule: nil, gist: "desk google login reminder", repeating: false, enabled: false, nextRun: nil, lastFired: "2026-10-26T07:00:28Z"),
        ]
    }()

    func dashData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async -> Data? {
        let enc = JSONEncoder()
        #if DEBUG
        if CommandLine.arguments.contains("-emptyDash"), path == "triggers" { return MockDash.data(path) }
        // `-changelog loading`: the log's answer never comes, for the loading state.
        if path == "changelog", UserDefaults.standard.string(forKey: "changelog") == "loading" { try? await Task.sleep(for: .seconds(3600)) }
        #endif
        if path == "triggers" { return try? enc.encode(["triggers": Self.triggers]) }
        if let canned = MockDash.data(path) { return canned }
        guard path == "triggers/item", let t = Self.triggers.first(where: { $0.id == query.first?.value }) else { return nil }
        var o = (try? JSONSerialization.jsonObject(with: enc.encode(t))) as? [String: Any] ?? [:]
        o["action"] = "Overnight fix the user asked for: replies in the app sound robotic. Find out why from the voice daemon’s own log, fix it on a branch, self-test it, and leave one line in the morning."
        o["createdAt"] = "2026-10-26T12:19:40Z"
        return try? JSONSerialization.data(withJSONObject: o)
    }

    func history(background: Bool, limit: Int, since: Date?) async -> [Message]? {
        return []
    }
    #if DEBUG
    /// `-olderMatches <n>`: the Mac found that many further back, a week apart, a few months ago.
    func searchHistory(_ words: String) async -> [Message]? {
        let n = UserDefaults.standard.integer(forKey: "olderMatches")
        guard n > 0 else { return nil }
        return (0..<n).map { i in
            Message(from: i % 2 == 0 ? .otto : .me, text: i % 2 == 0 ? "The \(words) is booked for the week after. I’ve put it in your calendar." : "Can you move the \(words) again?",
                    date: .now.addingTimeInterval(-86_400 * Double(120 + 7 * i)), serverID: "older-\(i)")
        }
    }
    #endif

    func send(_ text: String, id: String, replyTo: String?, shared: Bool) async -> Bool {
        Task {
            #if DEBUG || SCROLLLAB
            // `-quickReply`: the answer lands 1.5 s on, for recordings of a reply arriving (and the scroll lab's own build).
            try? await Task.sleep(for: .seconds(ProcessInfo.processInfo.arguments.contains("-quickReply") ? 1.5 : 60))
            #else
            try? await Task.sleep(for: .seconds(60))
            #endif
            out.yield(Message(from: .otto, text: "(mock) got it — \"\(text)\". the real me isn’t plugged in yet."))
        }
        return true
    }

    func tap(_ button: ActionButton, id: String, source: String?) async -> Bool {
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            out.yield(Message(from: .otto, text: "(mock) \(button.data ?? button.url ?? "") ✓"))
        }
        return true
    }

    func sendPhoto(_ jpeg: Data, caption: String, id: String, replyTo: String?, shared: Bool) async -> Bool {
        out.yield(Message(from: .otto, text: "(mock) nice photo"))
        return true
    }

    func sendVoice(_ m4a: Data, id: String, replyTo: String?, via: String?) async -> String? {
        out.yield(Message(from: .otto, text: "(mock) heard you"))
        return "(mock transcript)"
    }

    /// `-snoozed` starts it snoozed, for the card.
    private var snoozed: Snooze? = ProcessInfo.processInfo.arguments.contains("-snoozed")
        ? Snooze(until: .now.addingTimeInterval(1800), since: .now.addingTimeInterval(-1800),
                 held: [.init(text: "Marco read your message", at: .now.addingTimeInterval(-1500)),
                        .init(text: "A Figma newsletter", at: .now.addingTimeInterval(-900)),
                        .init(text: "Enel bill, €112, due Friday", at: .now.addingTimeInterval(-300))])
        : nil

    func snooze(_ change: SnoozeChange?) async -> Snooze? {
        switch change {
        case nil: break
        case .clear?: snoozed = nil
        case .minutes(let m)?:
            let from = snoozed?.until ?? .now
            snoozed = Snooze(until: from.addingTimeInterval(Double(m) * 60), since: snoozed?.since ?? .now, held: snoozed?.held ?? [])
        }
        return snoozed ?? Snooze(until: nil, since: nil, held: [])
    }

    func gate() async -> GateReply? {
        #if DEBUG
        // `-mockGate`: the flight-day card; off otherwise, so the other screenshots have a plain header.
        if !CommandLine.arguments.contains("-mockGate") { return nil }
        #endif
        let dep = Date().addingTimeInterval(3 * 3600)
        return GateReply(card: GateCard(
            key: "TA482@mock", flight: "TA482", carrier: "TA", from: "SFO", to: "JFK",
            fromCity: "San Francisco", toCity: "New York", date: String(ISO8601DateFormatter().string(from: dep).prefix(10)),
            departs: "08:45", arrives: "17:05", departsEst: "09:25", arrivesEst: "17:45",
            departsAt: ISO8601DateFormatter().string(from: dep), durationMinutes: 320, state: "scheduled",
            delayMinutes: 40, gate: "B12", terminal: "2", seat: "14A", cabin: "Economy", booking: "ABC123"))
    }

    #if DEBUG
    func settings(flip id: String?) async -> SettingsPage? {
        let t = { (id: String, label: String, on: Bool, section: String) in SettingToggle(id: id, label: label, on: on, section: section) }
        return SettingsPage(toggles: [
            t("brief", "morning brief", true, "otto"), t("voice", "speak replies when I speak", true, "otto"), t("quiet", "quiet hours", true, "otto"),
            t("scan", "email scans", true, "recurring"), t("digest", "weekly reading digest", false, "recurring"),
            t("gmail", "gmail", true, "connectors"), t("calendar", "calendar", true, "connectors"), t("drive", "drive", false, "connectors"),
        ], note: nil)
    }
    #endif

    func stamps() async -> StampsReply? {
        StampsReply(stamps: [
            TravelStamp(id: "new york", city: "New York", code: "JFK", country: "US", first: "2026-03-02", last: "2026-06-12", visits: 3,
                  places: [StampPlace(name: "Café Lume", kind: "cafe", status: "loved", note: "the cortado, and the window seat")]),
            TravelStamp(id: "lisboa", city: "Lisboa", country: "PT", first: "2026-05-01", last: "2026-05-01", visits: 1),
            TravelStamp(id: "san francisco", city: "San Francisco", code: "SFO", country: "US", first: "2026-06-20", last: "2026-06-20", visits: 1),
            TravelStamp(id: "tokyo", city: "Tokyo", code: "HND", country: "JP", first: "2026-08-14", last: "2026-08-14", visits: 1),
        ])
    }

    func brief() async -> Brief {
        let cal = Calendar.current
        func today(_ h: Int, _ m: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: Date())! }
        return Brief(
            asOf: Date(),
            events: [CalEvent(title: "Dentist", start: today(15, 30), minutes: 45),
                     CalEvent(title: "Call with design team", start: today(18), minutes: 30)],
            inbox: [MailItem(from: "Landlord", subject: "Boiler service this week"),
                    MailItem(from: "Electric Co.", subject: "Your bill is ready — €64.20")],
            bulk: 9,
            loops: [Loop(title: "Pay electric bill", due: cal.date(byAdding: .day, value: 2, to: Date())),
                    Loop(title: "Waiting on passport renewal", due: nil)],
            triggers: [Trigger(title: "Morning brief", next: cal.date(byAdding: .day, value: 1, to: today(8, 57))!),
                       Trigger(title: "Bill reminder", next: cal.date(byAdding: .day, value: 1, to: today(9))!)]
        )
    }
}
