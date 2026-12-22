import SwiftUI

/// Otto's contact photo everywhere he appears: the same 3D orange face as the thread's
/// header. Typing shows as working, sleeping as asleep, talking to it as listening; a reply landing
/// is a happy beat and a send that fails a moment's failed look. The face draws its own blink and Zs, and
/// cross-fades instead of moving under Reduce Motion.
struct OttoAvatar: View {
    var size: CGFloat = 44
    var thinking = false
    var asleep = false
    /// You're talking to it: a voice note recording, dictation, a talk or a call.
    var listening = false
    /// Bumped from outside for a hop (a reply landed) or a beat of joy (a job merged); both smile.
    var hops = 0
    var joys = 0
    /// Bumped when a send didn't go through.
    var fails = 0
    /// On its own, not inside a button: a tap makes it hop and smile, with a light tap back.
    var pokeable = false
    /// Off where there's no room above it (the header, right under the status bar): the beat pops in place instead of hopping.
    var roomAbove = true
    /// Wins over `thinking` and `asleep`: the contact card wears whatever face the header has.
    var look: FaceLook? = nil
    @State private var pokes = 0

    var body: some View {
        // Small faces play cached frames; large ones render live, for the eye transitions.
        FaceView(look: look ?? .otto.with(asleep ? .asleep : thinking ? .working : .rest), size: size, live: size > 32, joys: hops + joys + pokes,
                 listening: listening, fails: fails)
            .frame(width: size, height: size)
            .hop(hops: hops, joys: joys + pokes, size: size, roomAbove: roomAbove)
            .contentShape(.circle)
            // Off (`.subviews`) inside a button, which keeps the tap.
            .gesture(TapGesture().onEnded { pokes += 1 }, including: pokeable ? .all : .subviews)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: pokes)
    }
}

/// Anything custom you can press: it gives under the finger at once and settles back without a bounce,
/// interruptibly. System bordered, prominent and glass buttons already do their own, so this is for
/// plain and card-like ones. Under Reduce Motion it dims instead of moving; a disabled one never gives.
struct Press: ButtonStyle {
    /// Hears the finger land and leave, for something that has to get ready before the tap.
    var touch: ((Bool) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed && enabled
        configuration.label
            // The whole label takes the tap, as the default style's does: a face in it is a UIKit view that
            // doesn't hit-test, and without this a tap on Otto's face in the header went nowhere.
            .contentShape(.rect)
            .opacity(enabled ? (down && still ? 0.6 : 1) : 0.4)
            .scaleEffect(down && !still ? 0.96 : 1)
            .animation(.spring(duration: 0.2, bounce: 0), value: down)
            .onChange(of: down) { touch?(down) }
    }
}

extension ButtonStyle where Self == Press {
    static var press: Press { Press() }
}

/// Comes up into place as it appears, a beat after the ones before it: a short stagger for a set that lands
/// together (a question's answers). Under Reduce Motion it only fades in.
private struct Rise: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on || still ? 0 : 10)
            .onAppear { withAnimation(.spring(duration: 0.4, bounce: 0).delay(delay)) { on = true } }
    }
}

extension View {
    /// The `i`th of a set rising into place, 40 ms apart (Rise).
    func rise(_ i: Int) -> some View { modifier(Rise(delay: Double(i) * 0.04)) }
}

// MARK: - Design tokens (design/ios-redesign-mockup.html)

/// The redesign's colour roles. Blue is for actions and nothing else: the system's own blue fills the one
/// button that commits, and `actionInk` is blue as text. Tangerine is Otto and what is waiting on you,
/// never a button's fill. Your side of the thread stays slate (`outgoingBubble`), and everything else is
/// the system's greys, so charts and glyphs are drawn in the text colour (Health, below, is the one exception).
extension Color {
    /// `step`: how far it moves from the background under Increase Contrast (lighter in dark, darker in light), as the bubbles do.
    private static func pair(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1, step: CGFloat = 0) -> Color {
        func ui(_ hex: UInt32, _ a: CGFloat, _ d: CGFloat) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255 + d, green: CGFloat((hex >> 8) & 0xFF) / 255 + d, blue: CGFloat(hex & 0xFF) / 255 + d, alpha: a)
        }
        return Color(UIColor {
            let d = $0.accessibilityContrast == .high ? step : 0
            return $0.userInterfaceStyle == .dark ? ui(dark, darkAlpha, d) : ui(light, lightAlpha, -d)
        })
    }

    /// Tangerine as a fill: the "needs you" dot and badge.
    static let otto = pair(dark: 0xFF9230, light: 0xF08A1C)
    /// Tangerine as small text: clears 4.5:1 on white and on a card.
    static let ottoInk = pair(dark: 0xFF9230, light: 0xAD5200)
    /// Blue as text on any surface: a link, an action under a card. (A filled button uses `.blue`.)
    static let actionInk = pair(dark: 0x409CFF, light: 0x0063D1)
    /// Grey as words you read: a line of explanation, a transcript, the detail under a title. In dark it is the
    /// system's secondary grey. In light that grey is 3.5:1 on white and under 3:1 on Otto's bubble, so this one is a
    /// shade darker (5.7:1 on white, 4.7:1 on the bubble), and darker again under Increase Contrast. Labels and
    /// stamps (a time, "Read", a section's name) stay the system's.
    static let quietInk = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? .secondaryLabel
            : t.accessibilityContrast == .high ? UIColor(red: 0.28, green: 0.28, blue: 0.29, alpha: 1) : UIColor(red: 0.4, green: 0.4, blue: 0.42, alpha: 1)
    })
    /// Otto's cards in the thread, and a command block.
    static let card = pair(dark: 0x1C1C1E, light: 0xF2F2F5, step: 0.08)
    /// A card's hairline: a real edge under Increase Contrast.
    static let cardEdge = Color(UIColor { UIColor.label.withAlphaComponent($0.accessibilityContrast == .high ? 0.25 : 0.08) })
    /// Quoted text inside a card.
    static let well = pair(dark: 0x111113, light: 0xFFFFFF)
    /// A line Otto wrote down, inside its bubble: a code, a calendar event.
    static let chip = pair(dark: 0x000000, light: 0xFFFFFF, darkAlpha: 0.34, lightAlpha: 0.72)
    /// Red and green as small text and glyphs.
    static let redInk = pair(dark: 0xFF6961, light: 0xB81F14)
    static let greenInk = pair(dark: 0x30D158, light: 0x1A7F37)
    /// Status fills: a wrong and a right answer, a removed and an added line.
    static let redTint = pair(dark: 0xFF453A, light: 0xFF3B30, darkAlpha: 0.22, lightAlpha: 0.14)
    static let greenTint = pair(dark: 0x30D158, light: 0x34C759, darkAlpha: 0.2, lightAlpha: 0.16)
    // The Health screen's colours, after Apple's Health app (iOS 27.3), and only there: one for each page, one for each
    // sleep stage. Each is text as well as a mark, so it clears 4.5:1 on the page and on a card. Awake is a clear red:
    // Apple's coral is a step from tangerine, which is Otto's.
    static let healthSleep = pair(dark: 0x8391FF, light: 0x3F5CF5)
    static let healthBattery = pair(dark: 0x4FA3FF, light: 0x1A6CD0)
    static let healthSteps = pair(dark: 0x86E01E, light: 0x2A7F00)
    static let healthHeart = pair(dark: 0xFF6C88, light: 0xD81041)
    /// The big ring and the big heart, brighter than text can be.
    static let healthStepsRing = pair(dark: 0x86E01E, light: 0x339D00)
    static let healthHeartShape = pair(dark: 0xFF4A6B, light: 0xFF335A)
    /// Where body battery has been today, between the dot and the grey track.
    static let healthBatteryRange = pair(dark: 0x35699F, light: 0xA6C8F0)
    /// The chip of the page you're on.
    static let healthChip = pair(dark: 0x3A3A3C, light: 0xFFFFFF)
    static let sleepDeep = pair(dark: 0xA78BFF, light: 0x3735A3)
    static let sleepLight = pair(dark: 0x4FA0FF, light: 0x0068E0)
    static let sleepREM = pair(dark: 0x5CC6F2, light: 0x08749F)
    static let sleepAwake = pair(dark: 0xFF7F86, light: 0xCF2436)
}

/// The tangerine mark for anything waiting on you: a dot and a word, never a filled capsule
/// (a tinted capsule reads as an orange button).
struct NeedsMark: View {
    var text = String(localized: "Needs you")
    @ScaledMetric(relativeTo: .footnote) private var dot: CGFloat = 7
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color.otto).frame(width: dot, height: dot)
            Text(text.prefix(1).uppercased() + text.dropFirst()).font(size: 13, weight: .semibold, relativeTo: .footnote).foregroundStyle(Color.ottoInk)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A list row's glyph in the text colour. A list draws its labels' icons in the accent and a
/// `tint` on the section doesn't change that; rows that only navigate aren't an action's blue.
struct PlainIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label { configuration.title } icon: { configuration.icon.foregroundStyle(Color.primary) }
    }
}

/// A glyph on a neutral disc, for the lines Otto writes down in a bubble (a code, a schedule, a memory).
/// Glyphs take the text colour; they never get one of their own.
struct GlyphDisc: View {
    let symbol: String
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 30
    var body: some View {
        Image(systemName: symbol)
            .font(size: 14, weight: .semibold, relativeTo: .subheadline).foregroundStyle(.primary)
            .frame(width: side, height: side).background(Color(.tertiarySystemFill), in: .circle)
            .accessibilityHidden(true)
    }
}

/// The top line of a card: what kind of thing it is, and where it stands.
struct CardHead<Trailing: View>: View {
    var symbol: String? = nil
    let kind: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        // Side by side while they fit. At the largest text sizes where it stands goes under what it is: on one line
        // it pushed the kind to an ellipsis.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { name; Spacer(minLength: 8); trailing }
            VStack(alignment: .leading, spacing: 4) { HStack(spacing: 6) { name }; trailing }
        }
        .foregroundStyle(.secondary)
    }
    @ViewBuilder private var name: some View {
        if let symbol { Image(systemName: symbol).font(size: 12, weight: .semibold, relativeTo: .footnote) }
        Text(kind).font(size: 13, weight: .semibold, relativeTo: .footnote)
    }
}

extension CardHead where Trailing == EmptyView {
    init(symbol: String? = nil, kind: String) { self.init(symbol: symbol, kind: kind) { EmptyView() } }
}

extension View {
    /// One frame for what Otto sends as a card: a draft, a job, data, a study set.
    func ottoCard(width: CGFloat? = 288) -> some View {
        frame(maxWidth: width ?? .infinity, alignment: .leading)
            .background(Color.card, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.cardEdge, lineWidth: 0.5))
    }

    /// A neutral capsule button beside the blue one: grey fill, the text colour (or `ink`) on it.
    func quietButton(ink: Color = .primary) -> some View { modifier(QuietButton(ink: ink)) }
}

/// The ink is set by hand (a bordered button's own would be the tint), so it has to fade by hand too when the
/// button is off: a Decline that can't be pressed looked exactly like one that can.
private struct QuietButton: ViewModifier {
    let ink: Color
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.secondary).foregroundStyle(ink.opacity(enabled ? 1 : 0.35))
    }
}
