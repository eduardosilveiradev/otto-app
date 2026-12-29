#!/bin/bash
# The money screen's figures: the Mac's `combined` answer in the home currency where it sends one, the most used
# currency where it doesn't, and then the combined total worked out here: every currency into the main one at ECB
# rates, or nothing at all when a rate is missing. Runs DashMoney and ECB.combined from Dash.swift as a plain script.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)/check.swift
{ echo 'import Foundation'
  sed -n '/^struct DashMoney/,/^}/p; /^func money(/p; /^enum ECB/,/^}/p' Otto/Dash.swift
  sed -n '/^struct Lenient</,/^}/p' Otto/Suggested.swift
  cat <<'SWIFT'
typealias T = DashMoney.Total
let totals = [T(currency: "EUR", total: 1477.30, count: 42), T(currency: "USD", total: 412.00, count: 1), T(currency: "BRL", total: 100, count: 2)]
let r = ECB.Rates(base: "EUR", date: "2026-11-12", rates: ["USD": 1.1081, "BRL": 6.2])
let all = ECB.combined(totals, in: r)!
assert(abs(all - (1477.30 + 412 / 1.1081 + 100 / 6.2)) < 0.005, "\(all)")
// a missing, zero or broken rate leaves the line out rather than guessing
assert(ECB.combined(totals, in: ECB.Rates(base: "EUR", date: "2026-11-12", rates: ["USD": 1.1081])) == nil)
assert(ECB.combined(totals, in: ECB.Rates(base: "EUR", date: "2026-11-12", rates: ["USD": 1.1081, "BRL": 0])) == nil)
assert(ECB.combined(totals, in: ECB.Rates(base: "EUR", date: "2026-11-12", rates: ["USD": .nan, "BRL": 6.2])) == nil)
// the wire answer decodes as frankfurter.dev sends it
let wire = #"{"amount":1.0,"base":"USD","date":"2026-11-12","rates":{"BRL":5.6169,"EUR":0.90245}}"#
let w = try! JSONDecoder().decode(ECB.Rates.self, from: Data(wire.utf8))
assert(w.base == "USD" && w.rates["EUR"] == 0.90245)

// What the page draws. Invented sums throughout.
func page(_ combined: String) -> DashMoney {
    try! JSONDecoder().decode(DashMoney.self, from: Data((#"""
        {"records":[],"byCurrency":[{"currency":"EUR","total":300,"count":3},{"currency":"USD","total":110.5,"count":1},{"currency":"BRL","total":50,"count":1}],
         "byMonth":[{"month":"2026-11","totals":[{"currency":"EUR","total":100,"count":1}]},{"month":"2026-10","totals":[{"currency":"EUR","total":200,"count":2},{"currency":"USD","total":110.5,"count":1}]}],
         "byCategory":[{"category":"bills","total":180,"count":1},{"category":"travel","total":120,"count":2}]
        """# + combined + "}").utf8))
}
let full = #"""
    ,"combined":{"currency":"EUR","total":400,"count":4,"approximate":true,"missing":["BRL"],"rateDate":"2026-11-12",
    "byMonth":[{"month":"2026-11","total":100,"count":1,"approximate":false,"missing":[]},{"month":"2026-10","total":300,"count":3,"approximate":true,"missing":["BRL"]}],
    "byCategory":[{"category":"travel","total":220,"count":3,"approximate":true,"missing":[]},{"category":"bills","total":180,"count":1,"approximate":false,"missing":["BRL"]}]}
    """#
let home = page(full).shown(in: nil)
assert(home.currency == "EUR" && home.total.total == 400 && home.total.approximate && home.total.missing == ["BRL"], "the main number is the combined one")
assert(home.months.map(\.name) == ["2026-10", "2026-11"] && home.months.map(\.total) == [300, 100] && home.months.map(\.approximate) == [true, false], "a bar a month, oldest first")
assert(home.categories.map(\.name) == ["travel", "bills"] && home.categories.map(\.total) == [220, 180], "categories as the Mac orders them")
assert(home.categories[0].figure("EUR") == "≈ " + money(220, "EUR") && home.categories[0].said("EUR") == "About " + money(220, "EUR"), "a converted figure says so")
assert(home.categories[1].figure("EUR") == money(180, "EUR") && home.categories[1].said("EUR") == money(180, "EUR") + ", without BRL", "an exact one doesn't, and what's left out is named")
assert(home.barsMissing.isEmpty, "named once, under the main number")
// One currency picked: that one alone, exactly.
let usd = page(full).shown(in: "USD")
assert(usd.currency == "USD" && usd.total.figure("USD") == money(110.5, "USD") && usd.months.map(\.name) == ["2026-10"], "a picked currency is its own")
// A Mac that sends no `combined`, or one this build can't read: the most used currency, as before.
for old in ["", #","combined":null"#, #","combined":{"currency":7}"#, #","combined":{"total":4}"#, #","combined":[]"#] {
    let m = page(old), s = m.shown(in: nil)
    assert(m.combined == nil && m.byCurrency.count == 3, "costs only itself: \(old)")
    assert(s.currency == "EUR" && s.total.figure("EUR") == money(300, "EUR") && s.months.map(\.total) == [200, 100] && s.categories.map(\.name) == ["bills", "travel"], "as before: \(old)")
}
// Less than all of it is still used, a row at a time; a month left out of the main number names what its bar is without.
let part = page(#","combined":{"currency":"EUR","total":100,"byMonth":[{"month":"2026-11","total":100},{"month":"2026-10","total":250,"approximate":true,"missing":["BRL"]},{"month":"2026-09"}],"byCategory":[{"category":"bills","total":100},7]}"#).shown(in: nil)
assert(part.total.figure("EUR") == money(100, "EUR") && part.total.missing.isEmpty && part.months.count == 2 && part.categories.count == 1 && part.barsMissing == ["BRL"], "a row that doesn't read costs only itself")
// Nothing spent at all.
let none = try! JSONDecoder().decode(DashMoney.self, from: Data(#"{"records":[],"byCurrency":[],"byMonth":[],"byCategory":[]}"#.utf8)).shown(in: nil)
assert(none.currency == "EUR" && none.total.total == 0 && none.months.isEmpty && none.categories.isEmpty)
print("money ok")
SWIFT
} > "$T"
swift "$T"
