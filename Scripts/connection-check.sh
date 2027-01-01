#!/bin/bash
# The connection to the Mac: a slow answer never costs one that works, a dead one goes, the first try after a drop is at
# once and none after it is a tight loop, a drop shows once it has lasted, and the Mac is told why. First the decisions
# (Otto/Connection.swift), then the app's own socket loop (run and probe, from Otto/LiveBackend.swift) against a stand-in
# for the system's socket. In real time, every case at once: about 40 s. On a Mac or on Linux, no simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
python3 - "$T/check.swift" <<'PY'
import pathlib, re, sys

live = pathlib.Path('Otto/LiveBackend.swift').read_text()

def method(name):
    start = re.search(r'^    (?:private )?func ' + name + r'\(', live, re.M).start()
    return live[start:live.index('\n    }', start) + len('\n    }')]

link = live[live.index('    /// One connection, from its first try to its end.'):live.index("    /// The phone's network, for the whole app")]
parts = ['import Foundation\n#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif',
         pathlib.Path('Otto/Connection.swift').read_text().replace('import Foundation\n', ''), '''
enum Pairing {
    static let refusalsToForget = 3, forgotten = Notification.Name("forgotten")
    static func refused(status: Int?, close: Int) -> Bool { status == 401 || status == 403 || close == 4401 || close == 4403 }
    static func forget(token: String) -> Bool { false }
}
enum PeopleSearch { static func clear() {} }
@MainActor enum UIApplication { enum State { case active, background }; struct App { var applicationState = State.active }; static let shared = App() }
struct Out<T> { func yield(_ x: T) {} }
enum Own { case connected, lost }
struct Sync { func since(pairing: String) -> Int { 0 } }
final class LiveBackend: @unchecked Sendable {
    let base: URL, token = "t", desktopSync: Sync? = nil, lock = NSLock()
    var pair: (base: URL, token: String) { (base, token) }
    let browserOut = Out<Int?>(), ownOut = Out<Own>(), composingOn = Out<Bool>(), ringOut = Out<Int?>(), pinsOut = Out<[Int]>()
    var ring: Int?, wsSession = URLSession(configuration: .default), live = false, connects = 0, isAway = false, drop: String?, drops = DropLog(), link: Link?
    var acksOn: Bool?, acked: Set<String> = [], appAlerts: Set<String> = [], canStopTurn = false, hearsWords = false
    init(_ name: String) { base = URL(string: "http://" + name)! }
    /// The phone's network, as the test says it is.
    nonisolated(unsafe) static var paths: [String: LinkPath] = [:]
    static let pathLock = NSLock()
    func path() -> LinkPath { Self.pathLock.withLock { Self.paths[base.host!] ?? LinkPath(ways: ["none0"], kind: "wifi") } }   // a name no machine has, so it can be gone
    func dropJobs() {}
    func flush(_ t: URLSessionWebSocketTask) async {}
    func handle(_ m: URLSessionWebSocketTask.Message) {}
    @discardableResult func talkSend(_ f: [String: Any]) -> Bool { true }
    /// What the Mac answers a health report with, and what it was sent.
    var takes = true, told: [[String: Any]] = []
    func post(_ path: String, _ body: Data) async -> Data? {
        told.append((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
        return takes ? Data() : nil
    }
''', link, *[method(n) for n in ['run', 'check', 'letGo', 'lookAtPath', 'postHealth']]]
# probe(), and the one it hands on to.
start = live.index('    func probe() async {')
parts += [live[start:live.index('\n    }\n', start) + len('\n    }')], '}']
own = '\n'.join(parts).replace('private func', 'func').replace('private final class', 'final class').replace('Self.path()', 'self.path()')
pathlib.Path(sys.argv[1]).write_text(own + '\n')
PY
cat >> "$T/check.swift" <<'SWIFT'
/// The far end of one connection, and how slow it is: when it takes the connection, when the first pong and the later ones
/// come (nil: never), a frame every `chat` seconds, whether a later ping finds it broken before the receive does, and when it closes.
struct Far { var upgrade = 0.0, status = 101, first: Double? = 0, pong: Double? = 0, chat: Double? = nil, breaks = false, closes: (after: Double, code: Int)? = nil }

/// As much of the system's socket as the app's code touches. A cancel ends the receive, as the system's does.
final class URLSessionWebSocketTask: @unchecked Sendable {
    enum Message { case string(String), data(Data) }
    struct CloseCode: Equatable { let rawValue: Int; static let invalid = CloseCode(rawValue: 0), goingAway = CloseCode(rawValue: 1001) }
    let far: Far, lock = NSLock(), began = Date()
    private var open: Date?, ended: Date?, pings = 0, code = CloseCode.invalid, over: (any Error)?
    private let (stream, out) = AsyncThrowingStream<Message, any Error>.makeStream()
    private lazy var frames = stream.makeAsyncIterator()
    init(_ far: Far) { self.far = far }
    var closeCode: CloseCode { lock.withLock { code } }
    var response: URLResponse? { lock.withLock { open } == nil ? nil : HTTPURLResponse(url: URL(string: "http://otto.invalid")!, statusCode: far.status, httpVersion: nil, headerFields: nil) }
    var asked: Int { lock.withLock { pings } }
    /// When it ended, how long the Mac had it by then, and with what code.
    var end: (at: Date, up: Double, code: Int)? { lock.withLock { ended.map { ($0, $0.timeIntervalSince(open ?? $0), code.rawValue) } } }
    private func after(_ s: Double, _ f: @escaping @Sendable () -> Void) { DispatchQueue.global().asyncAfter(deadline: .now() + s, execute: f) }
    func resume() {
        after(far.upgrade) { [self] in
            lock.withLock { open = .now }
            if far.status != 101 { return finish(URLError(.badServerResponse)) }
            if let c = far.closes { after(c.after) { self.finish(URLError(.networkConnectionLost), CloseCode(rawValue: c.code)) } }
            if far.chat != nil { chatter() }
        }
    }
    private func chatter() { after(far.chat!) { [self] in if end == nil { out.yield(.string("{}")); chatter() } } }
    func receive() async throws -> Message { guard let m = try await frames.next() else { throw URLError(.cancelled) }; return m }
    func sendPing(pongReceiveHandler done: @escaping @Sendable ((any Error)?) -> Void) {
        let (n, e) = lock.withLock { pings += 1; return (pings, over) }
        if let e { return done(e) }
        if far.breaks, n > 1 { return done(URLError(.networkConnectionLost)) }
        guard let late = n == 1 ? far.first : far.pong else { return }
        after(max(0, far.upgrade - Date.now.timeIntervalSince(began)) + late) { [self] in done(lock.withLock { over }) }
    }
    func cancel(with code: CloseCode, reason: Data?) { finish(URLError(.cancelled), code) }
    private func finish(_ e: any Error, _ c: CloseCode = .invalid) {
        guard lock.withLock({ if over != nil { return false }; over = e; code = c; ended = .now; return true }) else { return }
        out.finish(throwing: e)
    }
}
struct URLSessionConfiguration { static let `default` = URLSessionConfiguration() }
final class URLSession: Sendable {
    init(configuration: URLSessionConfiguration) {}
    func webSocketTask(with r: URLRequest) -> URLSessionWebSocketTask { Mac.all[r.url!.host!]!.take() }
    func invalidateAndCancel() {}
}
/// Hands out the connections a case lays out, in order; the last one again for every one after it.
final class Mac: @unchecked Sendable {
    nonisolated(unsafe) static var all: [String: Mac] = [:]
    let fars: [Far], lock = NSLock()
    private var made: [URLSessionWebSocketTask] = []
    init(_ fars: [Far]) { self.fars = fars }
    func take() -> URLSessionWebSocketTask { lock.withLock { let t = URLSessionWebSocketTask(fars[min(made.count, fars.count - 1)]); made.append(t); return t } }
    var links: [URLSessionWebSocketTask] { lock.withLock { made } }
    /// Seconds from the end of each connection to the next try.
    var gaps: [Double] { zip(links, links.dropFirst()).map { a, b in a.end.map { b.began.timeIntervalSince($0.at) } ?? -1 } }
}

nonisolated(unsafe) var failed = 0
let tally = NSLock()
func check(_ ok: Bool, _ what: String) { if !ok { tally.withLock { failed += 1 }; print("FAIL", what) } }
func near(_ a: Double?, _ b: Double, _ by: Double = 0.6) -> Bool { a.map { abs($0 - b) <= by } ?? false }
func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

struct Case { let name: String, fars: [Far], act: @Sendable (LiveBackend, Mac) async -> Void }
let cases: [Case] = [
    // A pong 3 s late, asked on the way back from the background: it works, so it stays.
    Case(name: "slow", fars: [Far(pong: 3)]) { b, m in
        await wait(2); await b.probe(); await wait(1)
        check(m.links.count == 1 && m.links[0].end == nil, "a pong that's 3 s late costs the connection: \(m.links.count)")
        check(m.links[0].asked == 3, "asked twice: \(m.links[0].asked - 1)")
    },
    // No pong at all, but frames keep coming: alive, and known at the first of them.
    Case(name: "chatty", fars: [Far(pong: nil, chat: 0.7)]) { b, m in
        await wait(2); let t = Date(); await b.probe()
        check(Date().timeIntervalSince(t) < 1.5 && m.links.count == 1 && m.links[0].end == nil, "a frame since the ping counts as alive")
    },
    // Three asks within a second are one, and all three hear the answer.
    Case(name: "together", fars: [Far(pong: 1.5)]) { b, m in
        await wait(1)
        await withTaskGroup(of: Void.self) { g in for i in 0..<3 { g.addTask { await wait(Double(i) * 0.4); await b.probe() } } }
        check(m.links[0].asked == 2, "never two at a time: \(m.links[0].asked - 1) pings")
        check(m.links[0].end == nil, "and it stays")
    },
    // Really dead: let go after both asks, the next try at once, and the Mac is told.
    Case(name: "dead", fars: [Far(pong: nil), Far()]) { b, m in
        await wait(1); await b.probe(); await wait(1)
        check(near(m.links[0].end?.up, 11, 1.2) && m.links[0].end?.code == 1001, "a dead one goes after 2 and 8 s: \(String(describing: m.links[0].end))")
        check(m.links.count == 2 && near(m.gaps[0], 0, 0.3), "and the next try is at once: \(m.gaps)")
        let d = b.lock.withLock { b.drops.kept }
        check(d.count == 1 && d[0].why == .front && near(d[0].up, 11, 1.2) && d[0].net == "wifi" && d[0].front && d[0].code == nil, "why it went: \(d)")
        // Kept until a report gets there, sent once, and no such field with nothing to say.
        b.takes = false; await b.postHealth(["reason": "connect"])
        b.takes = true; await b.postHealth(["reason": "connect"]); await b.postHealth(["reason": "refresh"])
        let sent = b.told.map { ($0["drops"] as? [[String: Any]])?.map { $0["why"] as? String ?? "" } }
        check(sent == [["front"], ["front"], nil] && b.told.allSatisfy { $0["reason"] != nil }, "sent until taken: \(sent)")
    },
    // The ping finds it broken before the receive does: gone at once, and that's not told as the Mac's close.
    Case(name: "broken", fars: [Far(breaks: true), Far()]) { b, m in
        await wait(1); await b.probe(); await wait(1)
        check(near(m.links[0].end?.up, 1) && m.links.count == 2 && b.lock.withLock { b.drops.kept }.map(\.why) == [.lost], "broken: \(b.drops.kept)")
    },
    // The keep-alive's one late answer (12 s, past its 10) isn't the end of it either.
    Case(name: "keepalive", fars: [Far(pong: 12)]) { b, m in
        await wait(35); check(m.links.count == 1 && m.links[0].end == nil && m.links[0].asked >= 3, "the keep-alive asks twice")
    },
    Case(name: "keepalive-dead", fars: [Far(pong: nil), Far()]) { b, m in
        await wait(40)
        check(near(m.links[0].end?.up, 38, 1.5) && m.links.count == 2, "a dead one goes after 20, 10 and 8 s: \(String(describing: m.links[0].end))")
        check(b.lock.withLock { b.drops.kept }.map(\.why) == [.keepalive], "and says it was the keep-alive")
    },
    // Taken by the Mac 6 s in, and its first pong 5 s later: past the connect's own 10 s, and it works.
    Case(name: "connect", fars: [Far(upgrade: 6, first: 5)]) { b, m in
        await wait(13); check(m.links.count == 1 && m.links[0].end == nil && b.lock.withLock { b.live }, "a slow handshake with a late pong: \(m.links.count) connections")
    },
    // The Mac never answers at all: 10 s, as it was, and nothing that ended there to tell of.
    Case(name: "unreachable", fars: [Far(upgrade: 99, first: nil)]) { b, m in
        await wait(13); check(m.links.count == 2 && near(m.links[0].end?.at.timeIntervalSince(m.links[0].began), 10, 1) && near(m.gaps[0], 1) && b.lock.withLock { b.drops.kept }.isEmpty, "no answer: \(m.links.count) \(m.gaps)")
    },
    // Taken and closed at once, for ever: 0, 1, 2, 4 and 5 s, not a loop.
    Case(name: "closes", fars: [Far(closes: (0.1, 1011))]) { b, m in
        await wait(14); check(m.gaps.count >= 5 && zip(m.gaps, [0, 1, 2, 4, 5]).allSatisfy { near($0, $1, 0.4) }, "a Mac that closes at once: \(m.gaps)")
        check(b.lock.withLock { b.drops.kept }.first.map { $0.why == .closed && $0.code == 1011 } == true, "closed by the Mac, with its code")
    },
    // Turned down: three tries over 3 s, as before, and no more.
    Case(name: "refused", fars: [Far(status: 401)]) { b, m in
        await wait(7); check(m.links.count == 3 && near(m.gaps[0], 1) && near(m.gaps[1], 2), "a refused token: \(m.links.count) \(m.gaps)")
    },
    // The Mac restarts and for a moment knows no token: the pair isn't forgotten any sooner for the try at once.
    Case(name: "restart", fars: [Far(closes: (6, 1012)), Far(status: 401), Far(status: 401), Far(status: 401)]) { b, m in
        await wait(14); let all = m.links
        check(all.count == 4 && all[3].began.timeIntervalSince(all[0].end!.at) > 5.5, "the third refusal comes no sooner: \(m.gaps)")
    },
    // Off Wi-Fi with no VPN: that connection is over, and nobody waits to hear it.
    Case(name: "gone", fars: [Far(pong: 1), Far()]) { b, m in
        await wait(1); b.lookAtPath(); LiveBackend.pathLock.withLock { LiveBackend.paths["gone"] = LinkPath(ways: ["pdp_ip0"], kind: "cellular") }; b.lookAtPath(); await wait(1)
        // This machine may have a tunnel of its own up: then it's asked, and stays.
        if !LinkPath.tunnel() { check(m.links.count == 2 && near(m.links[0].end?.up, 1), "gone at once: \(m.links.count)"); check(b.lock.withLock { b.drops.kept }.map(\.why) == [.gone] && b.drops.kept[0].net == "wifi", "and says so") }
        // The new one was made on mobile data: the same look at the network leaves it alone.
        let n = m.links.last!.asked; b.lookAtPath(); await wait(0.3); check(m.links.last!.asked == n && m.links.last!.end == nil, "a connection made on the new network isn't asked about it")
    },
]

func decisions() {
    let wifi = LinkPath(ways: ["en0"], kind: "wifi"), both = LinkPath(ways: ["en0", "pdp_ip0"], kind: "wifi"), cell = LinkPath(ways: ["pdp_ip0"], kind: "cellular"), swapped = LinkPath(ways: ["pdp_ip0", "en0"], kind: "cellular"), none = LinkPath()
    func saw(_ on: LinkPath, vpn: Bool = false, up: Bool = false, _ then: LinkPath...) -> [LinkWatch.Verdict] { var w = LinkWatch(on, tunnel: vpn); return then.map { w.saw($0, up: { _ in up }) } }
    check(saw(wifi, wifi, both, wifi) == [.fine, .fine, .fine], "the same interface in use: nothing to ask")
    check(saw(wifi, cell) == [.gone] && saw(wifi, vpn: true, cell, cell) == [.ask, .fine], "its interface gone: at once, but through a VPN it's asked, once")
    check(saw(both, swapped, swapped, cell) == [.ask, .fine, .gone], "another in use with its own still there: asked; and then that one goes")
    check(saw(cell, up: true, wifi, wifi) == [.ask, .fine], "Wi-Fi joined and the only one listed, with mobile data still up: that connection can still work, so it's asked")
    var late = LinkWatch(wifi, tunnel: false)
    check([late.saw(cell, up: { _ in true }), late.saw(cell, up: { _ in false })] == [.ask, .gone], "off Wi-Fi with its address a moment behind: gone as soon as that is")
    check(LinkPath.up("lo") || LinkPath.up("lo0"), "an interface with an address is up"); check(!LinkPath.up("none0"), "one that isn't there is not")
    check(saw(wifi, none, none, wifi, wifi) == [.fine, .fine, .ask, .fine], "no network: nothing to ask; back on the same one, asked")
    check(saw(wifi, none, cell) == [.fine, .gone], "back on another one")
    check(saw(none, wifi, wifi, cell) == [.fine, .fine, .gone], "made before the system had said what it was on")

    func waits(_ all: [(Double?, Bool)]) -> [Double] { var r = Retry(); return all.map { r.wait(up: $0.0, refused: $0.1) } }
    let no: (Double?, Bool) = (nil, false), nope: (Double?, Bool) = (nil, true)
    check(waits([(60, false), no, no, no, no, no]) == [0, 1, 2, 4, 5, 5], "a drop: at once, then it grows")
    check(waits([no, no, no, no, no]) == [1, 2, 4, 5, 5], "never connected (no network, a Mac that's off): never at once")
    check(waits([(0, false), (0, false), (1, false), (4.9, false), (5, false)]) == [0, 1, 2, 4, 0], "only one that held starts over")
    check(waits([nope, nope]) == [1, 2] && waits([(600, true), nope]) == [1, 2], "refused, or closed for a revoked token: as before")
    check(waits([(600, false), nope, nope]) == [0, 2, 4], "refused after a drop: not hurried")

    func shown(_ s: String, ever: Bool = true, launch: Int = 5) -> String {   // a second each: "+" up, "-" down, "x" no network, "!" no network yet still up
        var d = DropShown(); d.launch = launch
        return String(s.map { d.second(live: "+!".contains($0), network: !"x!".contains($0), ever: ever) ? "z" : "." })
    }
    check(shown("++----+") == ".......", "a drop of 4 s never shows")
    check(shown("+-------+") == ".....zzz.", "a longer one does, until it's back")
    check(shown("+--+--+--+") == "..........", "short ones don't add up")
    check(shown("+xx+") == ".zz." && shown("+-x-+") == "..zz.", "no network shows at once, and stays till the Mac is back, not the network")
    check(shown("+!!+") == "....", "still connected, whatever the system says of the network")
    check(shown("-------", ever: false) == ".....zz" && shown("xx", ever: false) == ".." && shown("--", ever: false, launch: 0) == "zz", "launch has its own few seconds")

    var log = DropLog()
    for i in 0..<12 { log.add(Drop(at: Date(timeIntervalSince1970: Double(i)), why: .lost, up: 1, net: "wifi", front: true)) }
    check(log.kept.count == 10 && log.kept[0].at.timeIntervalSince1970 == 2, "the last ten")
    let sent = log.take(); log.add(Drop(at: .now, why: .gone, up: 1, net: "wifi", front: true)); log.back(sent)
    check(log.kept.count == 10 && log.kept.last?.why == .gone && log.kept[0].at.timeIntervalSince1970 == 3, "back in their place, in order")
    let w = Drop(at: Date(timeIntervalSince1970: 0), why: .closed, up: 7.4, net: "cellular", front: false, code: 1011).wire
    let json = String(decoding: (try? JSONSerialization.data(withJSONObject: w, options: .sortedKeys)) ?? Data(), as: UTF8.self)
    check(json == #"{"at":"1970-01-01T00:00:00Z","code":1011,"front":false,"net":"cellular","up":7,"why":"closed"}"#, "as the Mac gets it: \(json)")
}

@main enum Main {
    static func main() async {
        decisions()
        for c in cases { Mac.all[c.name] = Mac(c.fars) }
        await withTaskGroup(of: Void.self) { g in
            for c in cases { g.addTask {
                let b = LiveBackend(c.name), loop = Task { await b.run() }
                await c.act(b, Mac.all[c.name]!)
                loop.cancel()
            } }
        }
        print(failed == 0 ? "connection checks passed" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
SWIFT
swiftc -swift-version 5 -parse-as-library "$T/check.swift" -o "$T/check" 2> "$T/log" || { grep error: "$T/log"; exit 1; }
"$T/check"
