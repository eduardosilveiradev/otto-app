import Foundation

// What the app decides about its connection to the Mac: whether it's still there, how soon to try again, when the screen
// says it's gone, and what is told of why it went. Plain Swift: Scripts/connection-check.sh runs it with no phone.

/// Whether a connection still answers. One late answer isn't a dead one: it's asked twice, the second time for longer, and
/// anything at all that comes in meanwhile (a frame, or the first ask's late answer) says it's alive.
final class Pulse: @unchecked Sendable {
    enum Answer { case alive, silent, broken(any Error) }
    typealias Ping = @Sendable (@escaping @Sendable ((any Error)?) -> Void) -> Void

    /// How long the second ask waits, in seconds. A phone's radio waking up, or a big frame in front of the pong, takes a few.
    static let second = 8.0
    private static let step = 0.05

    private let lock = NSLock()
    private var heard = 0
    private var broke: (any Error)?
    private var first = 0.0
    private var asking: Task<Answer, Never>?

    /// Something came in on it.
    func hear() { lock.withLock { heard += 1 } }

    /// Only ever one at a time: asked again meanwhile, it's the same ask and the same answer, by the shorter first wait of the two.
    /// `again`: whether a second ask makes sense when nothing came of the first.
    func ask(within wait: Double, again: @escaping @Sendable () -> Bool = { true }, ping: @escaping Ping) async -> Answer {
        let task = lock.withLock { () -> Task<Answer, Never> in
            if let asking { first = min(first, wait); return asking }
            first = wait
            let before = heard
            let t = Task { await self.run(since: before, again: again, ping: ping) }
            asking = t
            return t
        }
        return await task.value
    }

    private func run(since before: Int, again: @Sendable () -> Bool, ping: Ping) async -> Answer {
        defer { lock.withLock { asking = nil } }
        for second in [false, true] {
            if second, !again() { break }
            ping { e in if let e { self.lock.withLock { self.broke = e } } else { self.hear() } }
            // Counted in steps, not by the clock: time the app spent frozen in the middle isn't time it listened.
            var waited = 0.0
            while waited < (second ? Self.second : lock.withLock { first }) {
                try? await Task.sleep(for: .seconds(Self.step))
                waited += Self.step
                let (now, e) = lock.withLock { (heard, broke) }
                if now != before { return .alive }
                if let e { return .broken(e) }
            }
        }
        return .silent
    }
}

/// The phone's network at one moment.
struct LinkPath: Equatable {
    /// The interfaces it can use ("en0", "pdp_ip0"), the one it does use first. None: no network.
    var ways: [String] = []
    /// "wifi", "cellular", "other" or "none".
    var kind = "none"

    /// A VPN is up (Tailscale). A connection through one stays whole when the phone goes from Wi-Fi to mobile data under it.
    /// By its IPv4 address: iOS has a few utun of its own, which never have one.
    static func tunnel() -> Bool { interface { name, v4 in v4 && ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: name.hasPrefix) } }
    /// This interface still has an address, whether or not the system lists it as one to use.
    static func up(_ name: String) -> Bool { interface { n, _ in n == name } }

    /// Whether any interface with an address of its own (`v4`, or an IPv6 one that isn't only link-local) is the one looked for.
    private static func interface(_ found: (_ name: String, _ v4: Bool) -> Bool) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return true }   // can't say: then nothing is dropped unasked
        defer { freeifaddrs(list) }
        var next = list
        while let i = next?.pointee {
            next = i.ifa_next
            guard let addr = i.ifa_addr else { continue }
            let v4 = addr.pointee.sa_family == sa_family_t(AF_INET)
            let v6 = addr.pointee.sa_family == sa_family_t(AF_INET6) && addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin6_addr) { !($0[0] == 0xfe && $0[1] & 0xc0 == 0x80) }
            }
            if v4 || v6, found(String(cString: i.ifa_name), v4) { return true }
        }
        return false
    }
}

/// What a change of network means for a connection made before it.
struct LinkWatch {
    enum Verdict { case fine, ask, gone }
    private let tunnel: Bool
    /// The interface it was made on, and the one last seen in use (nil with no network).
    private var on: String?, last: String?

    init(_ path: LinkPath, tunnel: Bool) { on = path.ways.first; last = on; self.tunnel = tunnel }

    /// `up`: whether an interface still has an address. On joining Wi-Fi the system may list only that, while a connection
    /// made on mobile data goes on working.
    mutating func saw(_ now: LinkPath, up: (String) -> Bool = LinkPath.up) -> Verdict {
        // No network: there's nothing to ask over, and one that comes straight back (a lift) can leave the connection whole.
        guard let first = now.ways.first else { last = nil; return .fine }
        defer { last = first }
        guard let on else { self.on = first; return .fine }   // made before the system had said what it was on
        if !tunnel, !now.ways.contains(on), !up(on) { return .gone }
        return first == last ? .fine : .ask
    }
}

/// How long to wait before the next try. The first after a drop goes at once; from there 1, 2, 4 and then 5 seconds.
struct Retry {
    /// A connection that was up this long was a good one, so its drop starts over. As long as the longest wait: one that
    /// keeps dropping is never tried more often than that.
    static let held = 5.0
    /// The waits given since a good connection, the one of no length included.
    private var given = 0

    /// `up`: how long the connection was up, nil when it never came up. `refused`: the Mac turned the token down.
    mutating func wait(up: Double?, refused: Bool) -> Double {
        if let up, up >= Self.held { given = 0 }
        // A few refusals in a row and the pair is forgotten (Pairing.refusalsToForget). A Mac that has just restarted can turn
        // down a good token for a moment, so those are never hurried, nor any sooner after a drop for having tried at once.
        if refused, given == 1 { given = 2 }
        if given == 0, up != nil, !refused { given = 1; return 0 }
        given = max(given, 1) + 1
        return min(pow(2, Double(given - 2)), 5)
    }
}

/// When the screen says the Mac is out of reach (the sleeping face, the header's line). Told once a second, and counted in
/// those: what the app slept through isn't time anyone watched it.
struct DropShown {
    /// Seconds the first connection gets at launch.
    var launch = 5
    /// And a drop, before it's shown: most are over by then.
    static let after = 4
    private var down = 0, out = false

    /// `ever`: it has been connected since launch. Once shown it stays until there is a connection, not only a network.
    mutating func second(live: Bool, network: Bool, ever: Bool) -> Bool {
        down = live ? 0 : down + 1
        out = !live && (out || down > (ever ? Self.after : launch) || (ever && !network))
        return out
    }
}

/// A connection that ended, for the Mac's own log: it only ever sees the close, not why.
struct Drop: Equatable {
    enum Why: String {
        /// The app let it go: asked twice, nothing at all came back. On coming to the front, for "ring my phone", after a
        /// change of network, by the 20 s keep-alive, or just after the Mac had taken the connection.
        case front, ring, path, keepalive, connect
        /// The app let it go at once: the network it was on is gone.
        case gone
        /// The Mac closed it (`code` is its close code), or the system found it broken (`code` is the error's).
        case closed, lost
    }
    let at: Date
    let why: Why
    /// Seconds it had been up.
    let up: Double
    /// What it was on (LinkPath.kind).
    let net: String
    /// The app was in front.
    let front: Bool
    var code: Int? = nil

    var wire: [String: Any] {
        var w: [String: Any] = ["at": at.ISO8601Format(), "why": why.rawValue, "up": Int(up.rounded()), "net": net, "front": front]
        if let code { w["code"] = code }
        return w
    }
}

/// The last drops, until the Mac has been told of them.
struct DropLog {
    static let most = 10
    private(set) var kept: [Drop] = []
    mutating func add(_ d: Drop) { kept = (kept + [d]).suffix(Self.most) }
    /// To send, and out of here meanwhile, so that no other report sends them too.
    mutating func take() -> [Drop] { defer { kept = [] }; return kept }
    /// They didn't get there.
    mutating func back(_ d: [Drop]) { kept = (d + kept).suffix(Self.most) }
}
