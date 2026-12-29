import Foundation
import SwiftUI

// The tasks Otto works on by himself (otto-core's docs/app-api.md, "Tasks Otto works on"): what the Mac last said of each,
// the page of one, and what you wrote to them. The list comes with the Tasks page (GET /app/tasks?v=2) and with every change
// in the socket's "tasks" frame; a page is read when it's open and its count (`rev`) has gone up. Their words may be
// somebody else's: shown, never followed. Drawn in OwnTaskViews.swift. Scripts/own-tasks-check.sh runs this file's types.

/// One task, or a coding job that stands among them.
struct OwnTask: Decodable, Identifiable, Equatable {
    struct Question: Decodable, Equatable {
        let text: String
        let options: [String]
        private enum Key: String, CodingKey { case text, options }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            text = try c.decode(String.self, forKey: .text)
            options = Array(((try? c.decodeIfPresent([String].self, forKey: .options)) ?? nil ?? []).filter { !$0.isEmpty }.prefix(6))
        }
    }
    let id: String
    /// "task", or "job" for a coding job, whose id is "job:" and the job's own.
    let kind: String
    var title: String
    /// ready, working, queued, stopped, resolved, or one from a newer server.
    let state: String
    let why: String?
    let summary: String
    let now: String?
    let priority: String
    /// Otto handed it over, not you.
    let byOtto: Bool
    let question: Question?
    let createdAt: String?, updatedAt: String?
    let rev: Int

    private enum Key: String, CodingKey { case id, kind, title, state, why, summary, now, priority, by, question, createdAt, updatedAt, rev }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func text(_ k: Key) -> String? { (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil }
        id = try c.decode(String.self, forKey: .id)
        kind = text(.kind) ?? "task"
        title = (text(.title) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // A task's id goes into addresses: only one that is one.
        guard !title.isEmpty, kind == "job" ? id.hasPrefix("job:") && id.count > 4 : Self.isID(id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [Key.id], debugDescription: "not a task"))
        }
        state = try c.decode(String.self, forKey: .state)
        why = text(.why); summary = text(.summary) ?? ""; now = text(.now); priority = text(.priority) ?? "normal"
        byOtto = text(.by) == "otto"
        let asked = (try? c.decodeIfPresent(Question.self, forKey: .question)) ?? nil
        question = state == "ready" && asked?.text.isEmpty == false ? asked : nil
        createdAt = text(.createdAt); updatedAt = text(.updatedAt)
        rev = ((try? c.decodeIfPresent(Int.self, forKey: .rev)) ?? nil) ?? 0
    }

    /// "t" and eight hex digits.
    static func isID(_ s: String) -> Bool { s.utf8.count == 9 && s.hasPrefix("t") && s.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase } }
    /// The coding job it is.
    var job: String? { kind == "job" ? String(id.dropFirst(4)) : nil }

    /// Where it stands, in words. Never told by a mark alone.
    var words: String {
        switch state {
        case "ready": question == nil ? "Ready for you" : "Asks you something"
        case "working": "Working"
        case "queued": why == "limit" ? "Queued until your plan has room" : "Queued"
        case "resolved": "Resolved"
        case "stopped":
            switch why {
            case "blocked": "Stopped, it can’t go on"
            case "waiting": "Stopped, waits for someone else"
            case "paused": "Paused"
            case "failed": "Stopped, it broke off"
            default: "Stopped"
            }
        default: "Open it to see"   // a state this build doesn't know
        }
    }
    /// The one line under its title: what it's at while it works, or else where it stands.
    var line: String {
        if state == "working", let now, !now.isEmpty { return now }
        let said = question?.text ?? summary
        return String(said.split(separator: "\n", maxSplits: 1).first ?? "").replacing("**", with: "").replacing("`", with: "").trimmingCharacters(in: .whitespaces)
    }
    /// A mark with a shape of its own for each state. The words stand beside it.
    var symbol: String {
        switch state {
        case "ready": question == nil ? "checkmark.circle" : "questionmark.circle"
        case "working": "circle.dotted"
        case "queued": "clock"
        case "resolved": "checkmark"
        case "stopped": why == "paused" ? "pause.circle" : why == "waiting" ? "hourglass" : why == "blocked" || why == "failed" ? "exclamationmark.circle" : "stop.circle"
        default: "circle"
        }
    }
    /// It broke off or can't go on: said in red as well as in words.
    var wrong: Bool { state == "stopped" && (why == "blocked" || why == "failed") }
    var needsYou: Bool { state == "ready" }
    var rests: Bool { state == "stopped" || (state == "queued" && why == "limit") }
}

/// A task's whole page: GET /app/tasks/<id>.
struct OwnTaskPage: Decodable, Equatable {
    struct Step: Decodable, Identifiable, Equatable { let id: String, text: String, result: String?, at: String? }
    struct Say: Decodable, Identifiable, Equatable {
        let id: String
        /// "user" is you, "task" the task, "otto" what Otto put in.
        let who: String
        let text: String, at: String?
        let kind: String?, op: String?, read: Bool?
    }
    struct Link: Decodable, Identifiable, Equatable {
        let title: String, url: URL
        var id: String { url.absoluteString }
        private enum Key: String, CodingKey { case title, url }
        /// A web address that opens in the browser when it's tapped, and nothing else.
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            guard let u = URL(string: try c.decode(String.self, forKey: .url)), ["https", "http"].contains(u.scheme), let host = u.host(), u.user() == nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: [Key.url], debugDescription: "not a web address"))
            }
            url = u
            let t = ((try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = t.isEmpty ? host : t
        }
    }
    struct File: Decodable, Identifiable, Equatable {
        let name: String, size: Int64?
        var id: String { name }
        private enum Key: String, CodingKey { case name, size }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            name = try c.decode(String.self, forKey: .name)
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), name.count <= 120 else {
                throw DecodingError.dataCorrupted(.init(codingPath: [Key.name], debugDescription: "not a file's name"))
            }
            size = (try? c.decodeIfPresent(Int64.self, forKey: .size)) ?? nil
        }
    }
    let task: OwnTask
    let goal: String
    let steps: [Step], talk: [Say], links: [Link], files: [File], jobs: [String]
    /// Which of `talk` is its result, its question, or why it can't go on.
    let result: String?

    private enum Key: String, CodingKey { case goal, steps, talk, links, files, jobs, result }
    private struct Maybe<T: Decodable>: Decodable { let value: T?; init(from d: any Decoder) throws { value = try? T(from: d) } }
    init(from decoder: any Decoder) throws {
        task = try OwnTask(from: decoder)
        guard task.kind == "task" else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "a job has no page here")) }
        let c = try decoder.container(keyedBy: Key.self)
        // A row that doesn't read costs only itself.
        func rows<T: Decodable>(_ k: Key) -> [T] { ((try? c.decodeIfPresent([Maybe<T>].self, forKey: k)) ?? nil ?? []).compactMap(\.value) }
        goal = ((try? c.decodeIfPresent(String.self, forKey: .goal)) ?? nil) ?? ""
        steps = rows(.steps); links = rows(.links); files = rows(.files); jobs = rows(.jobs)
        let all: [Say] = rows(.talk)
        talk = all.filter { ["user", "task", "otto"].contains($0.who) && !$0.text.isEmpty }
        result = (try? c.decodeIfPresent(String.self, forKey: .result)) ?? nil
    }
    /// What it came to, which stands on top and not in the conversation too.
    var outcome: Say? { talk.first { $0.id == result && $0.who == "task" } }
}

/// The socket's "tasks" frame, every open one, whole, with what Otto suggests; and its "scheduled" frame, which has what he does
/// on a schedule and neither of those.
struct OwnTasksFrame: Decodable {
    let tasks: [OwnTask]?, suggested: [Suggestion]?, scheduled: [ScheduledRun]?
    let hidden: Bool
    private enum Key: String, CodingKey { case tasks, suggested, scheduled, hidden }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func rows<T: Decodable>(_ k: Key) -> [T]? { ((try? c.decodeIfPresent([Lenient<T>].self, forKey: k)) ?? nil)?.compactMap(\.value) }
        tasks = rows(.tasks); suggested = rows(.suggested); scheduled = rows(.scheduled)
        guard tasks != nil || scheduled != nil else { throw DecodingError.dataCorrupted(.init(codingPath: [Key.tasks], debugDescription: "neither of the two frames")) }
        hidden = ((try? c.decodeIfPresent(Bool.self, forKey: .hidden)) ?? nil) ?? false
    }
}

/// How the open ones stand on the page.
enum OwnSort: String, CaseIterable {
    case state, recent, priority
    var words: String { switch self { case .state: "By state"; case .recent: "By latest change"; case .priority: "By priority" } }
}
enum OwnParts {
    static func part(_ t: OwnTask) -> Int { switch t.state { case "working": 1; case "queued", "stopped": 2; default: 0 } }
    private static func rank(_ t: OwnTask) -> Int { ["high": 0, "low": 2][t.priority] ?? 1 }
    /// Newest change first; by priority the high ones before them, and what needs you before what doesn't.
    static func sorted(_ list: [OwnTask], by: OwnSort) -> [OwnTask] {
        list.sorted { a, b in
            if by == .priority, rank(a) != rank(b) { return rank(a) < rank(b) }
            if by != .recent, part(a) != part(b) { return part(a) < part(b) }
            return (a.updatedAt ?? "", a.id) > (b.updatedAt ?? "", b.id)   // the server's times are all written alike
        }
    }
    /// Whether all the words typed are in what a row says, whatever their case and accents.
    static func holds(_ q: String, _ texts: [String?]) -> Bool {
        let said = fold(texts.compactMap(\.self).joined(separator: " "))
        return fold(q).split(whereSeparator: \.isWhitespace).allSatisfy { said.contains($0) }
    }
    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    /// The page's own list with the socket's word on the tasks in it: that one is newer, and has all that are open.
    static func live(_ listed: [OwnTask], _ rows: [OwnTask]?) -> [OwnTask] { listed.filter { $0.job != nil } + (rows ?? listed.filter { $0.job == nil }) }
    /// A list that has come, beside the one there was: which there are goes by the new one, and each row by its own count,
    /// since an answer can come late.
    static func newer(_ was: [OwnTask], _ now: [OwnTask]) -> [OwnTask] {
        let had = Dictionary(was.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return now.map { t in had[t.id].map { $0.rev > t.rev ? $0 : t } ?? t }
    }
}

/// A message to a task, or the goal of a new one, on its way. `op` is what the Mac knows it by, so it counts once.
struct SentToTask: Codable, Identifiable, Equatable {
    let op: String
    /// Nil: it's a goal, for a task that isn't there yet.
    var task: String?
    let text: String
    var at = Date.now
    /// Why it can't go. Nil while it's only waiting.
    var no: String?
    var id: String { op }
}

/// What the Mac said to something asked of a task.
enum TaskAnswer {
    case done(Data)
    /// There's no such task any more.
    case gone
    /// In the server's words.
    case refused(String)
    /// No answer, or a server in trouble: trying again can help.
    case unreachable
}

/// Every task the Mac has told this phone of, and what's on its way to them.
@MainActor @Observable
final class OwnTasks {
    /// The open ones. Nil until the Mac has said, or when its Otto is from before them.
    private(set) var rows: [OwnTask]?
    /// What he suggests and what he does on a schedule. Nil until the Mac has said, or from an Otto without them.
    private(set) var suggested: [Suggestion]?
    private(set) var scheduled: [ScheduledRun]?
    private(set) var pages: [String: OwnTaskPage] = [:]
    private(set) var gone: Set<String> = []
    private(set) var failed: Set<String> = []
    private(set) var busy: Set<String> = []
    private(set) var sent: [SentToTask]
    /// What you're writing: to a task by its id, a goal under "". It outlives the page it's on.
    var drafts: [String: String] = [:]
    /// Show-off mode: none of it is on screen.
    private(set) var hidden = false

    @ObservationIgnored private weak var backend: (any OttoBackend)?
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var closed = false

    /// What you've written waits on disk, beside the thread and named as it is, until the Mac has it.
    init(backend: any OttoBackend, folder: URL, name: String) {
        self.backend = backend
        file = folder.appending(path: "tasks-out-\(name).json")
        sent = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([SentToTask].self, from: $0) } ?? []
    }
    private func put(_ list: [SentToTask]) {
        sent = list
        if closed { return }
        if list.isEmpty { try? FileManager.default.removeItem(at: file) } else { try? JSONEncoder().encode(list).write(to: file, options: .atomic) }
    }
    /// Another pair takes over (OttoStore.close): what's still on its way writes nothing more. The next one reads the file from here.
    func close() { closed = true }

    func hear(_ f: OwnTasksFrame) {
        hidden = f.hidden
        if f.hidden { rows = nil; suggested = nil; scheduled = nil; pages = [:]; return }
        if let t = f.tasks { tell(t) }
        tell(f.suggested, f.scheduled)
    }
    /// What there is of the two. One that isn't there says nothing about it. `kept`: off a page this phone kept, which is
    /// older than anything already heard and only stands in for nothing at all.
    func tell(_ ideas: [Suggestion]?, _ runs: [ScheduledRun]?, kept: Bool = false) {
        if let ideas, ideas != suggested, !kept || suggested == nil && !hidden { suggested = ideas }
        if let runs, runs != scheduled, !kept || scheduled == nil && !hidden { scheduled = runs }
    }
    /// The open ones, as a frame or the page's own read has them (`kept`: as above).
    func tell(_ list: [OwnTask], kept: Bool = false) {
        if kept, hidden || rows != nil { return }
        hidden = false
        let next = OwnParts.newer(rows ?? [], list.filter { $0.kind == "task" })
        if next != rows { rows = next }
    }
    func row(_ id: String) -> OwnTask? { rows?.first { $0.id == id } }

    private func lost(_ id: String) { gone.insert(id); pages[id] = nil; rows?.removeAll { $0.id == id } }
    @discardableResult private func keep(_ data: Data) -> OwnTaskPage? {
        struct Answer: Decodable { let task: OwnTaskPage }
        guard let p = (try? JSONDecoder().decode(Answer.self, from: data))?.task else { return nil }
        if (pages[p.task.id]?.task.rev ?? -1) <= p.task.rev { pages[p.task.id] = p }   // answers can come in another order than they were asked for
        failed.remove(p.task.id)
        if let i = rows?.firstIndex(where: { $0.id == p.task.id }), let r = rows?[i], r.rev <= p.task.rev {
            if p.task.state == "resolved" { rows?.remove(at: i) } else { rows?[i] = p.task }
        }
        return p
    }

    func read(_ id: String) async {
        switch await backend?.task(id, nil, body: nil) {
        case .done(let data)?: if keep(data) == nil { failed.insert(id) }
        case .gone?: lost(id)
        default: if !Task.isCancelled { failed.insert(id) }   // broken off (the page left, its row moved on), it says nothing about the Mac
        }
    }
    /// Its words come as they are: the Mac only ever gives a task's file as text.
    func file(_ name: String, of id: String) async -> TaskAnswer { await backend?.taskFile(name, of: id) ?? .unreachable }

    /// Does something with one: nil when it went through, or the words for why not.
    func act(_ id: String, _ verb: String, _ body: [String: String] = [:]) async -> String? {
        guard !busy.contains(id) else { return nil }
        busy.insert(id); defer { busy.remove(id) }
        switch await backend?.task(id, verb, body: body) {
        case .done(let data)?: if verb == "delete" { lost(id) } else { keep(data) }; return nil
        case .gone?: lost(id); return verb == "delete" ? nil : "This task is gone."
        case .refused(let why)?: return why
        default: return "Can’t reach your Mac."
        }
    }

    /// Starts what he suggested, or takes it off the list for good: the new task's id, or the words for why not.
    func idea(_ id: String, _ verb: String) async -> (task: String?, why: String?) {
        guard !busy.contains(id) else { return (nil, nil) }
        busy.insert(id); defer { busy.remove(id) }
        switch await backend?.ask("suggested", id, verb) {
        case .done(let data)?:
            suggested?.removeAll { $0.id == id }
            guard verb == "start", let p = keep(data) else { return (nil, nil) }
            if rows != nil, row(p.task.id) == nil { rows?.insert(p.task, at: 0) }
            return (p.task.id, nil)
        case .gone?: suggested?.removeAll { $0.id == id }; return (nil, verb == "dismiss" ? nil : "This suggestion is gone.")
        case .refused(let why)?: return (nil, why)
        default: return (nil, "Can’t reach your Mac.")
        }
    }
    /// Runs one now, pauses it or lets it go on: nil when it went through, or the words for why not.
    func schedule(_ id: String, _ verb: String) async -> String? {
        guard !busy.contains(id) else { return nil }
        busy.insert(id); defer { busy.remove(id) }
        struct Answer: Decodable { let scheduled: ScheduledRun }
        switch await backend?.ask("scheduled", id, verb) {
        case .done(let data)?:
            if let r = (try? JSONDecoder().decode(Answer.self, from: data))?.scheduled, let i = scheduled?.firstIndex(where: { $0.id == id }) { scheduled?[i] = r }
            return nil
        case .gone?: scheduled?.removeAll { $0.id == id }; return "This is gone."
        case .refused(let why)?: return why
        default: return "Can’t reach your Mac."
        }
    }

    // MARK: What you write

    func say(_ text: String, to task: String? = nil) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        put(sent + [SentToTask(op: UUID().uuidString.lowercased(), task: task, text: words)])
        Task { await flush() }
    }
    func drop(_ op: String) { put(sent.filter { $0.op != op }) }
    /// One that was turned down, once more.
    func retry(_ op: String) {
        put(sent.map { var s = $0; if s.op == op { s.no = nil }; return s })
        Task { await flush() }
    }
    func waiting(for id: String?) -> [SentToTask] { sent.filter { $0.task == id } }

    /// Sends what waits, in the order you wrote it. What the Mac can't be reached for stays for the next time.
    func flush() async {
        guard !flushing else { again = true; return }
        flushing = true; defer { flushing = false }
        repeat {
            again = false
            while let s = sent.first(where: { $0.no == nil }) {
                let answer = await backend?.task(s.task, s.task == nil ? nil : "message", body: s.task == nil ? ["goal": s.text, "op": s.op] : ["text": s.text, "op": s.op]) ?? .unreachable
                switch answer {
                case .done(let data):
                    if let p = keep(data), s.task == nil, rows != nil, row(p.task.id) == nil { rows?.insert(p.task, at: 0) }
                    drop(s.op)
                case .unreachable:
                    // Asked for again meanwhile (the Mac came back while this try was running out): that one counts.
                    guard again else { return }
                    again = false
                case .gone: if let id = s.task { lost(id) }; fail(s.op, "this task is gone")
                case .refused(let why): fail(s.op, why)
                }
            }
        } while again
    }
    private func fail(_ op: String, _ why: String) { put(sent.map { var s = $0; if s.op == op { s.no = why }; return s }) }

    // MARK: What you're looking at

    @ObservationIgnored private var looking: String?
    /// The Mac is told which task's page is in front of you, so Otto doesn't write to you about what you see.
    func look(_ id: String?) { looking = id; backend?.look(task: id) }
    func left(_ id: String) { if looking == id { look(nil) } }
    /// A new connection doesn't know.
    func lookAgain() { if let looking { backend?.look(task: looking) } }

    #if DEBUG
    /// Invented ones, for screenshots (OwnTask.sample).
    func show(_ list: [OwnTask], _ page: [OwnTaskPage]) { rows = list; for p in page { pages[p.task.id] = p } }
    #endif
}
