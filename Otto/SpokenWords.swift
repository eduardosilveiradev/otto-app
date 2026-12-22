import SwiftUI

/// The words of the voice note being recorded, as the composer shows them: the showing half of parakeet-streaming's
/// main.py. Each time the server has heard more, the new text is matched with what's on screen. A word already there
/// keeps its place and its age, even with new punctuation, and new ones fade in, a beat after the one before.
@MainActor @Observable
final class SpokenWords {
    nonisolated static let fade = 0.3
    private static let stagger = 0.04
    /// However many words come at once, the last starts within this.
    private static let longest = 0.6
    /// The field growing, by the words' row or a line.
    static let grow = Animation.snappy(duration: 0.22)

    /// All of it, as text to lay out: the words still coming in carry their time (Born).
    private(set) var text = Text(verbatim: "")
    /// The same as a string, for VoiceOver.
    private(set) var said = ""
    /// The first word is in, and the field has a row for them. It stays, even if the next text is empty after all.
    private(set) var begun = false

    private struct Word { var text: String, key: String, born: Double }
    @ObservationIgnored private var words: [Word] = []

    func show(_ all: String, at now: Double = Date.now.timeIntervalSinceReferenceDate) {
        let new = all.split(whereSeparator: \.isWhitespace).map(String.init)
        said = new.joined(separator: " ")
        // Said here rather than in the field, so all of the bar, its glass too, grows in the one animation.
        if !begun, !new.isEmpty { withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : Self.grow) { begun = true } }
        let keys = new.map(Self.key)
        var gone = Set<Int>(), came = Set<Int>()
        for c in keys.difference(from: words.map(\.key)) {
            switch c {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): came.insert(i)
            }
        }
        var stayed = words.indices.lazy.filter { !gone.contains($0) }.makeIterator()
        let step = min(Self.stagger, Self.longest / Double(max(1, came.count)))
        var n = 0
        words = new.indices.map { i in
            defer { if came.contains(i) { n += 1 } }
            return Word(text: new[i], key: keys[i], born: came.contains(i) ? now + Double(n) * step : words[stayed.next()!].born)
        }
        // Everything up to the first word still fading is one run of plain text, however long the note gets.
        let settled = words.firstIndex { $0.born + Self.fade > now } ?? words.count
        var t = Text(verbatim: words[..<settled].map(\.text).joined(separator: " "))
        for i in settled..<words.count {
            t = Text("\(t)\(Text(verbatim: (i == 0 ? "" : " ") + words[i].text).customAttribute(Born(at: words[i].born)))")
        }
        text = t
    }

    /// What makes it the same word: its letters.
    private static func key(_ w: String) -> String {
        let k = w.lowercased().filter { $0.isLetter || $0.isNumber }
        return k.isEmpty ? w : k
    }

    #if DEBUG
    /// When each word starts to show, for the check (Scripts/spoken-words-check.sh).
    var births: [Double] { words.map(\.born) }
    #endif
}

/// When a word starts to fade in.
private struct Born: TextAttribute { var at: Double }

/// What's been said so far, where typed text would be: grey and in a row of its own over the bar's, as Claude's app
/// shows it. After the last word a caret stands as tall as the voice is loud. Five lines, then the oldest go up out
/// of sight (they scroll back).
struct SpokenWordsView: View {
    let words: SpokenWords
    let recorder: VoiceRecorder
    /// The box is another height: the thread makes room.
    let resized: () -> Void
    /// Reduce Motion: the words still fade, the caret keeps one height and only changes colour.
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var size
    /// A line of body text.
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    @State private var caret = CaretLevel()
    /// The tallest it has been: a text with fewer words doesn't shrink the box under them.
    @State private var tall: CGFloat = 0
    /// Past five lines it rolls up a line at a time, unless you've scrolled back to read.
    @State private var place = ScrollPosition(edge: .top)
    @State private var reading = false
    private static let lines: CGFloat = 5
    /// Room for the caret after a full line, inside what the scroll view clips.
    private static let end: CGFloat = 6
    private static let top: CGFloat = 10

    var body: some View {
        let height = min(max(tall, line), line * Self.lines)
        let more = tall > line * Self.lines + 1
        let row = words.begun ? height + Self.top : 0
        ScrollView {
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !words.begun)) { t in
                let now = t.date.timeIntervalSinceReferenceDate
                let level = caret.step(recorder.open ? recorder.loudness() : 0, at: now)
                words.text
                    .font(.body)
                    .foregroundStyle(Color.quietInk)
                    .textRenderer(WordsIn(now: now, level: still ? 0.6 : level, heard: caret.heard))
            }
            .frame(maxWidth: .infinity, minHeight: line, alignment: .leading)
            .padding(.trailing, Self.end)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                guard h > tall + 0.5 else { return }
                withAnimation(still ? nil : SpokenWords.grow) {
                    tall = h
                    if h > line * Self.lines, !reading { place.scrollTo(y: h - line * Self.lines) }
                }
            }
        }
        .scrollPosition($place)
        .onScrollPhaseChange { old, new, now in
            guard new == .idle, old == .interacting || old == .decelerating else { return }
            let g = now.geometry
            reading = g.contentSize.height - g.contentOffset.y - g.containerSize.height > line / 2
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollDisabled(!more)
        .frame(height: height)
        .padding(.trailing, -Self.end)
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(more ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: line * 0.8)
                Color.black
            }
            .padding(.trailing, -Self.end)
        }
        .padding(.horizontal, 14).padding(.top, Self.top)
        // Opens from nothing with the field, and cut to what's open so far: the first words would be over the time.
        .frame(height: row, alignment: .top)
        .clipped()
        .onChange(of: row) { resized() }
        .onChange(of: size) { tall = 0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live transcript")
        .accessibilityValue(words.said)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityHidden(!words.begun)
    }
}

/// The caret's height, main.py's meter: up with the voice at once, down over a third of a second.
@MainActor private final class CaretLevel {
    /// Decibels for an empty and a full caret.
    private static let range = (-50.0, -15.0)
    /// Of its full height, a second.
    private static let fall = 3.0
    /// Loud enough for the server to take as speech: quieter sound it leaves out.
    private static let speech = 0.01
    private var level = 0.0, last = 0.0
    /// The caret lights up with it, so its height isn't the only sign.
    private(set) var heard = false

    func step(_ rms: Double, at now: Double) -> Double {
        heard = rms >= Self.speech
        let loud = min(1, max(0, (20 * log10(rms + 1e-9) - Self.range.0) / (Self.range.1 - Self.range.0)))
        level = max(loud, level - Self.fall * max(0, now - last))
        last = now
        return level
    }
}

/// Draws each word at its age's opacity, and the caret after the last one in.
private struct WordsIn: TextRenderer {
    var now: Double
    var level: Double
    var heard: Bool
    private static let width: CGFloat = 3
    private static let gap: CGFloat = 2.5

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var end: Text.Layout.TypographicBounds?
        for run in layout.joined() {
            var c = ctx
            if let born = run[Born.self]?.at {
                guard now >= born else { continue }   // not its turn yet; the caret waits before it
                c.opacity = Self.easeOut((now - born) / SpokenWords.fade)
            }
            c.draw(run)
            end = run.typographicBounds
        }
        guard let end else { return }
        // From half the line's height, so it never passes for a full stop, to all of it, standing where the letters do.
        let full = end.ascent + end.descent, h = full * (0.5 + 0.5 * level)
        let r = CGRect(x: end.rect.maxX + Self.gap, y: end.origin.y + end.descent - h, width: Self.width, height: h)
        ctx.fill(Path(roundedRect: r, cornerRadius: Self.width / 2), with: .color(heard ? .accentColor : Color(.tertiaryLabel)))
    }

    /// Quint, the curve of cubic-bezier(0.23, 1, 0.32, 1).
    private static func easeOut(_ t: Double) -> Double { 1 - pow(1 - min(1, max(0, t)), 5) }
}
