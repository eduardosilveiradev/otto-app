#!/bin/bash
# The Tasks and Made pages (Otto/TasksViews.swift): both answers decode as docs/app-api.md writes them, a row that doesn't
# read costs only itself, and the line under each row says what its state and its time come to. Runs the page's own types.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)/check.swift
{ echo 'import Foundation'
  echo 'enum LiveBackend {'; sed -n '/static func date(_ s: String?)/,/^    }/p' Otto/LiveBackend.swift
  sed -n '/static let isoFormatters/,/^    }()/p' Otto/LiveBackend.swift; echo '}'
  sed -n '/^func dashDate(/p' Otto/Dash.swift
  sed -n '/^func moment(/,/^}/p' Otto/ComponentViews.swift
  echo 'extension String { var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() } }'
  sed -n '/^private struct Maybe</,/^}/p; /^struct DashTasks:/,/^}/p; /^struct DashMade:/,/^}/p; /^enum TaskWords /,/^}/p' Otto/TasksViews.swift
  sed -n '/^struct OwnTask:/,/^}/p; /^enum OwnSort:/,/^}/p; /^enum OwnParts /,/^}/p' Otto/OwnTasks.swift
  grep -v '^import' Otto/Suggested.swift
  cat <<'SWIFT'
func tasks(_ s: String) throws -> DashTasks { try JSONDecoder().decode(DashTasks.self, from: Data(s.utf8)) }
let t = try tasks(#"""
{"asOf":"2026-12-25T12:00:00.000Z","running":[{"id":"todo:a","kind":"todo","state":"queued","title":"A","open":{"type":"chat"}}],
 "waiting":[{"id":"loop:1","kind":"loop","state":"overdue","title":"Send it","day":"2026-12-20","open":{"type":"loop","id":"1"}},{"id":7}],
 "upcoming":[{"id":"x","kind":"comet","state":"glowing","title":"New here","open":{"type":"sky"}}],"done":[],"missing":["jobs"],"later":1}
"""#)
assert(t.running.count == 1 && t.waiting.map(\.id) == ["loop:1"] && t.upcoming[0].open.id == nil && t.missing == ["jobs"] && !t.isEmpty && t.news() == "1 waiting" && t.own == nil && !t.hidden)
assert((try? tasks(#"{"running":[]}"#)) == nil, "not the page at all")
let two = try tasks(#"""
{"running":[],"waiting":[],"upcoming":[],"done":[],"tasks":[{"id":"t0000000a","kind":"task","title":"A","state":"ready","rev":1},{"id":"job:j1","kind":"job","title":"J","state":"working"},{"id":"nope","title":"x","state":"ready"}],"resolved":[{"id":"t0000000b","title":"B","state":"resolved"}]}
"""#)
assert(two.own?.map(\.id) == ["t0000000a", "job:j1"] && two.resolved.count == 1 && two.news() == "1 waiting" && two.news([]) == "1 running", "the tasks, and the socket's word over the page's")
let more = try tasks(#"""
{"running":[],"waiting":[],"done":[],"upcoming":[{"id":"trigger:a","kind":"run","state":"scheduled","title":"Again","repeats":true,"open":{"type":"trigger","id":"a"}},{"id":"trigger:b","kind":"reminder","state":"scheduled","title":"Once","open":{"type":"trigger","id":"b"}}],
 "tasks":[],"suggested":[{"id":"s0000000a","title":"A","goal":"g"},{"id":1}],"scheduled":[{"id":"a","title":"Again"}]}
"""#)
assert(more.suggested?.count == 1 && more.scheduled?.count == 1 && more.upcoming.map(\.title) == ["Once"] && two.suggested == nil && two.scheduled == nil, "what he suggests and what comes round again")
assert(TaskWords.missing([]) == nil && TaskWords.missing(["jobs"])!.contains("coding jobs") && TaskWords.missing(["new"])!.hasPrefix("This may not be everything."))

func row(_ kind: String, _ state: String, _ rest: String = "") throws -> DashTasks.Row {
    try JSONDecoder().decode(DashTasks.Row.self, from: Data(#"{"id":"r","kind":"\#(kind)","state":"\#(state)","title":"T","open":{"type":"chat"}\#(rest)}"#.utf8))
}
func line(_ kind: String, _ state: String, _ rest: String = "") throws -> String {
    TaskWords.line(try row(kind, state, rest)) { d, timed in timed ? "Today at \(Int(d.timeIntervalSince1970) % 60)" : "Mon \(Calendar.current.component(.day, from: d))" }
}
let at = #","at":"2026-12-25T12:00:05.000Z""#
for (got, want) in [
    (try line("job", "working", at), "Working since today at 5"), (try line("job", "working", at + #","detail":"Running the tests""#), "Running the tests"),
    (try line("todo", "queued"), "In line"),
    (try line("approval", "approve", at + #","ends":"2026-12-25T12:30:09.000Z""#), "Needs your OK, until today at 9"),
    (try line("login", "sign-in"), "Waits for you to fill it in"),
    (try line("job", "review", #","detail":"Pull request #3""#), "Pull request #3, ready for you to look at"),
    (try line("loop", "overdue", #","day":"2026-12-20""#), "Was due Mon 20"),   // the calendar day, wherever the phone is
    (try line("loop", "due", #","day":"2026-12-28","reminder":{"id":"t","at":"2026-12-28T08:00:07.000Z"}"#), "Due Mon 28, reminder today at 7"),
    (try line("reminder", "scheduled", at), "Today at 5"), (try line("run", "scheduled", at + #","repeats":true"#), "Repeats, next today at 5"),
    (try line("job", "failed", #","detail":"no disk""#), "Failed: no disk"), (try line("reminder", "sent", at), "Reminded you today at 5"), (try line("run", "sent", at), "Ran today at 5"),
    (try line("comet", "glowing", at), "Today at 5"), (try line("comet", "glowing"), ""),
] { assert(got == want, "\(got), want \(want)") }

let m = try JSONDecoder().decode(DashMade.self, from: Data(#"""
{"items":[{"id":"file:9","kind":"file","title":"a.pdf","at":"2026-12-24T17:02:11.000Z","message":"4b","size":48213,"open":{"type":"file","id":"9"}},{"kind":"page"},
 {"id":"page:A","kind":"page","title":"Plan","at":"2026-12-23T09:30:00.000Z","open":{"type":"url","url":"https://claude.ai/x"}}],"next":"2026-12-23T09:30:00.000Z|page:A"}
"""#.utf8))
assert(m.items.map(\.id) == ["file:9", "page:A"] && m.items[0].size == 48213 && m.items[1].message == nil && m.next?.hasSuffix("|page:A") == true)
print("tasks and made ok")
SWIFT
} > "$T"
swift "$T"
