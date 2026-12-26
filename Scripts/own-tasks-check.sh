#!/bin/bash
# The tasks Otto works on (Otto/OwnTasks.swift): what the Mac sends is read as docs/app-api.md writes it, a row or an address
# that isn't one costs only itself, every state has words, a late answer never takes a newer one back, and what you wrote
# goes once, in order, and waits on disk while the Mac is out of reach. Runs the app's own file against a stand-in Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
{ echo 'import Foundation'
  echo '@preconcurrency protocol OttoBackend: AnyObject { func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer; func taskFile(_ name: String, of id: String) async -> TaskAnswer; func look(task id: String?) }'
  # Its observation and SwiftUI are only for drawing it.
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
check(try JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"type":"tasks","tasks":[\#(task("")),{"id":7},\#(task("", id: "nope"))],"resolved":3}"#)).tasks.count == 1, "a frame")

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
    func task(_ id: String?, _ verb: String?, body: [String: String]?) async -> TaskAnswer {
        got.append((id, verb, body ?? [:])); await Task.yield()
        if let answer { return answer }
        if let op = body?["op"], had.insert(op).inserted { counted += 1 }
        return .done(json(#"{"task":\#(row(#","goal":"g""#, id: id ?? "t0000000b"))}"#))
    }
    func taskFile(_ name: String, of id: String) async -> TaskAnswer { .gone }
    func look(task id: String?) { looks.append(id) }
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
mac.answer = .refused("it’s too long"); s.say("three", to: "t0000000a"); await s.flush(); try await Task.sleep(for: .milliseconds(50))
check(s.sent.first?.no == "it’s too long", "why it can’t go"); mac.answer = nil; s.retry(s.sent[0].op); try await Task.sleep(for: .milliseconds(50)); check(s.sent.isEmpty, "and once more")
mac.answer = .gone; await s.read("t0000000b"); check(s.gone == ["t0000000b"] && s.row("t0000000b") == nil, "gone is gone")
mac.answer = .refused("no"); let why = await s.act("t0000000a", "pause"); check(why == "no", "why not")
s.look("t0000000a"); s.left("t0000000b"); s.left("t0000000a"); s.lookAgain(); check(mac.looks == ["t0000000a", nil], "what you look at: \(mac.looks)")
s.hear(try JSONDecoder().decode(OwnTasksFrame.self, from: json(#"{"tasks":[],"hidden":true}"#))); check(s.hidden && s.rows == nil && s.pages.isEmpty, "show-off mode")
try? FileManager.default.removeItem(at: folder)
print("own tasks ok")
SWIFT
swiftc -swift-version 5 -o "$T/check" "$T/OwnTasks.swift" "$T/main.swift"
"$T/check"
