#!/bin/bash
# Run the real delivery/reconcile methods, the catch-up and its retries, and the wire decoder without an iOS test host.
# And the write of the thread's file, with what is never in it: a sign-in link.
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
         recorded[recorded.index('struct RecordedCard'):recorded.index('/// Sits inside')], pathlib.Path('Otto/Components.swift').read_text().replace('import Foundation', '')]
parts += ['''
struct DashTrigger: Codable, Hashable {}
struct OTPCode: Codable, Hashable { var code = "" }
struct CallRecord: Codable, Hashable {}
enum KeyboardCode { nonisolated(unsafe) static var cleared: [String] = []; static func clear(_ code: String) { cleared.append(code) } }
struct Card: Codable, Hashable { var actions: [ActionButton]? }
enum ImageStore { static func data(_ id: UUID) -> Data? { nil }; static func save(_ data: Data, for id: UUID) -> Bool { true } }
enum MediaCache { nonisolated(unsafe) static var forgotten: [String] = []; static func forget(_ files: [RemoteFile]) { forgotten += files.map(\.id) } }
enum VoiceStore { static var audio: Data? = Data([1]); static func data(_ id: UUID) -> Data? { audio } }
enum Notifier {
    static let shared = NotifierStub()
    nonisolated(unsafe) static var cleared: [[String]] = []
    static func clear(_ ids: [String], recount: Bool = false) { cleared.append(ids) }
    static func unsentID(_ id: String) -> String { "unsent-" + id }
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
    /// What reached the Mac, in order: a photo once its upload is let through, a text at once.
    var arrived: [String] = []
    var photo: CheckedContinuation<Bool, Never>?
    var texts = false
    func sendPhoto(_ audio: Data, caption: String, id: String, replyTo: String?, shared: Bool) async -> Bool {
        let ok = await withCheckedContinuation { photo = $0 }
        if ok { arrived.append(id) }
        return ok
    }
    func tap(_ button: ActionButton, id: String, source: String?) async -> Bool { false }
    func wallet(_ wallet: [String: String], id: String) async -> Bool { false }
    func send(_ text: String, id: String, replyTo: String?, shared: Bool) async -> Bool { if texts { arrived.append(id) }; return texts }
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
    /// Each change is a save of the whole thread.
    var changes = 0
    var messages: [Message] = [] { didSet { changes += 1 } }
    var foreground = true
    var threadShowing: Bool { foreground }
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
    var inLine: Set<UUID> = []
    var voiceReconcile: Task<Void, Never>?
    var otpDrawer: Message?
    var replyingTo: Message.ID?
    init(_ backend: FakeBackend) { self.backend = backend }
    /// Asked for with nothing changed in the thread: only the sync point moved.
    var saves = 0
    func save() { saves += 1 }
    var cleared: Set<String> = []
    func armTypingTimeout() {}
''']
for name in ['deliver', 'turn', 'deliverVoice', 'retry', 'resendPending', 'markUndelivered', 'catchUp', 'drop', 'takeOut', 'reconcileDesktop', 'applyDesktop', 'heardTyping', 'owe', 'loadOlder', 'dropLooseTaps']:
    parts.append(method(store, name))
# The tick's own line for a catch-up that's due.
parts.append('func tick(live: Bool) {\n' + re.search(r'^            if live, animated, let due = catchUpDue.*$', store, re.M).group(0) + '\n}')
# Optional on the pre-fix revision, so the check demonstrates its missing activity recovery.
if 'func reconcileVoiceDelivery()' in store:
    parts.append(method(store, 'reconcileVoiceDelivery'))
else:
    parts.append('func reconcileVoiceDelivery() {}')
# The thread's file: the write itself, and what is taken off each message of one read back.
for pattern in [r'let disk = ', r'var committed = ']:
    parts.append(re.search(r'^    nonisolated.*' + pattern + r'.*$', store, re.M).group(0))
start = store.index('    nonisolated private static func write(')
parts.append(store[start:store.index('\n    }', start) + len('\n    }')].replace('private static func', 'static func'))
parts.append('func load(_ saved: [Message]) -> [Message] { saved' + re.search(r'PipLeftovers\.clean\(.*name: backend\.name\)(\.map.*)$', store, re.M).group(1) + ' }')
# What the tick does to the thread each second, whatever that is.
each = re.search(r'^            expireVoiceWaits\(\)\n(?:            \w+\(\)\n)*', store, re.M).group(0)
parts += [method(store, name) for name in re.findall(r'(\w+)\(\)', each) if name != 'markUndelivered']
parts.append('func eachSecond() {\n' + each + '}')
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
pathlib.Path(sys.argv[1]).write_text('\n'.join(parts) + '\n')
PY
cat >> "$T/check.swift" <<'SWIFT'
@main struct Check {
    @MainActor static func main() async {
        let decoder = VoiceDecoder()
        for body in [#"{"text":"spoken words"}"#, #"{"text":""}"#] {
            decoder.response = Data(body.utf8)
            let result = await decoder.sendVoice(Data([1]), id: "test-note", replyTo: nil, via: "talk")
            assert(result != nil) // both normal and deduped 2xx responses are delivery
        }
        decoder.response = nil
        let failed = await decoder.sendVoice(Data([1]), id: "test-note", replyTo: nil, via: "talk")
        assert(failed == nil)
        // The real server preserves this exact UUID in /app/history, including its casing.
        let note = Message(from: .me, text: "", isVoice: true, pending: true)
        let payload = try! JSONSerialization.data(withJSONObject: [["dir": "in", "text": "spoken words", "ts": "2026-01-01T12:00:00Z", "id": note.wireID]])
        let rows = await HistoryDecoder(payload).history(background: false, limit: 50, since: nil)
        assert(rows?.count == 1 && rows?[0].wireID == note.wireID)
        let backend = FakeBackend()
        let store = Store(backend)
        store.messages = [note]
        backend.hold = true
        let upload = Task { await store.deliver(note.id) }
        while backend.held == nil { await Task.yield() }
        // A reconnect/retry cannot start a second upload while this one is waiting.
        await store.resendPending()
        store.retry(note.id)
        await Task.yield()
        assert(backend.calls == 1 && store.sending.contains(note.id))
        // Unrelated activity/history must never acknowledge our note.
        backend.rows = [Message(from: .me, text: "other", serverID: "unrelated")]
        await store.status("Working")
        await store.voiceReconcile?.value
        assert(store.messages[0].pending == true)
        // Server thinking + matching history proves receipt BEFORE HTTP completes.
        backend.rows = rows ?? []
        await store.status("Working")
        await store.voiceReconcile?.value
        assert(store.messages[0].pending == nil, "server activity/history left voice note Sending")
        assert(store.messages[0].text == "spoken words")
        backend.held!.resume(returning: nil) // response lost after server acceptance
        await upload.value
        assert(store.messages[0].failed == nil && store.sending.isEmpty)
        // ID-matched read receipts alone are also proof; another id is not.
        store.messages = [note]
        await store.read(["unrelated"])
        assert(store.messages[0].pending == true)
        store.messages[0].failed = true
        await store.read([note.wireID])
        assert(store.messages[0].read == true && store.messages[0].pending == nil && store.messages[0].failed == nil)
        store.messages = [note]
        await store.react(note.wireID, "👍")
        assert(store.messages[0].pending == nil && store.messages[0].reaction == "👍")
        // Yours on Otto's, taken off on another device: it goes, the dots stay, and Otto's on yours isn't touched.
        var draft = Message(from: .otto, text: "draft", serverID: "o1"); draft.reaction = "👍"
        store.messages[0].reaction = "👀"
        store.messages.append(draft); store.ottoTyping = true
        await store.react("o1", ""); await store.react(note.wireID, "")
        assert(store.messages.map(\.reaction) == ["👀", nil] && store.ottoTyping)
        store.ottoTyping = false
        for signal in ["typing", "todos"] {
            store.messages = [note]
            if signal == "typing" { await store.typing(true) }
            else { await store.todos([TodoItem(text: "Working", status: .in_progress)]) }
            await store.voiceReconcile?.value
            assert(store.messages[0].pending == nil && store.messages[0].text == "spoken words")
        }
        // A dedupe's empty transcript must not erase one recovered from history.
        backend.hold = false
        backend.response = ""
        store.messages[0].pending = true
        store.messages[0].text = "spoken words"
        await store.deliver(note.id)
        assert(store.messages[0].text == "spoken words" && store.messages[0].pending == nil)
        // HTTP failure with a committed history row still means delivered.
        store.messages = [note]
        backend.response = nil
        await store.deliver(note.id)
        assert(store.messages[0].pending == nil && store.messages[0].failed == nil)
        // Real failure keeps its audio and stable id for retry, and shows Not delivered.
        backend.rows = []
        store.messages = [note]
        await store.deliver(note.id)
        assert(store.messages[0].pending == true && store.messages[0].failed == true)
        backend.response = "retried words"
        store.retry(note.id)
        while store.messages[0].pending == true { await Task.yield() }
        assert(store.messages[0].failed == nil && store.messages[0].wireID == note.wireID)
        // Missing audio cannot be uploaded or offered as delivered.
        VoiceStore.audio = nil
        store.messages = [note]
        await store.deliver(note.id)
        assert(store.messages[0].failed == true && store.messages[0].pending == nil)
        // A text sent after a photo waits for its upload, and one written while the waiting ones go waits for those.
        backend.texts = true
        let photo = Message(from: .me, text: "", image: Data([1]), pending: true), about = Message(from: .me, text: "what is this?", pending: true)
        store.messages = [photo, about]
        store.inLine = [photo.id, about.id]
        let first = Task { await store.deliver(photo.id) }, second = Task { await store.deliver(about.id) }
        while backend.photo == nil { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(200))
        assert(backend.arrived.isEmpty && store.messages[1].pending == true, "a text overtook the photo it asks about")
        backend.photo!.resume(returning: true); backend.photo = nil
        await first.value; await second.value
        assert(backend.arrived == [photo.wireID, about.wireID] && store.messages.allSatisfy { $0.pending == nil } && store.inLine.isEmpty)
        // One that fails lets go of the ones behind it.
        store.messages = [photo, about]; backend.arrived = []
        let again = Task { await store.resendPending() }
        while backend.photo == nil { await Task.yield() }
        assert(store.inLine == [photo.id, about.id])
        backend.photo!.resume(returning: false); backend.photo = nil
        await again.value
        assert(backend.arrived == [about.wireID] && store.messages[0].pending == true && store.inLine.isEmpty && store.sending.isEmpty)
        // More than the server takes in one frame: never sent, never tried again. JSON makes a quote two characters.
        let long = Message(from: .me, text: String(repeating: "a", count: 70_000), pending: true), quotes = Message(from: .me, text: String(repeating: "\"", count: 40_000), pending: true)
        let fits = Message(from: .me, text: String(repeating: "a", count: 40_000), pending: true)
        store.messages = [long, quotes, fits]; backend.arrived = []
        await store.resendPending()
        assert(backend.arrived == [fits.wireID] && store.messages.map(\.failed) == [true, true, nil] && store.messages.allSatisfy { $0.pending == nil })
        assert(long.tooLong && quotes.tooLong && !fits.tooLong)
        backend.texts = false
        // Otto deleted messages while the phone was away (history's X-Otto-Deleted): they leave the
        // thread through the same removal as the live frame, and a reply to one is marked for its stub.
        let gone = HistoryDecoder(Data("[]".utf8))
        gone.deleted = "d1,d2,never-here"
        backend.rows = await gone.history(background: false, limit: 50, since: nil) ?? []
        assert(backend.rows.map(\.wireID).sorted() == ["d1", "d2", "never-here"])
        let code = Message(from: .otto, text: "code", serverID: "d1")
        let reply = Message(from: .me, text: "thanks", replyTo: "d2")
        store.messages = [code, Message(from: .otto, text: "stale", serverID: "d2"), reply, Message(from: .otto, text: "kept", serverID: "k")]
        store.otpDrawer = code
        store.replyingTo = code.id
        await store.catchUp(notify: false)
        assert(store.messages.map(\.wireID) == [reply.wireID, "k"])
        assert(store.messages[0].replyGone == true && store.otpDrawer == nil && store.replyingTo == nil)
        // The live frame takes the same road; an id that isn't here changes nothing.
        store.drop(["never-here"])
        assert(store.messages.count == 2)
        store.drop(["k"])
        assert(store.messages.map(\.wireID) == [reply.wireID])
        // A voice note of yours from another device: history's `voice` object makes it a voice message
        // with the server's copy of the audio; a row without one stays text, as before.
        let mac = "6F1C2A3B-0000-4000-8000-00000000AAAA"
        let spoken = try! JSONSerialization.data(withJSONObject: [
            ["dir": "in", "text": "call the plumber", "ts": "2026-01-01T12:00:00Z", "id": mac, "voice": ["id": "f1", "name": "note.m4a", "kind": "audio"]],
            ["dir": "in", "text": "typed", "ts": "2026-01-01T12:01:00Z", "id": "typed-1"],
        ])
        let both = await HistoryDecoder(spoken).history(background: false, limit: 50, since: nil) ?? []
        assert(both.count == 2 && both[0].isVoice && both[0].audio?.id == "f1" && both[0].text == "call the plumber" && both[0].wireID == mac)
        assert(!both[1].isVoice && both[1].audio == nil && both[1].text == "typed")
        // A photo of yours from another device comes with its files: they say it, not the words the server puts there for one
        // that had none. Yours stay, and so does the word where there's no file to show (gone from the Mac).
        let shot: [String: Any] = ["id": "p1", "name": "photo 1", "kind": "image"]
        func own(_ text: String, _ rest: [String: Any]) -> [String: Any] { ["dir": "in", "text": text, "ts": "2026-01-01T12:00:00Z", "id": text].merging(rest) { $1 } }
        let shots = try! JSONSerialization.data(withJSONObject: [
            own("(photo)", ["files": [shot]]), own("(2 photos)", ["files": [shot, shot]]), own("the view (photo)", ["files": [shot]]), own("(photo) ", [:]), own("(voice message)", ["voice": shot]),
        ])
        let pictures = await HistoryDecoder(shots).history(background: false, limit: 50, since: nil) ?? []
        assert(pictures.map(\.text) == ["", "", "the view (photo)", "(photo) ", ""] && pictures.map { $0.files?.count ?? 0 } == [1, 2, 1, 0, 0])
        // One kept as the word from before becomes the photo; one sent from here keeps its own copy and its own words.
        var here = Message(from: .me, text: "", serverID: "(2 photos)"); here.photo = true
        store.messages = [Message(from: .me, text: "(photo)", serverID: "(photo)"), here]
        backend.rows = pictures.filter { ["(photo)", "(2 photos)"].contains($0.wireID) }
        await store.catchUp(notify: false)
        assert(store.messages.count == 2 && store.messages[0].files?.first?.id == "p1" && store.messages[0].text.isEmpty && store.messages[1].files == nil)
        store.drop(["(photo)"])
        assert(MediaCache.forgotten == ["p1"], "taken back, its photo leaves the phone too")
        // The live echo frame: same, with and without the object.
        let live = Sink()
        let frames = HistoryDecoder(Data())
        frames.echo(Data(#"{"type":"echo","id":"e1","text":"hi","ts":"2026-01-01T12:00:00Z","voice":{"id":"f2","name":"n.m4a","kind":"audio"}}"#.utf8), live)
        frames.echo(Data(#"{"type":"echo","id":"e2","text":"hi","ts":"2026-01-01T12:00:00Z"}"#.utf8), live)
        assert(live.got.count == 2 && live.got[0].isVoice && live.got[0].audio?.id == "f2" && live.got[0].wireID == "e1")
        assert(!live.got[1].isVoice && live.got[1].audio == nil)
        frames.echo(Data(#"{"type":"echo","id":"e3","text":"(photo)","ts":"2026-01-01T12:00:00Z","files":[{"id":"p1","name":"photo 1","kind":"image"}]}"#.utf8), live)
        assert(live.got[2].from == .me && live.got[2].files?.first?.id == "p1" && live.got[2].text.isEmpty)
        // A note already stored as text (from before the server said so) turns into voice on the merge;
        // a typed one next to it is left alone.
        VoiceStore.audio = nil
        let stale = Message(id: UUID(uuidString: mac)!, from: .me, text: "call the plumber", serverID: mac)
        store.messages = [stale, Message(from: .me, text: "typed", serverID: "typed-1")]
        backend.rows = both
        await store.catchUp(notify: false)
        assert(store.messages.count == 2 && store.messages[0].isVoice && store.messages[0].audio?.id == "f1" && store.messages[0].text == "call the plumber")
        assert(!store.messages[1].isVoice && store.messages[1].audio == nil)
        // A reply in three bubbles that quotes yours: history has all three under one time, written before the
        // first goes out, with the quote on the first and the buttons on the last. The first came in live, stamped
        // when it was sent; a catch-up while the other two still pace out (a voice note's reconcile) puts them
        // under it, so the quote sits over the first bubble and they read in the order written.
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let asked = Message(from: .me, text: "asked", date: t0, serverID: "q1")
        let bubbles = ["one", "two", "three"].enumerated().map { i, text in
            Message(from: .otto, text: text, date: t0.addingTimeInterval(1), buttons: i == 2 ? [ActionButton(label: "OK", data: "ok")] : [],
                    serverID: "b\(i + 1)", replyTo: i == 0 ? "q1" : nil)
        }
        backend.rows = [asked] + bubbles
        // As they came in live, each stamped when it went out.
        let paced = bubbles.enumerated().map { i, m in var m = m; m.date = t0.addingTimeInterval(1.4 + 1.8 * Double(i)); return m }
        // Mid-reply catch-up after one or two came in live, then a reload with only yours, then history alone.
        for start in [[asked, paced[0]], [asked] + paced[0...1], [asked], []] {
            store.messages = start
            await store.catchUp(notify: false)
            assert(store.messages.map(\.wireID) == ["q1", "b1", "b2", "b3"], "quoted reply out of order: \(store.messages.map(\.wireID))")
            assert(store.messages.map(\.replyTo) == [nil, "q1", nil, nil] && store.messages[3].buttons.count == 1)
        }
        // Without the quote, the same.
        backend.rows = [asked] + bubbles.map { var m = $0; m.replyTo = nil; return m }
        for start in [[asked, paced[0]], [asked]] {
            store.messages = start
            await store.catchUp(notify: false)
            assert(store.messages.map(\.wireID) == ["q1", "b1", "b2", "b3"])
        }
        // A quoted reply in one bubble: the quote and its buttons on that one.
        var single = bubbles[0]
        single.buttons = bubbles[2].buttons
        backend.rows = [asked, single]
        for start in [[asked], []] {
            store.messages = start
            await store.catchUp(notify: false)
            assert(store.messages.map(\.wireID) == ["q1", "b1"] && store.messages[1].replyTo == "q1" && store.messages[1].buttons.count == 1)
        }
        // A code that ran out while the phone was away: history's row carries the masked card, and the code goes
        // everywhere it was. While it's still good the row has the code itself, and nothing is taken away.
        func part(_ json: String) -> Component { try! JSONDecoder().decode(Component.self, from: Data(json.utf8)) }
        let goodCode = part(#"{"kind":"code","from":"Shop","code":"482915","expiresAt":"2026-01-01T12:10:00Z"}"#)
        let holding = Message(from: .otto, text: "Shop: ••••••", date: t0, serverID: "c1", component: goodCode, otp: OTPCode(code: "482915"))
        let masked = part(#"{"kind":"masked","from":"Shop"}"#)
        // The last as an edit on its own, for a message older than the page.
        for (row, patch, kept) in [(goodCode, nil, true), (masked, nil, false), (masked, "edit", false)] as [(Component, String?, Bool)] {
            KeyboardCode.cleared = []
            store.messages = [holding]
            store.otpDrawer = holding
            backend.rows = [Message(from: .otto, text: "Shop: ••••••", date: t0, serverID: "c1", component: row, patch: patch)]
            await store.catchUp(notify: false)
            assert(store.messages.count == 1 && store.messages[0].component == row)
            assert((store.messages[0].otp != nil) == kept && KeyboardCode.cleared == (kept ? [] : ["482915"]), "a code that ran out is still held")
            assert((store.otpDrawer != nil) == kept, "the drawer still shows a code that ran out")
        }
        // A sign-in link's row never has its button: the one the live message brought stays.
        let link = part(#"{"kind":"login","from":"Shop","opens":"shop.example","expiresAt":"2026-01-01T12:10:00Z"}"#)
        store.messages = [Message(from: .otto, text: "Shop: login link", date: t0, buttons: [ActionButton(label: "log in", data: nil, url: "https://shop.example/in")], serverID: "l1", component: link)]
        backend.rows = [Message(from: .otto, text: "Shop: login link", date: t0, serverID: "l1", component: link)]
        await store.catchUp(notify: false)
        assert(store.messages[0].buttons.count == 1)
        // That button is the link, and it's only ever in memory. Every case is run and named, so one can't hide another.
        var wrong = 0
        func check(_ what: String, _ ok: Bool) { if !ok { wrong += 1; print("FAIL \(what)") } }
        let logIn = ActionButton(label: "log in", data: nil, url: "https://shop.example/in?token=only-once")
        func signIn(_ id: String, minutes: Double, opens: String = "shop.example") -> Message {
            let ends = ISO8601DateFormatter().string(from: .now.addingTimeInterval(minutes * 60))
            return Message(from: .otto, text: "Shop: login link", buttons: [logIn], serverID: id,
                           component: part(#"{"kind":"login","from":"Shop","opens":"\#(opens)","expiresAt":"\#(ends)"}"#))
        }
        // One whose site the server couldn't name has no card, only its words and the button: a link all the same.
        let good = signIn("good", minutes: 9), past = signIn("past", minutes: -1), bare = signIn("bare", minutes: 9, opens: ""), barePast = signIn("bare past", minutes: -1, opens: "")
        assert(good.component?.kind != nil && bare.component?.kind == nil)
        // Any other message keeps its buttons, one that opens a page too.
        let page = Message(from: .otto, text: "it's out", buttons: [ActionButton(label: "read", data: nil, url: "https://news.example/1")], serverID: "page")

        let file = FileManager.default.temporaryDirectory.appending(path: "thread-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        assert(Store.write([good, bare, page], gen: 1, to: file, cursor: nil))
        let onDisk = try! Data(contentsOf: file), readBack = try! JSONDecoder().decode([Message].self, from: onDisk)
        check("saved: the link is not in the thread's file", !String(decoding: onDisk, as: UTF8.self).contains("only-once"))
        check("saved: the card and every other button are", readBack.map(\.component) == [good.component, bare.component, nil] && readBack[2].buttons.count == 1)
        check("saved: one an older build wrote down goes as the file is read", store.load([good, bare, page]).map(\.buttons.count) == [0, 0, 1])

        store.messages = [past, barePast, good, page]
        store.eachSecond()
        check("ran out: the link goes from memory, with nothing heard from the server", store.messages.map(\.buttons.count) == [0, 0, 1, 1])
        check("ran out: its card stays", store.messages.map(\.component) == [past, barePast, good, page].map(\.component))
        let settled = store.changes
        store.eachSecond()
        check("ran out: once, not a save of the thread every second", store.changes == settled)

        // Otto's own edit says only the new words; one that comes with buttons brings its own.
        var said = good
        said.rewrite(Rewrite(id: "good", text: "that link is no use, ask for another"))
        check("edited: the link goes with its card", said.component == nil && said.buttons.isEmpty)
        said = bare
        said.rewrite(Rewrite(id: "bare", text: "that link is no use, ask for another"))
        check("edited: and with no card to go with", said.buttons.isEmpty)
        said = good
        said.rewrite(Rewrite(id: "good", text: "another link", component: signIn("next", minutes: 5, opens: "other.example").component))
        check("edited: a card for another link doesn't take over this one's", said.buttons.isEmpty)
        said = good
        said.rewrite(Rewrite(id: "good", text: "your link", component: good.component))
        check("edited: the same card keeps it", said.buttons.count == 1)
        said = good
        said.rewrite(Rewrite(id: "good", text: "try this", buttons: [ActionButton(label: "again", data: "again")]))
        check("edited: buttons that come with the edit are the ones there are", said.buttons.map(\.label) == ["again"])
        // The same, from history, for a message older than the page.
        store.messages = [good]
        backend.rows = [Message(from: .otto, text: "that link is no use, ask for another", serverID: "good", patch: "edit")]
        await store.catchUp(notify: false)
        check("edited: while the phone was away, the same", store.messages.count == 1 && store.messages[0].component == nil && store.messages[0].buttons.isEmpty)
        if wrong > 0 { exit(1) }
        await catchUps()
        await rowByRow()
        await scrolledUp()
        await once()
        print("voice delivery checks passed")
    }

    /// Otto's rows `n`, a second apart.
    static func rows(_ n: ClosedRange<Int>) -> [Message] {
        n.map { Message(from: .otto, text: "row \($0)", date: Date(timeIntervalSince1970: 1_800_000_000 + Double($0)), serverID: "r\($0)") }
    }

    /// A catch-up that fails, in whole or in part: what's missing is asked for again, and never marked as read.
    @MainActor static func catchUps() async {
        let backend = FakeBackend()
        let store = Store(backend)
        store.messages = rows(1...1)
        store.syncCursor = rows(1...1)[0].date
        // The newest page came, the longer read behind it didn't: the page goes in, and the sync point stays under the hole.
        backend.answers = [rows(6...8), nil]
        await store.catchUp(notify: false)
        assert(store.messages.map(\.text) == ["row 1", "row 6", "row 7", "row 8"], "the page was thrown away: \(store.messages.map(\.text))")
        assert(store.syncCursor == rows(1...1)[0].date && store.catchUpDue != nil, "a hole marked as synced")
        // Asked again, with no reconnect in between, it fills the hole, once each, and nothing more is owed.
        store.catchUpDue = .now
        backend.answers = [rows(6...8), rows(2...8)]
        backend.asked = []
        store.tick(live: true)
        for _ in 0..<1000 where store.catchUpMisses > 0 { await Task.yield() }
        assert(backend.asked.map(\.limit) == [50, 500] && backend.asked[1].since == rows(1...1)[0].date && store.syncCursor == rows(8...8)[0].date)
        assert(store.messages.map(\.text) == rows(1...8).map(\.text) && store.catchUpDue == nil && store.catchUpMisses == 0)
        // No answer at all: nothing changes, and it's asked for again after 2 s, 5, then every 15.
        for wait in [2.0, 5, 15, 15] {
            backend.answers = [nil]
            await store.catchUp(notify: false)
            assert(abs(store.catchUpDue!.timeIntervalSinceNow - wait) < 1, "asked again in \(store.catchUpDue!.timeIntervalSinceNow) s, not \(wait)")
        }
        assert(store.messages.count == 8 && store.syncCursor == rows(8...8)[0].date)
        // Not before its time, with no socket, or while the launch's own catch-up is still out: it stays owed.
        backend.asked = []
        store.tick(live: true)
        store.catchUpDue = .now
        store.tick(live: false)
        store.animated = false
        store.tick(live: true)
        await Task.yield()
        assert(backend.asked.isEmpty && store.catchUpDue != nil)
        // A connect while a read is out is still owed one once that read is in.
        await store.catchUp(notify: false)
        assert(store.catchUpDue != nil && store.catchUpMisses == 0)
        // A new phone: 500 in one read, and no banner for any of them. After that, what's new has one.
        NotifierStub.posted = []
        let new = Store(FakeBackend())
        new.backend.rows = rows(1...120)
        await new.catchUp(notify: true)
        assert(new.messages.count == 120 && new.backend.asked.map(\.limit) == [500] && NotifierStub.posted.isEmpty)
        new.backend.rows = rows(100...121)
        await new.catchUp(notify: true)
        assert(new.messages.count == 121 && NotifierStub.posted == ["r121"])
        // One the Mac's own push already rang for goes in without a second banner.
        let rang = try! JSONSerialization.data(withJSONObject: [["dir": "out", "text": "rang", "ts": Date.now.addingTimeInterval(60).ISO8601Format(), "id": "r122", "pushed": true],
                                                                ["dir": "out", "text": "not yet", "ts": Date.now.addingTimeInterval(61).ISO8601Format(), "id": "r123"]])
        new.backend.answers = [await HistoryDecoder(rang).history(background: false, limit: 50, since: nil)]
        await new.catchUp(notify: true)
        assert(new.messages.count == 123 && NotifierStub.posted == ["r121", "r123"])
    }

    /// Whatever an update brings, the thread changes once, and not at all when it brings nothing new.
    @MainActor static func once() async {
        let backend = FakeBackend()
        let store = Store(backend)
        let key = "voice-delivery-check-" + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let sync = DesktopSync(key: key)
        backend.desktopSync = sync
        var thread = rows(1...6)
        thread[1].buttons = [ActionButton(label: "OK", data: "ok")]
        store.messages = thread
        store.syncCursor = thread[5].date
        // Edits to three rows, a deletion, two new messages and a button used on the Mac.
        _ = sync.receive(Data(#"{"type":"button_tapped","id":"r2","op":"tap-2","data":"ok","label":"OK","ts":"2027-01-15T08:00:02Z"}"#.utf8))
        _ = sync.receive(Data(#"{"type":"notifications_read","ids":["r1","r2"]}"#.utf8))
        var page = rows(1...8)
        for i in [2, 3, 4] { page[i].text = "row \(i + 1), edited" }
        page[5].patch = "delete"
        backend.rows = page
        Notifier.cleared = []
        store.changes = 0; store.saves = 0
        await store.catchUp(notify: false)
        assert(store.changes == 1 && store.saves == 0, "\(store.changes) changes for one catch-up")
        assert(store.messages.map(\.wireID) == ["r1", "r2", "tap-2", "r3", "r4", "r5", "r7", "r8"], "\(store.messages.map(\.wireID))")
        assert(store.messages[1].buttons.isEmpty && store.messages[3...5].allSatisfy { $0.text.hasSuffix("edited") } && store.syncCursor == page[7].date)
        assert(Set(Notifier.cleared.joined()).isSuperset(of: ["r1", "r2"]))
        // The same again: nothing to change, to save or to ask iOS for.
        Notifier.cleared = []
        await store.catchUp(notify: false)
        store.reconcileDesktop()
        assert(store.changes == 1 && store.saves == 0 && Notifier.cleared.allSatisfy(\.isEmpty))
        // One read since then is the only one asked for.
        _ = sync.receive(Data(#"{"type":"notifications_read","ids":["r9"]}"#.utf8))
        store.reconcileDesktop()
        assert(store.changes == 1 && Notifier.cleared.joined().elementsEqual(["r9"]))
        // A message that came in live is in history with a later time than the sync point: only that is saved.
        store.messages.append(rows(9...9)[0])
        store.changes = 0
        backend.rows = rows(7...9)
        await store.catchUp(notify: false)
        assert(store.changes == 0 && store.saves == 1 && store.syncCursor == rows(9...9)[0].date)
        // An older page, with a button in it that was used long ago.
        store.messages = rows(3...4)
        backend.older = thread
        store.changes = 0
        let went = await store.loadOlder()
        assert(went == true && store.changes == 1 && store.messages.map(\.wireID) == ["r1", "r2", "tap-2", "r3", "r4"])
    }

    /// One row that doesn't read costs only itself, and an attachment that doesn't, only the attachment.
    @MainActor static func rowByRow() async {
        func row(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] {
            var r: [String: Any] = ["dir": "out", "text": "row \(id)", "ts": "2026-01-01T12:00:00Z", "id": id]
            r.merge(more) { $1 }
            return r
        }
        let card = ["kind": "memory", "id": "n1", "title": "Gate code"], file = ["id": "f1", "name": "a.pdf", "kind": "file"]
        let list: [Any] = [row("1", ["recorded": [card], "files": [file]]), row("2", ["recorded": [["kind": "memory"]], "files": [file], "voice": "gone", "buttons": 3]),
                           row("3", ["text": 7]), NSNull(), "row", row("4")]
        let body = try! JSONSerialization.data(withJSONObject: list)
        let got = await HistoryDecoder(body).history(background: false, limit: 50, since: nil) ?? []
        assert(got.map(\.text) == ["row 1", "row 2", "row 4"], "\(got.map(\.text))")
        assert(got[0].recorded?.count == 1 && got[1].recorded == nil && got[1].files?.count == 1 && !got[1].isVoice && got[1].buttons.isEmpty)
        let found = await HistoryDecoder(try! JSONSerialization.data(withJSONObject: ["matches": list])).searchHistory("row")
        assert(found?.count == 3)
        // An answer that isn't a list is still no answer, not an empty thread.
        for wrong in [#"{"error":"busy"}"#, "<html>"] {
            let page = await HistoryDecoder(Data(wrong.utf8)).history(background: false, limit: 50, since: nil)
            assert(page == nil)
        }
        // A live frame, the same.
        let live = Sink()
        HistoryDecoder(Data()).echo(Data(#"{"type":"message","id":"m1","text":"noted","ts":"2026-01-01T12:00:00Z","recorded":[{"kind":"memory"}],"files":[{"id":"f1","name":"a.pdf","kind":"file"}]}"#.utf8), live)
        assert(live.got.count == 1 && live.got[0].text == "noted" && live.got[0].recorded == nil && live.got[0].files?.count == 1)
        // The saved thread: a row with a card this build can't read keeps its words, its time and that it's unsent.
        let kept = Message(from: .me, text: "kept", date: Date(timeIntervalSince1970: 1_800_000_000.123), pending: true, serverID: "k",
                           recorded: [RecordedCard(kind: "memory", id: "n1", title: "Gate code", detail: nil, body: nil, action: nil)])
        var saved = try! JSONSerialization.jsonObject(with: JSONEncoder().encode([kept, kept, kept])) as! [[String: Any]]
        saved[0]["recorded"] = [["kind": "memory"]]
        saved[0]["buttons"] = [["data": "no label"]]
        saved[0]["held"] = "until noon"
        saved[0]["used"] = 3
        saved[1]["from"] = "someone"
        let thread: [Message?] = RowByRow.list(try! JSONSerialization.data(withJSONObject: saved))!
        var bare = kept
        bare.recorded = nil
        assert(thread == [bare, nil, kept], "\(thread)")
        // Both cursors say their zone: without one the Mac reads them as its own time.
        let asks = HistoryDecoder(Data("[]".utf8)), at = Date(timeIntervalSince1970: 1_800_000_000.5)
        _ = await asks.history(background: false, limit: 500, since: at)
        assert(asks.query == [URLQueryItem(name: "since", value: "2027-01-15T08:00:00.500Z")], "\(asks.query)")
        _ = await asks.olderHistory(than: at)
        assert(asks.query.first == URLQueryItem(name: "before", value: "2027-01-15T08:00:00Z"), "\(asks.query)")
    }

    /// The top of the thread: the page before it, once each and in order, without moving the sync point.
    @MainActor static func scrolledUp() async {
        let backend = FakeBackend()
        let store = Store(backend)
        let key = "voice-delivery-check-" + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        backend.desktopSync = DesktopSync(key: key)
        func tapped(_ source: String, _ op: String) {
            _ = backend.desktopSync!.receive(Data(#"{"type":"button_tapped","id":"\#(source)","op":"\#(op)","data":"ok","label":"OK","ts":"2027-01-15T08:00:02Z"}"#.utf8))
        }
        tapped("r2", "tap-2")
        tapped("long-gone", "tap-0")
        tapped("long-gone", "tap-1")
        func loose(_ op: String) -> Message { Message(from: .me, text: "OK", date: .distantPast, serverID: op) }
        // The labels an older build left above the first message go; the same further down, and one tapped here, stay.
        var here = loose("tap-0")
        here.tap = "ok"
        store.messages = [loose("tap-0"), loose("tap-1")] + rows(5...5) + [loose("tap-1")]
        store.dropLooseTaps()
        assert(store.messages.map(\.wireID) == ["r5", "tap-1"])
        store.messages = [here] + rows(5...5)
        store.dropLooseTaps()
        assert(store.messages.count == 2)
        // The thread starts at row 5, stamped as it came in live, a little after history has it.
        store.messages = rows(5...8)
        store.messages[0].date += 0.4
        store.syncCursor = rows(8...8)[0].date
        // Row 4 shares row 5's time (two bubbles of one reply), and row 2 still has the button that was used.
        var page = rows(1...6)
        page[1].buttons = [ActionButton(label: "OK", data: "ok")]
        page[3].date = page[4].date
        backend.older = page
        let went = await store.loadOlder()
        assert(went == true && backend.olderThan! > rows(5...5)[0].date.addingTimeInterval(0.4))
        assert(store.messages.map(\.wireID) == ["r1", "r2", "tap-2", "r3", "r4", "r5", "r6", "r7", "r8"], "\(store.messages.map(\.wireID))")
        assert(store.messages[1].buttons.isEmpty && store.syncCursor == rows(8...8)[0].date)
        // Nothing further back, a Mac that answers with its newest page instead, and no answer: nothing goes in. Only the last is worth asking again.
        for page in [[], rows(3...9), nil] as [[Message]?] {
            backend.older = page
            let went = await store.loadOlder()
            assert((page == nil ? went == nil : went == false) && store.messages.count == 9)
        }
    }
}
SWIFT
swiftc -parse-as-library "$T/check.swift" -o "$T/check"
"$T/check"
