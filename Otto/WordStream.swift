import Foundation

/// A voice note's live words: its sound goes to Otto's server while it's being recorded, and what's been said comes back
/// (the words.* frames, LiveBackend.swift). Only for you to see: the note is still sent whole, and the transcript that
/// counts is made from that. If the connection goes, the words stop where they are and the recording doesn't notice.
final class WordStream: @unchecked Sendable {
    let id = UUID().uuidString
    /// Puts a frame on the socket, or says it can't.
    private let send: @Sendable ([String: Any]) -> Bool
    private let done: @Sendable () -> Void
    private let lock = NSLock()
    private var pending = Data()
    private var over = false
    /// 200 ms of 16-bit sound at 16 kHz, the most a frame takes.
    private static let frame = 6_400

    init(send: @escaping @Sendable ([String: Any]) -> Bool, done: @escaping @Sendable () -> Void) {
        self.send = send
        self.done = done
        over = !send(["type": "words.start", "id": id])
    }

    /// Sound as it's recorded: 16 kHz mono, any amount, always from the same queue.
    func hear(_ x: [Float]) {
        lock.withLock {
            guard !over else { return }
            for v in x { withUnsafeBytes(of: Int16(max(-1, min(1, v)) * 32_767).littleEndian) { pending.append(contentsOf: $0) } }
            while pending.count >= Self.frame, !over {
                over = !send(["type": "words.audio", "id": id, "audio": pending.prefix(Self.frame).base64EncodedString()])
                pending = Data(pending.dropFirst(Self.frame))
            }
        }
    }

    /// The server gave up on it (words.error): no more sound for nobody.
    func stop() { lock.withLock { over = true } }

    /// Sent or cancelled: the server can stop listening.
    func end() {
        lock.withLock {
            if !over { _ = send(["type": "words.end", "id": id]) }
            over = true
        }
        done()
    }
}
