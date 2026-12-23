#!/bin/bash
# Run the real delivery/reconcile methods, the catch-up and its retries, and the wire decoder without an iOS test host.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
python3 - "$T/check.swift" <<'PY'
import pathlib, re, sys

def method(source, name):
    start = re.search(r'^    (?:private )?func ' + name + r'\(', source, re.M).start()
    end = source.index('\n    }', start) + len('\n    }')
    return source[start:end].replace('private func', 'func')

store = pathlib.Path('Otto/OttoApp.swift').read_text()
backend = pathlib.Path('Otto/Backend.swift').read_text()
live = pathlib.Path('Otto/LiveBackend.swift').read_text()
recorded = pathlib.Path('Otto/Recorded.swift').read_text()
parts = ['import Foundation', backend[backend.index('enum Sender:'):backend.index('struct CalEvent:')],
         recorded[recorded.index('struct RecordedCard'):recorded.index('/// Sits inside')]]
parts += ['''
struct DashTrigger: Codable, Hashable {}
struct OTPCode: Codable, Hashable { var code = "" }
struct CallRecord: Codable, Hashable {}
enum KeyboardCode { static func clear(_ code: String) {} }
struct Card: Codable, Hashable { var actions: [ActionButton]? }
enum ImageStore { static func data(_ id: UUID) -> Data? { nil } }
enum VoiceStore { static var audio: Data? = Data([1]); static func data(_ id: UUID) -> Data? { audio } }
enum Notifier {
    static let shared = NotifierStub()
    static func clear(_ ids: [String]) {}
}
struct NotifierStub { nonisolated(unsafe) static var posted: [String] = []; func post(_ message: Message) { Self.posted.append(message.wireID) } }
@MainActor class FakeBackend {
    var rows: [Message] = []
    var response: String? = "transcript"
    var held: CheckedContinuation<String?, Never>?
    var hold = false
    var calls = 0
    var desktopSync: DesktopSync? = nil
    /// The next history reads' answers, in order, nil for one that failed; `rows` once they're used up.
    var answers: [[Message]?] = []
    var asked: [(limit: Int, since: Date?)] = []
    func history(background: Bool, limit: Int, since: Date?) async -> [Message]? {
        asked.append((limit, since))
        return answers.isEmpty ? rows : answers.removeFirst()
    }
    var older: [Message]?
    var olderThan: Date?
    func olderHistory(than date: Date) async -> [Message]? { olderThan = date; return older }
    func sendVoice(_ audio: Data, id: String, replyTo: String?, via: String?) async -> String? {
        calls += 1
        if hold { return await withCheckedContinuation { held = $0 } }
        return response
    }
    func sendPhoto(_ audio: Data, caption: String, id: String, replyTo: String?, shared: Bool) async -> Bool { false }
    func tap(_ button: ActionButton, id: String, source: String?) async -> Bool { false }
    func wallet(_ wallet: [String: String], id: String) async -> Bool { false }
    func send(_ text: String, id: String, replyTo: String?, shared: Bool) async -> Bool { false }
}
@MainActor class MockBackend: FakeBackend {}
@MainActor class LiveBackend: FakeBackend {
    struct Answer {}
    func snap(_ audio: Data, note: String, id: String) async -> Answer? { nil }
    nonisolated static func date(_ s: String?) -> Date? { ISO8601DateFormatter().date(from: s ?? "") }
}
''', pathlib.Path('Otto/DesktopSync.swift').read_text(), '''
@MainActor final class Store {
    let backend: FakeBackend
    var messages: [Message] = []
    var foreground = true
    var animated = true
    var catchUpDue: Date?
    var catchUpMisses = 0
    var loadingOlder = false
    var ottoTyping = false
    var ottoStatus: String?
    var ottoShort: String?
    var ottoComposing = false
    var typingOffHeld = false
    var typingOffLater: Task<Void, Never>?
    var serverTyping = false
    var ottoTodos: [TodoItem] = []
    var syncCursor: Date?
    var sending: Set<UUID> = []
    var voiceReconcile: Task<Void, Never>?
    var otpDrawer: Message?
    var replyingTo: Message.ID?
    init(_ backend: FakeBackend) { self.backend = backend }
    func save() {}
    func armTypingTimeout() {}
''']
for name in ['deliver', 'deliverVoice', 'retry', 'resendPending', 'markUndelivered', 'catchUp', 'drop', 'reconcileDesktop', 'heardTyping', 'owe', 'loadOlder', 'dropLooseTaps']:
    parts.append(method(store, name))
# The tick's own line for a catch-up that's due.
parts.append('func tick(live: Bool) {\n' + re.search(r'^            if live, animated, let due = catchUpDue.*$', store, re.M).group(0) + '\n}')
# Optional on the pre-fix revision, so the check demonstrates its missing activity recovery.
if 'func reconcileVoiceDelivery()' in store:
    parts.append(method(store, 'reconcileVoiceDelivery'))
else:
    parts.append('func reconcileVoiceDelivery() {}')
# Exercise the exact read-stream handler rather than a reimplementation.
start = store.index('            for await ids in backend.reads {')
end = store.index('\n        }', start)
parts.append('func read(_ ids: [String]) async {\n' + store[start:end].replace('for await ids in backend.reads', 'for ids in [ids]') + '\n}')
for stream, signature, loop in [
    ('statuses', 'status(_ text: String, _ short: String? = nil)', '(text, short) in [(text, short)]'),
    ('todoLists', 'todos(_ items: [TodoItem])', 'items in [items]'),
    ('typing', 'typing(_ on: Bool)', 'on in [on]'),
    ('reactions', 'react(_ id: String, _ emoji: String)', '(id, emoji) in [(id, emoji)]'),
]:
    start = re.search(r'            for await .* in backend\.' + stream + r' \{', store).start()
    end = store.index('\n        }', start)
    body = re.sub(r'for await .* in backend\.' + stream, 'for ' + loop, store[start:end], count=1)
    parts.append('func ' + signature + ' async {\n' + body + '\n}')
parts.append('}')
# Decode history with the production mapper/types, feeding it fake HTTP rows.
wire_start = live.index('    private struct WireButton:')
wire_end = live.index('    private struct WireBrief:')
parts += ['''
final class HistoryDecoder {
    let payload: Data
    var deleted: String?
    var query: [URLQueryItem] = []
    init(_ payload: Data) { self.payload = payload }
    func fetch(_ path: String, background: Bool = false, query: [URLQueryItem]) async -> (Data, HTTPURLResponse)? {
        self.query = query
        return (payload, HTTPURLResponse(url: URL(string: "http://otto.invalid")!, statusCode: 200, httpVersion: nil, headerFields: deleted.map { ["X-Otto-Deleted": $0] })!)
    }
    static func date(_ s: String?) -> Date? { LiveBackend.date(s) }
    static func terminal(_ text: String, ts: String) -> Message { Message(from: .terminal, text: text) }
''', live[wire_start:wire_end], method(live, 'history'), method(live, 'olderHistory'), method(live, 'searchHistory')]
# The row mapper history runs on each row.
mapper = live.index('    private static func message(_ r: WireHistory)')
parts.append(live[mapper:live.index('\n    }', mapper) + len('\n    }')])
# The live echo and message frames' branches, exactly as handle() runs them.
frame = re.search(r'^        guard let f: WireMessage = .*$', live, re.M).group(0)
message_start = live.index('        guard f.type == "message"')
message_end = live.index('\n    }', message_start)
echo_start = live.index('        if f.type == "echo"')
echo_end = live.index('\n        }', echo_start) + len('\n        }')
parts += ['    func echo(_ data: Data, _ out: Sink) {\n' + '\n'.join([frame, live[echo_start:echo_end], live[message_start:message_end]]) + '\n    }', '}',
          'final class Sink { var got: [Message] = []; func yield(_ m: Message) { got.append(m) } }']
parts += ['class VoiceDecoder { var response: Data?; func post(_ path: String, _ body: Data, query: [URLQueryItem]) async -> Data? { response }', method(live, 'sendVoice'), '}']
chat = pathlib.Path('Otto/ChatView.swift').read_text()
win = re.search(r'    private func windowStart\(_ messages.*?\n    \}', chat, re.S).group(0).replace('private ', '')
on = re.search(r'            if windowTop\.flatMap\(\{ id in store\.messages.*?\n            \}', chat, re.S).group(0)
parts.append('@MainActor final class Win { let store: Store; var windowTop: Message.ID?; static let page = 60; init(_ s: Store) { store = s }\n' + win + '\n    func counted() {\n' + on + '\n    }\n    var laidOut: Int { store.messages.count - windowStart(store.messages) } }')
pathlib.Path(sys.argv[1]).write_text('\n'.join(parts) + '\n')
PY
cat >> "$T/check.swift" <<'SWIFT'
@main struct Check {
    static func rows(_ n: ClosedRange<Int>) -> [Message] {
        n.map { Message(from: .otto, text: "row \($0)", date: Date(timeIntervalSince1970: 1_800_000_000 + Double($0)), serverID: "r\($0)") }
    }
    @MainActor final class Mac: FakeBackend {
        var all: [Message] = []
        override func history(background: Bool, limit: Int, since: Date?) async -> [Message]? {
            asked.append((limit, since))
            return since.map { s in all.filter { $0.date > s } } ?? Array(all.suffix(limit))
        }
    }
    @MainActor static func main() async {
        // 1. half an emoji in a field
        func body(_ field: String) -> Data {
            Data(#"[{"dir":"out","id":"a","text":"one","ts":"2026-01-01T12:00:00Z"},{"dir":"out","id":"b","text":"two","ts":"2026-01-01T12:00:01Z",\#(field)},{"dir":"out","id":"c","text":"three","ts":"2026-01-01T12:00:02Z"}]"#.utf8)
        }
        for (name, field) in [("whole emoji in why", #""why":"abc\ud83d\ude00…""#), ("half emoji in why", #""why":"abc\ud83d…""#), ("half emoji then quote", #""why":"abc\ud83d""#),
                              ("half emoji in recorded body", #""recorded":[{"kind":"memory","id":"n","title":"t","detail":"d","body":"abc\ud83d"}]"#),
                              ("half emoji in steps, which the app skips", #""steps":[{"label":"abc\ud83d"}]"#), ("text wrong type", #""text2":1,"why":5"#)] {
            let d = body(field)
            let got = await HistoryDecoder(d).history(background: false, limit: 50, since: nil)
            var err = "ok"
            do { _ = try JSONSerialization.jsonObject(with: d) } catch { err = "\(error)" }
            print("BREAK history, \(name): \(got.map { "\($0.map(\.text))" } ?? "nil, the whole page") | JSONSerialization: \(err.prefix(160))")
        }
        let live = Sink()
        HistoryDecoder(Data()).echo(Data(#"{"type":"message","id":"m1","text":"noted","ts":"2026-01-01T12:00:00Z","why":"abc\ud83d…"}"#.utf8), live)
        print("BREAK live frame, half emoji in why: \(live.got.map(\.text))")
        // 2. a saved row that didn't read, so no sync point, and 700 missed
        let mac = Mac(); mac.all = rows(1...703)
        let store = Store(mac)
        UserDefaults.standard.removeObject(forKey: "otto.syncedThrough")
        store.messages = rows(1...3).filter { $0.wireID != "r2" }
        await store.catchUp(notify: false)
        let have = Set(store.messages.map(\.wireID)), missing = (1...703).filter { !have.contains("r\($0)") }
        print("BREAK row lost from the saved thread: asked \(mac.asked.map { "\($0.limit)/\($0.since == nil ? "nil" : "since")" }), missing \(missing.count): \(missing.first ?? 0)...\(missing.last ?? 0), owed \(store.catchUpDue != nil), cursor at newest \(store.syncCursor == rows(703...703)[0].date)")
        mac.older = []
        _ = await store.loadOlder()
        print("BREAK loadOlder asks before the first row: \(mac.olderThan! < rows(3...3)[0].date)")
        let kept = Store(mac)
        kept.messages = rows(1...3).filter { $0.wireID != "r2" }; kept.syncCursor = rows(3...3)[0].date
        await kept.catchUp(notify: false)
        print("BREAK same with the sync point kept: \(kept.messages.count) of 703")
        // 3. a message written before the first history lands
        let fresh = Store(mac), win = Win(fresh)
        win.counted()
        fresh.messages.append(Message(from: .me, text: "hi", date: Date(timeIntervalSince1970: 1_900_000_000), pending: true)); win.counted()
        await fresh.catchUp(notify: false); win.counted()
        print("BREAK written while loading: holds \(fresh.messages.count), laid out \(win.laidOut)")
        let quiet = Store(mac), win2 = Win(quiet)
        win2.counted(); await quiet.catchUp(notify: false); win2.counted()
        print("BREAK nothing written: holds \(quiet.messages.count), laid out \(win2.laidOut)")
    }
}
SWIFT
swiftc -parse-as-library "$T/check.swift" -o "$T/check"
"$T/check"
