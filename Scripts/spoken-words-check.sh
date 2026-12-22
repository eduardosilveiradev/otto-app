#!/bin/bash
# A voice note's live words: how they come in (Otto/SpokenWords.swift, the showing half of parakeet-streaming's
# main.py) and how the sound goes out (Otto/WordStream.swift). Built on the Mac with the rest of the app stubbed.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/main.swift" <<'SWIFT'
import SwiftUI
enum UIAccessibility { static let isReduceMotionEnabled = true }
extension Color { static let quietInk = Color.gray, tertiaryLabel = Color.gray }
extension Color { init(_ c: Color) { self = c } }
@MainActor final class VoiceRecorder { let open = true; func loudness() -> Double { 0 } }

@MainActor func run() {
    func ok(_ c: Bool, _ why: String) { if !c { print("spoken words:", why); exit(1) } }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }
    let s = SpokenWords()
    s.show("", at: 99); ok(!s.begun, "no row before the first word")
    s.show("We need to meet Pete", at: 100); var b = s.births
    ok(s.begun && b.count == 5 && (0..<5).allSatisfy { near(b[$0], 100 + Double($0) * 0.04) }, "words that come together start 40 ms apart")
    s.show("We need two meat pizzas and", at: 100.5); b = s.births
    ok(near(b[0], 100) && near(b[1], 100.04), "a word already there keeps its age")
    ok(near(b[2], 100.5) && near(b[3], 100.54) && near(b[5], 100.62), "a corrected word comes in new, where it stands")
    s.show("We need two meat pizzas, and a salad.", at: 101); let c = s.births
    ok(zip(b, c).allSatisfy(near) && near(c[6], 101), "new punctuation doesn't make a word new")
    s.show((0..<60).map { "w\($0)" }.joined(separator: " "), at: 200); ok(s.births.last! < 200.6, "however many, the last starts within 0.6 s")
    s.show("", at: 300); ok(s.begun, "the row stays")
    for n in 0..<400 { s.show((0..<(n % 37)).map { "w\($0 * (n % 5 + 1))" }.joined(separator: " "), at: 310 + Double(n) * 0.5) }

    final class Wire: @unchecked Sendable { var frames: [[String: Any]] = []; var up = true; var ended = 0 }
    let w = Wire()
    let stream = WordStream(send: { if w.up { w.frames.append($0) }; return w.up }, done: { w.ended += 1 })
    ok(w.frames.count == 1 && w.frames[0]["type"] as? String == "words.start" && w.frames[0]["id"] as? String == stream.id, "says it's starting, before any sound")
    stream.hear([Float](repeating: 0.5, count: 3_199)); ok(w.frames.count == 1, "sound goes 200 ms at a time")
    stream.hear([Float](repeating: -2, count: 3_201))
    let sound = w.frames.dropFirst().compactMap { ($0["audio"] as? String).flatMap { Data(base64Encoded: $0) } }
    ok(sound.map(\.count) == [6_400, 6_400], "in frames of 6400 bytes, none lost")
    let pcm = Data(sound.joined()).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    ok(pcm[0] == 16_383 && pcm[3_199] == -32_767, "16-bit, too loud a sample held at the edge")
    stream.end(); ok(w.frames.last?["type"] as? String == "words.end" && w.ended == 1, "says it's over")
    stream.hear([Float](repeating: 0, count: 6_400)); ok(w.frames.count == 4, "and then sends nothing")
    let cut = WordStream(send: { if w.up { w.frames.append($0) }; return w.up }, done: {}); w.up = false
    cut.hear([Float](repeating: 0, count: 3_200)); w.up = true; cut.hear([Float](repeating: 0, count: 3_200)); cut.end()
    ok(w.frames.count == 5, "a drop ends it: the server has lost the start of the note")
    let gone = WordStream(send: { w.frames.append($0); return true }, done: {}); gone.stop()
    gone.hear([Float](repeating: 0, count: 6_400)); gone.end()
    ok(w.frames.count == 6, "the server gave up: nothing more is sent")
    print("spoken words: ok")
}
MainActor.assumeIsolated { run() }
SWIFT
xcrun swiftc -D DEBUG -swift-version 5 "$T/main.swift" Otto/SpokenWords.swift Otto/WordStream.swift -o "$T/check" 2> "$T/log" || { grep error "$T/log"; exit 1; }
"$T/check"
