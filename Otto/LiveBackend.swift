import CryptoKit
import Foundation
import Network
import UIKit

/// The real backend: a websocket to otto/server.ts over Tailscale.
///
/// Wire protocol (documented in full at the "App transport" block in server.ts):
///   GET  <server>/app          websocket, `Authorization: Bearer <token>`
///     app -> otto  {"type":"message","id":"<uuid>","text":"...","reply_to":"<id>"?}
///                  {"type":"tap","id":"<source wire ID>","op":"<uuid>","data":"<button data>","label":"..."}
///                  {"type":"react","op":"<uuid>","id":"<id>","emoji":"❤️"}
///                  {"type":"unreact","op":"<uuid>","id":"<id>"}   the emoji you had on it came off
///                  {"type":"stop","op":"<uuid>"}   end the turn Otto is on; only to a server whose hello says "stop":true
///                  {"type":"approval","op":"<uuid>","id":"<id>","decision":"approve"|"decline","scope":"task"|"always"?}
///                   `scope` only when the approval frame offered it ("scopes") and you picked it; absent means this once
///                  Each op is kept until {"type":"ack","id":"<op or message id>"} comes back and resent on the
///                  next connect until it does; the server handles a repeat once. A server that says
///                  {"type":"hello","acks":true} on connect acks; with an older one the write is all we get.
///                  Its hello may add "alerts":["approval"]: the app then alerts for an approval itself and says so with
///                  {"type":"approval_alerted","id":"<id>"}; unacked within 5 s, the server pushes as before (server-contract.md, item 7).
///     otto -> app  {"type":"message","id":"...","text":"...","ts":"<ISO>","buttons":[{"label","data"} or {"label","url"}],
///                   "files":[{"id","name","kind"}]?,"voice":{"id","name","kind"}?,"reply_to":"<id>"?,
///                   "src"?,"why"?  (only on messages Otto sent unprompted)}
///                   it may carry "component":{"kind":"code"|"limit"|…, …}: what the server wrote by itself, as data, drawn instead of the
///                   text and the card (Components.swift; a kind this build doesn't know shows the text), and "held":true with
///                   "reason":"talking"|"away"|"busy": kept back until you were free. History rows carry both too
///                  {"type":"react","id":"<id>","emoji":"👍"}
///                  {"type":"unreact","id":"<id>","from":"user"}   you took yours off on another device
///                  {"type":"edit","id":"<id>","text":"...","component"?:{…},"buttons"?:[…]}   Otto rewrote a message it sent (also takes
///                   off its `otp`, and its component unless a new one comes along: a service that's back changes the row it was down in)
///                  a history row may carry "componentUsed":["rule:<id>","pr:<repo>#<n>"]: rows of its component already answered; a
///                   "button_tapped" names one of them the same way in `card`
///                  {"type":"delete","id":"<id>"}   Otto deleted a message it sent (history names it in X-Otto-Deleted)
///                  a "message" may carry "otp":{"code","sender"?}: a verification code, shown in a drawer (OTP.swift)
///                  {"type":"status","text":"Reading ChatView.swift","short"?:"Reading ChatView"}   while a reply is in the works;
///                   `short` is the step in at most four words, for the header
///                  {"type":"composing","on":bool}   Otto's reply tool is writing a message for this thread (several bubbles are one
///                   span); on connect too, right after "typing". The only time the thread shows the typing dots
///                  {"type":"approval","id","title","summary","files","expires",…}   something that needs your yes (Approvals.swift);
///                   {"type":"approval_done","id"} once it's settled. It may carry "payment", and, from a server that has them,
///                   "scopes":["task","always"] with "rule":"…" (a yes that lasts) and "draft":{"channel","to","cc"?,"subject"?,"body"}
///                  {"type":"read","ids":["<uuid>"]}   your messages Otto has taken in
///                  {"type":"terminal","text":"first six words…","ts":"<ISO>"}   a prompt typed in Otto's terminal
///                  {"type":"echo","id","text","ts","shared"?,"files"?,"voice"?}   yours, from the share sheet or the dashboard
///                  {"type":"todos","items":[{"text","status":"pending"|"in_progress"|"completed"}]}   Otto's to-do list while it works; [] when done
///                  {"type":"open_todos","items":[{"text","status":"pending"|"in_progress"}]}   its open to-dos, idle too; on connect and on change
///                  {"type":"browser","image":"data:image/jpeg;base64,…"|null,"caption":"example.com · clicks Generate","url","ts":<epoch ms>}
///                   what Otto is doing in Chrome, whole each time (≤ 1/s; on connect only while live); {"type":"browser","done":true} ends it.
///                   From a server that can hand the page over it may carry "control":true, and "held":true while you have it:
///                   POST /app/browser/hold {"hold":bool} and POST /app/browser/input (server-contract.md, item 8)
///                  {"type":"browser","source":"server",…}, {"type":"browser.control",…} and {"type":"browser.login",…}   Otto's own
///                   browser, who has control of it, and a form for a login or a code (OwnBrowser.swift; app-api.md, "Otto's own browser")
///     app -> otto  {"type":"hello","logins":true}   first on every connection: this app has that form
///                  {"type":"browser.look"}, {"type":"browser.take"}, {"type":"browser.input"}, {"type":"browser.handback"},
///                  {"type":"browser.login.fill"}, {"type":"browser.login.cancel"}   no acks, and none is sent twice
///     otto -> app  a "message" (and its history row) may carry "quiet":true: a desktop was focused, so no banner
///                  {"type":"notify","id":"<newest held id>","text":"...","count":N}   focus ended: one banner for what was held, no bubble
///                  {"type":"reminders","items":[{"id","at":"<ISO>","text"}]}   every upcoming reminder, on connect and on change:
///                   each becomes a local notification (Reminders.swift), so it fires with the Mac off; we answer
///                   {"type":"reminders_ack","items":[{"id","at"}]} for those really pending, and the server stops alerting for them
///                  {"type":"jobs","jobs":[WireJob],"usage","github"}   the coding jobs, whole: on connect when the Mac has them
///                   and whenever one changes (Jobs.swift). A "message" (and its history row) may carry "jobs":["<job id>"]
///                   (or "job", the first of them): each draws as a card under that message. GET /app/jobs is the same list;
///                   POST /app/jobs/<answer|steer|stop|merge|resolve> {"id","text"?} acts on one and answers with it.
///                  {"type":"tasks","tasks":[Row],"resolved":N}   the tasks Otto works on, every open one: on connect and with every change.
///                   A "message" (and its history row) may carry "task":{"id","title","state"}: the one it's about
///     app -> otto  {"type":"task.look","id":"t…"|null}   which task's page is in front of you, so nothing is said in the chat about it
///     otto -> app  {"type":"helpers","helpers":[{"id","label","state":"working"|"done"|"failed","step"?,"startedAt","endedAt"?,"error"?,
///                   "steps":[{"label","ts"}]}]}   Otto's helpers (subagents), whole: on connect, and on change during and after a turn.
///                   A done one leaves 6 s after it ended; a failed one stays until we send {"type":"helpers.seen","id"} (Helpers.swift)
///                  {"type":"voice","id":"<id>","voice":{"id","name","kind"}|null}   the spoken version of a message
///                   that came with "voicePending":true (we connect with ?voiceLater=1); null = none coming
///                  {"type":"notifications_read","ids"} and {"type":"button_tapped",…}   what your other devices read and used, kept in
///                   DesktopSync; on connect those since our ?synced=, then {"type":"synced","ts":<epoch ms>}, the time to connect
///                   with next. 0 until one has come. An older server sends all of them each time, and no "synced"
///                  {"type":"pins","pins":[{"id","pinnedAt":"<ISO>","message":<its history row as it read when pinned>}]}   the
///                   pinned messages, oldest first, at most 20, whole: on every connect (empty too) and after every change from any
///                   device. Empty while show-off mode is live; the hello's "showoff":{"until"} says when to read GET /app/pins again
///                  {"type":"ring.phone","on":true,"until":"<ISO>"} or {"type":"ring.phone","on":false}   "ring my phone": while on,
///                   every message rings this phone, Mac app open or not. On every connect and every change (the Mac turns it off
///                   at its first real input, or at `until`); a server from before the switch never sends it
///     app -> otto  {"type":"ring.phone","on":bool}   turns it on (again: 12 more hours) or off. No ack: the frame above comes
///                   back to every app, this one too; an off when it's already off gets nothing back
///   talk mode, on the same socket (otto-core's otto/talk.ts has the whole protocol; Talk.swift speaks it):
///     app -> otto  {"type":"talk.start"}, {"type":"talk.audio","audio":"<base64 16 kHz mono s16le, ≤ 200 ms>"},
///                  {"type":"talk.end"} (the phone's pause), {"type":"talk.cut"} (you talked over Otto), {"type":"talk.stop"}
///     otto -> app  talk.ready, talk.partial, talk.ending, talk.final, talk.accepted, talk.text, talk.audio (a playable
///                  WAV each, in order), talk.done, talk.cut, talk.error, talk.timing: each with the server's "turn"
///                  An older server ignores talk.start and never says talk.ready: talk then sends voice notes.
///   a voice note's live words, on the same socket (WordStream.swift), only to a server whose hello says "words":true:
///     app -> otto  {"type":"words.start","id":"<uuid>"} as the note begins, {"type":"words.audio","id","audio":"<as talk's>"},
///                  {"type":"words.end","id"} once it's sent or cancelled
///     otto -> app  {"type":"words.partial","id","text"}   everything said so far, whole each time; {"type":"words.error","id","error"}
///                  Only for showing: the note still goes to POST /app/voice, whose transcript is the one that counts.
///   GET  <server>/app/approvals  [approval frame without "type"], the ones still pending ([] when none); not on every
///                   server yet, and a 404 means "can't say", never "none" (design/hillclimb-2026-11-16/server-contract.md)
///   GET  <server>/app/brief    brief JSON
///   GET  <server>/app/history?limit=|since=|before=&limit=  [{"dir":"in"|"out","text","ts","id"?,"kind":"terminal"?,"read"?, and on Otto's: "files","voice","reply_to","buttons"?,"src"?,"why"?}]   (X-Otto-Background: 1 from the background refresh)
///   GET  <server>/app/file/<id>  a file or voice clip from a message
///   POST <server>/app/photo?text=<caption>&id=<uuid>  JPEG body -> 204 once the server has it
///   POST <server>/app/voice?id=<uuid>&via=talk?    m4a body -> {"text": "<transcript>"}; an id the Mac already has
///                   (a talk turn's, saved over the stream) is answered and not taken in twice
///   POST <server>/app/ask     {"id","text","via":"siri"|"here","place"?} -> {"reply"?:{"id","text","buttons"}}  (Siri; waits for Otto's first reply)
///   POST <server>/app/photo?snap=1&id=<uuid>  JPEG body -> the same answer, for the Snap intent
///   GET  <server>/app/history/search?q=  {"matches":[rows as above]}, from the whole thread, newest first, 20 at most; 404 on an older server
///   POST <server>/app/health  JSON {notifications, backgroundRefresh, keepAwake, shareConfigured, lastRefresh?, build, version, ios, reason, drops?} -> 204
///                   `drops`: the connections that ended since the last report, oldest first, 10 at most (Connection.swift, Drop):
///                   {"at":"<ISO>","why":"front"|"ring"|"path"|"keepalive"|"connect"|"gone"|"closed"|"lost","up":<seconds>,
///                   "net":"wifi"|"cellular"|"other"|"none","front":bool,"code"?:<close code, or the system's error>}
///   POST <server>/app/crash  JSON {app: "ios", version, build, screen, reason, stack} -> 204: a crash iOS reported (Crashes.swift)
///   GET  <server>/app/pins      {"pins":[…]} as the frame; POST /app/pins {"id"} pins a message (404: history has no such id),
///                   POST /app/pins/unpin {"id"} unpins it; both answer {"pins"} and send every app the frame
///   GET  <server>/app/tasks?v=2, /app/made   what's on the go and what Otto made, for their pages (TasksViews.swift); 404 on an older server
///   GET  <server>/app/tasks/<id>, POST /app/tasks and /app/tasks/<id>/<verb>, GET /app/tasks/<id>/files/<name>   the tasks Otto works on
///                   by himself (OwnTasks.swift; app-api.md, "Tasks Otto works on"). A server from before them has no "tasks" in the first
///   <server>/app/dash/*         the web dashboard's API (otto/dash-types.ts), same token
final class LiveBackend: OttoBackend {
    let name = "Otto server"
    var isLive: Bool { lock.withLock { live } }
    var connections: Int { lock.withLock { connects } }
    /// Why the socket last dropped, and when — shown under Status, since a drop that only
    /// happens on one network can't be seen from the Mac.
    var lastDrop: String? { lock.withLock { drop } }
    private var drop: String?
    /// The same for the Mac, which only sees that they closed: sent with the next health report.
    private var drops = DropLog()
    let incoming: AsyncStream<Message>
    let reactions: AsyncStream<(String, String)>
    let statuses: AsyncStream<(String, String?)>
    let todoLists: AsyncStream<[TodoItem]>
    let openTodoLists: AsyncStream<[TodoItem]>
    let browserTiles: AsyncStream<BrowserTile?>
    let ownBrowser: AsyncStream<OwnBrowserEvent>
    let jobLists: AsyncStream<[CodeJob]>
    let helperLists: AsyncStream<[Helper]>
    let taskLists: AsyncStream<OwnTasksFrame>
    let pinLists: AsyncStream<[Pin]>
    let ringPhones: AsyncStream<RingPhone?>
    let desktopSync: DesktopSync?
    let reads: AsyncStream<[String]>
    let typing: AsyncStream<Bool>
    let composing: AsyncStream<Bool>
    let approvalUpdates: AsyncStream<ApprovalUpdate>
    let voices: AsyncStream<(String, RemoteFile?)>
    let edits: AsyncStream<Rewrite>
    let deletes: AsyncStream<String>
    let notifies: AsyncStream<(String, String)>

    /// The pair in use: http(s)://host:port and its token. Replaced only once the Mac has refused the token
    /// and setup has saved a new pair (setup runs in this same process, and the store keeps this backend).
    private var base: URL { lock.withLock { pair.base } }
    private var token: String { lock.withLock { pair.token } }
    private var pair: (base: URL, token: String)
    private let out: AsyncStream<Message>.Continuation
    private let reacted: AsyncStream<(String, String)>.Continuation
    private let status: AsyncStream<(String, String?)>.Continuation
    private let todosOut: AsyncStream<[TodoItem]>.Continuation
    private let openTodosOut: AsyncStream<[TodoItem]>.Continuation
    private let browserOut: AsyncStream<BrowserTile?>.Continuation
    private let ownOut: AsyncStream<OwnBrowserEvent>.Continuation
    private let jobsOut: AsyncStream<[CodeJob]>.Continuation
    private let helpersOut: AsyncStream<[Helper]>.Continuation
    private let tasksOut: AsyncStream<OwnTasksFrame>.Continuation
    private let pinsOut: AsyncStream<[Pin]>.Continuation
    private let ringOut: AsyncStream<RingPhone?>.Continuation
    /// "Ring my phone" as this connection's server last said it, nil until it has; and how many times it has said.
    private var ring: RingPhone?
    private var ringFrames = 0
    /// Show-off mode ends on its own with no frame: the pins are read again then.
    private var showoffEnd: Task<Void, Never>?
    private let readIDs: AsyncStream<[String]>.Continuation
    private let typingOn: AsyncStream<Bool>.Continuation
    private let composingOn: AsyncStream<Bool>.Continuation
    private let approvalOut: AsyncStream<ApprovalUpdate>.Continuation
    private let voiceOut: AsyncStream<(String, RemoteFile?)>.Continuation
    private let edited: AsyncStream<Rewrite>.Continuation
    private let deleted: AsyncStream<String>.Continuation
    private let notifyOut: AsyncStream<(String, String)>.Continuation
    private let session = URLSession(configuration: .default)
    /// The socket's own session, replaced on every drop. After iOS suspends the app a
    /// session can be left where every new websocket handshake fails while plain HTTP on
    /// the shared one still works: "not connected" for good, with history still syncing.
    private var wsSession = URLSession(configuration: .default)
    private let lock = NSLock()
    private var live = false
    private var connects = 0
    /// The app is in the background (`away(_:)`).
    private var isAway = false
    /// The connection in use, once it's up, and its socket.
    private var link: Link?
    private var socket: URLSessionWebSocketTask? { link?.task }
    /// Tapbacks not yet acked, oldest first. On disk, so one made just before the app is
    /// killed still goes. (Messages, taps and payments are kept in the thread instead.)
    private var outbox: [String] = UserDefaults.standard.stringArray(forKey: "otto.outbox") ?? [] {
        didSet { UserDefaults.standard.set(outbox, forKey: "otto.outbox") }
    }
    /// Whether this connection's server acks (its hello); nil until it has said, or 3s have passed.
    private var acksOn: Bool?
    /// What this connection's server leaves to the app to alert for (its hello's "alerts"): with "approval"
    /// there, it holds its own push for five seconds and drops it if the app says it alerted (server-contract.md, item 7).
    private var appAlerts: Set<String> = []
    var alertsApprovals: Bool { lock.withLock { live && appAlerts.contains("approval") } }
    /// Its hello's "stop": it takes {"type":"stop"} and ends the turn Otto is on.
    private var canStopTurn = false
    /// Its hello's "words": it takes a voice note's sound as it's recorded and says what it hears.
    private var hearsWords = false
    /// The note being recorded, and where its words go.
    private var wordsOut: (stream: WordStream, show: @MainActor @Sendable (String) -> Void)?
    /// The last failure of each card page, by path (see `dashFailure`).
    private var dashFailures: [String: Int] = [:]
    func dashFailure(_ path: String) -> Int? { lock.withLock { dashFailures[path] } }
    /// Op ids the server has acked and nobody has collected yet, and those it acked as gone.
    private var acked: Set<String> = []
    private var gone: Set<String> = []
    private var loop: Task<Void, Never>?
    private var talkOut: AsyncStream<Data>.Continuation?
    /// Where talk.* frames go, in the order they came: the talk under way, if any.
    var talkSink: AsyncStream<Data>.Continuation? {
        get { lock.withLock { talkOut } }
        set { lock.withLock { talkOut?.finish(); talkOut = newValue } }
    }

    init(serverURL: URL, token: String) {
        let base = Self.origin(serverURL)
        pair = (base, token)
        desktopSync = DesktopSync(key: "otto.desktopSync.\(base.absoluteString)")
        defer { sweepKept(); PeopleSearch.keep(only: base) }
        (incoming, out) = AsyncStream.makeStream()
        (reactions, reacted) = AsyncStream.makeStream()
        (statuses, status) = AsyncStream.makeStream()
        (todoLists, todosOut) = AsyncStream.makeStream()
        (openTodoLists, openTodosOut) = AsyncStream.makeStream()
        (browserTiles, browserOut) = AsyncStream.makeStream()
        (ownBrowser, ownOut) = AsyncStream.makeStream()
        (jobLists, jobsOut) = AsyncStream.makeStream()
        (helperLists, helpersOut) = AsyncStream.makeStream()
        (taskLists, tasksOut) = AsyncStream.makeStream()
        (pinLists, pinsOut) = AsyncStream.makeStream()
        (ringPhones, ringOut) = AsyncStream.makeStream()
        (reads, readIDs) = AsyncStream.makeStream()
        (typing, typingOn) = AsyncStream.makeStream()
        (composing, composingOn) = AsyncStream.makeStream()
        (approvalUpdates, approvalOut) = AsyncStream.makeStream()
        (voices, voiceOut) = AsyncStream.makeStream()
        (edits, edited) = AsyncStream.makeStream()
        (deletes, deleted) = AsyncStream.makeStream()
        (notifies, notifyOut) = AsyncStream.makeStream()
        loop = Task { [weak self] in await self?.run() }
    }

    deinit { loop?.cancel(); showoffEnd?.cancel(); socket?.cancel(with: .goingAway, reason: nil); wsSession.invalidateAndCancel() }

    private static func origin(_ url: URL) -> URL {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if c.scheme == "ws" { c.scheme = "http" }
        if c.scheme == "wss" { c.scheme = "https" }
        c.path = ""
        return c.url!
    }

    static func fromDefaults() -> LiveBackend? {
        guard let p = Pairing.pair() else {
            PeopleSearch.keep(only: nil); KeptJobs.clear()   // unpaired: no Mac's people stay in Search, nor its jobs here
            // Paired once: its own thread, with no token and no connection, until it's paired again. Never sample data.
            return Pairing.last().map { LiveBackend(serverURL: $0, token: "") }
        }
        ShareDirect.save(serverURL: p.server.absoluteString, token: p.token)   // the share sheet's way in on builds without an app group
        return LiveBackend(serverURL: p.server, token: p.token)
    }

    // MARK: OttoBackend

    func history(background: Bool, limit: Int, since: Date?) async -> [Message]? {
        // With its Z: a time without a zone is read as the Mac's own, hours off.
        let q = since.map { [URLQueryItem(name: "since", value: $0.formatted(.iso8601.year().month().day().timeZone(separator: .omitted).time(includingFractionalSeconds: true)))] }
            ?? [URLQueryItem(name: "limit", value: String(limit))]
        guard let (data, resp) = await fetch("app/history", background: background, query: q),
              let list: [WireHistory?] = RowByRow.list(data) else { return nil }
        let rows = list.compactMap { $0 }
        // Messages the server took back: a "delete" patch each, so the thread drops its copy.
        let gone = (resp.value(forHTTPHeaderField: "X-Otto-Deleted") ?? "").split(separator: ",").map { id -> Message in
            var m = Message(from: .otto, text: "", date: .distantPast, serverID: String(id)); m.patch = "delete"; return m   // dated nowhere, so the sync cursor never moves for it
        }
        // Ids make the merge exact: yours come back under the UUID this phone sent them with.
        // One of yours without an id (written before they had one) can't be matched, so it's left out.
        return rows.filter { $0.dir != "in" || $0.id != nil || $0.kind == "terminal" }.map(Self.message) + gone
    }

    func olderHistory(than date: Date) async -> [Message]? {
        guard let (data, _) = await fetch("app/history", query: [URLQueryItem(name: "before", value: date.ISO8601Format()), URLQueryItem(name: "limit", value: "100")]),
              let rows: [WireHistory?] = RowByRow.list(data) else { return nil }
        return rows.compactMap { $0 }.map(Self.message).filter { $0.patch == nil }
    }

    func searchHistory(_ words: String) async -> [Message]? {
        guard let (data, _) = await fetch("app/history/search", query: [URLQueryItem(name: "q", value: words)]),
              let matches: [WireHistory?] = RowByRow.list(data, in: "matches") else { return nil }
        return matches.compactMap { $0 }.map(Self.message).filter { $0.patch == nil }
    }
    /// One /app/history row as a message; a pin's copy is one of these too.
    private static func message(_ r: WireHistory) -> Message {
        var m = r.kind == "terminal" ? terminal(r.text, ts: r.ts)
        : r.dir == "in"
            // Preserve the exact wire ID, including UUID casing from other devices.
            // A voice note or a photo of yours from another device (the Mac) carries the server's copy.
            ? Message(id: r.id.flatMap(UUID.init(uuidString:)) ?? UUID(), from: .me, text: Message.typed(r.text, files: r.files, voice: r.voice), date: date(r.ts) ?? Date(),
                      isVoice: r.voice != nil, shared: r.shared, serverID: r.id, read: r.read, files: r.files, audio: r.voice)
            : Message(from: .otto, text: r.text, date: date(r.ts) ?? Date(),
                      buttons: (r.buttons ?? []).map(\.button),
                      isVoice: r.voice != nil || r.voicePending == true, serverID: r.id, replyTo: r.reply_to, files: r.files, audio: r.voice,
                      thread: r.thread, level: r.level, src: r.src, why: r.why, scheduled: r.scheduled, recorded: r.recorded, card: r.card,
                      component: r.component, held: Held(r.held, reason: r.reason),
                      jobs: r.jobs ?? r.job.map { [$0] }, task: r.task, quiet: r.quiet, pushed: r.pushed)
        m.reaction = r.reaction
        // Rows of its component answered on another device: which, not how.
        for key in r.componentUsed ?? [] { if let row = m.component?.row(named: key) { m.spend(row, "") } }
        if r.kind == "edit" || r.kind == "reaction" { m.patch = r.kind }
        return m
    }

    /// The pins of a frame or an answer. One that doesn't read is left out rather than losing them all;
    /// nil only when the list itself doesn't, so a bad frame never reads as "none pinned".
    static func pins(from data: Data) -> [Pin]? {
        struct One: Decodable {
            let pin: Pin?
            init(from d: Decoder) throws {
                struct Wire: Decodable { let id: String; let pinnedAt: String; let message: WireHistory }
                pin = (try? Wire(from: d)).flatMap { w in LiveBackend.date(w.pinnedAt).map { Pin(id: w.id, pinnedAt: $0, message: LiveBackend.message(w.message)) } }
            }
        }
        struct List: Decodable { let pins: [One] }
        return (try? JSONDecoder().decode(List.self, from: data))?.pins.compactMap(\.pin)
    }

    func pins(_ id: String?, on: Bool) async -> PinOutcome {
        var req = URLRequest(url: base.appending(path: id == nil ? "app/pins" : on ? "app/pins" : "app/pins/unpin"), timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let id {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["id": id])
        }
        guard let (data, resp) = try? await session.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode else { return .failed }
        if code == 404 && id != nil && on { return .unknown }
        guard code == 200, let list = Self.pins(from: data) else { return .failed }
        return .done(list)
    }

    /// Show-off mode is on until `until`: past it the Mac sends no frame, so the pins are read again then.
    private func rereadPins(after until: String?) {
        guard let end = Self.date(until), end > .now else { return }
        lock.withLock {
            showoffEnd?.cancel()
            showoffEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 2))
                guard !Task.isCancelled, let self, case .done(let list) = await pins(nil, on: false) else { return }
                pinsOut.yield(list)
            }
        }
    }

    /// "Ring my phone", on or off, now or never: the frame has no ack, so an outbox would hold it at its head for good,
    /// and a replayed "on" would turn it back on after the Mac had turned it off. The answer is the frame that comes back.
    /// From a background launch (Shortcuts, the Action button) the socket may still be on its way, so it's waited for.
    func ringPhone(_ on: Bool) async -> RingOutcome {
        await probe(.ring)   // a socket iOS froze reads as live: settle it first
        let up = { self.lock.withLock { self.live && self.socket?.state == .running } }
        var end = Date.now.addingTimeInterval(10)
        while !up(), Date.now < end { try? await Task.sleep(for: .milliseconds(100)) }
        end = Date.now.addingTimeInterval(3)   // the Mac says it right after the connect
        while up() && lock.withLock({ ring == nil }), Date.now < end { try? await Task.sleep(for: .milliseconds(100)) }
        let (task, now, seen) = lock.withLock { (live ? socket : nil, ring, ringFrames) }
        guard let task else { return .unreachable }
        guard let now else { return .unknown }
        if !on && !now.on { return .done(now) }   // off already, and a second off gets no answer
        guard let json = try? JSONSerialization.data(withJSONObject: ["type": "ring.phone", "on": on]),
              (try? await task.send(.string(String(decoding: json, as: UTF8.self)))) != nil else { return .unreachable }
        end = Date.now.addingTimeInterval(5)
        while Date.now < end {
            // Counted, not compared: an "on" while on comes back as the same value.
            if let r = lock.withLock({ ringFrames > seen ? ring : nil }), r.on == on { return .done(r) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return .unreachable
    }

    /// Straight onto the open socket, no outbox: the store keeps unsent messages
    /// (saved with the thread) and retries them, so they survive a restart.
    func send(_ text: String, id: String, replyTo: String?, shared: Bool) async -> Bool {
        if text.lowercased().hasPrefix("forget ") { dropKept() }   // a forget asked for in words: nothing kept outlives the asking
        var frame: [String: Any] = ["type": "message", "text": text, "id": id]
        if let replyTo { frame["reply_to"] = replyTo }
        if shared { frame["shared"] = true }
        return await handOver(frame, op: id)
    }

    /// A tap is kept in the thread like a message (its bubble is the label), under its own id.
    func tap(_ button: ActionButton, id: String, source: String?) async -> Bool {
        if (button.data ?? "").lowercased().hasPrefix("forget ") { dropKept() }   // the thread's "Forget it" chip
        return await handOver(DesktopSync.tapFrame(button, op: id, source: source), op: id)
    }

    /// A Wallet payment that couldn't go up over HTTP when it happened, kept in the thread until acked.
    func wallet(_ fields: [String: String], id: String) async -> Bool {
        await handOver(fields.merging(["type": "wallet", "op": id]) { a, _ in a }, op: id)
    }

    /// Straight to the socket and waited on, not the outbox: see OttoStore.decide. One op per
    /// approval, so "Try again" after a lost ack is recognised as the same decision.
    func decide(approval id: String, approve: Bool, scope: ApprovalScope) async -> ApprovalOutcome {
        let op = "approval-\(id)"
        var frame = ["type": "approval", "op": op, "id": id, "decision": approve ? "approve" : "decline"]
        if approve && scope != .once { frame["scope"] = scope.rawValue }
        switch await hand(frame, op: op) {
        case .notSent: return .notSent   // no socket, or the write failed: nothing reached the Mac
        case .unconfirmed: return .unknown
        case .confirmed: return lock.withLock { gone.remove(op) != nil } ? .gone : .done
        }
    }

    /// Ends the turn Otto is on. True once the Mac has the ask; it says in the thread that it stopped.
    func stopTurn() async -> Bool {
        let op = UUID().uuidString
        return await handOver(["type": "stop", "op": op], op: op)
    }
    var canStop: Bool { lock.withLock { live && canStopTurn } }

    func hearWords(_ show: @escaping @MainActor @Sendable (String) -> Void) -> WordStream? {
        guard let conn = lock.withLock({ live && hearsWords ? connects : nil }) else { return nil }
        // Only on the connection it began on: after a drop the server has lost the start of the note.
        let words = WordStream(send: { [weak self] in self?.connections == conn && self?.talkSend($0) == true },
                               done: { [weak self] in self?.lock.withLock { self?.wordsOut = nil } })
        lock.withLock { wordsOut = (words, show) }
        return words
    }

    func pendingApprovals(background: Bool) async -> [ApprovalRequest]? { await get("app/approvals", background: background) }

    /// Straight onto the socket, once, with no op. It only means anything inside the Mac's five seconds, so it
    /// is never queued or sent again; and the outbox waits for an ack per frame, which this one never gets:
    /// queued there, the first alert held up every frame behind it (the next approval's alert among them).
    func alerted(approval id: String) async { await sendOnce(["type": "approval_alerted", "id": id]) }
    /// The same way: the sheet says it again each time it opens, so a lost one is sent again then.
    func seen(helper id: String) async { await sendOnce(["type": "helpers.seen", "id": id]) }
    private func sendOnce(_ frame: [String: String]) async {
        guard let task = lock.withLock({ socket }),
              let json = try? JSONSerialization.data(withJSONObject: frame),
              let s = String(data: json, encoding: .utf8) else { return }
        try? await task.send(.string(s))
    }

    /// The Mac's own word for it, not just a 2xx: `held` as asked, `ok` true.
    func holdBrowser(_ hold: Bool) async -> Bool {
        struct Held: Decodable { let held: Bool }
        return (await postJSON("app/browser/hold", ["hold": hold]).flatMap { try? JSONDecoder().decode(Held.self, from: $0) })?.held == hold
    }
    func tell(browser frame: [String: Any]) -> Bool { talkSend(frame) }
    func browserInput(_ input: BrowserInput) async -> Bool {
        struct Done: Decodable { let ok: Bool }
        return (await postJSON("app/browser/input", input.body).flatMap { try? JSONDecoder().decode(Done.self, from: $0) })?.ok == true
    }

    /// A small JSON POST: the body of a 2xx, or nil. Ten seconds: these answer a tap.
    private func postJSON(_ path: String, _ body: [String: Any]) async -> Data? {
        var req = URLRequest(url: base.appending(path: path), timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(code) else { return nil }
        return data
    }

    func react(to id: String, emoji: String) async {
        await write(["type": "react", "id": id, "emoji": emoji])
    }

    /// Behind the `react` it takes back, which may still be waiting in the outbox.
    func unreact(_ id: String) async {
        await write(["type": "unreact", "id": id])
    }

    /// A tapback of this phone's own on `id` is still on its way to the Mac: newer than anything another device did.
    private func reacting(to id: String) -> Bool {
        lock.withLock { outbox }.contains {
            guard let f = $0.data(using: .utf8).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return false }
            return f["type"] as? String == "react" && f["id"] as? String == id
        }
    }

    /// True once the server has it: a write into a socket iOS froze also "succeeds", so a
    /// server that acks is waited on, and one that doesn't answer in time is a failure to retry.
    private func handOver(_ frame: [String: Any], op: String) async -> Bool { await hand(frame, op: op) == .confirmed }

    /// How far a frame got: never out of the phone, out with no ack, or acked.
    private enum Handed { case notSent, unconfirmed, confirmed }
    private func hand(_ frame: [String: Any], op: String) async -> Handed {
        guard let task = lock.withLock({ socket }),
              let json = try? JSONSerialization.data(withJSONObject: frame),
              let s = String(data: json, encoding: .utf8) else { return .notSent }
        do { try await task.send(.string(s)) } catch { return .notSent }
        return await confirmed(op, on: task) ? .confirmed : .unconfirmed
    }

    /// The server's ack for `op`, or true at once for a server too old to send one.
    /// ponytail: polls every 50ms rather than keeping continuations; there are only ever a few waiting.
    private func confirmed(_ op: String, on task: URLSessionWebSocketTask) async -> Bool {
        let end = Date.now.addingTimeInterval(3)
        while lock.withLock({ acksOn == nil && socket === task }), Date.now < end { try? await Task.sleep(for: .milliseconds(50)) }
        let acks = lock.withLock { () -> Bool in
            if acksOn == nil && socket === task { acksOn = false }   // no hello: a server from before acks
            return acksOn == true
        }
        guard acks else { return lock.withLock { socket === task } }
        let deadline = Date.now.addingTimeInterval(10)
        while Date.now < deadline {
            let (got, alive) = lock.withLock { (acked.remove(op) != nil, socket === task) }
            if got { return true }
            if !alive { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// True once the server has it (a 2xx), which it sends only after writing it down.
    // ponytail: the server's /app/photo and /app/voice don't read reply_to yet; it's sent so they can.
    func sendPhoto(_ jpeg: Data, caption: String, id: String, replyTo: String?, shared: Bool) async -> Bool {
        await post("app/photo", jpeg, query: [URLQueryItem(name: "id", value: id)]
                   + (replyTo.map { [URLQueryItem(name: "reply_to", value: $0)] } ?? [])
                   + (caption.isEmpty ? [] : [URLQueryItem(name: "text", value: caption)])
                   + (shared ? [URLQueryItem(name: "shared", value: "1")] : [])) != nil
    }

    func file(_ id: String) async throws -> Data? {
        var req = URLRequest(url: base.appending(path: "app/file/\(id)"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        switch (resp as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }

    func sendVoice(_ m4a: Data, id: String, replyTo: String?, via: String?) async -> String? {
        guard let data = await post("app/voice", m4a, query: [URLQueryItem(name: "id", value: id)]
                                    + (replyTo.map { [URLQueryItem(name: "reply_to", value: $0)] } ?? [])
                                    + (via.map { [URLQueryItem(name: "via", value: $0)] } ?? [])) else { return nil }
        return (try? JSONDecoder().decode([String: String].self, from: data))?["text"] ?? ""
    }

    /// What a Siri intent gets back: Otto's first reply, if it came within the server's wait.
    /// A nil `reply` means it's still coming and will land in the thread.
    struct Answer: Decodable {
        struct Reply: Decodable { let id: String; let text: String; let buttons: [ActionButton] }
        let reply: Reply?
    }

    /// Nil when the server can't be reached or predates /app/ask (404), so the caller falls back.
    func ask(id: String, text: String, via: String, place: [String: Any]? = nil) async -> Answer? {
        var body: [String: Any] = ["id": id, "text": text, "via": via]
        if let place { body["place"] = place }
        guard let json = try? JSONSerialization.data(withJSONObject: body), let data = await post("app/ask", json) else { return nil }
        return (try? JSONDecoder().decode(Answer.self, from: data)) ?? Answer(reply: nil)
    }

    /// A Wallet payment from the Shortcuts "Transaction" automation. Otto files it without
    /// answering, so nothing waits on a reply. False when the server can't be reached.
    func logPayment(id: String, amount: String, merchant: String, card: String) async -> Bool {
        let body: [String: Any] = ["id": id, "text": "", "via": "wallet", "amount": amount, "merchant": merchant, "card": card]
        guard let json = try? JSONSerialization.data(withJSONObject: body) else { return false }
        return await post("app/ask", json) != nil
    }

    /// A photo to be filed. An older server answers 204 with no body: delivered, nothing to say.
    func snap(_ jpeg: Data, note: String, id: String) async -> Answer? {
        guard let data = await post("app/photo", jpeg, query: [URLQueryItem(name: "id", value: id), URLQueryItem(name: "snap", value: "1")]
                                    + (note.isEmpty ? [] : [URLQueryItem(name: "text", value: note)])) else { return nil }
        return (try? JSONDecoder().decode(Answer.self, from: data)) ?? Answer(reply: nil)
    }

    /// The protocol can't say "unavailable", so a failed fetch is an empty brief
    /// stamped `.distantPast` — never something that looks like a clear day.
    func brief() async -> Brief {
        guard let b: WireBrief = await get("app/brief") else {
            return Brief(asOf: .distantPast, events: [], inbox: [], bulk: 0, loops: [], triggers: [])
        }
        return Brief(
            asOf: Self.date(b.asOf) ?? Date(),
            events: (b.events ?? []).compactMap { e in
                Self.date(e.start).map { CalEvent(title: e.title, start: $0, minutes: e.minutes) }
            },
            inbox: (b.inbox ?? []).map { MailItem(from: $0.from, subject: $0.subject) },
            bulk: b.bulk,
            loops: b.loops.map { Loop(id: $0.id ?? UUID().uuidString, title: $0.title, due: $0.due.flatMap(Self.date)) },
            triggers: b.triggers.compactMap { t in Self.date(t.next).map { Trigger(title: t.title, next: $0) } }
        )
    }

    // MARK: Socket

    /// One connection, from its first try to its end. Its vars are behind `lock`.
    private final class Link: @unchecked Sendable {
        let task: URLSessionWebSocketTask
        let pulse = Pulse()
        /// What it's on, from when it came up, and what a change of network means for it.
        var net: String?
        var watch: LinkWatch?
        /// Why the app let it go, when it was the app.
        var why: Drop.Why?
        init(_ task: URLSessionWebSocketTask) { self.task = task }
    }

    /// The phone's network, for the whole app: whether there's one at all (OttoStore.tick), and what a connection is on.
    static let network: NWPathMonitor = { let m = NWPathMonitor(); m.start(queue: .global(qos: .utility)); return m }()
    private static func path() -> LinkPath {
        let p = network.currentPath
        guard p.status != .unsatisfied else { return LinkPath() }
        return LinkPath(ways: p.availableInterfaces.map(\.name), kind: p.usesInterfaceType(.wifi) ? "wifi" : p.usesInterfaceType(.cellular) ? "cellular" : "other")
    }

    /// Another pair takes over (OttoStore.renew): the socket goes, and whoever reads a stream is done.
    func close() {
        loop?.cancel(); showoffEnd?.cancel()
        lock.withLock { defer { link = nil; live = false }; return socket }?.cancel(with: .goingAway, reason: nil)
        talkSink = nil
        out.finish(); reacted.finish(); status.finish(); todosOut.finish(); openTodosOut.finish(); browserOut.finish(); ownOut.finish()
        jobsOut.finish(); helpersOut.finish(); tasksOut.finish(); pinsOut.finish(); ringOut.finish(); readIDs.finish(); typingOn.finish(); composingOn.finish()
        approvalOut.finish(); voiceOut.finish(); edited.finish(); deleted.finish(); notifyOut.finish()
        desktopSync?.close()
    }

    private func run() async {
        guard !lock.withLock({ pair.token.isEmpty }) else { return }
        var retry = Retry()
        var refusals = 0
        while !Task.isCancelled {
            var url = URLComponents(url: base.appendingPathComponent("app"), resolvingAgainstBaseURL: false)!
            url.scheme = url.scheme == "https" ? "wss" : "ws"
            // Text first, its voice after; and of the used buttons and read marks, those since it last had them all.
            url.queryItems = [URLQueryItem(name: "voiceLater", value: "1"),
                              URLQueryItem(name: "synced", value: String(desktopSync?.since(pairing: token) ?? 0))]
            // From the background: without the live frames (`away(_:)`), which were most of what a connect brings.
            if lock.withLock({ isAway }) { url.queryItems?.append(URLQueryItem(name: "away", value: "1")) }
            var req = URLRequest(url: url.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let task = lock.withLock { wsSession }.webSocketTask(with: req)
            let link = Link(task)
            var since: ContinuousClock.Instant?, up: Double?
            task.resume()
            // Receive from the first moment. URLSession only reads control frames while a receive
            // is pending, so a frame the server sends on connect (pending replies, an approval)
            // used to sit unread in front of the pong: the handshake ping timed out (-1001),
            // every reconnect, for as long as the server kept something to send.
            let frames = AsyncThrowingStream<URLSessionWebSocketTask.Message, Error> { c in
                let reader = Task { do { while true { let m = try await task.receive(); link.pulse.hear(); c.yield(m) } } catch { c.finish(throwing: error) } }
                c.onTermination = { _ in reader.cancel() }
            }
            do {
                // Handshake done, token accepted. The 10 s are for the whole of it: once the Mac has taken the connection, a
                // pong that's late on top of a slow handshake gets a second ask like any other.
                let taken = { @Sendable in (task.response as? HTTPURLResponse)?.statusCode == 101 }
                switch await link.pulse.ask(within: 10, again: taken, ping: { task.sendPing(pongReceiveHandler: $0) }) {
                case .alive: break
                case .broken(let e): throw e
                case .silent:
                    if taken() { lock.withLock { link.why = .connect } }
                    throw URLError(.timedOut)
                }
                since = .now
                let path = Self.path(), tunnel = LinkPath.tunnel()
                lock.withLock { link.net = path.kind; link.watch = LinkWatch(path, tunnel: tunnel); self.link = link; live = true; connects += 1; acksOn = nil; acked = []; appAlerts = []; canStopTurn = false; hearsWords = false }
                // A live tile comes again right after connect; a `done` missed while away must not leave one up.
                browserOut.yield(nil)
                talkSend(["type": "hello", "logins": true])
                talkSend(["type": "away", "on": lock.withLock { isAway }])   // it may have changed since the URL was made
                ownOut.yield(.connected)
                refusals = 0
                // Not awaited: the flush waits on acks, which only the loop below reads.
                Task { [weak self] in await self?.flush(task) }
                // Proxies (Funnel) cut idle sockets; a ping every 20s keeps it open
                // and turns a dead one into a receive error, i.e. a prompt reconnect.
                let keepalive = Task { [weak self] in
                    while true {
                        try? await Task.sleep(for: .seconds(20))
                        guard !Task.isCancelled else { return }
                        await self?.check(link, .keepalive, within: 10)
                    }
                }
                defer { keepalive.cancel() }
                for try await m in frames { handle(m) }
                throw URLError(.networkConnectionLost)   // the stream ends only when the socket does
            } catch {
                up = since.map { (ContinuousClock.now - $0) / .seconds(1) }
                let why = "\(Date.now.formatted(date: .omitted, time: .shortened)): \(error.localizedDescription)"
                    + (task.closeCode != .invalid ? " (close \(task.closeCode.rawValue))" : "")
                refusals = Pairing.refused(status: (task.response as? HTTPURLResponse)?.statusCode, close: task.closeCode.rawValue) ? refusals + 1 : 0
                let closed = task.closeCode   // before the cancel below puts the app's own there
                let ours = lock.withLock { () -> Drop.Why? in
                    if self.link === link { self.link = nil }
                    live = false; drop = why
                    return link.why
                }
                ownOut.yield(.lost)
                composingOn.yield(false)   // a span can't outlive the socket: the next connect says where it is
                // Nor can "ring my phone": the Mac may turn it off while we can't hear, and the next connect says it again.
                if lock.withLock({ defer { ring = nil }; return ring != nil }) { ringOut.yield(nil) }
                task.cancel(with: .goingAway, reason: nil)
                let stale = lock.withLock { () -> URLSession in
                    defer { wsSession = URLSession(configuration: .default) }
                    return wsSession
                }
                stale.invalidateAndCancel()
                // A try that never got to the Mac isn't one that ended there.
                if up != nil || ours != nil {
                    let front = await MainActor.run { UIApplication.shared.applicationState != .background }
                    lock.withLock {
                        drops.add(Drop(at: .now, why: ours ?? (closed == .invalid ? .lost : .closed), up: up ?? 0, net: link.net ?? Self.path().kind, front: front,
                                       code: ours != nil ? nil : closed == .invalid ? (error as NSError).code : closed.rawValue))
                    }
                }
                // The Mac turned this token down, try after try: back to setup, and no more tries with it. A new pair gets a
                // backend of its own (OttoStore.renew). Anything else (no network, a Mac asleep or out of reach, a timeout) only waits for the next try.
                if refusals >= Pairing.refusalsToForget {
                    let gone = lock.withLock { pair }
                    pinsOut.yield([])   // that Mac's pins go with its token
                    dropJobs()
                    await MainActor.run { if Pairing.forget(token: gone.token) { PeopleSearch.clear(); NotificationCenter.default.post(name: Pairing.forgotten, object: nil) } }
                    return
                }
            }
            // Short at the longest: the usual drop is iOS suspending the app, and coming back
            // to it should reconnect within seconds, not half a minute.
            let wait = retry.wait(up: up, refused: refusals > 0)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        }
    }

    /// The app went to the background, or is back in front. Meanwhile the Mac keeps the steps, the jobs and the browser's
    /// pictures to itself and sends the newest of each after: nobody is looking, and a night of them was ~170 MB. Messages
    /// come all the same. A Mac that doesn't know the frame ignores it.
    func away(_ on: Bool) {
        lock.withLock { isAway = on }
        talkSend(["type": "away", "on": on])
    }

    /// Back in front: a socket iOS froze, or one whose network changed under it, still reads as live until the
    /// 20 s keep-alive finds out. Asked now; a dead one is dropped and the loop reconnects.
    func probe() async { await probe(.front) }
    private func probe(_ why: Drop.Why) async {
        guard let link = lock.withLock({ link }) else { return }
        await check(link, why, within: 2)
    }

    /// Lets a connection go only when it's asked twice and nothing comes (Pulse). Bounded: one caught in a network
    /// switch (wifi to cellular) can leave the pong handler never called.
    private func check(_ link: Link, _ why: Drop.Why, within wait: Double) async {
        let task = link.task
        switch await link.pulse.ask(within: wait, ping: { task.sendPing(pongReceiveHandler: $0) }) {
        case .alive: break
        case .silent: letGo(link, why)
        case .broken:   // it ended by itself: by the Mac's close if there was one, which the loop reads, and never as if this one were it
            if task.closeCode == .invalid { letGo(link, .lost) } else { task.cancel(with: .goingAway, reason: nil) }
        }
    }
    private func letGo(_ link: Link, _ why: Drop.Why) {
        lock.withLock { if link.why == nil { link.why = why } }
        link.task.cancel(with: .goingAway, reason: nil)
    }

    /// Once a second (OttoStore.tick): Wi-Fi to mobile data, say. Judged against the network this connection was made on, not
    /// the last one seen: a connection already made on the new one has nothing to answer for.
    func lookAtPath() {
        let now = Self.path()
        guard let link = lock.withLock({ link }) else { return }
        switch lock.withLock({ link.watch?.saw(now) }) {
        case .gone?: letGo(link, .gone)
        case .ask?: Task { await check(link, .path, within: 2) }
        case .fine?, nil: break
        }
    }

    private func handle(_ msg: URLSessionWebSocketTask.Message) {
        let data: Data
        switch msg {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return
        }
        if desktopSync?.receive(data) == true { return }
        // Before WireMessage: an approval's `files` aren't RemoteFiles, so it would fail that decode whole.
        struct Kind: Decodable { let type: String; let id: String?; let gone: Bool? }
        if let k = try? JSONDecoder().decode(Kind.self, from: data) {
            if k.type.hasPrefix("talk.") { talkSink?.yield(data); return }
            if k.type.hasPrefix("words.") {
                struct Partial: Decodable { let text: String }
                guard let words = lock.withLock({ wordsOut }), words.stream.id == k.id else { return }
                if k.type == "words.error" { words.stream.stop() }
                if k.type == "words.partial", let p = try? JSONDecoder().decode(Partial.self, from: data) {
                    Task { @MainActor in words.show(p.text) }
                }
                return
            }
            if k.type == "approval" { if let a = try? JSONDecoder().decode(ApprovalRequest.self, from: data) { approvalOut.yield(.show(a)) }; return }
            if k.type == "approval_done", let id = k.id { approvalOut.yield(.done(id)); return }
            // Here, not below: its `ts` is a number, which WireMessage would refuse.
            if k.type == "browser" || k.type.hasPrefix("browser.") {
                if let e = OwnBrowserEvent(json: data) { ownOut.yield(e) } else if let f = BrowserFrame(json: data) { browserOut.yield(f.tile) }
                return
            }
            // The coding jobs, whole: on connect when the Mac has them, and whenever one changes.
            if k.type == "helpers" { if let f = try? JSONDecoder().decode(HelperFrame.self, from: data) { helpersOut.yield(f.helpers) }; return }
            if k.type == "tasks" || k.type == "scheduled" { if let f = try? JSONDecoder().decode(OwnTasksFrame.self, from: data) { tasksOut.yield(f) }; return }
            if k.type == "jobs" { if let list = heardJobs(data, from: base) { jobsOut.yield(list) }; return }
            if k.type == "pins" { if let list = Self.pins(from: data) { pinsOut.yield(list) }; return }
            if k.type == "ring.phone" {
                struct Ring: Decodable { let on: Bool; let until: String? }
                guard let w = try? JSONDecoder().decode(Ring.self, from: data) else { return }
                let r = RingPhone(on: w.on, until: w.on ? Self.date(w.until) : nil)
                lock.withLock { ring = r; ringFrames += 1 }
                ringOut.yield(r)
                return
            }
            // Show-off mode, turned on or off from any device: it ends on its own at `until`, with no frame.
            struct Showoff: Decodable { let until: String? }
            if k.type == "showoff" { rereadPins(after: (try? JSONDecoder().decode(Showoff.self, from: data))?.until); return }
            if k.type == "hello" {
                struct Hello: Decodable { let alerts: [String]?; let stop: Bool?; let words: Bool?; let showoff: Showoff? }
                let hello = try? JSONDecoder().decode(Hello.self, from: data)
                lock.withLock { acksOn = true; appAlerts = Set(hello?.alerts ?? []); canStopTurn = hello?.stop == true; hearsWords = hello?.words == true }
                rereadPins(after: hello?.showoff?.until)
                return
            }
            if k.type == "reminders" {
                struct Frame: Decodable { let items: [ReminderItem] }
                guard let set = try? JSONDecoder().decode(Frame.self, from: data), let task = lock.withLock({ socket }) else { return }
                Task { if let ack = await Reminders.sync(set.items) { try? await task.send(.string(ack)) } }
                return
            }
            if k.type == "ack", let id = k.id { lock.withLock { acked.insert(id); if k.gone == true { gone.insert(id) } }; return }
        }
        guard let f: WireMessage = RowByRow.one(data) else { return }
        if f.type == "react", let id = f.id, let emoji = f.emoji { reacted.yield((id, emoji)); return }
        if f.type == "unreact", let id = f.id { if !reacting(to: id) { reacted.yield((id, "")) }; return }
        if f.type == "edit", let id = f.id, let text = f.text { edited.yield(Rewrite(id: id, text: text, component: f.component, buttons: f.buttons?.map(\.button))); return }
        if f.type == "delete", let id = f.id { deleted.yield(id); return }
        if f.type == "status", let text = f.text { status.yield((text, f.short)); return }
        if f.type == "todos" { todosOut.yield(f.items ?? []); return }
        if f.type == "open_todos" { openTodosOut.yield(f.items ?? []); return }
        if f.type == "read", let ids = f.ids { readIDs.yield(ids); return }
        if f.type == "typing", let on = f.on { typingOn.yield(on); return }
        // On connect it comes after the state of Otto's own browser: what hasn't come by then is over.
        if f.type == "composing", let on = f.on { composingOn.yield(on); ownOut.yield(.settled); return }
        if f.type == "terminal", let text = f.text, let ts = f.ts { out.yield(Self.terminal(text, ts: ts)); return }
        if f.type == "voice", let id = f.id { voiceOut.yield((id, f.voice)); return }
        if f.type == "notify", let id = f.id, let text = f.text {
            notifyOut.yield((id, (f.count ?? 1) > 1 ? "\(text) (+\(f.count! - 1) more)" : text)); return
        }
        // Yours, sent from somewhere other than this thread (the share sheet, the dashboard). Same id as /app/history gives it.
        if f.type == "echo", let text = f.text {
            out.yield(Message(id: f.id.flatMap(UUID.init(uuidString:)) ?? UUID(), from: .me, text: Message.typed(text, files: f.files, voice: f.voice), date: Self.date(f.ts) ?? Date(),
                              isVoice: f.voice != nil, shared: f.shared, serverID: f.id, files: f.files, audio: f.voice))
            return
        }
        guard f.type == "message", let text = f.text else { return }
        out.yield(Message(from: .otto, text: text, date: Self.date(f.ts) ?? Date(),
                          buttons: (f.buttons ?? []).map(\.button),
                          isVoice: f.voice != nil || f.voicePending == true, serverID: f.id, replyTo: f.reply_to,
                          files: f.files, audio: f.voice, thread: f.thread, level: f.level, src: f.src, why: f.why, scheduled: f.scheduled, recorded: f.recorded, card: f.card,
                          component: f.component, held: Held(f.held, reason: f.reason),
                          jobs: f.jobs ?? f.job.map { [$0] }, task: f.task, otp: f.otp, quiet: f.quiet))
    }

    /// A talk frame, now or never: talk keeps its own copy of a turn (its voice note) for when the socket is down.
    /// Sent in the order called, so a turn's audio stays in order.
    @discardableResult func talkSend(_ frame: [String: Any]) -> Bool {
        guard let task = lock.withLock({ live ? socket : nil }),
              let json = try? JSONSerialization.data(withJSONObject: frame), let s = String(data: json, encoding: .utf8) else { return false }
        task.send(.string(s)) { _ in }
        return true
    }

    #if DEBUG
    /// Talk's `-talkDrop`: the socket cut from under a turn, as a lift or a tunnel would.
    func dropSocket() { lock.withLock { socket }?.cancel(with: .goingAway, reason: nil) }
    #endif

    private func write(_ frame: [String: String]) async {
        var frame = frame
        frame["op"] = UUID().uuidString
        guard let json = try? JSONSerialization.data(withJSONObject: frame),
              let s = String(data: json, encoding: .utf8) else { return }
        lock.withLock { outbox.append(s) }
        if let task = lock.withLock({ socket }) { await flush(task) }
    }

    /// Sends queued frames in order, each kept until the server has it; the rest wait for the next connect.
    /// Two flushes at once can send a frame twice, which the server's op ids make harmless.
    private func flush(_ task: URLSessionWebSocketTask) async {
        while let next = lock.withLock({ outbox.first }) {
            guard let data = next.data(using: .utf8),
                  let op = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["op"] as? String else {
                lock.withLock { if outbox.first == next { outbox.removeFirst() } }   // unreadable: drop it
                continue
            }
            do { try await task.send(.string(next)) } catch { return }
            guard await confirmed(op, on: task) else { return }
            lock.withLock { if outbox.first == next { outbox.removeFirst() } }
        }
    }

    func release() async -> Release? { await get("app/update") }

    func gate() async -> GateReply? { await get("app/gate") }
    func stamps() async -> StampsReply? { await get("app/stamps") }

    func setLoop(_ id: String, done: Bool) async -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: ["id": id, "done": done]) else { return false }
        return await post("app/loop", body, timeout: 20) != nil   // someone is looking at the circle
    }

    func speakReplies(set: Bool?) async -> Bool? {
        struct Settings: Decodable { let speakReplies: Bool }
        if let set {
            guard let body = try? JSONSerialization.data(withJSONObject: ["speakReplies": set]),
                  let data = await post("app/settings", body) else { return nil }
            return (try? JSONDecoder().decode(Settings.self, from: data))?.speakReplies
        }
        let s: Settings? = await get("app/settings")
        return s?.speakReplies
    }

    func settings(flip id: String?) async -> SettingsPage? {
        guard let id else { return await get("app/settings") }
        guard let body = try? JSONSerialization.data(withJSONObject: ["id": id]),
              let data = await post("app/settings", body) else { return nil }
        return try? JSONDecoder().decode(SettingsPage.self, from: data)
    }

    /// The phone's own state for otto_status. Fire-and-forget: a server without the route
    /// answers 404/405 and post() returns nil, which is the right amount of noise (none).
    /// The last drops go along, and are kept until one report has got there.
    func postHealth(_ fields: [String: Any]) async {
        var fields = fields
        let gone = lock.withLock { drops.take() }
        if !gone.isEmpty { fields["drops"] = gone.map(\.wire) }
        guard let body = try? JSONSerialization.data(withJSONObject: fields), await post("app/health", body) != nil else { return lock.withLock { drops.back(gone) } }
    }

    /// True once the Mac has it.
    func postCrash(_ report: [String: String]) async -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: report) else { return false }
        return await post("app/crash", body, contentType: "application/json") != nil
    }

    @MainActor private var lastSeenSent: Int64 = 0

    /// Best effort, including on older servers: never queue or repeat an attempted timestamp.
    @MainActor func seen(_ date: Date) async {
        let ts = Int64((date.timeIntervalSince1970 * 1000).rounded())
        guard !Task.isCancelled, ts > lastSeenSent,
              let body = try? JSONSerialization.data(withJSONObject: ["ts": ts]) else { return }
        lastSeenSent = ts
        _ = await post("app/seen", body, contentType: "application/json")
    }

    func snooze(_ change: SnoozeChange?) async -> Snooze? {
        var req = URLRequest(url: base.appendingPathComponent("app/snooze"), timeoutInterval: 20)   // someone is looking at the moon
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let change {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = switch change {
            case .minutes(let m): ["minutes": m]
            case .clear: ["clear": true]
            }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? Snooze.decoder.decode(Snooze.self, from: data)
    }

    func callPass() async -> String? {
        await CallPass.fetch(base: base, token: token) { try await session.data(for: $0) }
    }

    func dashData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async -> Data? {
        // The Tasks and Made pages have routes of their own, beside the dashboard's.
        var c = URLComponents(url: base.appending(path: path == "tasks" || path == "made" ? "app/\(path)" : "app/dash/\(path)"), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query; c.percentEncodedQuery = c.percentEncodedQuery?.replacing("+", with: "%2B") }   // as in `fetch`
        var req = URLRequest(url: c.url!, timeoutInterval: 15)   // a page somebody is looking at: a stalled Mac isn't waited on for the default minute
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let answer = try? await session.data(for: req)
        let code = (answer?.1 as? HTTPURLResponse)?.statusCode
        // Remembered so the page can say what went wrong: no such page on this Mac, an error there, or no answer.
        lock.withLock { dashFailures[path] = code.map { (200..<300).contains($0) ? nil : $0 } ?? 0 }
        // The Mac says it's gone: so is the copy kept here.
        if method == "GET", code == 404 || code == 410, let file = keptFile(path, query) { try? FileManager.default.removeItem(at: file) }
        if code == 401 { PeopleSearch.clear() }   // this phone's token is revoked: unpaired
        guard let answer, let code, (200..<300).contains(code) else { return nil }
        if method == "GET", path == "people", let p = try? JSONDecoder().decode(People.self, from: answer.0) { PeopleSearch.index(p.cards, from: base) }
        // A page that was read is kept, so it can still be shown (as old) with the Mac out of reach: see dashKept.
        // Readable only while the phone is unlocked: these are your memories, people and money. A change made
        // through these routes (a forget, a rule taken back) drops everything kept, so nothing shown later as
        // "from 9:40" is something you have since removed.
        if method == "GET", let file = keptFile(path, query) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? answer.0.write(to: file, options: [.atomic, .completeFileProtection])
        } else if method != "GET", let folder = keptFile("", [])?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: folder)
        }
        return answer.0
    }

    /// Where a card page's last answer is kept: the Caches folder (iOS may clear it; nothing depends on it), one
    /// file per server, page and query, so another Mac's pages are never shown for this one.
    /// ponytail: no pruning of its own; a page per memory or schedule opened adds a small file until iOS clears Caches.
    private func keptFile(_ path: String, _ query: [URLQueryItem]) -> URL? {
        let name = base.absoluteString + "|" + path + "|" + query.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        let hash = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appending(path: "dash/\(hash).json")
    }

    /// A kept page is good for a day. Past that it isn't shown: something forgotten from another device, or
    /// through the chat, is gone from the Mac's own pages by its overnight tidy-up, and mustn't outlive that here.
    private static let keptFor: TimeInterval = 24 * 3600

    func dashKept(_ path: String, query: [URLQueryItem]) -> (data: Data, at: Date)? {
        guard let file = keptFile(path, query),
              let at = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        guard Date.now.timeIntervalSince(at) < Self.keptFor else { try? FileManager.default.removeItem(at: file); return nil }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (data, at)
    }

    /// Everything kept, dropped: asked for when the owner forgets something, whichever way the forgetting goes.
    func dropKept() {
        PeopleSearch.clear()   // back in Search the next time People is read
        if let folder = keptFile("", [])?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: folder) }
    }

    /// At launch: kept pages past their day are deleted, whether or not anyone opens them again.
    private func sweepKept() {
        guard let folder = keptFile("", [])?.deletingLastPathComponent() else { return }
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for f in files where (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map({ Date.now.timeIntervalSince($0) >= Self.keptFor }) ?? true {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    func jobs() async -> [CodeJob]? {
        let server = base
        guard let (data, _) = await fetch("app/jobs") else { return nil }
        return heardJobs(data, from: server)
    }

    /// The jobs in an answer or a frame, which is held for `keepJobs`.
    private func heardJobs(_ data: Data, from server: URL) -> [CodeJob]? {
        guard let w = try? JSONDecoder().decode(CodeJobs.self, from: data) else { return nil }
        lock.withLock { jobsHeard = (data, server) }
        return w.jobs
    }
    /// The newest list and the Mac that sent it, until it's on disk.
    private var jobsHeard: (list: Data, server: URL)?

    /// Puts the newest list on disk (KeptJobs). Asked for as the app leaves the front, not for each list as it comes:
    /// that's a big one every 20 s for as long as a job works.
    func keepJobs() {
        guard let heard = lock.withLock({ defer { jobsHeard = nil }; return jobsHeard }) else { return }
        KeptJobs.save(heard.list, from: heard.server)
    }
    func keptJobs() -> [CodeJob]? { KeptJobs.load(for: base) }

    /// This Mac's jobs go with its pairing: off the screen, and off the disk.
    private func dropJobs() {
        lock.withLock { jobsHeard = nil }
        KeptJobs.clear()
        jobsOut.yield([])
    }

    func jobAction(_ verb: JobVerb, id: String, text: String?) async -> JobOutcome {
        var req = URLRequest(url: base.appending(path: "app/jobs/\(verb.rawValue)"))
        req.httpMethod = "POST"
        req.timeoutInterval = 120   // a merge or a steer answers once the agent has it
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["id": id]
        if let text { body["text"] = text }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode else {
            return .failed(String(localized: "Can’t reach your Mac."))
        }
        if (200..<300).contains(code) { return .done(try? JSONDecoder().decode(CodeJob.self, from: data)) }
        struct Failure: Decodable { let error: String }
        return .failed((try? JSONDecoder().decode(Failure.self, from: data))?.error ?? String(localized: "Your Mac couldn’t do that."))
    }

    func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer {
        await askTask(["app", "tasks", id, verb].compactMap(\.self), body: body)
    }
    func taskFile(_ name: String, of id: String) async -> TaskAnswer { await askTask(["app", "tasks", id, "files", name]) }
    func ask(_ list: String, _ id: String, _ verb: String?) async -> TaskAnswer { await askTask(["app", list, id, verb].compactMap(\.self), body: verb == nil ? nil : [:]) }
    /// Someone is looking at the answer, so a stalled Mac isn't waited on for long.
    private func askTask(_ path: [String], body: [String: String]? = nil) async -> TaskAnswer {
        var req = URLRequest(url: path.reduce(base) { $0.appending(component: $1) }, timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, resp) = try? await session.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode else { return .unreachable }
        if (200..<300).contains(code) {
            // As in dashData: a change here drops the Tasks page kept from before it, so nothing you've deleted comes back with the Mac out of reach.
            if body != nil, let file = keptFile("tasks", DashTasks.query.map { URLQueryItem(name: $0.key, value: $0.value) }) { try? FileManager.default.removeItem(at: file) }
            return .done(data)
        }
        if code == 404 { return .gone }
        // Not yours to put right, and it may go through later: a token on its way out, a server that's starting or busy.
        if code == 401 || code == 408 || code == 429 || code >= 500 { return .unreachable }
        struct Failure: Decodable { let error: String }
        return .refused((try? JSONDecoder().decode(Failure.self, from: data))?.error ?? String(localized: "Your Mac couldn’t do that."))
    }
    func look(task id: String?) { talkSend(["type": "task.look", "id": id ?? NSNull()]) }

    // MARK: HTTP

    private func get<T: Decodable>(_ path: String, background: Bool = false, query: [URLQueryItem] = []) async -> T? {
        guard let (data, _) = await fetch(path, background: background, query: query) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// A 200's body and response, for the one read that needs a header (history's X-Otto-Deleted).
    private func fetch(_ path: String, background: Bool = false, query: [URLQueryItem] = []) async -> (Data, HTTPURLResponse)? {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // A plus goes as %2B: URLComponents leaves it, and the server reads it as a space ("C++").
        if !query.isEmpty { c.queryItems = query; c.percentEncodedQuery = c.percentEncodedQuery?.replacing("+", with: "%2B") }
        var req = URLRequest(url: c.url!, timeoutInterval: 15)   // history and the brief at launch wait on this: not the default minute
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if background { req.setValue("1", forHTTPHeaderField: "X-Otto-Background") }
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 401 { PeopleSearch.clear() }   // revoked on the Mac (history asks at every launch)
        guard http.statusCode == 200 else { return nil }
        return (data, http)
    }

    /// Uploads go over plain HTTP, not the socket: its frames are capped at 64 KB.
    private func post(_ path: String, _ body: Data, query: [URLQueryItem] = [], contentType: String? = nil, timeout: TimeInterval = 120) async -> Data? {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.timeoutInterval = timeout   // 120: transcription runs before the response
        guard let (data, resp) = try? await session.upload(for: req, from: body),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
        return data
    }

    /// The server stamps the live frame and the history line with the same ts, so the id
    /// made from it is how the store knows a replayed one is already in the thread.
    private static func terminal(_ text: String, ts: String) -> Message {
        Message(from: .terminal, text: text, date: date(ts) ?? Date(), serverID: "terminal|\(ts)|\(text)")
    }

    // MARK: Wire types

    private struct WireButton: Decodable { let label: String; let data: String?; let url: String?; let copy: String?; var button: ActionButton { ActionButton(label: label, data: data, url: url, copy: copy) } }
    private struct WireMessage: Decodable {
        let type: String; let id: String?; let text: String?; let ts: String?; let buttons: [WireButton]?
        let files: [RemoteFile]?; let voice: RemoteFile?; let reply_to: String?; let emoji: String?; let ids: [String]?; let on: Bool?
        let thread: String?; let level: String?; let src: String?; let why: String?
        let voicePending: Bool?; let scheduled: [DashTrigger]?; let recorded: [RecordedCard]?; let shared: Bool?
        let card: Card?; let component: Component?; let held: JSON?; let reason: String?
        /// Coding jobs the reply started; `job` is the first of them, from a server that sends only one.
        let jobs: [String]?; let job: String?; let task: TaskRef?
        let items: [TodoItem]?
        let otp: OTPCode?
        let quiet: Bool?; let count: Int?
        let short: String?
    }
    /// Otto's entries carry what the live frame did, so a message that arrived while the
    /// socket was asleep still has its photos, voice and buttons.
    private struct WireHistory: Decodable {
        let dir: String; let text: String; let ts: String; let id: String?; let kind: String?
        let files: [RemoteFile]?; let voice: RemoteFile?; let voicePending: Bool?; let reply_to: String?; let buttons: [WireButton]?
        let thread: String?; let level: String?; let src: String?; let why: String?; let scheduled: [DashTrigger]?; let recorded: [RecordedCard]?; let card: Card?
        let component: Component?; let componentUsed: [String]?; let held: JSON?; let reason: String?
        let shared: Bool?; let reaction: String?; let read: Bool?; let quiet: Bool?; let pushed: Bool?
        let jobs: [String]?; let job: String?; let task: TaskRef?
    }
    private struct WireBrief: Decodable {
        struct Event: Decodable { let title: String; let start: String; let minutes: Int }
        struct Mail: Decodable { let from: String; let subject: String }
        struct LoopItem: Decodable { let id: String?; let title: String; let due: String? }
        struct Armed: Decodable { let title: String; let next: String }
        let asOf: String
        let events: [Event]?
        let inbox: [Mail]?
        let bulk: Int
        let loops: [LoopItem]
        let triggers: [Armed]
    }

    /// Server timestamps are ISO 8601 with milliseconds; loop dues may be a bare date.
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        for f in isoFormatters { if let d = f.date(from: s) { return d } }
        return nil
    }
    /// Made once: the thread's header reads a date on every message, and three new formatters each time was a
    /// visible share of the frame a message lands in.
    private static let isoFormatters: [ISO8601DateFormatter] = {
        [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]].map { (opts: ISO8601DateFormatter.Options) in
            let f = ISO8601DateFormatter()
            f.formatOptions = opts
            if opts == [.withFullDate] { f.timeZone = .autoupdatingCurrent }
            return f
        }
    }()
}
