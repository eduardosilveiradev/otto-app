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

// MARK: - Colours

/// The app's colour roles, the same as the Mac app's. Untinted greys carry the layout, a step or two apart, and nothing is
/// outlined: a panel is a tone of its own. Colour is kept for what it says. Orange is the talk between the two of you (Otto's
/// face, what you say, Send) and what is waiting on you; the button that commits is black on light and white on dark; red and
/// green say how something went.
extension Color {
    /// `step`: how far it moves from the background under Increase Contrast (lighter in dark, darker in light).
    static func pair(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1, step: CGFloat = 0) -> Color {
        func ui(_ hex: UInt32, _ a: CGFloat, _ d: CGFloat) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255 + d, green: CGFloat((hex >> 8) & 0xFF) / 255 + d, blue: CGFloat(hex & 0xFF) / 255 + d, alpha: a)
        }
        return Color(UIColor {
            let d = $0.accessibilityContrast == .high ? step : 0
            return $0.userInterfaceStyle == .dark ? ui(dark, darkAlpha, d) : ui(light, lightAlpha, -d)
        })
    }
    /// White on dark, black on light, thin enough to sit on anything (the page, a sheet's glass, another panel).
    private static func wash(dark: CGFloat, light: CGFloat) -> Color {
        Color(UIColor {
            let k: CGFloat = $0.accessibilityContrast == .high ? 1.8 : 1
            return $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: dark * k) : UIColor(white: 0, alpha: light * k)
        })
    }

    /// The page everything stands on: the thread, and every page behind the header.
    static let ground = Color(UIColor.ground)
    /// A panel on the page: a tone of its own, no outline.
    static let panel = wash(dark: 0.07, light: 0.045)
    /// What stands on a panel, or a small control on the page: an answer, a glyph's tile, a quiet button.
    static let raised = wash(dark: 0.1, light: 0.065)
    /// A line between two rows of one panel.
    static let hairline = wash(dark: 0.1, light: 0.09)
    /// The button that commits, and the words on it.
    static let main = pair(dark: 0xEDEDED, light: 0x1A1A1A)
    static let onMain = pair(dark: 0x191919, light: 0xFFFFFF)

    /// What you say, as on the Mac: burnt orange with white words, or pale orange with dark ones.
    static let mine = pair(dark: 0x98490C, light: 0xFFE8CF, step: -0.03)
    static let onMine = pair(dark: 0xFFFFFF, light: 0x1A1A1A)
    /// Send, and the arrow on it. With `mine`, the only orange you press.
    static let send = LinearGradient(colors: [Color(red: 1, green: 0.63, blue: 0.29), Color(red: 0.984, green: 0.498, blue: 0.118)], startPoint: .top, endPoint: .bottom)
    static let onSend = Color(red: 0.098, green: 0.098, blue: 0.098)

    /// Orange as a fill: the "needs you" dot, a badge, the line that marks now.
    static let otto = pair(dark: 0xFB7F1E, light: 0xF27A17)
    /// Orange as small text: clears 4.5:1 on the page and on a panel.
    static let ottoInk = pair(dark: 0xFF9A45, light: 0xA34E05)
    /// Words you can press inside a line of text: the text colour, told apart by weight or an underline.
    static let actionInk = pair(dark: 0xFFFFFF, light: 0x000000)
    /// Grey as words you read: a line of explanation, a transcript, the detail under a title.
    static let quietInk = Color(UIColor { t in
        let high = t.accessibilityContrast == .high
        return t.userInterfaceStyle == .dark ? UIColor(white: high ? 0.8 : 0.65, alpha: 1) : UIColor(white: high ? 0.27 : 0.38, alpha: 1)
    })
    /// Grey for what only has to be found, not read: a chevron, a placeholder glyph.
    static let faintInk = pair(dark: 0x8C8C8C, light: 0x767676)
    /// Otto's cards in the thread. Solid: they lift out of it in a menu.
    static let card = pair(dark: 0x232323, light: 0xF4F4F4, step: 0.08)
    /// Red, green, amber and blue as small text and glyphs.
    static let redInk = pair(dark: 0xFF6B6B, light: 0xC22F2F)
    static let greenInk = pair(dark: 0x1FD196, light: 0x127A4B)
    static let blueInk = pair(dark: 0x5AA9FF, light: 0x0062D1)
    /// Red as a button's fill, under white words: End, Hang up.
    static let hangUp = pair(dark: 0xD13636, light: 0xD13636)
    /// Status fills: a wrong and a right answer, a removed and an added line.
    static let redTint = pair(dark: 0xFF6363, light: 0xD93D3D, darkAlpha: 0.18, lightAlpha: 0.12)
    static let greenTint = pair(dark: 0x1FD196, light: 0x1F9D62, darkAlpha: 0.16, lightAlpha: 0.14)

    // Health, and only there: a colour for each page and each sleep stage, after Apple's Health app. Each is text as well as
    // a mark, so it clears 4.5:1 on the page and on a panel. Awake is a clear red: Apple's coral is a step from Otto's orange.
    static let healthSleep = pair(dark: 0x8391FF, light: 0x3F5CF5)
    static let healthBattery = pair(dark: 0x4FA3FF, light: 0x1A6CD0)
    static let healthSteps = pair(dark: 0x86E01E, light: 0x2A7F00)
    static let healthHeart = pair(dark: 0xFF6C88, light: 0xD81041)
    /// The big ring and the big heart, brighter than text can be.
    static let healthStepsRing = pair(dark: 0x86E01E, light: 0x339D00)
    static let healthHeartShape = pair(dark: 0xFF4A6B, light: 0xFF335A)
    /// Where body battery has been today, between the dot and the grey track.
    static let healthBatteryRange = pair(dark: 0x35699F, light: 0xA6C8F0)
    static let sleepDeep = pair(dark: 0xA78BFF, light: 0x3735A3)
    static let sleepLight = pair(dark: 0x4FA0FF, light: 0x0068E0)
    static let sleepREM = pair(dark: 0x5CC6F2, light: 0x08749F)
    static let sleepAwake = pair(dark: 0xFF7F86, light: 0xCF2436)
}

extension UIColor {
    /// The page: near black, or white.
    static let ground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0x12 / 255, alpha: 1) : .white }
}

// MARK: - Buttons

extension View {
    /// The button that commits, one to a screen or a card: the system's prominent capsule in the text colour, not a hue.
    func mainButton() -> some View { modifier(MainButton()) }
    /// The one beside it: a grey capsule with the text colour (or `ink`) on it.
    func quietButton(ink: Color = .primary) -> some View { modifier(QuietButton(ink: ink)) }
}

/// Buttons side by side while the words of each fit on one line: equal widths if they can be, else each as wide as it
/// needs. Under each other when they don't fit. (A plain row halves its width whatever is in it, so "Tomorrow" broke in
/// two beside "Drop it" at the larger text sizes.)
struct ButtonRow: Layout {
    private static let gap: CGFloat = 8

    private func gaps(_ views: Subviews) -> CGFloat { Self.gap * CGFloat(max(0, views.count - 1)) }

    /// How wide each one is in a row this wide, or nil if they don't fit in one.
    private func widths(_ total: CGFloat?, _ views: Subviews) -> [CGFloat]? {
        let need = views.map { $0.sizeThatFits(.unspecified).width.rounded(.up) }
        guard let total, !need.isEmpty else { return need }
        let room = total - gaps(views), sum = need.reduce(0, +), share = room / CGFloat(need.count)
        if need.allSatisfy({ $0 <= share }) { return need.map { _ in share } }
        return sum <= room ? need.map { $0 + (room - sum) / CGFloat(need.count) } : nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let row = widths(proposal.width, subviews) {
            let heights = zip(subviews, row).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            return CGSize(width: row.reduce(0, +) + gaps(subviews), height: heights.max() ?? 0)
        }
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +) + gaps(subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if let row = widths(bounds.width, subviews) {
            var x = bounds.minX
            for (view, width) in zip(subviews, row) {
                view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
                x += width + Self.gap
            }
        } else {
            var y = bounds.minY
            for view in subviews {
                let size = ProposedViewSize(width: bounds.width, height: nil)
                view.place(at: CGPoint(x: bounds.minX, y: y), proposal: size)
                y += view.sizeThatFits(size).height + Self.gap
            }
        }
    }
}

/// The ink is set by hand on both: a prominent button writes in white whatever its fill, and white on white said nothing.
/// So it fades by hand too when the button is off.
private struct MainButton: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(Color.main)
            .foregroundStyle(enabled ? Color.onMain : Color.faintInk)
    }
}

private struct QuietButton: ViewModifier {
    let ink: Color
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.secondary).foregroundStyle(ink.opacity(enabled ? 1 : 0.35))
    }
}

/// One of a set of answers, a row each: as wide as what it's in, its words from the leading edge, however long they run.
struct AnswerRow: View {
    let text: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Text(text).font(size: 16, weight: .medium, relativeTo: .callout).foregroundStyle(enabled ? Color.primary : Color.faintInk)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Color.raised, in: .rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.press)
    }
}

// MARK: - Marks

/// The mark for anything waiting on you: an orange dot and a word, never a filled capsule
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

/// How many, on orange: a tile with something in it that waits on you.
struct Badge: View {
    let count: Int
    var body: some View {
        Text(count, format: .number).font(size: 13, weight: .semibold, relativeTo: .footnote).monospacedDigit().foregroundStyle(Color.onSend)
            .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22).background(Color.otto, in: .capsule)
    }
}

/// A glyph on a small rounded tile, in the text colour: what kind of thing a row or a card is.
struct GlyphTile: View {
    let symbol: String
    var tint: Color = .primary
    var size: CGFloat = 36
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1
    var body: some View {
        // As tall as the words beside it, up to a third more: at the accessibility sizes it would crowd them out.
        let k = min(scale, 1.35)
        Image(systemName: symbol)
            .font(.system(size: size * 0.42 * k, weight: .medium)).foregroundStyle(tint)
            .frame(width: size * k, height: size * k)
            .background(Color.raised, in: .rect(cornerRadius: size * 0.3 * k, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A person, drawn from their name: steps of one colour, dithered into each other the way a small screen fakes a gradient.
/// The same name always gets the same picture.
struct DitherAvatar: View {
    let name: String
    let size: CGFloat
    /// Dark to light, four steps each.
    private static let inks: [[UInt32]] = [
        [0x0B5563, 0x1C8A8D, 0x63C6A7, 0xD3F0C2], [0x47246B, 0x8B42A6, 0xD873B3, 0xFFCAD4], [0x1D3E8F, 0x3C77DB, 0x82B8F5, 0xDDEFFF],
        [0x2F4A1F, 0x608A31, 0xACC94F, 0xF0F3B0], [0x7A3020, 0xC4573D, 0xF0986C, 0xFCE0BE], [0x2D2C64, 0x6D53B3, 0xE27E8D, 0xFFD3A2],
    ]
    /// The order a 4 by 4 patch of cells takes the next colour in (Bayer).
    private static let order: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }

    var body: some View {
        let seed = name.unicodeScalars.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1.value)) &* 1099511628211 }
        let ink = Self.inks[Int(seed % UInt64(Self.inks.count))]
        let turn = Double((seed >> 9) % 360) * .pi / 180, bend = Double((seed >> 21) % 7) * 0.05
        Canvas(rendersAsynchronously: false) { ctx, box in
            let n = 16, cell = box.width / CGFloat(n)
            for y in 0..<n {
                for x in 0..<n {
                    let u = (Double(x) + 0.5) / Double(n) - 0.5, v = (Double(y) + 0.5) / Double(n) - 0.5
                    // Where the cell is along the gradient, bowed a little so the bands curve round the disc.
                    let t = min(max(0.5 + (u * cos(turn) + v * sin(turn)) * 1.15 + (u * u + v * v - 0.12) * (0.5 + bend), 0), 0.999) * Double(ink.count - 1)
                    let step = Int(t) + (t - floor(t) > Self.order[(y % 4) * 4 + x % 4] ? 1 : 0)
                    let c = ink[min(step, ink.count - 1)]
                    let colour = Color(red: Double((c >> 16) & 0xFF) / 255, green: Double((c >> 8) & 0xFF) / 255, blue: Double(c & 0xFF) / 255)
                    // A hair over each cell's edge: at a fraction of a pixel the seams between them showed.
                    ctx.fill(Path(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell + 0.4, height: cell + 0.4)), with: .color(colour))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}

/// A list row's glyph in the text colour. A list draws its labels' icons in the accent and a
/// `tint` on the section doesn't change that; rows that only navigate aren't an action.
struct PlainIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label { configuration.title } icon: { configuration.icon.foregroundStyle(Color.primary) }
    }
}

// MARK: - A page

/// What a part of a page is, and how many there are in it.
struct PartTitle: View {
    let title: LocalizedStringKey
    var count: Int? = nil
    init(_ title: LocalizedStringKey, count: Int? = nil) { self.title = title; self.count = count }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(size: 20, weight: .semibold, relativeTo: .title3).foregroundStyle(Color.primary)
            if let count { Text(count, format: .number).font(size: 17, relativeTo: .body).monospacedDigit().foregroundStyle(Color.quietInk) }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The page in a sentence, under its name: what you'd want to know before reading any of it.
struct Lead: View {
    let text: Text
    init(_ text: Text) { self.text = text }
    init(_ words: String) { text = Text(words) }
    var body: some View {
        text.font(size: 20, relativeTo: .title3).foregroundStyle(Color.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One of the pages behind the header that isn't a list: its parts down one column, on the page itself.
struct PageScroll<Content: View>: View {
    var spacing: CGFloat = 32
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)   // on the edge the page's large name stands on
                .frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color.ground)
    }
}

/// A part of such a page: its name, then what's in it.
struct Part<Content: View>: View {
    let title: LocalizedStringKey
    var count: Int? = nil
    var spacing: CGFloat = 14
    @ViewBuilder let content: Content
    init(_ title: LocalizedStringKey, count: Int? = nil, spacing: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.title = title; self.count = count; self.spacing = spacing; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            PartTitle(title, count: count)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One thing known about something: its name in a column of its own, so a set of them reads down like a table.
struct Fact: View {
    let name: LocalizedStringKey
    let value: Text
    @Environment(\.dynamicTypeSize) private var type
    init(_ name: LocalizedStringKey, _ value: String) { self.name = name; self.value = Text(value) }
    init(_ name: LocalizedStringKey, _ value: Text) { self.name = name; self.value = value }
    var body: some View {
        let line = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        line {
            Text(name).foregroundStyle(Color.quietInk).frame(width: type.isAccessibilitySize ? nil : 116, alignment: .leading)
            value.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(size: 16, relativeTo: .callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// A capsule that opens a menu: the word it's on, and the mark that says there are others.
struct MenuCapsule: View {
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down").font(size: 11, weight: .semibold, relativeTo: .caption2).foregroundStyle(Color.quietInk).accessibilityHidden(true)
        }
        .font(size: 15, weight: .medium, relativeTo: .subheadline).foregroundStyle(Color.primary)   // the colour, not the level: in a menu's label that one is the tint
        .padding(.horizontal, 14).frame(minHeight: 36).background(Color.panel, in: .capsule)
        .padding(.vertical, 4).contentShape(.rect).padding(.vertical, -4)
    }
}

/// One of a row of choices that narrow what's under them: the one picked is filled.
struct Chip: View {
    let text: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(size: 15, weight: .medium, relativeTo: .subheadline).lineLimit(1)
                .foregroundStyle(on ? Color.onMain : .primary)
                .padding(.horizontal, 14).frame(minHeight: 36).background(on ? Color.main : Color.panel, in: .capsule)
                .padding(.vertical, 4).contentShape(.rect).padding(.vertical, -4)
        }
        .buttonStyle(.press)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    /// A sheet of words that stops half way up. The system's is glass there, and the thread's bubbles showed through it as
    /// smudges under what you're reading; this one is the page's own colour, however far it's pulled.
    func readingSheet() -> some View { presentationDetents([.medium, .large]).presentationBackground(Color.ground) }
    /// A list as one of the pages behind the header: its name large at the top, its parts on the page itself.
    func pageList() -> some View {
        listStyle(.insetGrouped)
            .listSectionSpacing(28)
            .contentMargins(.top, 12, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .environment(\.defaultMinListRowHeight, 10)
            .scrollEdgeEffectStyle(.soft, for: .top)
    }
    /// The page's name, large, and small in the bar once it's scrolled.
    func pageTitle(_ title: String) -> some View { navigationTitle(title).navigationBarTitleDisplayMode(.large) }
    /// Rows on the page itself, with nothing drawn round or between them.
    func openRows(_ vertical: CGFloat = 10) -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: vertical, leading: 0, bottom: vertical, trailing: 0))
    }
    /// Rows that belong together, on one panel.
    func panelRows() -> some View { listRowBackground(Color.panel).listRowSeparatorTint(.hairline) }
    /// A part's title over its rows, on the same edge as they are.
    func partHeader() -> some View { listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0)) }
    /// What stands on a panel of its own, off a list.
    func panelBox(_ padding: CGFloat = 16, corner: CGFloat = 24) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: .rect(cornerRadius: corner, style: .continuous))
    }
}

// MARK: - A card in the thread

/// The top of a card: its glyph, what it is, a line under that, and where it stands.
struct CardHead<Trailing: View>: View {
    let symbol: String
    let title: String
    var line: String? = nil
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !type.isAccessibilitySize { GlyphTile(symbol: symbol) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(size: 16, weight: .semibold, relativeTo: .callout).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading).lineLimit(type.isAccessibilitySize ? nil : 3)
                if let line, !line.isEmpty {
                    Text(line).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                        .multilineTextAlignment(.leading).lineLimit(type.isAccessibilitySize ? nil : 2)
                }
                trailing
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
    }
}

extension CardHead where Trailing == EmptyView {
    init(symbol: String, title: String, line: String? = nil) { self.init(symbol: symbol, title: title, line: line) { EmptyView() } }
}

extension View {
    /// One frame for what Otto sends as a card: a draft, a job, data, a study set.
    func ottoCard(width: CGFloat? = 306) -> some View {
        frame(maxWidth: width ?? .infinity, alignment: .leading)
            .background(Color.card, in: .rect(cornerRadius: Bubble.radius, style: .continuous))
    }
}

extension View {
    /// A line Otto wrote down, inside its bubble: its tile 8pt in from the bubble's edge, so the tile's corner is the bubble's
    /// less 8, and nothing drawn round it.
    func chipBox() -> some View {
        padding(.trailing, 8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
    }
}

/// The bubble's own measures, which the dots, the to-do list, a quote and a search result share.
enum Bubble {
    /// The empty space beside one: how far short of the other edge the widest stops.
    static let inset: CGFloat = 64
    static let h: CGFloat = 16
    static let v: CGFloat = 10
    /// A one-line bubble is a full capsule.
    static let radius: CGFloat = 21
}
