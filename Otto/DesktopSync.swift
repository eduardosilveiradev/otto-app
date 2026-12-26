import CryptoKit
import Foundation

/// A durable journal: history may arrive after these frames. A tap whose message isn't in the thread waits here for it.
final class DesktopSync: @unchecked Sendable {
    struct Tap: Codable, Equatable {
        let id: String
        let op: String
        let data: String
        let label: String
        let ts: String
        let dismissed: Bool?
        /// The recorded card whose action this was. Nil when it answered the message itself.
        let card: String?
    }
    struct State: Codable {
        var read: Set<String> = []
        var taps: [String: Tap] = [:]
        /// When this had all of them, as the server's last `synced` put it (its clock, in ms), and the pairing it said it to.
        /// Saved in one piece with them, so it can't speak for marks that aren't here.
        var synced: Int?
        var pairing: String?

        func notificationIDs(in messages: [Message]) -> [String] {
            Array(read.union(messages.filter { read.contains($0.wireID) }.map { $0.id.uuidString }))
        }

        /// False when the thread already had all of it, and then it isn't written to: that alone would copy the whole of it.
        /// One pass over the thread however many taps there are: they are never let go of, and this runs for each new message.
        @discardableResult func apply(to messages: inout [Message]) -> Bool {
            guard !taps.isEmpty else { return false }
            let byMessage = Dictionary(grouping: taps.values, by: \.id)
            var changed = false
            // Which of the messages tapped, and of the taps' own bubbles, the thread has.
            var here = Set<String>()
            for i in messages.indices {
                let id = messages[i].wireID, used = byMessage[id], own = taps[id]
                guard used != nil || own != nil else { continue }
                let first = here.insert(id).inserted
                var m = messages[i]
                for tap in used ?? [] { m.use(tap.data, label: tap.label, card: tap.card) }
                if first, let own, own.dismissed != true { m.text = own.label; m.pending = nil; m.failed = nil }
                if m != messages[i] { messages[i] = m; changed = true }
            }
            // The Mac replays every tap ever made to a new phone: one on a message that isn't in the thread would be a
            // bubble with nothing around it.
            for tap in taps.values where tap.dismissed != true && here.contains(tap.id) && !here.contains(tap.op) {
                let m = Message(id: UUID(uuidString: tap.op) ?? UUID(), from: .me, text: tap.label,
                                date: LiveBackend.date(tap.ts) ?? .distantPast, serverID: tap.op)
                messages.insert(m, at: messages.lastIndex { $0.date <= m.date }.map { $0 + 1 } ?? 0)
                changed = true
            }
            return changed
        }
    }

    let updates: AsyncStream<Void>
    private let out: AsyncStream<Void>.Continuation
    private let lock = NSLock()
    private let key: String
    private var state: State
    var snapshot: State { lock.withLock { state } }

    init(key: String) {
        self.key = key
        state = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        // Newest only: a burst of new frames is one pass over the thread, not one per frame.
        (updates, out) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Nobody reads it any more (LiveBackend.close).
    func close() { out.finish() }

    /// What to connect with (`?synced=`): the server then sends what came since, not every button ever used. 0, for all of
    /// them, until it has said `synced` to this pairing. A server that doesn't know the question sends all of them anyway.
    func since(pairing token: String) -> Int {
        let pairing = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        return lock.withLock {
            if state.pairing != pairing { state.pairing = pairing; state.synced = nil }
            return state.synced ?? 0
        }
    }

    /// Under the lock.
    private func save() {
        if let saved = try? JSONEncoder().encode(state) { UserDefaults.standard.set(saved, forKey: key) }
    }

    @discardableResult func receive(_ data: Data) -> Bool {
        struct Frame: Decodable { let type: String; let ids: [String]? }
        guard let frame = try? JSONDecoder().decode(Frame.self, from: data) else { return false }
        if frame.type == "synced" {   // after the last of them
            struct Synced: Decodable { let ts: Int }
            if let ts = (try? JSONDecoder().decode(Synced.self, from: data))?.ts, ts > 0 { lock.withLock { state.synced = ts; save() } }
            return true
        }
        guard frame.type == "notifications_read" || frame.type == "button_tapped" else { return false }
        // The server replays its journal on connect: the last day of it, or from an older server all of it (thousands of
        // frames). One already applied changes nothing, so it isn't saved again or handed to the thread.
        let changed = lock.withLock { () -> Bool in
            if frame.type == "notifications_read", let ids = frame.ids {
                guard !state.read.isSuperset(of: ids) else { return false }
                state.read.formUnion(ids)
            } else if frame.type == "button_tapped", let tap = try? JSONDecoder().decode(Tap.self, from: data),
                      !tap.id.isEmpty, !tap.op.isEmpty, LiveBackend.date(tap.ts) != nil {
                guard state.taps[tap.op] != tap else { return false }
                state.taps[tap.op] = tap
            } else { return false }
            save()
            return true
        }
        if changed { out.yield(()) }
        return true
    }

    static func tapFrame(_ button: ActionButton, op: String, source: String?) -> [String: String] {
        var frame = ["type": "tap", "op": op, "data": button.data ?? "", "label": button.label]
        if let source { frame["id"] = source }
        return frame
    }
}
