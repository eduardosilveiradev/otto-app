import Foundation

// What Otto suggests, and what he does on a schedule (otto-core's docs/app-api.md, "Suggested and scheduled"), as the Mac
// sends them with the Tasks page and in the socket's "tasks" and "scheduled" frames. Drawn in SuggestedViews.swift.
// Scripts/own-tasks-check.sh runs this file's types.

/// A task he thinks you may want, with its brief written. It does nothing until you start it.
struct Suggestion: Decodable, Identifiable, Equatable {
    let id: String, title: String, goal: String, brief: String, why: String
    /// "mail", "page" or "other": what he had read when he thought of it. Nil when it was nothing of anybody else's.
    let from: String?
    let expires: String?

    private enum Key: String, CodingKey { case id, title, goal, brief, why, from, expires }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func text(_ k: Key) -> String { ((try? c.decodeIfPresent(String.self, forKey: k)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        id = try c.decode(String.self, forKey: .id)
        title = text(.title); goal = text(.goal); brief = text(.brief); why = text(.why)
        from = (try? c.decodeIfPresent(String.self, forKey: .from)) ?? nil
        expires = (try? c.decodeIfPresent(String.self, forKey: .expires)) ?? nil
        // Its id goes into an address: "s" and eight hex digits, and nothing else.
        guard id.utf8.count == 9, id.hasPrefix("s"), id.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit && !$0.isUppercase }), !title.isEmpty, !goal.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: [Key.id], debugDescription: "not a suggestion"))
        }
    }
    /// Where it came from, in words. One a newer server made up is still somebody else's words.
    var origin: String? { from.map { ["mail": "From a mail", "page": "From a web page"][$0] ?? "From something he read" } }
}

/// Something he does again and again: at set times, or when a mail or a post comes in.
struct ScheduledRun: Decodable, Identifiable, Equatable {
    struct Last: Decodable, Equatable { let at: String; let how: String? }
    let id: String, title: String
    /// "time", "mail" or "post".
    let kind: String
    /// When it runs, in words.
    let when: String
    let next: String?
    let last: Last?
    let paused: Bool, working: Bool, canRun: Bool

    private enum Key: String, CodingKey { case id, title, kind, when, next, last, paused, working, canRun }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func text(_ k: Key) -> String? { (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil }
        func flag(_ k: Key) -> Bool { ((try? c.decodeIfPresent(Bool.self, forKey: k)) ?? nil) ?? false }
        id = try c.decode(String.self, forKey: .id)
        title = (text(.title) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        kind = text(.kind) ?? "time"; when = text(.when) ?? ""; next = text(.next)
        last = (try? c.decodeIfPresent(Last.self, forKey: .last)) ?? nil
        paused = flag(.paused); working = flag(.working); canRun = flag(.canRun)
        guard !title.isEmpty, (1...64).contains(id.utf8.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [Key.id], debugDescription: "not one of these"))
        }
    }

    var symbol: String { paused ? "pause.circle" : kind == "mail" ? "envelope.badge" : kind == "post" ? "bolt" : "repeat" }
    /// Its next time and its last, with what came of that. `say`: a moment as it's said on the phone ("Today at 14:30").
    func line(_ say: (Date) -> String) -> String {
        func lower(_ s: String) -> String { ["Today", "Tomorrow", "Yesterday"].contains { s.hasPrefix($0) } ? s.prefix(1).lowercased() + s.dropFirst() : s }
        let ran = last.flatMap { l in dashDate(l.at).map { ["Last ran \(lower(say($0)))", l.how.flatMap { Self.ended[$0] }].compactMap(\.self).joined(separator: ", ") } }
        if working { return "At it now" }
        let comes = paused ? nil : dashDate(next).map { "Next \(lower(say($0)))" }
        return [comes, ran ?? (comes == nil ? "Hasn’t run yet" : nil)].compactMap(\.self).joined(separator: ". ")
    }
    private static let ended = ["said": "wrote to you", "nothing": "nothing to tell", "same": "nothing new", "chat": "while you were talking", "stopped": "you stopped it", "failed": "broke off"]
}

/// GET /app/scheduled/<id>: the row with what he does each time and its last runs, newest first.
struct ScheduledPage: Decodable, Equatable {
    struct Run: Decodable, Identifiable, Equatable {
        let id: String, at: String, end: String?
        /// You started it, and not its schedule.
        let mine: Bool
        /// How it ended. Nil while it's at it.
        let how: String?
        /// What Otto wrote, unless the message was deleted.
        let text: String
        let times: Int
        private enum Key: String, CodingKey { case id, at, end, by, how, text, times }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func text(_ k: Key) -> String? { (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil }
            id = try c.decode(String.self, forKey: .id); at = try c.decode(String.self, forKey: .at); end = text(.end)
            mine = text(.by) == "user"; how = text(.how); self.text = text(.text) ?? ""
            times = max(1, ((try? c.decodeIfPresent(Int.self, forKey: .times)) ?? nil) ?? 1)
        }
        var words: String {
            let came: String = switch how {
            case nil: end == nil ? "At it now" : "Ran"
            case "said": "Wrote to you"
            case "nothing": "Nothing to tell you"
            case "same": times > 1 ? "Nothing new, \(times) checks in a row" : "Checked, nothing new"
            case "chat": "Ran while you two were talking"
            case "stopped": "You stopped it"
            case "failed": "Broke off"
            default: "Ran"   // a way to end this build doesn't know
            }
            return mine ? "\(came), started by you" : came
        }
    }
    let row: ScheduledRun, does: String, runs: [Run]
    private enum Key: String, CodingKey { case does, runs }
    private struct Maybe: Decodable { let value: Run?; init(from d: any Decoder) throws { value = try? Run(from: d) } }
    init(from decoder: any Decoder) throws {
        row = try ScheduledRun(from: decoder)
        let c = try decoder.container(keyedBy: Key.self)
        does = ((try? c.decodeIfPresent(String.self, forKey: .does)) ?? nil) ?? ""
        runs = ((try? c.decodeIfPresent([Maybe].self, forKey: .runs)) ?? nil ?? []).compactMap(\.value)
    }
    static func read(_ data: Data) -> ScheduledPage? {
        struct Answer: Decodable { let scheduled: ScheduledPage }
        return (try? JSONDecoder().decode(Answer.self, from: data))?.scheduled
    }
}

/// A row that doesn't read costs only itself.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}
