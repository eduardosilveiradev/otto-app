import Combine
import SwiftUI
import UIKit

/// Clicks only play from an input view that says it wants them.
final class ClickingInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

final class KeyboardViewController: UIInputViewController, KeyboardViewDelegate {
    private let model = BoardModel()
    private let board = KeyboardView()
    private var bar: UIHostingController<TopBar>!
    private let backdrop = UIView()
    private let gradient = CAGradientLayer()
    private var height: NSLayoutConstraint!
    private var barHeight: NSLayoutConstraint!
    private var lexicon: Lexicon?
    /// Tied to the keyboard's view: the view-less generator (deprecated since iOS 17.5) has no window to play in from an
    /// extension. Haptics in a keyboard need Allow Full Access; without it iOS stays silent.
    private lazy var haptic = UIImpactFeedbackGenerator(style: .light, view: view)
    private var watch: AnyCancellable?
    private var panelMode: BoardModel.Mode = .keys

    /// Typed text that autocorrect replaced, so a backspace straight after puts it back.
    private var lastCorrection: (original: String, corrected: String)?
    /// Words they took back a correction on; iOS stops correcting those, so this does too.
    private var keptAsTyped = Set<String>()
    /// The last swiped word, the decoder's other readings of it, and for the next swipe's second look its scored
    /// readings (none once picked from the bar: a word they chose is never revised) and the text before it.
    private var lastSwipe: (word: String, others: [String], readings: [Lexicon.Reading], before: String)? {
        didSet { if lastSwipe == nil { revision = nil } }
    }
    /// The swiped word the next swipe revised ("se" → "see" before "you"), for undo: the bar offers the original back,
    /// and a backspace straight after restores it.
    private var revision: (original: String, revised: String)?
    /// The user's own words iOS gives keyboards (names from their contact card), so a swipe can spell them.
    private var userWords: [String] = []
    /// A swiped word waits for its space until the next word starts, as on iOS.
    private var pendingSpace = false
    /// The end of the text that space comes after.
    private var owedAfter = ""
    /// Whether that space still belongs here. Once the message is sent, or the cursor put somewhere else, it doesn't, and only
    /// the text says so: the next message began with a space.
    private var owesSpace: Bool {
        guard pendingSpace, !hasSelection else { return false }
        let t = textDocumentProxy
        // No text to read: an empty field, or an app that doesn't show it to keyboards.
        guard let ctx = t.documentContextBeforeInput else { return t.hasText && t.documentContextAfterInput == nil }
        return ctx.hasSuffix(owedAfter)
    }
    private var lastSpace: Date?
    /// What an Otto rewrite replaced, and what it put in, for Undo.
    private var ottoUndo: (removed: String, inserted: String)?

    private static let keysHeight: CGFloat = 216

    // Tells iOS this keyboard brings its own dictation, so it drops the mic from the strip under the keys.
    override var hasDictationKey: Bool { get { true } set {} }

    override func loadView() {
        inputView = ClickingInputView(frame: .zero, inputViewStyle: .keyboard)
        // Sized by our own height constraint only; self-sizing let iOS pad a band above the bar.
        inputView?.allowsSelfSizing = false
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        requestSupplementaryLexicon { [weak self] lex in
            // Names, not text replacements ("omw" → "On my way!"): an entry that types itself.
            let words = lex.entries.filter { $0.userInput == $0.documentText }
                .flatMap { $0.documentText.split(separator: " ") }.map(String.init)
                .filter { $0.count >= 2 && $0.allSatisfy(\.isLetter) }
            DispatchQueue.main.async { self?.userWords = words }   // the callback's thread isn't documented
        }
        view.backgroundColor = .clear
        if BoardModel.sheet {
            // iOS 27's keyboard is a sheet with rounded top corners; paint inside them, not over them.
            view.layer.cornerRadius = 34
            view.layer.cornerCurve = .continuous
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            view.clipsToBounds = true
        }
        backdrop.layer.addSublayer(gradient)
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdrop)

        bar = UIHostingController(rootView: TopBar(m: model))
        bar.view.backgroundColor = .clear
        bar.view.clipsToBounds = true
        addChild(bar)
        bar.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar.view)
        bar.didMove(toParent: self)

        board.translatesAutoresizingMaskIntoConstraints = false
        board.delegate = self
        board.popupHost = view
        view.addSubview(board)

        barHeight = bar.view.heightAnchor.constraint(equalToConstant: 44)
        height = view.heightAnchor.constraint(equalToConstant: 44 + Self.keysHeight)
        height.priority = .init(999)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: view.topAnchor), backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.view.topAnchor.constraint(equalTo: view.topAnchor), barHeight,
            bar.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), bar.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            board.topAnchor.constraint(equalTo: bar.view.bottomAnchor), board.heightAnchor.constraint(equalToConstant: Self.keysHeight),
            board.leadingAnchor.constraint(equalTo: view.leadingAnchor), board.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            height,
        ])

        model.pick = { [weak self] in self?.pick($0) }
        model.ask = { [weak self] in self?.askOtto($0) }
        model.undoOtto = { [weak self] in self?.undoOtto() }
        model.retryOtto = { [weak self] in if let self, let a = lastAsk { askOtto(a.instruction, id: a.id) } }
        model.typeEmoji = { [weak self] in self?.insert($0) }
        model.deleteBackward = { [weak self] in self?.textDocumentProxy.deleteBackward() }
        model.settingsChanged = { [weak self] in self?.applySettings() }
        model.pasteCurrent = { [weak self] in self?.pasteCurrent() }
        model.copyField = { [weak self] in self?.copyField() }
        model.toggleDictation = { [weak self] in self?.toggleDictation() }
        DictationBridge.observe(DictationBridge.toKeyboard) { [weak self] in self?.dictationChanged() }
        DictationBridge.observe(KeyboardCode.changed) { [weak self] in self?.refreshSuggestions() }
        // SwiftUI changes the mode and the Otto state; the UIKit side follows once they've landed.
        DispatchQueue.global(qos: .utility).async { _ = Emoji.categories }   // first tap shouldn't pay for the Unicode scan
        watch = model.$mode.combineLatest(model.$otto).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.layoutForModel(); self?.refreshContext() }
        applySettings()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // iOS keeps a separate keyboard process alive per app, so a change made while typing in
        // another app only reaches this one by reading the saved copy again each time it shows.
        let saved = KeyboardSettings.load()
        if saved != model.settings { model.settings = saved; applySettings() }
        model.clips = UserDefaults.standard.stringArray(forKey: "clipHistory") ?? []
        // Panels read their state when built (emoji recents too): rebuild them from what's saved now.
        if model.mode == .keys {
            for h in panels.values { h.willMove(toParent: nil); h.view.removeFromSuperview(); h.removeFromParent() }
            panels = [:]
        }
        refreshContext()
        // Back from the app, possibly in a fresh process: pick up a dictation that finished meanwhile.
        shown = true
        handingOff = false
        dictationChanged()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        shown = false
        dictationLapse?.cancel()
        // Put away mid-dictation: tell the app to let the mic go. Not when this keyboard is opening Otto to start one.
        if handingOff { handingOff = false } else if model.dictation == .listening, let id = dictated?.id {
            DictationBridge.write(.init(action: .cancel, id: id))
            DictationBridge.post(DictationBridge.toApp)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gradient.frame = backdrop.bounds
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applySettings()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        refreshContext()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The system's edge-gesture recognizers hold back touches near the screen's sides and
        // bottom until they give up, so a's, q's and p's arrive late or out of order. Keyboards
        // can't opt out of the gestures, only out of the hold.
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.panelHost(.emoji) }
        #if DEBUG
        _ = runPreviewCommands()
        #endif
    }

    #if DEBUG
    var previewModel: BoardModel { model }
    func previewApplySettings() { applySettings() }
    func previewSwipe(_ word: String) { swiped(board.demoTrail(through: word)) }
    func previewPickFirst() { model.suggestions.first.map(pick) }
    func previewPress(_ ch: String) { board.demoPress(ch) }
    func previewZones() {
        refreshLikely()
        var out = board.zoneMaps()
        // What the lean costs: building the word lists (off the main thread) and a lookup per key (on it).
        let t0 = CACurrentMediaTime()
        let all = Lexicon(langs: [.en, .it, .pt])
        out += String(format: "Lexicon(en, it, pt): %.0f ms\n", (CACurrentMediaTime() - t0) * 1000)
        for p in ["", "s", "co", "pre", "cons"] {
            let t1 = CACurrentMediaTime()
            _ = all.nextLetters(after: p)
            out += "nextLetters(\"\(p)\"): \(String(format: "%.2f", (CACurrentMediaTime() - t1) * 1000)) ms\n"
        }
        try? out.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("kbd-zones.txt"), atomically: true, encoding: .utf8)
    }
    #endif

    // MARK: settings and look

    private func applySettings() {
        let s = model.settings
        model.dark = traitCollection.userInterfaceStyle == .dark || textDocumentProxy.keyboardAppearance == .dark
        let style = model.style
        if lexicon?.langs != s.languages {
            Self.lexicon(s.languages) { [weak self] lex in self?.lexicon = lex; self?.refreshSuggestions(); self?.refreshLikely() }
        }
        board.style = style
        board.swipeEnabled = s.swipe
        board.popupsEnabled = s.keyPopups
        // Blank like iOS 26's; the languages show for a moment so a bilingual board says what it is.
        let langs = s.languages.count > 1 ? s.languages.map(\.label).joined(separator: ", ") : s.languages[0].label
        board.spaceTitle = langs
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            UIView.transition(with: self?.board ?? UIView(), duration: 0.3, options: .transitionCrossDissolve) { self?.board.spaceTitle = "" }
        }
        if !style.seeThrough { gradient.colors = (style.background.count > 1 ? style.background : style.background + style.background).map { $0.ui.cgColor } }
        // The system's own blur shows through the default style, as on iOS.
        backdrop.isHidden = style.followsSystem || style.seeThrough
        layoutForModel()
    }

    /// The word lists, built once per process and shared by every keyboard iOS makes in it. applySettings runs four or
    /// five times as the keyboard comes up (load, trait changes, appear), and each used to start its own build: five at
    /// once took the extension from 10 to ~88 MB for a second, past what iOS lets a keyboard use on a phone.
    private static var shared: Lexicon?
    private static var building: [Lang]?
    private static var waiting: [(Lexicon) -> Void] = []

    private static func lexicon(_ langs: [Lang], _ done: @escaping (Lexicon) -> Void) {
        if let l = shared, l.langs == langs { return done(l) }
        waiting.append(done)
        guard building != langs else { return }
        building = langs
        shared = nil   // the old lists go before the new ones are built, not after
        DispatchQueue.global(qos: .userInitiated).async {
            let lex = Lexicon(langs: langs)
            DispatchQueue.main.async {
                guard building == langs else { return }   // languages changed meanwhile: that build answers everyone
                building = nil
                shared = lex
                let w = waiting
                waiting = []
                w.forEach { $0(lex) }
            }
        }
    }

    /// iOS 27 pads ~17pt above a third-party keyboard over plain text fields in portrait (Messages, Settings and
    /// Contacts search, Otto's composer), but not over URL or web-search fields (Safari's address bar, Otto's server
    /// field) nor in landscape. The bar's own inset on top of iOS's showed as an empty band; where iOS's isn't
    /// known to be there (other keyboard types are untried), the bar keeps its inset, clear of the sheet's corners.
    private var iOSPadsAbove: Bool {
        !BoardModel.sheet || traitCollection.verticalSizeClass != .compact && (textDocumentProxy.keyboardType ?? .default) == .default
    }

    private func layoutForModel() {
        let inset: CGFloat = iOSPadsAbove ? 0 : 12
        if model.topInset != inset { model.topInset = inset }
        // Under iOS's strip the sheet's rounded top is above the view: rounding it too cut notches into a coloured style.
        if BoardModel.sheet { view.layer.cornerRadius = iOSPadsAbove ? 0 : 34 }
        let newBar = model.barHeight, newHeight = model.barHeight + Self.keysHeight + model.extraHeight
        if newBar != barHeight.constant || newHeight != height.constant {
            barHeight.constant = newBar
            height.constant = newHeight
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.view.layoutIfNeeded() }
        }
        guard model.mode != panelMode else { return }
        panelMode = model.mode
        panels.values.forEach { $0.view.isHidden = true }
        board.isHidden = model.mode != .keys
        bar.view.isHidden = model.mode != .keys   // or it shows through the panel while it shrinks
        guard model.mode != .keys else { return }
        let host = panelHost(model.mode)
        host.view.isHidden = false
        view.bringSubviewToFront(host.view)
    }

    /// Panels are built once and kept: making a hosting controller and an emoji grid on every
    /// tap cost half a second. Emoji is built ahead of time, the rest on first use.
    private var panels: [BoardModel.Mode: UIHostingController<AnyView>] = [:]

    @discardableResult
    private func panelHost(_ mode: BoardModel.Mode) -> UIHostingController<AnyView> {
        if let h = panels[mode] { return h }
        let root: AnyView = switch mode {
        case .emoji: AnyView(EmojiPanel(m: model).plainScrollEdges())
        case .settings: AnyView(SettingsPanel(m: model).plainScrollEdges())
        case .clipboard: AnyView(ClipboardPanel(m: model).plainScrollEdges())
        case .keys: AnyView(EmptyView())
        }
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        // Panels take the whole keyboard, bar included, like iOS's emoji keyboard.
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor), host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        host.view.isHidden = true
        panels[mode] = host
        return host
    }

    // MARK: context

    private var before: String { textDocumentProxy.documentContextBeforeInput ?? "" }

    /// Text is selected: the next key replaces it, so there's no word being typed. Correcting the word before it deleted the
    /// selection with the first backspace, and then left the word's first letter behind.
    private var hasSelection: Bool { textDocumentProxy.selectedText?.isEmpty == false }

    /// The word being typed: letters and apostrophes right before the cursor.
    private var currentWord: String {
        hasSelection ? "" : String(before.reversed().prefix { $0.isLetter || $0 == "'" }.reversed())
    }

    private func refreshContext() {
        board.showGlobe = needsInputModeSwitchKey
        board.returnTitle = switch textDocumentProxy.returnKeyType {
        case .go: "go"; case .google, .yahoo, .search: "search"; case .join: "join"; case .next: "next"
        case .route: "route"; case .send: "send"; case .done: "done"; case .continue: "continue"; case .emergencyCall: "SOS"
        default: "return"
        }
        board.returnIsAccent = board.returnTitle != "return"
        layoutForModel()   // another field may want the bar's own top inset, or not
        board.extraKeys = switch textDocumentProxy.keyboardType {
        case .emailAddress: ["@", "."]
        case .URL, .webSearch: ["."]
        default: board.returnTitle == "search" || board.returnTitle == "go" ? ["."] : []
        }
        refreshClipboard()
        updateShift()
        // Now, not on the next turn: with fast typing the next finger is often already down, and rollover types this key
        // just before that finger's key is chosen. Cleared-and-queued, that key got no lean at all.
        refreshLikely()
        // Suggestions run the lexicon and the spell checker; once per burst of keys is enough.
        guard !suggestionsQueued else { return }
        suggestionsQueued = true
        DispatchQueue.main.async { [weak self] in self?.suggestionsQueued = false; self?.refreshSuggestions() }
    }
    private var suggestionsQueued = false

    /// Leans the tap zones toward the letters likely next in the word being typed, from the word lists on the
    /// phone; nothing typed is kept. None where the text isn't words or can't be read.
    private func refreshLikely() {
        guard model.otto == .closed, let lex = lexicon, let ctx = textDocumentProxy.documentContextBeforeInput, takesWords
        else { board.likely = [:]; return }
        // A swiped word's space is still to come, so the next letter starts a word.
        board.likely = lex.nextLetters(after: owesSpace ? "" : String(ctx.reversed().prefix { $0.isLetter || $0 == "'" }.reversed()))
    }

    /// Whether the field is for words, and not an address, a user name or a code.
    private var takesWords: Bool {
        let t = textDocumentProxy
        let words: Set<UIKeyboardType> = [.default, .asciiCapable, .twitter]
        let notWords: Set<UITextContentType> = [.URL, .emailAddress, .username, .password, .newPassword, .oneTimeCode]
        return words.contains(t.keyboardType ?? .default) && t.isSecureTextEntry != true
            && ((t.textContentType ?? nil).map { !notWords.contains($0) } ?? true)
    }

    /// The word autocorrect would put in for `w`, the one before the cursor, or nil to leave it. Nothing in a field that isn't
    /// for words or asked for no corrections (a "." in an email address changed the name before it), nor for a word they
    /// took back, a name from their contact card, or one they swiped or picked, which was a word already.
    private func correction(for w: String) -> String? {
        guard model.settings.autocorrect, takesWords, textDocumentProxy.autocorrectionType != .no, let lex = lexicon,
              !keptAsTyped.contains(w.lowercased()), !userWords.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }),
              lastSwipe?.word != w else { return nil }
        return lex.correction(for: w, before: before).map { matchCase($0, w) }
    }

    private func updateShift() {
        guard board.shift != .locked else { return }
        let type = textDocumentProxy.autocapitalizationType ?? .sentences
        // Only while asking: with Otto's answer just in, the field's own text decides, or the next letter came out a capital.
        guard model.settings.autoCapitalize, type != UITextAutocapitalizationType.none, model.otto != .composing else {
            if model.otto == .composing { board.shift = model.prompt.isEmpty ? .once : .off }
            else { board.shift = .off }
            return
        }
        if type == .allCharacters { board.shift = .once; return }
        let ctx = before
        let trimmed = ctx.trimmingCharacters(in: .whitespaces)
        let sentenceStart = trimmed.isEmpty || ctx.hasSuffix("\n") || (ctx.last == " " && ".!?".contains(trimmed.last!))
        let wordStart = type == .words && (ctx.isEmpty || ctx.last == " ")
        board.shift = sentenceStart || wordStart ? .once : .off
    }

    private func refreshSuggestions() {
        if model.otto == .closed, let t = offered { model.suggestions = [.init(text: "“\(t)”", primary: true, code: t)]; return }
        guard model.otto == .closed, let lex = lexicon else { model.suggestions = []; return }
        if let swipe = lastSwipe, before.hasSuffix(swipe.word) {
            let undo: [BoardModel.Suggestion] = revision.map { [.init(text: $0.original, literal: true)] } ?? []
            model.suggestions = undo + swipe.others.lazy.filter(lex.knows).prefix(3 - undo.count).map { .init(text: $0) }
            return
        }
        let w = currentWord
        guard !w.isEmpty else { model.suggestions = liveCode().map { [$0] } ?? []; return }
        var out: [BoardModel.Suggestion] = [.init(text: w, literal: true)]
        if let fix = correction(for: w) { out.append(.init(text: fix, primary: true)) }
        for c in lex.completions(w, limit: 3) + lex.neighbors(w, limit: 3) where !out.contains(where: { $0.text.lowercased() == c }) {
            out.append(.init(text: matchCase(c, w)))
        }
        model.suggestions = Array(out.prefix(3))
    }

    private var codeLapse: DispatchWorkItem?

    /// The app's login code while it lasts, checked on every refresh and again the moment it lapses.
    /// Only with Full Access: without it the keyboard can't clear a code it used, so it doesn't offer one.
    private func liveCode() -> BoardModel.Suggestion? {
        codeLapse?.cancel()
        guard hasFullAccess, let c = KeyboardCode.current() else { return nil }
        let lapse = DispatchWorkItem { [weak self] in self?.refreshSuggestions() }
        codeLapse = lapse
        DispatchQueue.main.asyncAfter(deadline: .now() + c.expires.timeIntervalSinceNow, execute: lapse)
        return .init(text: c.sender.flatMap { $0.isEmpty ? nil : "Code from \($0)" } ?? "Verification code", primary: true, code: c.code)
    }

    private func matchCase(_ word: String, _ typed: String) -> String {
        if typed.count > 1, typed == typed.uppercased() { return word.uppercased() }
        if typed.first?.isUppercase == true { return word.prefix(1).uppercased() + word.dropFirst() }
        return word
    }

    // MARK: typing

    private func insert(_ s: String) {
        let owed = owesSpace   // an emoji or a paste after a swiped word: the space waits behind it now
        textDocumentProxy.insertText(s)
        if owed { owedAfter = String(s.suffix(20)) }
        offered = nil
        lastCorrection = nil
        lastSwipe = nil
        refreshContext()
    }

    /// Autocorrects the word just finished, before a space, return or punctuation.
    private func finishWord() {
        let w = currentWord
        guard !w.isEmpty, let fixed = correction(for: w) else { return }
        for _ in w { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(fixed)
        lastCorrection = (w, fixed)
    }

    func typed(_ s: String) {
        if model.otto == .composing { model.prompt += s; updateShift(); return }
        // While Otto is thinking too: space, delete and swipes already typed then, and letters were dropped without a word.
        clearOttoAfterglow()
        if owesSpace, s.first?.isLetter == true || s.first?.isNumber == true { textDocumentProxy.insertText(" ") }
        pendingSpace = false
        let punct = ".,!?;:".contains(s)
        if punct {
            finishWord()
            // "word ." from a swipe's waiting space: tuck the punctuation onto the word.
        }
        let kept = lastCorrection
        insert(s)
        if punct { lastCorrection = kept }
        if board.shift == .once { board.shift = .off }
        updateShift()
    }

    func tapped(_ kind: KeyKind) {
        switch kind {
        case .space: space()
        case .ret:
            if model.otto == .composing { if !model.prompt.isEmpty { askOtto(model.prompt) }; return }
            finishWord()
            pendingSpace = false
            insert("\n")
        case .delete: delete()
        case .globe: advanceToNextInputMode()
        case .emoji: model.mode = .emoji
        case .page(let p): board.page = p
        case .otto: model.otto = .composing
        default: break
        }
    }

    private func space() {
        if model.otto == .composing { model.prompt += " "; return }
        clearOttoAfterglow()
        let now = Date()
        if owesSpace {
            pendingSpace = false
            textDocumentProxy.insertText(" ")
            lastSwipe = nil
            lastSpace = now   // the first of a double space, as after a typed word
            refreshContext()
            return
        }
        pendingSpace = false
        let ctx = before
        if model.settings.doubleSpacePeriod, let last = lastSpace, now.timeIntervalSince(last) < 0.45, ctx.hasSuffix(" "),
           let prev = ctx.dropLast().last, prev.isLetter || prev.isNumber {
            textDocumentProxy.deleteBackward()
            insert(". ")
            lastSpace = nil
            return
        }
        lastSpace = now
        finishWord()
        let kept = lastCorrection
        insert(" ")
        lastCorrection = kept
        if board.page != .letters { board.page = .letters }
    }

    private func delete() {
        if model.otto == .composing { if !model.prompt.isEmpty { model.prompt.removeLast() }; updateShift(); return }
        clearOttoAfterglow()
        if hasSelection {   // the selection goes, and nothing before it
            textDocumentProxy.deleteBackward()
            pendingSpace = false
            lastSwipe = nil
            lastCorrection = nil
            refreshContext()
            return
        }
        if pendingSpace, undoRevision() { return }
        if pendingSpace { pendingSpace = false; deleteSwipedWord(); return }
        // Backspace right after an autocorrect: put back what they typed, as iOS does.
        if let c = lastCorrection, before.hasSuffix(c.corrected + " ") || before.hasSuffix(c.corrected) {
            let trailing = before.hasSuffix(" ") ? 1 : 0
            for _ in 0..<(c.corrected.count + trailing) { textDocumentProxy.deleteBackward() }
            keptAsTyped.insert(c.original.lowercased())
            insert(c.original)
            return
        }
        textDocumentProxy.deleteBackward()
        lastCorrection = nil
        refreshContext()
    }

    /// Backspace after a swipe takes the whole word, as on iOS.
    private func deleteSwipedWord() {
        if let w = lastSwipe?.word, before.hasSuffix(w) { for _ in w { textDocumentProxy.deleteBackward() } }
        else { textDocumentProxy.deleteBackward() }
        lastSwipe = nil
        refreshContext()
    }

    func deleteRepeat(words: Bool) {
        if model.otto == .composing { delete(); return }
        guard words else { delete(); return }
        let ctx = before
        let trailingSpaces = ctx.reversed().prefix { $0 == " " }.count
        let word = ctx.dropLast(trailingSpaces).reversed().prefix { !$0.isWhitespace }.count
        for _ in 0..<max(1, trailingSpaces + word) { textDocumentProxy.deleteBackward() }
        lastCorrection = nil
        refreshContext()
    }

    @discardableResult
    func swiped(_ path: [CGPoint]) -> Bool {
        guard let lex = lexicon else { return false }
        let swipe = lex.decode(path: path, centers: board.letterCenters, unit: board.unitWidth, extra: userWords)
        guard !swipe.isEmpty else { return false }
        let capitalize = board.shift != .off
        func cased(_ w: String) -> String { board.shift == .locked ? w.uppercased() : capitalize ? w.prefix(1).uppercased() + w.dropFirst() : w }
        if model.otto == .composing {
            guard let word = lex.rank(swipe, before: model.prompt).first.map({ cased($0.word) }) else { return false }
            if let last = model.prompt.last, last != " " { model.prompt += " " }
            model.prompt += word
            updateShift()
            return true
        }
        clearOttoAfterglow()
        // The second look: a swiped word still waiting for its space may read differently now the next word is here.
        var readings: [Lexicon.Reading]?
        let owed = owesSpace
        if owed, let last = lastSwipe, !last.readings.isEmpty, before.hasSuffix(last.word),
           let rev = lex.revise(previous: last.readings, before: last.before, swipe: swipe) {
            let fixed = matchCase(rev.previous, last.word)
            for _ in last.word { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(fixed)
            revision = (last.word, fixed)
            readings = rev.readings
        } else {
            revision = nil
        }
        let ctx = before
        if owed || !lex.joins(ctx) { textDocumentProxy.insertText(" ") }
        let start = before
        let read = readings ?? lex.rank(swipe, before: start)
        guard let word = read.first.map({ cased($0.word) }) else { return false }
        textDocumentProxy.insertText(word)
        lastCorrection = nil
        offered = nil
        lastSwipe = (word, read.dropFirst().map { cased($0.word) }, read, start)
        pendingSpace = true
        owedAfter = word
        if board.shift == .once { board.shift = .off }
        // The bar spell-checks the alternatives: after the word has landed, not before.
        DispatchQueue.main.async { [weak self] in self?.refreshSuggestions() }
        return true
    }

    /// Puts back the word a swipe's second look changed, leaving the new word where it is. False when there's none.
    private func undoRevision() -> Bool {
        guard let r = revision, let w = lastSwipe?.word, before.hasSuffix(r.revised + " " + w) else { return false }
        for _ in 0..<(w.count + 1 + r.revised.count) { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(r.original + " " + w)
        revision = nil
        refreshSuggestions()
        return true
    }

    func moveCursor(_ by: Int) {
        textDocumentProxy.adjustTextPosition(byCharacterOffset: by)
        pendingSpace = false
    }

    func shiftChanged() {}

    func keyDown() {
        // The system keyboard's tap: a light impact at full strength (0.6 of light was too faint to feel).
        if model.settings.haptics { haptic.impactOccurred(); haptic.prepare() }
        if model.settings.clicks { UIDevice.current.playInputClick() }
    }

    private func pick(_ s: BoardModel.Suggestion) {
        if let t = s.code, t == offered { dictated = nil; insertDictated(t); return }
        // Used once: gone for the app and every keyboard before it lands, and never into clip history.
        if let code = s.code { KeyboardCode.clear(code); insert(code); return }
        if s.literal, s.text == revision?.original, undoRevision() { return }
        if let swipe = lastSwipe, before.hasSuffix(swipe.word), !hasSelection {
            for _ in swipe.word { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(s.text)
            owedAfter = s.text
            lastSwipe = (s.text, swipe.others.filter { $0 != s.text } + [swipe.word], [], swipe.before)
            refreshSuggestions()
            return
        }
        for _ in currentWord { textDocumentProxy.deleteBackward() }
        insert(s.text + " ")
        pendingSpace = false
    }

    // MARK: clipboard

    private static let seenKey = "clipSeenChangeCount"

    /// changeCount and hasStrings don't read the clipboard, so iOS shows no paste banner for them.
    private func refreshClipboard() {
        let pb = UIPasteboard.general
        model.pasteReady = hasFullAccess && pb.hasStrings && pb.changeCount != UserDefaults.standard.integer(forKey: Self.seenKey)
    }

    private func pasteCurrent() {
        guard hasFullAccess else { model.flash = "Needs Allow Full Access"; return }
        let pb = UIPasteboard.general
        UserDefaults.standard.set(pb.changeCount, forKey: Self.seenKey)
        guard let s = pb.string, !s.isEmpty else { refreshClipboard(); return }
        model.remember(clip: s)
        if model.mode == .clipboard { model.mode = .keys }
        insert(s)
    }

    /// Copies everything in the field (or what's selected), and keeps it in the history.
    private func copyField() {
        guard hasFullAccess else { model.flash = "Needs Allow Full Access"; return }
        let p = textDocumentProxy
        let text = p.selectedText?.isEmpty == false ? p.selectedText! : (p.documentContextBeforeInput ?? "") + (p.documentContextAfterInput ?? "")
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        UserDefaults.standard.set(UIPasteboard.general.changeCount, forKey: Self.seenKey)
        model.remember(clip: text)
        model.flash = "Copied"
    }

    // MARK: dictation

    /// The dictation this keyboard asked for. On disk: iOS often ends the keyboard's
    /// process while they're in the app starting it.
    private var dictated: Dictated? {
        get { UserDefaults.standard.data(forKey: "dictation").flatMap { try? JSONDecoder().decode(Dictated.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "dictation") }
    }
    private struct Dictated: Codable {
        let id: String
        /// The field it was asked for in, and when this keyboard last saw it going on: the words are typed only there and
        /// soon after. Anywhere else, or later, the bar offers them.
        let field: UUID?
        var seen: Date
        /// When the app was first seen writing the words down.
        var writing: Date?
    }
    /// The field's identifier. Asked for this way because the property isn't optional, and traps while there's no field yet,
    /// as there may not be when the keyboard is just coming up.
    private var fieldID: UUID? {
        textDocumentProxy.perform(#selector(getter: UITextDocumentProxy.documentIdentifier))?.takeUnretainedValue() as? UUID
    }
    /// Dictated words that belong to another field or an earlier moment, offered in the bar until something is typed. The
    /// next time the keyboard shows they're offered again, for an hour.
    private var offered: String?

    private var shown = false
    /// Set while this keyboard is opening Otto to start a dictation, so going away for it doesn't cancel it.
    private var handingOff = false

    private func toggleDictation() {
        guard hasFullAccess else { model.flash = "Needs Allow Full Access"; return }
        if model.dictation == .listening, let id = dictated?.id {
            DictationBridge.write(.init(action: .stop, id: id))
            DictationBridge.post(DictationBridge.toApp)
            return
        }
        let id = UUID().uuidString
        dictated = Dictated(id: id, field: fieldID, seen: .now)
        offered = nil
        DictationBridge.write(.init(action: .start, id: id, preceding: String(before.suffix(200)),
                                    langs: model.settings.languages.map(\.rawValue)))
        // Typing in Otto itself: the app is in front and starts on this. Anywhere else nothing answers, and iOS won't let
        // a backgrounded app turn the mic on: open it, as Raycast's keyboard does.
        DictationBridge.post(DictationBridge.toApp)
        DispatchQueue.main.asyncAfter(deadline: .now() + DictationBridge.answerWait) { [weak self] in
            guard let self, dictated?.id == id, DictationBridge.needsOpen(DictationBridge.readState(), id: id) else { return }
            handingOff = true
            openContainingApp(DictationBridge.openURL)
        }
    }

    /// Runs out when the app has said nothing about a dictation for too long.
    private var dictationLapse: DispatchWorkItem?

    private func dictationChanged() {
        // Not on screen: there's no field to type into. The text stays where the app left it, for when this shows again.
        guard shown, var d = dictated else { return }
        let s = DictationBridge.readState()
        guard s.id == d.id else { return }
        dictationLapse?.cancel()
        model.dictLevel = s.level
        switch s.phase {
        case .done:
            model.dictation = .idle
            let late = Date.now.timeIntervalSince(d.seen)
            guard let t = s.text, !t.isEmpty, late < 3600 else { dictated = nil; offered = nil; return }
            if let here = fieldID, d.field == here, late < 180 {
                dictated = nil
                insertDictated(t)
            } else {
                offered = t
                refreshSuggestions()
            }
        case .failed:
            dictated = nil
            model.dictation = .idle
            model.flash = s.text
        default:
            guard s.phase != .idle else { model.dictation = .idle; break }
            // The app says something every 1.5 s while it listens, and takes a while to write the words down. Closed or
            // crashed, it says nothing more, and the bar stayed on "Listening", with no suggestions, mic or Otto.
            let listening = s.phase == .listening, id = d.id
            if listening || d.writing == nil {
                d.seen = .now
                if !listening { d.writing = .now }
                dictated = d
            }
            // Counted from when it began writing, not from each time the keyboard opens. After that the bar is free, and
            // the words are still taken if they come.
            let left = listening ? 8 : 60 - Date.now.timeIntervalSince(d.writing ?? .now)
            guard left > 0 else { model.dictation = .idle; break }
            model.dictation = s.phase
            let lapse = DispatchWorkItem { [weak self] in
                guard let self, dictated?.id == id else { return }
                if listening { dictated = nil }   // while it writes, the words may still come
                model.dictation = .idle
                model.flash = "Dictation stopped"
            }
            dictationLapse = lapse
            DispatchQueue.main.asyncAfter(deadline: .now() + left, execute: lapse)
        }
        // On screen and listening: tell the app someone is still dictating, or it lets the mic go.
        if shown, model.dictation == .listening { DictationBridge.post(DictationBridge.seen) }
    }

    private func insertDictated(_ t: String) {
        let ctx = before
        let joined = ctx.isEmpty || ctx.last!.isWhitespace || t.first.map { $0 == " " || $0.isPunctuation } == true
        insert((joined ? "" : " ") + t)
    }

    /// Keyboards aren't given `open(_:)`, but the UIApplication at the end of the responder
    /// chain still answers it; this is how other keyboards hand off to their app.
    private func openContainingApp(_ url: URL) {
        let sel = NSSelectorFromString("openURL:options:completionHandler:")
        var r: UIResponder? = self
        while let cur = r {
            if cur is UIApplication, cur.responds(to: sel) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
                unsafeBitCast(cur.method(for: sel), to: Open.self)(cur, sel, url as NSURL, [:], nil)
                return
            }
            r = cur.next
        }
        model.flash = "Open Otto to dictate"
    }

    // MARK: Otto

    private var isOttoAfterglow: Bool { if case .done = model.otto { true } else if case .failed = model.otto { true } else { false } }

    /// Typing after Otto answered closes the bar; the answer stays.
    private func clearOttoAfterglow() {
        if isOttoAfterglow { model.otto = .closed; ottoUndo = nil }
    }

    /// The ask whose answer is still wanted; a newer ask replaces it, so an older answer is dropped.
    private var askGen = UUID()

    /// The ask the retry chip sends again, under the same id: if the first did land after all,
    /// the server answers the retry from the thread instead of asking Otto twice.
    private var lastAsk: (instruction: String, id: String)?

    private func askOtto(_ instruction: String, id: String = UUID().uuidString) {
        guard hasFullAccess else {
            model.otto = .failed("Turn on Allow Full Access: Settings › General › Keyboard › Keyboards › Otto.")
            return
        }
        guard let (base, token) = ShareDirect.load() else {
            model.otto = .failed("Open the Otto app once, so the keyboard knows where to reach it.")
            return
        }
        // Selected text is what they mean, and what a rewrite replaces. The text before it went instead, and the answer
        // then took the selection's place: gone, and not in Undo.
        let picked = textDocumentProxy.selectedText ?? ""
        let field = picked.isEmpty ? before : picked
        let rewrite = instruction.hasPrefix("Rewrite") && !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        model.otto = .thinking
        lastAsk = (instruction, id)
        var req = URLRequest(url: base.appending(path: "app/ask"), timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "id": id, "text": instruction, "via": "keyboard", "field": field,
        ])
        let gen = UUID(), doc = textDocumentProxy.documentIdentifier
        askGen = gen
        // Still this ask and still open: otherwise the answer is someone else's business, drop it.
        let mine = { [weak self] in self.map { $0.askGen == gen && $0.model.otto == .thinking } ?? false }
        // Still the same field (not another one that happens to read the same)? Asked only once the
        // Mac is known to have the ask, so "the answer is in the app" is never said for one that didn't land.
        let here = { [weak self] in self?.textDocumentProxy.documentIdentifier == doc }
        Task { @MainActor in
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard mine() else { return }
                // Only a 200 means the Mac has the ask; anything else (a 503 "send again", Funnel's 502
                // with the Mac away) means it never landed, so it can go again.
                let status = (resp as? HTTPURLResponse)?.statusCode
                guard status == 200 else { fail(ServerProblem(status: status, error: nil) ?? .server(status ?? 0)); return }
                guard here() else { model.otto = .failed("You moved to another field. The answer is in the app."); return }
                guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let reply = json["reply"] as? [String: Any], let text = reply["text"] as? String, !text.isEmpty
                else { model.otto = .failed("Otto didn't answer in time. It'll be in the app."); return }
                // Typed into while it worked: pasting the answer whole would land text where it wasn't asked for.
                let now = textDocumentProxy.selectedText ?? ""
                guard picked.isEmpty ? now.isEmpty && before == field : now == picked else { model.otto = .failed("The text changed while Otto was writing. It's in the app."); return }
                apply(text, replacing: rewrite ? field : nil, selected: picked)
            } catch {
                if mine() { fail(ServerProblem(status: nil, error: error) ?? .unreachable) }
            }
        }
    }

    /// Short: two lines beside the retry chip, which already says "Try again".
    private func fail(_ problem: ServerProblem) {
        let why = switch problem {
        case .offline: "You're offline."
        case .unreachable: "Can't reach your Mac."
        // A timed-out ask may still have landed, and then its answer goes to the app.
        case .timedOut: "Otto took too long. It may answer in the app."
        case .server(let code): "Otto's server hit an error (\(code))."
        case .notSetUp, .refused, .notOtto: problem.message
        }
        model.otto = .failed(why, retry: problem != .refused)
    }

    /// `selected`: the selected text, if any; what's typed takes its place.
    private func apply(_ text: String, replacing old: String?, selected: String) {
        if !selected.isEmpty {
            // Not a rewrite: the answer goes after the selection, which stays.
            let added = selected.last?.isWhitespace == true ? text : " " + text
            textDocumentProxy.insertText(old != nil ? text : selected + added)
            ottoUndo = old != nil ? (selected, text) : ("", added)
            model.otto = .done(old != nil ? "Rewritten" : "Added")
        } else if let old, before.hasSuffix(old) {
            for _ in old { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(text)
            ottoUndo = (old, text)
            model.otto = .done("Rewritten")
        } else {
            let ctx = before
            let lead = ctx.isEmpty || ctx.last?.isWhitespace == true ? "" : " "
            textDocumentProxy.insertText(lead + text)
            ottoUndo = ("", lead + text)
            model.otto = .done("Added")
        }
        model.prompt = ""
        refreshContext()
    }

    private func undoOtto() {
        guard let u = ottoUndo, before.hasSuffix(u.inserted) else { model.otto = .closed; return }
        for _ in u.inserted { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(u.removed)
        ottoUndo = nil
        model.otto = .closed
        refreshContext()
    }
}
