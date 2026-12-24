import SwiftUI

/// The message field while a voice note records: the time, the sound of it and Send, on one row, and above it what's being said,
/// from the first word on. The row is faint for the moment the microphone takes to open, and solid once it hears.
struct RecordingField: View {
    let recorder: VoiceRecorder
    let resized: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let words = recorder.words { SpokenWordsView(words: words, resized: resized) }
            HStack(spacing: 12) {
                Group {
                    clock
                    wave
                }
                .accessibilityHidden(!recorder.open)
                Spacer(minLength: 0)
                Button(action: send) { SendArrow() }
                    .buttonStyle(.press)
                    .padding(SendArrow.margin)
                    .accessibilityLabel("Send voice message")
            }
            .padding(.leading, 4)
            .frame(minHeight: ComposerUI.bar)
            .opacity(recorder.open ? 1 : 0.4)
            .animation(.easeOut(duration: 0.15), value: recorder.open)
        }
        .frame(maxWidth: .infinity, minHeight: ComposerUI.bar, alignment: .leading)
    }

    /// What the microphone hears, newest at the right, in the dots the note is drawn in once it's sent. Reduce Motion: it
    /// holds still, and the clock alone says it's recording.
    private var wave: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([34, 26, 18, 10], id: \.self) { n in LiveWave(columns: n, level: { recorder.level() }) }
        }
        .frame(height: 21)
    }

    /// What's recorded, not the time since the tap: it stands still while a phone call has the microphone.
    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let s = Int(recorder.seconds)
            Text(String(format: "%d:%02d", s / 60, s % 60)).font(.body.weight(.medium)).monospacedDigit()
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // its row is Send's height
        }
    }
}

/// The last few seconds of the microphone's level, a column every 90 ms.
private struct LiveWave: View {
    let columns: Int
    let level: () -> Double
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var heard = Heard()
    /// Boxed: a new level is drawn by the timeline's own tick, never by a state change.
    final class Heard { var levels: [CGFloat] = []; var at = Date.distantPast }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.09)) { tl in
            DotWave(levels: next(tl.date), columns: columns, ink: .primary) { 0.35 + 0.65 * Double($0 + 1) / Double(columns) }
        }
    }

    private func next(_ now: Date) -> [CGFloat] {
        guard !still else { return Array(repeating: 0.3, count: columns) }
        if now.timeIntervalSince(heard.at) > 0.05 {
            heard.at = now
            heard.levels = Array((heard.levels + [CGFloat(min(1, level() * 6))]).suffix(columns))
        }
        return Array(repeating: 0, count: columns - heard.levels.count) + heard.levels
    }
}

/// Send's face, for words and for a voice note: a 36pt circle 8pt in from the bar's right and bottom edges, so concentric
/// with its corner (18 + 8), centred on one line and pinned to the bottom as the field grows. Orange, as what you send is.
struct SendArrow: View {
    static let margin: CGFloat = 8
    var body: some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Color.onSend)
            .frame(width: 36, height: 36)
            .background(Color.send, in: .circle)
            .overlay { Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .center), lineWidth: 1) }
            .padding(6).contentShape(.rect).padding(-6)   // 48pt to tap, laid out at 36
    }
}

/// The composer's first button: a plus that turns into the ✕ that drops a recording, and back.
struct PlusGlyph: View {
    static let width: CGFloat = 48
    var turned = false
    var body: some View {
        Image(systemName: "plus").font(.system(size: 20, weight: .medium)).foregroundStyle(.primary)
            .rotationEffect(.degrees(turned ? 45 : 0))
            .frame(width: Self.width, height: ComposerUI.bar).contentShape(.rect)
    }

    /// Both buttons turn together as one takes the other's place, so it reads as one glyph turning.
    static func turn(_ degrees: Double) -> AnyTransition {
        .modifier(active: Turn(degrees: degrees, shown: false), identity: Turn(degrees: 0, shown: true))
    }
    private struct Turn: ViewModifier {
        let degrees: Double, shown: Bool
        func body(content: Content) -> some View { content.rotationEffect(.degrees(degrees)).opacity(shown ? 1 : 0) }
    }
}

/// The microphone in the message field. It opens as a finger lands on it. While the finger stays, the note is on: the bar and
/// the words come up under it, and letting go sends it, by the rules of a hold on the field (Composer.record). A tap starts a
/// note that stays until Send.
struct MicButton: View {
    let recorder: VoiceRecorder
    let backend: any OttoBackend
    /// Starts a note under the finger, and gives back what letting go of it does.
    let hold: () -> (() -> Void)?
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var landed: ContinuousClock.Instant?
    @State private var waiting: Task<Void, Never>?
    @State private var letGo: (() -> Void)?

    static let width: CGFloat = 48
    /// Down this long, the bar comes up under the finger: a tap is over by then.
    private static let shows = Duration.milliseconds(200)
    /// Down this long, lifting it is letting go of a hold. Sooner it was a tap, a slow one with the bar up already, and the note stays.
    private static let held = Duration.milliseconds(500)

    var body: some View {
        Image(systemName: "waveform").font(.system(size: 19, weight: .medium)).foregroundStyle(.primary)
            .frame(width: Self.width, height: ComposerUI.bar)
            // As any button here gives under a finger (Press).
            .opacity(landed != nil && still ? 0.6 : 1).scaleEffect(landed != nil && !still ? 0.96 : 1)
            .animation(.spring(duration: 0.2, bounce: 0), value: landed != nil)
            .overlay { FingerArea(on: touched) }
            .onDisappear { recorder.lift() }   // gone from under a finger that's still on it
            .accessibilityElement()
            .accessibilityLabel("Record voice message")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { recorder.start(backend) }
    }

    private func touched(_ finger: FingerArea.Finger) {
        switch finger {
        case .down:
            guard recorder.started == nil else { return }
            landed = .now
            recorder.press(backend)
            waiting = Task {
                try? await Task.sleep(for: Self.shows)
                // Where iOS still has to ask for the microphone, only once it lifts: asking takes the finger off, and this may be a tap.
                if !Task.isCancelled, VoiceRecorder.allowed { letGo = hold() }
            }
        case .up(let inside):
            guard let landed else { return }
            if landed.duration(to: .now) >= Self.held { (letGo ?? hold())?() }
            else if inside { recorder.start(backend) }   // on already if the bar is up
            else if recorder.started != nil { cancel() }
            else { recorder.lift() }
            over()
        case .gone:
            // Taken away (a call or an alert came over the app) isn't letting go: a note that's on stays, with its Send and cancel.
            guard landed != nil else { return }
            recorder.lift()
            over()
        }
    }

    private func over() { waiting?.cancel(); waiting = nil; letGo = nil; landed = nil }
}

/// A finger on something, from the moment it lands. A SwiftUI button only says it was tapped, and only once it lifts.
struct FingerArea: UIViewRepresentable {
    enum Finger { case down, up(inside: Bool), gone }
    let on: (Finger) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        let finger = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.changed))
        finger.minimumPressDuration = 0
        v.addGestureRecognizer(finger)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.on = on }
    func makeCoordinator() -> Coordinator { Coordinator(on: on) }

    final class Coordinator: NSObject {
        var on: (Finger) -> Void
        init(on: @escaping (Finger) -> Void) { self.on = on }
        @objc func changed(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began: on(.down)
            // A little past the edge is still on it, as for any button.
            case .ended: on(.up(inside: g.view.map { $0.bounds.insetBy(dx: -30, dy: -30).contains(g.location(in: $0)) } ?? false))
            case .cancelled: on(.gone)
            default: break
            }
        }
    }
}
