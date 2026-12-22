import SwiftUI
import ThinkingOrbsKit

/// The message field while a voice note records: the orb, the time and Send, on one row, and above it what's being said,
/// from the first word on. The row is faint for the moment the microphone takes to open, and solid once it hears.
struct RecordingField: View {
    let recorder: VoiceRecorder
    let resized: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let words = recorder.words { SpokenWordsView(words: words, recorder: recorder, resized: resized) }
            HStack(spacing: 8) {
                Group {
                    ThinkingOrb(state: .listening, size: .px20)
                    clock
                }
                .accessibilityHidden(!recorder.open)
                Spacer(minLength: 0)
                Button(action: send) { SendArrow() }
                    .buttonStyle(.press)
                    .padding(4)
                    .accessibilityLabel("Send voice message")
            }
            .padding(.leading, 14)
            .frame(minHeight: 40)
            .opacity(recorder.open ? 1 : 0.4)
            .animation(.easeOut(duration: 0.15), value: recorder.open)
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        // Grey words over the glow at its brightest were under 3:1: behind them the field is nearly plain.
        .background { Color(.secondarySystemBackground).opacity(recorder.words?.begun == true ? 0.75 : 0) }
    }

    /// What's recorded, not the time since the tap: it stands still while a phone call has the microphone.
    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let s = Int(recorder.seconds)
            Text(String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit()
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // its row is Send's height
        }
    }
}

/// Send's face, for words and for a voice note: a 32pt circle 4pt in from the field's right and bottom edges, so
/// concentric with its 20pt corner (16 + 4), centred on one line and pinned to the bottom as the field grows.
struct SendArrow: View {
    var body: some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Color.blue, in: .circle)   // it commits, so it's blue: a grey arrow read as one that can't send
            .padding(6).contentShape(.rect).padding(-6)   // 44pt to tap, laid out at 32
    }
}

/// The composer's round button: a plus that turns into the ✕ that drops a recording, and back.
struct PlusGlyph: View {
    var turned = false
    var body: some View {
        Image(systemName: "plus").font(.system(size: 19, weight: .medium))
            .rotationEffect(.degrees(turned ? 45 : 0))
            .frame(width: 40, height: 40)
            // 44pt to tap; the circle stays Messages' 40.
            .padding(2).contentShape(.rect).padding(-2)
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
