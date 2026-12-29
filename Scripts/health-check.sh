#!/bin/bash
# The Health screens' wire model against the mock backend's sample and worst-case answers (from the mockup's
# health.sample.json and health.worst.json): both decode, and a null reading stays nil, never a zero. Then what the
# screen says about them (HealthWords.swift): the headlines, with and without each reading, stale and not.
set -euo pipefail
cd "$(dirname "$0")/.."
D=$(mktemp -d)
{ echo 'import Foundation'
  echo 'enum ECB { struct Rates { let base: String; let date: String; let rates: [String: Double] } }'
  echo 'enum DashChangelog { static func fixture(_ c: String) -> Data? { nil } }'
  sed -n '/^struct DashHealth/,/^}/p' Otto/Dash.swift
  sed -n '/^enum TaskAnswer/,/^}/p' Otto/OwnTasks.swift   # what the sample answers about a task
  sed '1d' Otto/MockDash.swift
  echo 'enum Otto { static func day(_ s: String) -> String { s } }'
  sed '1d' Otto/HealthWords.swift
  cat <<'SWIFT'
// The contact card's probe: no watch, and show-off mode's veil, both mean no row.
let off = try! JSONDecoder().decode(DashHealth.Probe.self, from: Data(#"{"connected":false}"#.utf8))
let veiled = try! JSONDecoder().decode(DashHealth.Probe.self, from: Data(#"{"connected":false,"hidden":true}"#.utf8))
assert(!off.connected && off.hidden == nil && veiled.hidden == true)
func expect(_ n: HealthNote, _ title: String, _ text: String) { assert(n == HealthNote(title: title, text: text), "\(n)") }
let worst = CommandLine.arguments.contains("-healthWorst")
let h = try! JSONDecoder().decode(DashHealth.self, from: MockDash.data("health")!)
assert(h.days.count == 14)
if worst {
    assert(h.stale && h.today.sleep == nil && h.today.bodyBattery == nil && h.today.restingHr == nil)
    assert(h.today.steps == 0, "no steps yet is a zero, not a gap")
    assert(h.days[1].sleepHours == nil && h.days[13].sleepHours == nil && h.days[13].steps == 0)
    assert(h.activity[0].label.count > 40 && h.days.last!.date == h.day && h.beats.isEmpty)
    expect(h.sleepNote, "No sleep recorded", "The watch may have been off your wrist. The last night it recorded was 2026-11-19.")
    expect(h.batteryNote, "No body battery reading", "The watch hasn’t sent one.")
    expect(h.stepsNote, "No steps recorded", "0 of 7,500 on 2026-11-20. Over two weeks you average 8,842 a day.")
    expect(h.heartNote, "No resting heart rate", "The watch hasn’t sent one.")
    assert(h.order(hour: 20)[0] == .sleep, "quiet since another day: not today's steps")
} else {
    expect(h.sleepNote, "A poor night’s sleep", "You slept about 1h 25m less than the night before. Your score was 52. Over two weeks you average 55.")
    expect(h.batteryNote, "Body battery is low", "It peaked at 49 at 07:10 and is at 33 now.")
    expect(h.stepsNote, "3,960 steps to go", "3,540 of 7,500 so far today. Over two weeks you average 7,813 a day.")
    expect(h.heartNote, "Resting heart rate is steady", "58 bpm, 2 above your 7-day average of 56.")
    assert(h.order(hour: 8)[0] == .sleep && h.order(hour: 14)[0] == .steps && h.order(hour: nil)[0] == .sleep)
    assert(HealthPage.allCases.dropFirst().allSatisfy { h.order(hour: 14).contains($0) && h.order(hour: 8).contains($0) })
    assert(h.beats.count == 30 && h.beats[0].minute == 0 && h.beats.allSatisfy { $0.low <= $0.high })
    assert(h.goalDays == 6 && h.latestBeat! == (bpm: 77, at: "14:40"))
    assert(hm(462) == "7h 42m" && hm(6) == "6m" && hm(60) == "1h 0m")
    let s = h.today.sleep!
    assert(!h.stale && s.minutes == s.stages.deep + s.stages.light + s.stages.rem)
    assert(h.days.allSatisfy { $0.sleepHours != nil && $0.steps != nil } && h.days.last!.date == h.day)
}
// What the live server (otto-core's WatchHealth) can also send: never synced, a night with no times, a
// fractional blood oxygen, no step goal, 14 days of nothing.
let live = #"""
{"connected":true,"source":"Garmin","syncedAt":null,"day":"2026-11-22","stale":true,
 "today":{"sleep":{"minutes":400,"score":null,"qualifier":null,"from":null,"to":null,"stages":{"deep":60,"light":280,"rem":55,"awake":5},
          "awakeCount":null,"respiration":13.5,"spo2":91.5},
          "bodyBattery":{"now":20,"high":40,"highAt":null,"low":12},"steps":0,"stepGoal":0,"restingHr":null,"restingHr7d":null},
 "days":[\#((0..<14).map { #"{"date":"2026-11-\#(String(format: "%02d", 9 + $0))","sleepHours":null,"sleepScore":null,"steps":null,"bodyBattery":null}"# }.joined(separator: ","))],
 "heartRate":[],"activity":[{"date":"2026-11-21","label":"Ride","km":3.25,"minutes":14,"avgHr":null}],"lastWorkout":null}
"""#
let l = try! JSONDecoder().decode(DashHealth.self, from: Data(live.utf8))
assert(l.syncedAt == nil && l.today.sleep!.from == nil && l.today.sleep!.to == nil && l.today.sleep!.spo2 == 91.5)
assert(l.today.stepGoal == 0 && l.days.count == 14 && l.days.allSatisfy { $0.sleepHours == nil && $0.steps == nil })
expect(l.sleepNote, "6h 40m asleep", "There’s no earlier night to compare it with.")
expect(l.batteryNote, "Body battery was very low", "It peaked at 40 and was at 20 when the watch last synced.")
expect(l.stepsNote, "No steps recorded", "0 steps on 2026-11-22.")
assert(l.stepShare == 0 && l.usualSteps == nil && l.nightAverage == nil && l.beats.isEmpty)
// An older snapshot kept on the phone, without the heart rate or the battery's range: still a page.
let old = live.replacingOccurrences(of: #""heartRate":[],"#, with: "").replacingOccurrences(of: #","high":40,"highAt":null,"low":12"#, with: "")
let o = try! JSONDecoder().decode(DashHealth.self, from: Data(old.utf8))
expect(o.batteryNote, "Body battery was very low", "It was at 20 when the watch last synced.")
// Garmin's own averages and ranges aren't rounded on the way: still a page, rounded where they're shown.
let frac = live.replacingOccurrences(of: #""high":40,"highAt":null,"low":12"#, with: #""high":40.6,"highAt":null,"low":11.5"#)
    .replacingOccurrences(of: #""restingHr":null,"restingHr7d":null"#, with: #""restingHr":60,"restingHr7d":56.4"#)
    .replacingOccurrences(of: #""date":"2026-11-21","sleepHours":null,"sleepScore":null,"steps":null,"bodyBattery":null"#, with: #""date":"2026-11-21","sleepHours":7.5,"sleepScore":61.5,"steps":9000,"bodyBattery":[8.5,71.2]"#)
let f = try! JSONDecoder().decode(DashHealth.self, from: Data(frac.utf8))
expect(f.heartNote, "Resting heart rate is up", "60 bpm, 4 above your 7-day average of 56.")
expect(f.batteryNote, "Body battery was very low", "It peaked at 41 and was at 20 when the watch last synced.")
expect(f.sleepNote, "6h 40m asleep", "You slept about 50m less than the night before.")
assert(f.usualScore == 62 && f.days[12].bodyBattery! == [8.5, 71.2])
// The goal reached, and passed.
let past = String(decoding: MockDash.data("health")!, as: UTF8.self).replacingOccurrences(of: #""steps":3540,"stepGoal""#, with: #""steps":9540,"stepGoal""#)
let g = try! JSONDecoder().decode(DashHealth.self, from: Data(past.utf8))
if !worst { assert(g.stepsNote.title == "Step goal reached" && g.stepShare > 1.27 && g.stepShare < 1.28) }
print("health ok\(worst ? " (worst)" : "")")
SWIFT
} > "$D/check.swift"
swiftc -D DEBUG -o "$D/check" "$D/check.swift" 2>&1 | grep -v warning || true
"$D/check"; "$D/check" -healthWorst
