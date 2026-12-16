#!/bin/bash
# What's new: the server's answer decodes as docs/app-api.md shows it, this phone keeps its own lines and
# the shared ones, and a long log folds older releases by month, then by year. Runs DashChangelog from
# WhatsNew.swift as a plain script.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)/check.swift
{ echo 'import Foundation'
  sed -n '/^struct DashChangelog/,/^}/p' Otto/WhatsNew.swift
  cat <<'SWIFT'
// The doc's sample, the all-null unreleased group included.
let doc = #"""
{"channel":"nightly","currentVersion":"0.17","currentName":"2026-12-06:0.17",
 "releases":[{"name":"2026-12-06:0.17","version":"0.17","date":"2026-12-06","entries":[
   {"kind":"new","text":"Coding jobs appear on their project boards.","app":"Mac","highlight":true},
   {"kind":"fixed","text":"Reminders keep their schedule through edits.","app":null,"highlight":false}]}],
 "unreleased":{"name":null,"version":null,"date":null,"entries":[
   {"kind":"fixed","text":"Voice replies finish in Talk and Siri.","app":"iPhone","highlight":false}]}}
"""#
let log = try! JSONDecoder().decode(DashChangelog.self, from: Data(doc.utf8))
assert(log.currentName == "2026-12-06:0.17" && log.releases[0].name == "2026-12-06:0.17")
assert(log.releases[0].mine.map(\.text) == ["Reminders keep their schedule through edits."], "the Mac's line stays on the Mac")
assert(log.unreleased?.mine.count == 1 && log.unreleased?.name == nil)
// The release channel, and a release before the log existed
let none = try! JSONDecoder().decode(DashChangelog.self, from: Data(#"{"channel":"release","currentVersion":null,"currentName":null,"releases":[],"unreleased":null}"#.utf8))
assert(none.releases.isEmpty && none.unreleased == nil && none.shape.full.isEmpty && none.shape.folds.isEmpty)

func rel(_ date: String) -> DashChangelog.Release { .init(name: "\(date):0.1", version: "0.1", date: date, entries: []) }
func shaped(_ dates: [String]) -> (full: [String], folds: [String]) {
    let s = DashChangelog(currentName: nil, releases: dates.map(rel), unreleased: nil).shape
    return (s.full.map { $0.date! }, s.folds.map { "\($0.key)×\($0.releases.count)" })
}
// Six or fewer: everything in full, across months
assert(shaped(["2026-12-06", "2026-11-29", "2026-11-22"]).folds.isEmpty)
assert(shaped(["2026-12-06", "2026-11-29", "2026-11-22", "2026-11-15", "2026-11-08", "2026-11-01"]).full.count == 6)
// Past six: the newest month in full, then a row per month this year and per year before
let long = shaped(["2026-12-06", "2026-11-29", "2026-11-22", "2026-11-15", "2026-11-08", "2026-10-30", "2026-01-04", "2025-12-28", "2025-06-01", "2024-03-03"])
assert(long.full == ["2026-12-06"], "\(long.full)")
assert(long.folds == ["2026-11×4", "2026-10×1", "2026-01×1", "2025×2", "2024×1"], "\(long.folds)")
// A release name as What's new heads it: the day in this phone's words, then the number; anything else as written
let shown = DashChangelog.shown("2026-12-06:0.17")
assert(shown.hasSuffix(" · 0.17") && shown.contains("2026") && !shown.contains("2026-12-06"), shown)
assert(DashChangelog.shown("nightly") == "nightly" && DashChangelog.shown("v2:0.3") == "v2:0.3")
print("changelog ok")
SWIFT
} > "$T"
swift "$T"
