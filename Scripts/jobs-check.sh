#!/bin/bash
# Coding jobs decode as the server sends them (otto-core's WireJob, in GET /app/jobs and the socket's
# "jobs" frame): fields this app doesn't read are ignored, ones an older server leaves out fall back,
# and a job that won't decode is left out without losing the rest. The last list is kept on disk for the next
# launch, for the Mac that sent it alone, and a kept job doesn't count as one the Mac has listed. Runs the model
# code from Jobs.swift, and LiveBackend's own keeping and dropping, as a plain Swift script (no simulator).
set -euo pipefail
cd "$(dirname "$0")/.."
D=$(mktemp -d); T=$D/check.swift
trap 'rm -rf "$D"' EXIT
{ echo 'import Foundation'
  sed -n '/^struct CodeJob:/,/^}/p; /^extension CodeJob.Question: Decodable/,/^}/p; /^extension CodeJob: Decodable/,/^}/p; /^struct CodeJobs/,/^}/p; /^enum KeptJobs/,/^}/p; /^final class JobStore/,/^}/p' Otto/Jobs.swift |
    sed 's/URL\.cachesDirectory/URL(filePath: CommandLine.arguments[1])/'   # kept in this run's own folder
  echo 'final class Out { var last: [CodeJob]?; func yield(_ l: [CodeJob]) { last = l } }'
  echo 'final class LiveBackend { let base: URL; let lock = NSLock(); let jobsOut = Out(); init(_ mac: URL) { base = mac }'
  sed -n '/^    \/\/\/ The jobs in an answer or a frame/,/^    func jobAction(/p' Otto/LiveBackend.swift | sed '$d; s/private func/func/'
  echo '}'
  cat <<'SWIFT'
let wire = #"""
{"type":"jobs","github":{"reachable":true},"usage":{"jobsToday":3,"tokensToday":1200000,"tokenBudget":5000000},"jobs":[
 {"id":"a","state":"running","t3Status":"running","threadId":"t1","threadUrl":null,"title":"Compare the quotes","project":"home","branch":"otto/quotes",
  "agent":"claude","where":"local","model":null,"createdAt":"2026-11-15T08:00:00Z","startedAt":"2026-11-15T08:01:00Z","endedAt":null,
  "tokensUsed":1200,"tokenBudget":50000,"now":"Reading the second quote","question":null,"council":[],
  "steps":[{"ts":"2026-11-15T08:02:00Z","text":"Read the PDFs"},{"ts":"2026-11-15T08:05:00Z","text":"Built the table","note":"three rows"}],"pr":null},
 {"id":"b","state":"input","title":"Rename the keys","question":{"text":"Rename both?","answers":["Rename both","Keep both"],"askedAt":"2026-11-15T08:10:00Z"}},
 {"id":"c","state":"review","title":"Quieter route","pr":{"n":214,"title":"A quieter route","url":"https://example.com/pull/214","add":81,"del":4,"files":3,
  "mergeable":"CONFLICTING","base":"main","checks":"passing","draft":false,"diff":[{"file":"a.ts","hunk":"@@","lines":[["+","x"]]}]}},
 {"id":"d","state":"review","pr":{"n":7}},
 {"state":"running","title":"no id: left out"},
 {"id":"e","state":"input","question":{"text":"No answers offered"}},
 "not a job at all"
]}
"""#
let w = try! JSONDecoder().decode(CodeJobs.self, from: Data(wire.utf8))
assert(w.jobs.map(\.id) == ["a", "b", "c", "d", "e"], "\(w.jobs.map(\.id))")
let a = w.jobs[0], b = w.jobs[1], c = w.jobs[2], d = w.jobs[3], e = w.jobs[4]
assert(a.working && !a.needsYou && a.steps.count == 2 && a.steps[1].note == "three rows" && a.pr == nil && a.question == nil)
assert(a.project == "home" && a.now == "Reading the second quote" && a.startedAt == "2026-11-15T08:01:00Z" && a.endedAt == nil)
assert(b.needsYou && !b.working && b.question?.answers == ["Rename both", "Keep both"] && b.steps.isEmpty && b.project == nil)
assert(c.conflicts && !c.canMerge && c.pr?.n == 214 && c.pr?.add == 81 && c.pr?.base == "main")
assert(d.canMerge && !d.conflicts && d.title == "" && d.pr?.mergeable == nil)   // an older server sends no `mergeable`: it doesn't block
assert(e.needsYou && e.question?.text == "No answers offered" && e.question?.answers == [])
// a frame with no list, and one that isn't a list, are both no jobs rather than an error
assert(try! JSONDecoder().decode(CodeJobs.self, from: Data(#"{"type":"jobs"}"#.utf8)).jobs.isEmpty)
assert(try! JSONDecoder().decode(CodeJobs.self, from: Data(#"{"jobs":"none"}"#.utf8)).jobs.isEmpty)
// one action's answer is the job itself
let one = try! JSONDecoder().decode(CodeJob.self, from: Data(#"{"id":"c","state":"merged","title":"Quieter route","cost":"2.1M Claude tokens"}"#.utf8))
assert(one.over && one.cost == "2.1M Claude tokens" && !one.canMerge)

// Kept for the next launch: the list as it came, held until the app leaves the front, then read back the same.
let mac = URL(string: "https://mac.example")!, phone = LiveBackend(mac)
assert(phone.keptJobs() == nil, "a first launch has nothing kept")
assert(phone.heardJobs(Data(wire.utf8), from: mac) == w.jobs)
assert(phone.keptJobs() == nil, "not written for each list that comes")
phone.keepJobs()
assert(phone.keptJobs() == w.jobs, "\(String(describing: phone.keptJobs()))")
// An answer that isn't a list says nothing: what was kept stays.
assert(phone.heardJobs(Data("not json".utf8), from: mac) == nil)
phone.keepJobs()
assert(phone.keptJobs() == w.jobs)
// Paired with another Mac: its jobs are never this one's, and they're gone from the disk, not passed over.
assert(LiveBackend(URL(string: "https://other.example")!).keptJobs() == nil)
assert(phone.keptJobs() == nil, "another Mac's list stayed on disk")
// A pair the Mac refused: off the disk and the screen, and a list still held isn't written later.
_ = phone.heardJobs(Data(wire.utf8), from: mac); phone.keepJobs()
_ = phone.heardJobs(Data(wire.utf8), from: mac); phone.dropJobs()
phone.keepJobs()
assert(phone.keptJobs() == nil && phone.jobsOut.last == [])

// A kept job is drawn, but the Mac hasn't listed it: it's still asked for, and nothing on it can be answered.
let store = JobStore()
store.restore(w.jobs)
assert(store.job("b") == b && store.byID.isEmpty)
// The Mac's own list replaces it whole: one it no longer has draws nothing.
store.set([a])
assert(store.job("a") == a && store.byID["a"] == a && store.job("b") == nil)
print("jobs ok")
SWIFT
} > "$T"
swift "$T" "$D"
