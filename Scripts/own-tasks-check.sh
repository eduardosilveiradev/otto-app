#!/bin/bash
# The tasks Otto works on (Otto/OwnTasks.swift), with what he suggests and does on a schedule (Otto/Suggested.swift): what the Mac sends is read as docs/app-api.md writes it, a row or an address
# that isn't one costs only itself, every state has words, a late answer never takes a newer one back, and what you wrote
# goes once, in order, and waits on disk while the Mac is out of reach. Runs the app's own file against a stand-in Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
# Paired with another Mac, whoever reads what the old one sent is done: close() finishes every stream it makes.
ends=$(sed -n '/^    func close() {/,/^    }/p' Otto/LiveBackend.swift)
for o in $(sed -n 's/.*, \([A-Za-z]*\)) = AsyncStream.makeStream()/\1/p' Otto/LiveBackend.swift); do
  case "$ends" in *" $o.finish()"*) ;; *) echo "FAILED: close() leaves $o open"; exit 1 ;; esac
done
T=$(mktemp -d)
{ echo 'import Foundation'
  echo '@preconcurrency protocol OttoBackend: AnyObject { func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer; func taskFile(_ name: String, of id: String) async -> TaskAnswer; func look(task id: String?); func ask(_ list: String, _ id: String, _ verb: String?) async -> TaskAnswer }'
  # Its observation and SwiftUI are only for drawing it.
  echo 'func dashDate(_ s: String?) -> Date? { s.flatMap { ISO8601DateFormatter().date(from: $0) } }'
  grep -v '^import' Otto/Suggested.swift
  grep -v '^import' Otto/OwnTasks.swift | sed 's/^@MainActor @Observable$/@MainActor/; s/@ObservationIgnored //'
} > "$T/OwnTasks.swift"
cat > "$T/main.swift" <<'SWIFT'
import Foundation
func json(_ s: String) -> Data { Data(s.utf8) }
func task(_ rest: String, id: String = "t0000000a", state: String = "working") -> String { #"{"id":"\#(id)","kind":"task","title":"T","state":"\#(state)","rev":1\#(rest)}"# }
func row(_ rest: String, id: String) -> String { task(rest, id: id) }
func read(_ s: String) throws -> OwnTask { try JSONDecoder().decode(OwnTask.self, from: json(s)) }
func check(_ ok: Bool, _ what: String) { if !ok { print("FAILED: \(what)"); exit(1) } }

// One row.
let q = try read(task(#","question":{"text":"Which?","options":["a","","b"]},"summary":"s","by":"otto","priority":"high""#, state: "ready"))
check(q.question?.options == ["a", "b"] && q.words == "Asks you something" && q.line == "Which?" && q.byOtto && q.needsYou, "a question")
check(try read(task(#","question":{"text":"Which?"}"#)).question == nil, "one at work asks nothing")
for (state, why, want) in [("ready", "", "Ready for you"), ("working", "", "Working"), ("queued", "place", "Queued"), ("queued", "limit", "Queued until your plan has room"), ("stopped", "waiting", "Stopped, waits for someone else"),
                           ("stopped", "blocked", "Stopped, it can’t go on"), ("stopped", "failed", "Stopped, it broke off"), ("stopped", "paused", "Paused"), ("stopped", "sleepy", "Stopped"), ("resolved", "", "Resolved"), ("dreaming", "", "Open it to see")] {
    let t = try read(task(#","why":"\#(why)""#, state: state)); check(t.words == want, "\(state) \(why): \(t.words)"); check(!t.symbol.isEmpty, "a mark for \(state)")
}
check(try read(task(#","now":"Reading mail","summary":"Half way""#)).line == "Reading mail" && (try read(task(#","now":"x","summary":"**Three** fit.\nMore""#, state: "ready"))).line == "Three fit.", "the line")
for bad in ["t0000000", "../../etc", "T0000000a", "t0000000g", "x0000000a", "t0000000a/x"] { check((try? read(task("", id: bad))) == nil, "\(bad) isn’t a task’s id") }
check(try read(#"{"id":"job:j1","kind":"job","title":"J","state":"ready"}"#).job == "j1" && (try? read(#"{"id":"job:","kind":"job","title":"J","state":"ready"}"#)) == nil, "a job")

// A page: only what can be drawn and opened.
let p = try JSONDecoder().decode(OwnTaskPage.self, from: json(task(##"""
,"goal":"find it","result":"b","talk":[{"id":"a","who":"user","text":"x","op":"o1"},{"id":"b","who":"task","text":"Done","kind":"result"},{"id":"c","who":"stranger","text":"x"},7],
"steps":[{"id":"s","text":"Read it"},{"id":"u"}],"links":[{"title":"ok","url":"https://example.com/a"},{"url":"https://example.com/b"},{"url":"javascript:alert(1)"},{"url":"file:///etc/passwd"},{"url":"otto://pair"},{"url":"https://user:pw@example.com"}],
"files":[{"name":"a.md","size":3},{"name":"../a"},{"name":".env"},{"name":"a/b"}],"jobs":["j1"]
"""##, state: "ready")))
check(p.goal == "find it" && p.outcome?.text == "Done" && p.talk.map(\.id) == ["a", "b"] && p.steps.count == 1 && p.links.map(\.title) == ["ok", "example.com"] && p.files.map(\.name) == ["a.md"] && p.jobs == ["j1"], "a page: \(p)")
check(try JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"type":"tasks","tasks":[\#(task("")),{"id":7},\#(task("", id: "nope"))],"resolved":3}"#)).tasks?.count == 1, "a frame")

// What he suggests, and what he does on a schedule.
func idea(_ id: String, _ rest: String = "") -> String { #"{"id":"\#(id)","title":"Ferries","goal":"compare them"\#(rest)}"# }
func round(_ id: String, _ rest: String = "") -> String { #"{"id":"\#(id)","title":"Brief","when":"Every day at 07:30"\#(rest)}"# }
let both = try JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"type":"tasks","tasks":[],"suggested":[\#(idea("s0000000a", #","from":"mail","why":" x ""#)),\#(idea("s0000000b", #","from":"moon""#)),\#(idea("s0000000c")),\#(idea("../a")),\#(idea("t0000000a")),{"id":"s0000000d","title":"no goal"},7]}"#))
check(both.scheduled == nil && both.suggested?.map(\.origin) == ["From a mail", "From something he read", nil] && both.suggested?[0].why == "x", "what he suggests: \(both)")
let when: (Date) -> String = { "Today at \(Int($0.timeIntervalSince1970) % 60)" }
let runs = try JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"type":"scheduled","scheduled":[\#(round("a1", #","next":"2026-12-26T12:00:05Z","last":{"at":"2026-12-26T12:00:01Z","how":"nothing"},"canRun":true"#)),\#(round("a2", #","paused":true,"next":"2026-12-26T12:00:05Z","last":{"at":"2026-12-26T12:00:01Z","how":"dreamt"}"#)),\#(round("a3", #","working":true"#)),\#(round("a4", #","kind":"mail""#)),\#(round("a/b")),\#(round(""))]}"#))
check(runs.tasks == nil && runs.suggested == nil && runs.scheduled?.map { $0.line(when) } == ["Next today at 5. Last ran today at 1, nothing to tell", "Last ran today at 1", "At it now", "Hasn’t run yet"], "on a schedule: \(runs.scheduled?.map { $0.line(when) } ?? [])")
check((try? JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"type":"tasks"}"#))) == nil, "neither")
let past = ScheduledPage.read(json(#"{"scheduled":{"id":"a1","title":"Brief","does":"Look","runs":[{"id":"r","at":"x","by":"user"},{"id":"q","at":"x","end":"y","how":"same","times":6},{"id":"p","at":"x","end":"y","how":"dreamt"},{"id":"o","at":"x","end":"y","how":"said","text":"Rain"},{"at":"x"}]}}"#))
check(past?.does == "Look" && past?.runs.map(\.words) == ["At it now, started by you", "Nothing new, 6 checks in a row", "Ran", "Wrote to you"] && past?.runs.last?.text == "Rain", "its runs: \(String(describing: past))")
check(ScheduledPage.read(json("{}")) == nil, "not a page")

// The order, the search, and which of two is the newer.
func one(_ n: Int, _ state: String, _ more: String = "") throws -> OwnTask { try read(#"{"id":"t0000000\#(n)","title":"T\#(n)","state":"\#(state)","updatedAt":"2026-12-26T12:0\#(9 - n):00.000Z"\#(more)}"#) }
let l = try [one(1, "stopped"), one(2, "working"), one(3, "ready", #","priority":"low""#), one(4, "queued", #","priority":"high""#), one(5, "odd")]
func ids(_ by: OwnSort) -> String { OwnParts.sorted(l, by: by).map { String($0.id.last!) }.joined() }
check(ids(.state) == "35214" && ids(.recent) == "12345" && ids(.priority) == "45213", "sorted: \(ids(.state)) \(ids(.recent)) \(ids(.priority))")
check(OwnParts.holds("hotel  TRIESTE", ["Ein Hôtel", nil, "in Trieste"]) && !OwnParts.holds("hotel rome", ["Hotel in Trieste"]), "the search")
check(OwnParts.newer([try one(1, "ready", #","rev":5"#)], [try one(1, "working", #","rev":4"#), try one(2, "working")]).map(\.state) == ["ready", "working"], "a late one doesn’t take a row back")

// What you write, and a Mac that comes and goes.
final class Mac: OttoBackend, @unchecked Sendable {
    var got: [(id: String?, verb: String?, body: [String: String])] = [], answer: TaskAnswer? = .unreachable, looks: [String?] = [], had: Set<String> = [], counted = 0
    /// How long the next answer is on its way. Broken off, it's no answer, as with URLSession.
    var slow = 0
    func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer {
        let answer = answer
        got.append((id, verb, body ?? [:])); await Task.yield()
        if slow > 0 { let wait = slow; slow = 0; do { try await Task.sleep(for: .milliseconds(wait)) } catch { return .unreachable } }
        if let answer { return answer }
        if let op = body?["op"], had.insert(op).inserted { counted += 1 }
        return .done(json(#"{"task":\#(row(#","goal":"g""#, id: id ?? "t0000000b"))}"#))
    }
    func taskFile(_ name: String, of id: String) async -> TaskAnswer { .gone }
    func look(task id: String?) { looks.append(id) }
    var asked: [String] = [], says: TaskAnswer = .unreachable
    func ask(_ list: String, _ id: String, _ verb: String?) async -> TaskAnswer { asked.append("\(list)/\(id)/\(verb ?? "")"); return says }
}
let mac = Mac(), folder = URL(filePath: NSTemporaryDirectory()).appending(path: "own-tasks-\(ProcessInfo.processInfo.processIdentifier)")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
@MainActor func store() -> OwnTasks { OwnTasks(backend: mac, folder: folder, name: "x") }
var s = store()
s.tell([try read(task(""))])
s.say(" one ", to: "t0000000a"); s.say("two", to: "t0000000a"); s.say("a goal"); s.say("   ")
await s.flush(); try await Task.sleep(for: .milliseconds(50))
check(s.sent.map(\.text) == ["one", "two", "a goal"] && s.sent.allSatisfy { $0.no == nil }, "kept while it’s out of reach")
s = store(); s.tell([])
check(s.sent.map(\.text) == ["one", "two", "a goal"], "and through a restart")
mac.got = []; mac.answer = nil
async let a: Void = s.flush(); async let b: Void = s.flush(); _ = await (a, b)
check(mac.got.map { $0.body["text"] ?? $0.body["goal"] } == ["one", "two", "a goal"] && mac.got.map(\.verb) == ["message", "message", nil] && mac.counted == 3 && s.sent.isEmpty, "each goes once, in the order you wrote them: \(mac.got)")
check(s.row("t0000000b") != nil && store().sent.isEmpty, "the new one is on the list, and nothing is left to send")
// The Mac is back while the last try is still running out: that one isn't the end of it.
mac.answer = .unreachable; mac.slow = 60; s.say("late", to: "t0000000a"); try await Task.sleep(for: .milliseconds(20)); mac.answer = nil; await s.flush(); try await Task.sleep(for: .milliseconds(150))
check(s.sent.isEmpty, "what was asked for during a try that failed is tried again: \(s.sent.map(\.text))")
// A read broken off (the page left, or its row moved on) says nothing about the Mac.
mac.slow = 500; let left = Task { await s.read("t0000000a") }; try await Task.sleep(for: .milliseconds(20)); left.cancel(); await left.value
check(s.failed.isEmpty, "a read that was broken off isn’t a Mac out of reach")
mac.answer = .unreachable; await s.read("t0000000a"); check(s.failed == ["t0000000a"], "no answer is"); mac.answer = nil; await s.read("t0000000a"); check(s.failed.isEmpty, "until it answers")
mac.answer = .refused("it’s too long"); s.say("three", to: "t0000000a"); await s.flush(); try await Task.sleep(for: .milliseconds(50))
check(s.sent.first?.no == "it’s too long", "why it can’t go"); mac.answer = nil; s.retry(s.sent[0].op); try await Task.sleep(for: .milliseconds(50)); check(s.sent.isEmpty, "and once more")
mac.answer = .gone; await s.read("t0000000b"); check(s.gone == ["t0000000b"] && s.row("t0000000b") == nil, "gone is gone")
mac.answer = .refused("no"); let why = await s.act("t0000000a", "pause"); check(why == "no", "why not")
s.look("t0000000a"); s.left("t0000000b"); s.left("t0000000a"); s.lookAgain(); check(mac.looks == ["t0000000a", nil], "what you look at: \(mac.looks)")
s.hear(both); s.hear(runs); check(s.suggested?.count == 3 && s.scheduled?.count == 4 && s.rows == [], "each frame says its own")
var got = await s.idea("s0000000a", "start"); check(got.task == nil && got.why == "Can’t reach your Mac." && s.suggested?.count == 3, "it stays while the Mac is out of reach")
mac.says = .done(json(#"{"task":\#(row(#","goal":"g""#, id: "t0000000c"))}"#)); got = await s.idea("s0000000a", "start"); check(got.task == "t0000000c" && got.why == nil && s.suggested?.count == 2 && s.row("t0000000c") != nil, "started, it’s a task")
mac.says = .done(json(#"{"ok":true}"#)); got = await s.idea("s0000000b", "dismiss"); check(got.task == nil && got.why == nil && s.suggested?.map(\.id) == ["s0000000c"], "taken off")
mac.says = .gone; got = await s.idea("s0000000c", "dismiss"); check(got.why == nil && s.suggested == [], "gone already is as good")
mac.says = .done(json(#"{"scheduled":\#(round("a1", #","paused":true"#))}"#)); var no = await s.schedule("a1", "pause"); check(no == nil && s.scheduled?[0].paused == true, "paused")
mac.says = .refused("it is at work already"); no = await s.schedule("a3", "run"); check(no == "it is at work already", "why not, in the Mac’s words")
check(mac.asked == ["suggested/s0000000a/start", "suggested/s0000000a/start", "suggested/s0000000b/dismiss", "suggested/s0000000c/dismiss", "scheduled/a1/pause", "scheduled/a3/run"], "what was asked: \(mac.asked)")
// The page as it was kept, shown with the Mac out of reach: older than what the socket said, and never on screen in show-off mode.
let kept = [try read(task("", id: "t0000000d"))], ideas = s.suggested, runs2 = s.scheduled
s.tell(kept, kept: true); s.tell(both.suggested, runs.scheduled, kept: true); check(s.row("t0000000d") == nil && s.row("t0000000c") != nil && s.suggested == ideas && s.scheduled == runs2, "a kept page takes nothing back")
s.hear(try JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"tasks":[],"hidden":true}"#))); check(s.hidden && s.rows == nil && s.pages.isEmpty && s.suggested == nil && s.scheduled == nil, "show-off mode")
s.tell(kept, kept: true); s.tell(both.suggested, runs.scheduled, kept: true); check(s.hidden && s.rows == nil && s.suggested == nil && s.scheduled == nil, "nor in show-off mode")
s = store(); s.tell(kept, kept: true); s.tell(both.suggested, nil, kept: true); check(s.rows?.count == 1 && s.suggested?.count == 3, "it’s better than nothing")
// Paired with another Mac while one was on its way: what waited is off the disk, and the answer doesn't put the rest back for the next one.
mac.answer = nil; mac.slow = 60; s = store(); s.say("for this Mac", to: "t0000000a"); s.say("and this", to: "t0000000a"); try await Task.sleep(for: .milliseconds(20))
let waits = folder.appending(path: "tasks-out-x.json"); check(store().sent.count == 2, "two wait")
s.close(); mac.answer = .unreachable; try FileManager.default.removeItem(at: waits); try await Task.sleep(for: .milliseconds(150))
check(!FileManager.default.fileExists(atPath: waits.path), "nothing of the last Mac's is written for the next")
try? FileManager.default.removeItem(at: folder)
print("own tasks ok")
SWIFT
swiftc -swift-version 5 -o "$T/check" "$T/OwnTasks.swift" "$T/main.swift"
"$T/check"
