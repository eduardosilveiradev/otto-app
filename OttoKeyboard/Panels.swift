import SwiftUI

/// State the SwiftUI parts share with the controller.
@MainActor
final class BoardModel: ObservableObject {
    enum Mode { case keys, emoji, settings, clipboard }
    /// `retry`: the ask didn't get through and can go again as it was.
    enum Otto: Equatable { case closed, composing, thinking, done(String), failed(String, retry: Bool = false) }
    /// `code`: the app's login code, inserted as is; `text` then names where it came from. Or words dictated for another
    /// field, and `text` is those words.
    struct Suggestion: Hashable { var text: String; var literal = false; var primary = false; var code: String? = nil }

    @Published var mode: Mode = .keys
    @Published var otto: Otto = .closed
    @Published var prompt = ""
    @Published var suggestions: [Suggestion] = []
    @Published var settings = KeyboardSettings.load()
    @Published var dark = false
    /// Something new is on the clipboard (known without reading it, so no paste banner until they tap).
    @Published var pasteReady = false
    @Published var clips: [String] = (UserDefaults.standard.stringArray(forKey: "clipHistory") ?? [])
    /// A word in the bar for a moment. It takes itself away: most of the places that set it left it there for good.
    @Published var flash: String? {
        didSet {
            guard let shown = flash else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.flash == shown { self?.flash = nil } }
        }
    }
    @Published var dictation: DictationBridge.State.Phase = .idle
    @Published var dictLevel: Float = 0

    var style: KeyStyle { settings.style.followsSystem ? .system(dark: dark) : settings.style }
    /// 44pt, so Ask Otto and dictation are 44×44 to the finger: iOS's own ~17pt strip above the keyboard is outside the
    /// extension and takes no taps, so the old 28pt bar left them 28 tall. The keyboard stands 16pt taller than Apple's.
    /// Three slots or none, like iOS: blanks keep each word where it was.
    /// A login code takes the whole row, as iOS's own AutoFill does.
    var paddedSuggestions: [Suggestion] {
        suggestions.isEmpty || suggestions[0].code != nil ? suggestions : Array((suggestions + Array(repeating: Suggestion(text: ""), count: 3)).prefix(3))
    }
    /// iOS 27 draws the keyboard as a rounded sheet.
    static let sheet = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    /// Room above the bar where iOS leaves none, so the sheet's top edge and corners don't crowd it (set by the controller).
    @Published var topInset: CGFloat = 0
    var barHeight: CGFloat {
        mode == .settings || mode == .emoji || mode == .clipboard ? 0 : (otto == .closed ? 44 : 76) + topInset
    }
    /// Panels own the bar's space too; settings also get room to breathe instead of a cramped scroll.
    var extraHeight: CGFloat { mode == .settings ? 170 : mode == .keys ? 0 : 44 }   // emoji and clipboard: the bar's height, so the keyboard doesn't jump

    // Wired by the controller.
    var pick: (Suggestion) -> Void = { _ in }
    var ask: (String) -> Void = { _ in }
    var undoOtto: () -> Void = {}
    var retryOtto: () -> Void = {}
    var typeEmoji: (String) -> Void = { _ in }
    var deleteBackward: () -> Void = {}
    var settingsChanged: () -> Void = {}
    var pasteCurrent: () -> Void = {}
    var copyField: () -> Void = {}
    var toggleDictation: () -> Void = {}

    /// Changes the look. The default style is drawn from the system's light or dark, not from what's saved, so a change on
    /// top of it starts a style of the user's own from what's on screen now. (Roundness and font did nothing there, and an
    /// accent picked in the dark turned the keyboard light.)
    func restyle(_ change: (inout KeyStyle) -> Void) {
        var s = style
        if s.followsSystem { s.followsSystem = false; s.name = "Custom" }
        change(&s)
        settings.style = s
    }

    /// Newest first, no repeats, 25 kept.
    func remember(clip: String) {
        let c = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        // A login code pasted from the app's drawer stays out of the history.
        guard !c.isEmpty, c != KeyboardCode.current()?.code else { return }
        clips = Array(([clip] + clips.filter { $0 != clip }).prefix(25))
        UserDefaults.standard.set(clips, forKey: "clipHistory")
    }
}

private extension RGBA { var color: Color { Color(uiColor: ui) } }

extension View {
    /// iOS 26+ shades scroll views' edges; inside a keyboard that reads as a dark smudge across the keys.
    func plainScrollEdges() -> some View { scrollEdgeEffectHidden(true, for: .all) }
}

/// Every button in the keyboard: the whole frame takes the tap (a plain style only hits the
/// drawn pixels, so an ✕ was a few strokes wide), and it dims while pressed.
struct Tap: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // contentShape alone isn't enough inside a keyboard: the hosting view drops touches on
            // fully transparent pixels, so the frame gets a fill nobody can see.
            .background(Color.black.opacity(0.001))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private func boardBackground(_ s: KeyStyle) -> some View {
    LinearGradient(colors: s.seeThrough ? [.clear] : s.background.map(\.color), startPoint: .top, endPoint: .bottom)
}

// MARK: - the bar above the keys

struct TopBar: View {
    @ObservedObject var m: BoardModel

    var body: some View {
        let s = m.style
        VStack(spacing: 0) {
            if m.dictation == .listening || m.dictation == .working { dictationRow(s) }
            else if m.otto == .closed { suggestionRow(s) } else { ottoRows(s) }
        }
        .plainScrollEdges()
        .padding(.top, m.topInset)
        .padding(.horizontal, BoardModel.sheet ? 8 : 0)   // clear of the sheet's curved corners
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(s.text.color)
        // Rows crossfade as the keyboard grows or shrinks around them, instead of snapping.
        .animation(.easeOut(duration: 0.18), value: m.otto == .closed)
        .animation(.easeOut(duration: 0.18), value: m.dictation)
    }

    private func suggestionRow(_ s: KeyStyle) -> some View {
        HStack(spacing: 0) {
            // The bar's full height, and out to the screen's edge (the bar's 8pt inset was a dead strip beside it).
            Button { m.otto = .composing; m.prompt = "" } label: {
                OttoMark(size: 26).frame(width: 44).padding(.leading, BoardModel.sheet ? 8 : 0).frame(maxHeight: .infinity)
            }
                .accessibilityLabel("Ask Otto")
            HStack(spacing: 0) {
                if m.suggestions.isEmpty, m.pasteReady {
                    Button { m.pasteCurrent() } label: {
                        Label("Paste", systemImage: "doc.on.clipboard").font(Font(s.uiFont(15, weight: .medium)))
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(s.key.color.opacity(0.8)))
                            .frame(maxHeight: .infinity)
                    }
                }
                if let f = m.flash { Text(f).font(Font(s.uiFont(14))).opacity(0.7) }
                ForEach(Array(m.paddedSuggestions.enumerated()), id: \.offset) { i, sug in
                    Button { m.pick(sug) } label: {
                        Group {
                            if sug.code != nil {
                                // Whole if it fits, a size down if that fits, else a long sender gives way before "tap to insert" does.
                                ViewThatFits(in: .horizontal) {
                                    Text(sug.text + ": tap to insert")
                                    Text(sug.text + ": tap to insert").font(Font(s.uiFont(14, weight: .semibold)))
                                    HStack(spacing: 0) { Text(sug.text); Text(": tap to insert").fixedSize() }
                                        .font(Font(s.uiFont(14, weight: .semibold)))
                                }
                                .padding(.horizontal, 12)
                            } else {
                                Text(sug.literal ? "“\(sug.text)”" : sug.text).minimumScaleFactor(0.6)
                            }
                        }
                        .font(Font(s.uiFont(17, weight: sug.primary ? .semibold : .regular)))
                        .lineLimit(1).padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // The one space will take, on a capsule of its own; the others are words on the bar, told apart by the room between them.
                        .background(sug.primary ? Capsule().fill(s.key.color.opacity(0.85)).padding(.vertical, 5).padding(.horizontal, 2) : nil)
                        .contentShape(Rectangle())
                    }
                    // A blank slot is no button: tapped (a finger aiming for the top row lands here), it took the word
                    // being typed and left a space.
                    .disabled(sug.text.isEmpty)
                    // Names the sender, never the digits: VoiceOver can be heard by anyone nearby.
                    .accessibilityLabel(sug.literal ? "“\(sug.text)”" : sug.text)
                    .accessibilityHint(sug.code != nil ? "Types it into this field" : "")
                }
            }
            .frame(maxWidth: .infinity)   // keeps Otto left and settings right with nothing to suggest
            Button { m.toggleDictation() } label: {
                Image(systemName: "mic").font(.system(size: 18, weight: .medium))
                    .frame(width: 44).padding(.trailing, BoardModel.sheet ? 8 : 0).frame(maxHeight: .infinity)
            }
            .accessibilityLabel("Dictate")
        }
        .padding(.horizontal, BoardModel.sheet ? -8 : 0)   // undo the bar's inset: the two end buttons own the edges
        .buttonStyle(Tap())
    }

    /// While the app records for the keyboard: a level meter and the button that finishes it.
    private func dictationRow(_ s: KeyStyle) -> some View {
        let working = m.dictation == .working
        return HStack(spacing: 10) {
            OttoMark(size: 28, thinking: working)
            if working {
                Text("Cleaning it up…").font(Font(s.uiFont(15))).opacity(0.75)
            } else {
                Dots(level: CGFloat(m.dictLevel), ink: s.text.color)
                Text("Listening").font(Font(s.uiFont(15))).opacity(0.75)
            }
            Spacer()
            if !working {
                Button { m.toggleDictation() } label: {
                    Text("Done").font(Font(s.uiFont(15, weight: .semibold))).foregroundStyle(s.onAccent.color)
                        .padding(.horizontal, 16).frame(height: 32).background(Capsule().fill(s.accent.color))
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .buttonStyle(Tap())
    }

    private func ottoRows(_ s: KeyStyle) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button { m.otto = .closed; m.prompt = "" } label: { OttoMark(size: 28, thinking: m.otto == .thinking).frame(width: 44, height: 36) }
                    .padding(.leading, -8)   // 44 wide with the face where it was, on the row's edge
                Group {
                    switch m.otto {
                    case .thinking: Text("Otto is on it…").opacity(0.7)
                    case .done(let what):
                        HStack { Text(what).lineLimit(1); Spacer(); Button { m.undoOtto() } label: { Text("Undo").fontWeight(.semibold).frame(minWidth: 44, minHeight: 36) } }
                    case .failed(let why, let retry):
                        HStack(spacing: 8) {
                            Text(why).font(.system(size: 13)).lineLimit(2).opacity(0.85)
                            Spacer(minLength: 0)
                            if retry {
                                // The chip row's capsule, a size down to sit inside the bar. Tinted with the text
                                // colour, as the row's divider is: a key-coloured fill vanishes on the key-coloured bar.
                                Button { m.retryOtto() } label: {
                                    Text("Try again").font(Font(s.uiFont(14, weight: .medium))).fixedSize()
                                        .padding(.horizontal, 12).frame(height: 28)
                                        .background(Capsule().fill(s.text.color.opacity(0.1)))
                                        .frame(height: 36)
                                }
                                .accessibilityHint("Asks Otto the same thing again")
                            }
                        }
                    default:
                        HStack(spacing: 1) {
                            Text(m.prompt.isEmpty ? "Ask Otto, or pick one below" : m.prompt)
                                .opacity(m.prompt.isEmpty ? 0.5 : 1).lineLimit(1).truncationMode(.head)
                            if !m.prompt.isEmpty { Caret(color: s.accent.color) }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .font(Font(s.uiFont(16)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 18).fill(s.key.color.opacity(0.85)))
                if m.otto == .composing, !m.prompt.isEmpty {
                    Button { m.ask(m.prompt) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)).foregroundStyle(s.accent.color)
                            .frame(width: 44, height: 36)
                    }
                    .accessibilityLabel("Ask Otto")
                }
                Button { m.otto = .closed; m.prompt = "" } label: {
                    // 44 wide but row-high: a taller frame pushed the chip row up over it and it ate the taps.
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).frame(width: 44, height: 36)
                }
                .accessibilityLabel("Close Otto")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([("list.clipboard", BoardModel.Mode.clipboard, "Clipboard"), ("slider.horizontal.3", .settings, "Settings")], id: \.0) { icon, mode, name in
                        Button { m.otto = .closed; m.mode = mode } label: {
                            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                                .frame(width: 36, height: 30).background(Capsule().fill(s.specialKey.color))
                                .frame(width: 44, height: 32)
                        }
                        .accessibilityLabel(name)
                    }
                    ForEach(Self.chips, id: \.0) { title, prompt in
                        Button { m.ask(prompt) } label: {
                            Text(title).font(Font(s.uiFont(14, weight: .medium)))
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(Capsule().fill(s.specialKey.color))
                                .frame(height: 32)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 32)
            .scrollClipDisabled()   // the capsules' tops were shaved off by the row's clip
            .disabled(m.otto == .thinking)
            .opacity(m.otto == .thinking ? 0.4 : 1)
        }
        .padding(.horizontal, 8).padding(.top, 2)
        .buttonStyle(Tap())
        .onChange(of: m.otto) { _, otto in
            if case .failed(let why, _) = otto { AccessibilityNotification.Announcement(why).post() }
        }
    }

    /// Quick asks. The ones starting "Rewrite" replace the text before the cursor; the rest insert.
    static let chips: [(String, String)] = [
        ("Reply", "Write my reply to this."),
        ("Fix", "Rewrite: fix spelling and grammar, change nothing else."),
        ("Shorter", "Rewrite: make it shorter."),
        ("Warmer", "Rewrite: make it warmer and friendlier."),
        ("→ EN", "Rewrite: translate it to English."),
        ("→ IT", "Rewrite: translate it to Italian."),
        ("→ PT", "Rewrite: translate it to Brazilian Portuguese."),
        ("Finish it", "Continue this where it stops."),
    ]
}

/// Your voice as the app draws a voice note: columns of dots, more of them lit the louder it is.
private struct Dots: View {
    let level: CGFloat
    let ink: Color
    var body: some View {
        Canvas { ctx, _ in
            for i in 0..<20 {
                let reach = Int((3 * min(1, level * 1.6) * CGFloat(0.35 + 0.65 * abs(sin(Double(i) * 1.1)))).rounded())
                for r in 0..<7 {
                    ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(i) * 4.5, y: CGFloat(r) * 4.5, width: 3, height: 3)), with: .color(ink.opacity(abs(r - 3) <= reach ? 1 : 0.18)))
                }
            }
        }
        .frame(width: 88.5, height: 30)
    }
}

private struct Caret: View {
    var color: Color
    @State private var on = true
    var body: some View {
        Rectangle().fill(color).frame(width: 2, height: 20).opacity(on ? 1 : 0)
            .onAppear { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { on = false } }
    }
}

/// Otto's face, small enough for a bar: the app's renderer's own resting frame, shipped as otto-face.png (the same
/// file as the widget's). The keyboard can't run the renderer, and without Full Access can't read the app's files.
struct OttoMark: View {
    var size: CGFloat
    var thinking = false
    @State private var bob = false
    var body: some View {
        Image(uiImage: UIImage(named: "otto-face") ?? UIImage()).resizable().interpolation(.high)
            .frame(width: size, height: size)
        .offset(y: bob ? -2 : 0)
        .onChange(of: thinking, initial: true) {
            withAnimation(thinking ? .easeInOut(duration: 0.45).repeatForever() : .default) { bob = thinking }
        }
    }
}

// MARK: - emoji

struct EmojiPanel: View {
    @ObservedObject var m: BoardModel
    @State private var cat = 0
    /// A tap on a category, the lit one included: after scrolling away from it, tapping it again did nothing.
    @State private var jump = 0
    @AppStorage("emojiRecents") private var recentsRaw = ""

    private var recents: [String] { recentsRaw.split(separator: " ").map(String.init) }

    var body: some View {
        let s = m.style
        let sets = [Emoji.Category(icon: "clock", name: "Recently used", items: recents)] + Emoji.categories
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(38), spacing: 2), count: 5), spacing: 2) {
                        ForEach(sets.indices, id: \.self) { i in
                            ForEach(Array(sets[i].items.enumerated()), id: \.offset) { j, e in
                                Button { pick(e) } label: { Text(e).font(.system(size: 30)).frame(width: 42, height: 38) }
                                    .id(j == 0 ? "cat\(i)" : "\(i)-\(j)")
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: jump) { withAnimation { proxy.scrollTo("cat\(cat)", anchor: .leading) } }
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 0) {
                Button { m.mode = .keys } label: { Text("ABC").font(Font(s.uiFont(15))).frame(width: 46, height: 44) }
                ForEach(sets.indices, id: \.self) { i in
                    if i > 0 || !recents.isEmpty {
                        Button { cat = i; jump += 1 } label: {
                            Image(systemName: sets[i].icon).font(.system(size: 15))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(cat == i ? Circle().fill(s.specialKey.color).frame(width: 30, height: 30) : nil)
                        }
                        .accessibilityLabel(sets[i].name)
                        .accessibilityAddTraits(cat == i ? .isSelected : [])
                    }
                }
                Button { m.deleteBackward() } label: { Image(systemName: "delete.left").frame(width: 46, height: 44) }
                    .accessibilityLabel("Delete")
            }
        }
        .buttonStyle(Tap())
        .foregroundStyle(s.text.color)
    }

    private func pick(_ e: String) {
        m.typeEmoji(e)
        recentsRaw = ([e] + recents.filter { $0 != e }).prefix(30).joined(separator: " ")
    }
}

// MARK: - clipboard

struct ClipboardPanel: View {
    @ObservedObject var m: BoardModel

    var body: some View {
        let s = m.style
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { m.mode = .keys } label: { Text("ABC").font(Font(s.uiFont(15))).frame(width: 46, height: 44) }
                Spacer(minLength: 0)
                // The bar that shows this is hidden here, so without Full Access both buttons seemed to do nothing.
                if let f = m.flash { Text(f).font(.system(size: 13)).lineLimit(2).minimumScaleFactor(0.8).opacity(0.7) }
                // The capsules were outside the buttons, so only the words took taps.
                Button { m.copyField() } label: {
                    Label("Copy field", systemImage: "doc.on.doc").font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 30).background(Capsule().fill(s.specialKey.color)).frame(height: 44)
                }
                Button { m.pasteCurrent() } label: {
                    Label("Paste", systemImage: "doc.on.clipboard").font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 30).background(Capsule().fill(s.accent.color)).foregroundStyle(s.onAccent.color)
                        .frame(height: 44)
                }
            }
            .padding(.horizontal, 8)
            if m.clips.isEmpty {
                Text("Things you paste or copy here are kept for a quick reuse.")
                    .font(.system(size: 14)).opacity(0.6).multilineTextAlignment(.center).padding(24)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(m.clips, id: \.self) { clip in
                            HStack(spacing: 0) {
                                Button { m.typeEmoji(clip) } label: {
                                    Text(clip).font(Font(s.uiFont(15))).lineLimit(2).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                                        .contentShape(Rectangle())
                                }
                                Button { UIPasteboard.general.string = clip; m.flash = "Copied" } label: {
                                    Image(systemName: "doc.on.doc").frame(width: 44).frame(minHeight: 36, maxHeight: .infinity)   // the row's full height
                                }
                                .accessibilityLabel("Copy")
                            }
                            .fixedSize(horizontal: false, vertical: true)   // sized by the clip's text, so the copy button can fill it
                            .background(RoundedRectangle(cornerRadius: s.corner + 2).fill(s.key.color.opacity(0.85)))
                            .contextMenu { Button("Remove", role: .destructive) { m.clips.removeAll { $0 == clip }; UserDefaults.standard.set(m.clips, forKey: "clipHistory") } }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 8)
                }
            }
        }
        .buttonStyle(Tap())
        .foregroundStyle(s.text.color)
    }
}

// MARK: - settings

struct SettingsPanel: View {
    @ObservedObject var m: BoardModel

    var body: some View {
        let s = m.style
        VStack(spacing: 0) {
            HStack {
                Text("Otto keyboard").font(Font(s.uiFont(17, weight: .semibold)))
                Spacer()
                Button { m.mode = .keys } label: { Text("Done").fontWeight(.semibold).frame(minWidth: 44, minHeight: 44) }
                    .foregroundStyle(s.accent.color)
            }
            .padding(.horizontal, 14).frame(height: 44)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    section("Choose one or two languages") {
                        HStack(spacing: 8) {
                            ForEach(Lang.allCases, id: \.self) { l in
                                let on = m.settings.languages.contains(l)
                                Button { toggle(l) } label: {
                                    Text(l.name).font(Font(s.uiFont(14, weight: .medium)))
                                        .padding(.horizontal, 12).frame(height: 32)
                                        .background(Capsule().fill(on ? s.accent.color : s.key.color))
                                        .foregroundStyle(on ? s.onAccent.color : s.text.color)
                                        .frame(height: 44)
                                }
                                .padding(.vertical, -6)   // 44 to the finger, the same room on screen
                            }
                        }
                    }
                    section("Style") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(KeyStyle.presets, id: \.name) { p in
                                    Button { update { $0.style = p } } label: { Swatch(style: p, on: m.settings.style.name == p.name) }
                                }
                            }
                        }
                    }
                    section("Accent") {
                        HStack(spacing: 0) {
                            ForEach(KeyStyle.accents, id: \.self) { a in
                                Button { restyle { $0.accent = a; $0.name = "Custom" } } label: {
                                    Circle().fill(a.color).frame(width: 26, height: 26)
                                        .overlay(Circle().strokeBorder(s.text.color, lineWidth: m.settings.style.accent == a ? 2 : 0))
                                        .frame(width: 40, height: 44)
                                }
                                .padding(.vertical, -9)
                            }
                        }
                        .padding(.horizontal, -7)   // the first circle stays on the section's edge
                    }
                    section("Keys") {
                        HStack {
                            Text("Roundness").font(.system(size: 14))
                            Slider(value: Binding(get: { s.corner }, set: { v in restyle { $0.corner = v.rounded() } }), in: 0...16)
                                .tint(s.accent.color)
                        }
                        Picker("Font", selection: Binding(get: { s.font }, set: { f in restyle { $0.font = f } })) {
                            ForEach(KeyStyle.Font.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                        }
                        .pickerStyle(.segmented)
                    }
                    section("Typing") {
                        toggle("Slide to type", \.swipe)
                        toggle("Autocorrect", \.autocorrect)
                        toggle("Auto-capitalisation", \.autoCapitalize)
                        toggle("“.” shortcut (double space)", \.doubleSpacePeriod)
                        toggle("Character preview", \.keyPopups)
                        toggle("Haptics", \.haptics)
                        toggle("Key clicks", \.clicks)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 16)
            }
        }
        .foregroundStyle(s.text.color)
        .buttonStyle(Tap())
        .background(boardBackground(s))
    }

    /// A part of the settings: its name, then the rows on a panel.
    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 16, weight: .semibold)).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 10) { c() }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(m.style.key.color.opacity(m.style.seeThrough ? 0.9 : 0.95)))
        }
    }

    private func toggle(_ title: String, _ kp: WritableKeyPath<KeyboardSettings, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { m.settings[keyPath: kp] }, set: { v in update { $0[keyPath: kp] = v } }))
            .font(.system(size: 16)).tint(m.style.accent.color)
    }

    private func toggle(_ l: Lang) {
        update { s in
            if let i = s.languages.firstIndex(of: l) { if s.languages.count > 1 { s.languages.remove(at: i) } }
            else { s.languages = Array((s.languages + [l]).suffix(2)) }
        }
    }

    private func restyle(_ change: (inout KeyStyle) -> Void) {
        m.restyle(change)
        m.settings.save()
        m.settingsChanged()
    }

    private func update(_ f: (inout KeyboardSettings) -> Void) {
        f(&m.settings)
        m.settings.save()
        m.settingsChanged()
    }
}

private struct Swatch: View {
    let style: KeyStyle
    let on: Bool
    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if style.seeThrough { Color.gray.opacity(0.35) } else { boardBackground(style) }
                HStack(spacing: 3) {
                    ForEach(0..<3) { i in
                        RoundedRectangle(cornerRadius: style.corner / 2).fill((i == 2 ? style.accent : style.key).color)
                            .frame(width: 14, height: 18)
                    }
                }
            }
            .frame(width: 64, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style.accent.color, lineWidth: on ? 2.5 : 0))
            Text(style.name).font(.system(size: 11))
        }
    }
}
