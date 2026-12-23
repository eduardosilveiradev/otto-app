#!/bin/bash
# Run the real sync journal and message models without an app/test host.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
{
  echo 'import Foundation'
  sed -n '/^enum Sender:/,/^struct CalEvent:/p' Otto/Backend.swift | sed '$d'
  sed -n '/^struct Card: Codable/,/MARK: - Views/p' Otto/Cards.swift
  sed -n '/^    static func date(_ s: String?)/,$p' Otto/LiveBackend.swift | sed '$d' | { echo 'enum LiveBackend {'; cat; echo '}'; }
  sed -n '/^struct RecordedCard/,/^}/p' Otto/Recorded.swift
  sed '/^import/d' Otto/Components.swift
  cat Otto/DesktopSync.swift
  cat <<'SWIFT'
struct CallRecord: Codable, Equatable {}
struct DashTrigger: Codable, Equatable {}
struct OTPCode: Codable, Equatable {}
enum ImageStore { static func data(_ id: UUID) -> Data? { nil } }
let key = "desktop-sync-check-" + UUID().uuidString
UserDefaults.standard.removeObject(forKey: key)
defer { UserDefaults.standard.removeObject(forKey: key) }
let sync = DesktopSync(key: key)
let local = UUID()
let source = "source-wire-id"
let op = UUID().uuidString.lowercased()
let read = Data(#"{"type":"notifications_read","ids":["source-wire-id"]}"#.utf8)
let tap = try JSONSerialization.data(withJSONObject: ["type": "button_tapped", "id": source, "op": op, "data": "choose", "label": "Chosen", "ts": "2026-01-01T12:00:00.000Z"])
assert(sync.receive(read) && sync.receive(tap))
// Persist before history exists, then replay after restart.
let restored = DesktopSync(key: key)
assert(restored.snapshot.read.contains(source))
var messages: [Message] = []
restored.snapshot.apply(to: &messages)
assert(messages.count == 1 && messages[0].wireID == op && messages[0].pending != true)
messages.append(Message(id: local, from: .otto, text: "Pick", buttons: [ActionButton(label: "Choose", data: "choose")], serverID: source, card: Card(blocks: [], actions: [ActionButton(label: "Choose", data: "choose")])))
restored.snapshot.apply(to: &messages)
assert(messages.last!.buttons.isEmpty && messages.last!.card!.actions!.isEmpty)
// A tap on one row of a component, replayed or live, leaves the other rows their buttons.
let rules = Component(["kind": .string("rules"), "unused": .array(["r1", "r2"].map { .object(["id": .string($0), "title": .string("Rule")]) })])
messages[messages.count - 1].component = rules
messages[messages.count - 1].buttons = ["r1", "r2"].flatMap { [ActionButton(label: "delete", data: "delete rule \($0)"), ActionButton(label: "keep", data: "keep rule \($0)")] }
messages[messages.count - 1].use("keep rule r1", label: "keep")
restored.snapshot.apply(to: &messages)
let ids = Set(restored.snapshot.notificationIDs(in: messages))
assert(ids == [source, local.uuidString])
assert(!ids.contains("unrelated"))
// The server replays its whole journal on every connect: what's already applied wakes nothing, a new read does.
func woke(_ s: DesktopSync) async -> Bool {
    await withTaskGroup(of: Bool.self) { g in
        g.addTask { var it = s.updates.makeAsyncIterator(); return await it.next() != nil }
        g.addTask { try? await Task.sleep(for: .milliseconds(200)); return false }
        let first = await g.next()!
        g.cancelAll()
        return first
    }
}
assert(restored.receive(tap) && restored.receive(read))
let replayWoke = await woke(restored)
assert(!replayWoke)
let next = DesktopSync(key: key)
assert(next.receive(Data(#"{"type":"notifications_read","ids":["newer-wire-id"]}"#.utf8)))
let newWoke = await woke(next)
assert(newWoke)
restored.snapshot.apply(to: &messages)
assert(messages.count == 2 && messages.filter { $0.wireID == op }.count == 1)
// History-first ordering also upserts the same lowercase UUID op.
var history = [Message(id: UUID(uuidString: op)!, from: .me, text: "Chosen", serverID: op)]
restored.snapshot.apply(to: &history)
assert(history.count == 1 && history[0].wireID == op)
// A history row with the tap op merges and clears pending without changing its local id.
messages[0].pending = true
messages[0].failed = true
restored.snapshot.apply(to: &messages)
assert(messages[0].pending == nil && messages[0].failed == nil)
let pending = Message(from: .me, text: "Chosen", pending: true, tap: "choose", tapOf: source)
let retried = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(pending))
let frame = DesktopSync.tapFrame(ActionButton(label: retried.text, data: retried.tap), op: retried.wireID, source: retried.tapOf)
assert(frame["id"] == source && frame["op"] == pending.wireID)
assert(frame["label"] == "Chosen" && frame["data"] == "choose")
assert(!restored.receive(Data(#"{"type":"read","ids":["other"]}"#.utf8)))
// Typed answers dismiss actions without adding a user row, live or after restart/replay.
let dismissedSource = "typed-question"
let dismissedOp = UUID().uuidString
let dismissed = try JSONSerialization.data(withJSONObject: ["type": "button_tapped", "id": dismissedSource, "op": dismissedOp, "data": "", "label": "", "dismissed": true, "ts": "2026-01-01T12:01:00.000Z"])
let question = Message(from: .otto, text: "Question stays", buttons: [ActionButton(label: "Choose", data: "choose")], serverID: dismissedSource, card: Card(blocks: [.stat(.init(value: "42", label: "Kept", delta: nil, tone: nil))], actions: [ActionButton(label: "Choose", data: "choose")]))
assert(sync.receive(dismissed))
for journal in [sync, DesktopSync(key: key)] {
    var rows = [question]
    journal.snapshot.apply(to: &rows)
    assert(rows.count == 2) // The earlier ordinary tap still adds its reply.
    let kept = rows.first { $0.wireID == dismissedSource }!
    assert(kept.text == question.text && kept.card?.blocks == question.card?.blocks)
    assert(kept.buttons.isEmpty && kept.card?.actions?.isEmpty == true)
    assert(!rows.contains { $0.wireID == dismissedOp })
    assert(journal.receive(dismissed))
    journal.snapshot.apply(to: &rows)
    assert(rows.count == 2)
}
// The ordinary tap above has no dismissed field, including in its saved JSON.
assert(restored.snapshot.taps[op]?.dismissed == nil)
// A recorded card's action is one-shot on its own: the card beside it and the message's buttons stay (frames with `card`).
let cardMessage = "recorded-wire-id"
func recordedRow() -> Message {
    Message(from: .otto, text: "noted both", buttons: [ActionButton(label: "Thanks", data: "say thanks")], serverID: cardMessage,
            recorded: [RecordedCard(kind: "memory", id: "n1", title: "Gate code", detail: nil, body: nil, action: .init(label: "Forget it", data: "forget note n1")),
                       RecordedCard(kind: "loop", id: "n2", title: "Ring the dentist", detail: "Open", body: nil, action: .init(label: "Done", data: "close loop n2"))],
            card: Card(blocks: [], actions: [ActionButton(label: "Choose", data: "choose")]))
}
func tapped(_ data: String, _ label: String, card: String?) throws -> Data {
    var f = ["type": "button_tapped", "id": cardMessage, "op": UUID().uuidString, "data": data, "label": label, "ts": "2026-01-01T12:02:00.000Z"]
    f["card"] = card
    return try JSONSerialization.data(withJSONObject: f)
}
let closed = try tapped("close loop n2", "Done", card: "n2")
assert(sync.receive(closed))
for journal in [sync, DesktopSync(key: key)] {   // live, and after a restart
    var rows = [recordedRow()]
    journal.snapshot.apply(to: &rows)
    let row = rows.first { $0.wireID == cardMessage }!
    assert(row.recorded!.map(\.done) == [nil, "Done"])
    assert(row.buttons.count == 1 && row.card?.actions?.count == 1)
    assert(row.recorded!.map(\.outcome) == [nil, "Done"] && row.recorded![1].heading == "Closed loop")
}
// The message's own buttons after that: they go, the memory still has its action.
let thanked = try tapped("say thanks", "Thanks", card: nil)
assert(sync.receive(thanked))
var both = [recordedRow()]
sync.snapshot.apply(to: &both)
let used = both.first { $0.wireID == cardMessage }!
assert(used.buttons.isEmpty && used.card?.actions?.isEmpty == true && used.recorded!.map(\.done) == [nil, "Done"])
// A tap from before cards had their own keys names none: it is the card whose action it was.
var legacy = recordedRow()
legacy.use("forget note n1", label: "Forget it")
assert(legacy.recorded!.map(\.done) == ["Forget it", nil] && legacy.recorded![0].outcome == "Asked to forget")
// History marks a used card, and one that doesn't know yet never unmarks it.
let theirs = try JSONDecoder().decode([RecordedCard].self, from: Data(#"[{"kind":"memory","id":"n1","title":"Gate code"},{"kind":"loop","id":"n2","title":"Ring the dentist","action":{"label":"Done","data":"close loop n2"},"done":"Done"}]"#.utf8))
var healed = recordedRow()
healed.heal(theirs)
assert(healed.recorded!.map(\.done) == [nil, "Done"] && healed.buttons.count == 1)
legacy.heal(theirs)
assert(legacy.recorded!.map(\.done) == ["Forget it", "Done"])
print("desktop sync checks passed")
SWIFT
} > "$T/check.swift"
swift "$T/check.swift"
