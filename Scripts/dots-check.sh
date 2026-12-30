#!/bin/bash
# The typing dots over a run of Otto's bubbles: they come up once, stay while each bubble goes in above them, and end
# with the last. Runs the store's own methods, live loop and stream handlers (Otto/OttoApp.swift) as a plain script,
# against the server's frames in the orders it sends them; no simulator.
# Runs in real time, with about 0.2 s to spare where the span goes off and on: run it again if the Mac was very busy.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
python3 - "$T/check.swift" <<'PY'
import pathlib, re, sys

store = pathlib.Path('Otto/OttoApp.swift').read_text()
backend = pathlib.Path('Otto/Backend.swift').read_text()
recorded = pathlib.Path('Otto/Recorded.swift').read_text()

def method(name):
    start = re.search(r'^    (?:private )?func ' + name + r'\(', store, re.M).start()
    return store[start:store.index('\n    }', start) + len('\n    }')]

def line(pattern):
    return re.search(r'^    .*' + pattern + r'.*$', store, re.M).group(0)

parts = ['import Foundation', backend[backend.index('enum Sender:'):backend.index('struct CalEvent:')],
         recorded[recorded.index('struct RecordedCard'):recorded.index('/// Sits inside')], pathlib.Path('Otto/Components.swift').read_text().replace('import Foundation', ''), '''
enum LiveBackend { static func date(_ s: String?) -> Date? { s.flatMap { try? Date($0, strategy: .iso8601) } } }
struct DashTrigger: Codable, Hashable {}
struct OTPCode: Codable, Hashable { var code = "" }
struct CallRecord: Codable, Hashable {}
struct Card: Codable, Hashable { var actions: [ActionButton]? }
enum ImageStore { static func data(_ id: UUID) -> Data? { nil } }
enum KeyboardCode { static func clear(_ code: String) {} }
struct Notifier { static let shared = Notifier(); func post(_ m: Message) {} }
struct Read { var read: Set<String> = [] }
struct Sync { var snapshot = Read() }
@MainActor final class Backend {
    let (incoming, say) = AsyncStream<Message>.makeStream()
    let (edits, edit) = AsyncStream<Rewrite>.makeStream()
    let (deletes, delete) = AsyncStream<String>.makeStream()
    let (voices, voice) = AsyncStream<(String, RemoteFile?)>.makeStream()
    var desktopSync: Sync?
}
@MainActor final class Store {
    let backend = Backend()
    /// What showed, in order: "dots", each message by its words, "no dots", "typing off".
    var seen: [String] = []
    var messages: [Message] = []
    var ottoComposing = false { didSet { if ottoComposing != oldValue { seen.append(ottoComposing ? "dots" : "no dots") } } }
    var ottoTyping = false { didSet { if oldValue, !ottoTyping { seen.append("typing off") } } }
    var threadShowing: Bool { foreground }
    var foreground = true, animated = true, serverTyping = false, typingOffHeld = false, serverComposing = false
    var dotsSince = ContinuousClock.now
    var dotsLater: Task<Void, Never>?, typingOffLater: Task<Void, Never>?
    var heldBack: Message?, otpDrawer: Message?
    var behind: [Message] = []
    var inLine: Set<UUID> = []
    func add(_ m: Message) { messages.append(m); seen.append(m.text) }
    func drop(_ ids: [String]) { messages.removeAll { ids.contains($0.wireID) } }
    func offerToKeyboard(_ otp: OTPCode, sent: Date) {}
    func takeReply() -> String? { nil }
    func deliver(_ id: UUID) async {}
    func reconcileVoiceDelivery() {}
    func armTypingTimeout() {}
''']
parts += [line('static let dotsMinimum'), line('static let dotsSettle'), line('private var moreComing')]
parts += [method(n) for n in ['takesDots', 'heardComposing', 'retireDots', 'doneComposing', 'heardTyping', 'landIncoming', 'send']]
# The streams' own handlers, which reach a message still waiting its turn.
for stream in ['edits', 'deletes', 'voices']:
    start = re.search(r'^            for await .* in backend\.' + stream + r' \{', store, re.M).start()
    parts.append('func ' + stream + '() async {\n' + store[start:store.index('\n        }', start)] + '\n}')
parts.append('}')
pathlib.Path(sys.argv[1]).write_text('\n'.join(parts) + '\n')
PY
cat >> "$T/check.swift" <<'SWIFT'
extension Store {
    func start() {
        Task { await landIncoming() }
        Task { await edits() }
        Task { await deletes() }
        Task { await voices() }
    }
    func otto(_ text: String) { backend.say.yield(Message(from: .otto, text: text, serverID: text)) }
}
@MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

@main struct Check {
    @MainActor static var failed = 0
    /// Plays one order of frames into a store of its own; `rest`: long enough for the last bubble and the dots to go.
    @MainActor static func run(_ what: String, _ want: [String], rest: Double = 1.8, _ play: @MainActor (Store) async -> Void) async {
        let s = Store()
        s.start()
        await wait(0.05)
        await play(s)
        await wait(rest)
        if s.seen != want { failed += 1; print("FAIL \(what): \(s.seen), want \(want)") }
    }

    @MainActor static func main() async {
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await run("one bubble takes the dots' place", ["dots", "a", "no dots"]) { s in
                s.heardComposing(true); s.otto("a"); s.heardComposing(false)
            } }
            g.addTask { await run("paced out by the server", ["dots", "a", "b", "c", "no dots"]) { s in
                s.heardComposing(true); s.otto("a"); await wait(1)
                s.heardComposing(true); s.otto("b"); await wait(1)
                s.otto("c"); s.heardComposing(false)
            } }
            g.addTask { await run("all at once", ["dots", "a", "b", "c", "no dots"], rest: 3) { s in
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.otto("c"); s.heardComposing(false)
            } }
            g.addTask { await run("two messages, the span off and straight back on", ["dots", "a", "b", "no dots"], rest: 2.4) { s in
                s.heardComposing(true); s.otto("a"); s.heardComposing(false)
                await wait(0.15)
                s.heardComposing(true); s.otto("b"); s.heardComposing(false)
            } }
            g.addTask { await run("the same, the dots long up", ["dots", "a", "b", "no dots"], rest: 2.4) { s in
                s.heardComposing(true); await wait(1.2)
                s.otto("a"); s.heardComposing(false)
                await wait(0.15)
                s.heardComposing(true); await wait(0.6)
                s.otto("b"); s.heardComposing(false)
            } }
            g.addTask { await run("nothing sent, the span off and straight back on", ["dots", "a", "no dots"], rest: 2.4) { s in
                s.heardComposing(true); await wait(1); s.heardComposing(false)
                await wait(0.15)
                s.heardComposing(true); s.otto("a"); s.heardComposing(false)
            } }
            g.addTask { await run("the call failed", ["dots", "no dots"]) { s in s.heardComposing(true); s.heardComposing(false) } }
            g.addTask { await run("the span closes with nothing after the first", ["dots", "a", "no dots"]) { s in
                s.heardComposing(true); s.otto("a"); await wait(1.2); s.heardComposing(false)
            } }
            g.addTask { await run("the next one deleted while it waits", ["dots", "a", "no dots"]) { s in
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false)
                await wait(0.2); s.backend.delete.yield("b")
            } }
            g.addTask { await run("the last one deleted while the dots hold it", ["dots", "a", "no dots"]) { s in
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false)
                await wait(1); s.backend.delete.yield("b")
            } }
            g.addTask { await run("the next one brought by history first", ["dots", "a", "no dots"]) { s in
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false)
                await wait(1); s.messages.append(Message(from: .otto, text: "b", serverID: "b"))
            } }
            g.addTask { await run("a sign-in link history brought first gets its button from the live copy", []) { s in
                let link = Component(["kind": .string("login"), "from": .string("Shop"), "opens": .string("shop.example"), "expiresAt": .string("2026-01-01T12:10:00Z")])
                s.messages = [Message(from: .otto, text: "l", serverID: "l", component: link), Message(from: .otto, text: "t", serverID: "t")]
                s.backend.say.yield(Message(from: .otto, text: "l", buttons: [ActionButton(label: "log in", data: nil, url: "https://shop.example/in")], serverID: "l", component: link))
                s.backend.say.yield(Message(from: .otto, text: "t", buttons: [ActionButton(label: "Yes", data: "yes")], serverID: "t"))
                await wait(0.2)
                if s.messages.map(\.buttons.count) != [1, 0] { failed += 1; print("FAIL the link's button comes with the live copy, and one already used doesn't come back: \(s.messages.map(\.buttons.count))") }
            } }
            g.addTask { await run("a live copy whose card has moved on takes a sign-in link's button with the old one", []) { s in
                let link = Component(["kind": .string("login"), "from": .string("Shop"), "opens": .string("shop.example"), "expiresAt": .string("2026-01-01T12:10:00Z")])
                s.messages = [Message(from: .otto, text: "l", buttons: [ActionButton(label: "log in", data: nil, url: "https://shop.example/in")], serverID: "l", component: link)]
                s.backend.say.yield(Message(from: .otto, text: "l", serverID: "l", component: Component(["kind": .string("done"), "what": .string("Signed in")])))
                await wait(0.2)
                if !s.messages[0].buttons.isEmpty { failed += 1; print("FAIL the link's button is still under a card that isn't its own") }
            } }
            g.addTask { await run("you send while the first is held", ["dots", "a", "b", "no dots"], rest: 2.4) { s in
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false)
                await wait(0.2); s.send("mine")
                assert(s.messages.map(\.text) == ["a", "mine"] && s.ottoComposing, "the held one lands before yours, the dots stay")
            } }
            g.addTask { await run("edited and voiced while it waits", ["dots", "a", "b, as edited", "no dots"], rest: 2.4) { s in
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false)
                await wait(0.2)
                s.backend.edit.yield(Rewrite(id: "b", text: "b, as edited"))
                s.backend.voice.yield(("b", RemoteFile(id: "v", name: "b.m4a", kind: "audio")))
                await wait(1.8)
                assert(s.messages.last?.isVoice == true && s.messages.last?.audio?.id == "v", "the voice reached it")
            } }
            g.addTask { await run("typing off waits for the last", ["dots", "a", "b", "no dots", "typing off"], rest: 2.8) { s in
                s.heardTyping(true)
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false); s.heardTyping(false)
            } }
            g.addTask { await run("in the background nothing waits", ["dots", "a", "b", "no dots"]) { s in
                s.foreground = false
                s.heardComposing(true); s.otto("a"); s.otto("b"); s.heardComposing(false)
                await wait(0.2)
                assert(s.messages.count == 2, "both in at once")
            } }
            g.addTask { await run("an older server, no span", ["a", "b"]) { s in s.otto("a"); s.otto("b") } }
        }
        if failed > 0 { exit(1) }
        print("dots checks passed")
    }
}
SWIFT
nice -n 19 swiftc -parse-as-library "$T/check.swift" -o "$T/check"
"$T/check"
