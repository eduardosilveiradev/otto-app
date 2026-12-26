import SwiftUI
import CryptoKit

/// A study set Otto sends as a `<name>.study.json` attachment: cards to flip and a quiz,
/// both written from the user's own textbook page. Finishing one texts Otto the result,
/// so the next set can lean on what was missed.
struct StudySet: Codable {
    struct Card: Codable, Hashable { let front: String; let back: String }
    struct Question: Codable, Hashable { let q: String; let options: [String]; let answer: Int; let why: String? }
    let title: String
    let source: String?
    let cards: [Card]
    let quiz: [Question]

    static func isStudy(_ f: RemoteFile) -> Bool { f.name.hasSuffix(".study.json") }

    /// The set's identity: a hash of its content, so the same set sent again shares its progress
    /// and an edited one starts fresh.
    var key: String {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return "otto.study." + SHA256.hash(data: (try? e.encode(self)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    /// Where you got to, kept on this phone only (a second device starts at the beginning).
    func progress(in d: UserDefaults = .standard) -> StudyProgress {
        let fresh = StudyProgress(size: [cards.count, quiz.count])
        #if DEBUG
        if Self.debugOpen != nil { return fresh }   // screenshots: each `-studyOpen` state starts clean
        #endif
        guard let data = d.data(forKey: key), let p = try? JSONDecoder().decode(StudyProgress.self, from: data),
              p.size == fresh.size else { return fresh }   // counts that don't match would index past the end
        return p
    }
    func save(_ p: StudyProgress, in d: UserDefaults = .standard) {
        #if DEBUG
        if Self.debugOpen != nil { return }
        #endif
        // ponytail: one small entry per set ever opened, never pruned; prune by age if it ever matters.
        d.set(try? JSONEncoder().encode(p), forKey: key)
    }

    #if DEBUG
    /// For screenshots: `-studyThread` serves it, `-studyOpen cards|flipped|quiz` opens it on that pane.
    static var debugOpen: String? {
        let a = ProcessInfo.processInfo.arguments
        return a.firstIndex(of: "-studyOpen").map { $0 + 1 < a.count ? a[$0 + 1] : "cards" }
    }
    static let demo = StudySet(title: "Photosynthesis", source: "Biology, p. 112", cards: [
        Card(front: "Where does photosynthesis happen?", back: "In the chloroplasts, mostly in the leaf’s mesophyll cells."),
        Card(front: "What does the light reaction make?", back: "ATP and NADPH, and oxygen as a by-product."),
        Card(front: "What is the Calvin cycle’s input?", back: "Carbon dioxide, fixed by RuBisCO into sugar."),
    ], quiz: [
        Question(q: "Which gas do plants release during photosynthesis?", options: ["Carbon dioxide", "Oxygen", "Nitrogen"], answer: 1,
                 why: "Splitting water in the light reaction frees oxygen."),
        Question(q: "Where is chlorophyll found?", options: ["Mitochondria", "Nucleus", "Chloroplasts"], answer: 2, why: nil),
    ])
    #endif
}

/// The bubble for a study set: what it is and how much is in it, like an iMessage app message.
struct StudyBubble: View {
    @Environment(OttoStore.self) private var store
    let file: RemoteFile
    @State private var set: StudySet?
    /// The server says it's gone (a 404).
    @State private var missing = false
    /// Anything else that kept it from loading: tap to retry, and it retries once the connection is back.
    @State private var failed = false
    @State private var tries = 0
    @State private var open = false
    @State private var progress = StudyProgress()
    /// The bubble grows into the set and shrinks back into place (the contact card's zoom).
    @Namespace private var zoom

    var body: some View {
        Button {
            // Re-read: the same set sent twice is two bubbles, and the other one may have moved on.
            if let set { progress = set.progress(); open = true } else { tries += 1 }
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                CardHead(symbol: "book", title: set?.title ?? (missing ? String(localized: "No longer available") : String(localized: "Study set")), line: set?.source) {
                    if let set { Text(hint(set)).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(1) }
                }
                Group {
                    if failed { Text.couldntLoad }
                    else { Text("Study").foregroundStyle(set == nil ? Color.faintInk : .primary) }
                }
                .font(size: 16, weight: .semibold, relativeTo: .callout)
                .frame(maxWidth: .infinity, minHeight: 44).background(Color.raised, in: .rect(cornerRadius: 14, style: .continuous))
            }
            .padding(14)
            .ottoCard()
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .matchedTransitionSource(id: file.id, in: zoom)
        .disabled(set == nil && !failed)
        .task(id: "\(file.id) \(tries)") {
            guard set == nil else { return }
            failed = false
            do {
                guard let d = try await store.backend.file(file.id) else { missing = true; return }
                set = try? JSONDecoder().decode(StudySet.self, from: d)
                if let set { progress = set.progress() }
                failed = set == nil   // a file it can't read isn't gone either
                #if DEBUG
                open = set != nil && StudySet.debugOpen != nil
                #endif
            } catch { failed = !Task.isCancelled }
        }
        .onChange(of: store.connected) { if store.connected && failed { tries += 1 } }
        .fullScreenCover(isPresented: $open) { if let set { StudyView(set: set, progress: $progress).navigationTransition(.zoom(sourceID: file.id, in: zoom)) } }
    }

    /// Where you got to, once you've started; what's in it before that.
    private func hint(_ s: StudySet) -> String {
        let c = progress.cards, q = progress.quiz
        let cards = c.seen == 0 ? nil : c.queue?.isEmpty == true ? "\(s.cards.count) of \(s.cards.count) known" : "card \(c.known.count + 1) of \(s.cards.count)"
        let quiz = q.answered.isEmpty ? nil : q.at >= s.quiz.count
            ? "quiz \(q.answered.filter { s.quiz[$0.key].answer == $0.value }.count)/\(s.quiz.count)"
            : "question \(q.at + 1) of \(s.quiz.count)"
        return (progress.mode == 1 ? quiz ?? cards : cards ?? quiz) ?? count(s)
    }

    private func count(_ s: StudySet) -> String {
        [s.cards.isEmpty ? nil : "\(s.cards.count) cards", s.quiz.isEmpty ? nil : "\(s.quiz.count) questions"]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct StudyView: View {
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let set: StudySet
    @Binding var progress: StudyProgress
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !set.cards.isEmpty && !set.quiz.isEmpty {
                    Picker("", selection: $progress.mode) { Text("Cards").tag(0); Text("Quiz").tag(1) }
                        .pickerStyle(.segmented).controlSize(.large).padding(.horizontal, 16).padding(.bottom, 18)
                }
                if progress.mode == 0 && !set.cards.isEmpty { CardsPane(cards: set.cards, run: $progress.cards) }
                else { QuizPane(quiz: set.quiz, run: $progress.quiz) }
            }
            .background(Color.ground)
            .navigationTitle(set.title).navigationBarTitleDisplayMode(.inline)
            #if DEBUG
            .onAppear {
                if StudySet.debugOpen == "flipped" { progress.cards.flipped = true }
                if StudySet.debugOpen == "quiz" { progress.mode = 1; progress.quiz.answered[0] = 0 }
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                // Up here, away from Again and Knew it, and it asks first: it's the one tap that loses your place.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Start over", systemImage: "arrow.counterclockwise") { confirmReset = true }
                        .disabled(progress.isEmpty)
                        .confirmationDialog("Start this set over?", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("Start over", role: .destructive) { progress = StudyProgress(mode: progress.mode, size: progress.size) }
                        } message: { Text("Your place in the cards and the quiz is cleared.") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        // A finished set reopens on its result: Done again sends nothing new.
                        let r = report()
                        if r != progress.sent { store.send(r); progress.sent = r }
                        dismiss()
                    }.bold().disabled(progress.isEmpty)
                }
            }
        }
        .tint(.primary)
        // Saved on every change, so a swipe down or the app being killed loses nothing.
        .onChange(of: progress) { set.save(progress) }
    }

    /// One line back to Otto: the score and exactly what to go over again.
    private func report() -> String {
        let cards = progress.cards, quiz = progress.quiz
        var parts: [String] = []
        if cards.seen > 0 { parts.append("cards \(cards.known.count)/\(set.cards.count)") }
        if !quiz.answered.isEmpty {
            parts.append("quiz \(quiz.answered.filter { set.quiz[$0.key].answer == $0.value }.count)/\(quiz.answered.count)")
        }
        // In the set's own order: a Set's changes each launch, and the same result went to Otto again.
        let weak = cards.missed.sorted().map { set.cards[$0].front }
            + quiz.answered.filter { set.quiz[$0.key].answer != $0.value }.keys.sorted().map { set.quiz[$0].q }
        return ("📚 \(set.title): \(parts.joined(separator: ", "))" + (weak.isEmpty ? "" : "\nto review: " + weak.joined(separator: " · ")))
    }
}

/// Everything about a set you'd want back after closing it. Which side of a card is up isn't kept.
struct StudyProgress: Codable, Equatable {
    var mode = 0
    var cards = CardsRun()
    var quiz = QuizRun()
    /// The card and question counts it was saved against.
    var size: [Int] = []
    /// The last result Done sent to Otto.
    var sent: String? = nil
    var isEmpty: Bool { cards.seen == 0 && quiz.answered.isEmpty }
}

struct CardsRun: Codable, Equatable {
    var queue: [Int]? = nil
    var flipped = false
    var known: Set<Int> = []
    var missed: Set<Int> = []
    var seen: Int { known.count + missed.count }
    private enum CodingKeys: String, CodingKey { case queue, known, missed }
}

/// Flip a card, then say whether you knew it. Missed cards come back three cards later
/// until each one is known.
private struct CardsPane: View {
    let cards: [StudySet.Card]
    @Binding var run: CardsRun
    /// Reduce Motion: the card cross-fades to its other side instead of turning over.
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var finished = 0

    var body: some View {
        let queue = run.queue ?? Array(cards.indices)
        VStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Segments(on: run.known.count, of: cards.count)
                Text("\(run.known.count) of \(cards.count) known").font(.subheadline).foregroundStyle(Color.quietInk).monospacedDigit()
                    .contentTransition(still ? .opacity : .numericText(value: Double(run.known.count)))
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
            if let i = queue.first {
                let c = cards[i]
                side(run.flipped ? c.back : c.front)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(Color.card, in: .rect(cornerRadius: 32, style: .continuous))
                    .rotation3DEffect(.degrees(run.flipped && !still ? 180 : 0), axis: (0, 1, 0)).scaleEffect(x: run.flipped && !still ? -1 : 1)
                    .contentShape(.rect)
                    .onTapGesture { withAnimation(still ? .easeInOut(duration: 0.2) : .snappy) { run.flipped.toggle() } }
                    // To VoiceOver the card is a button that says which side is up and what a tap does.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(run.flipped ? "Answer: \(c.back)" : "Question: \(c.front)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(run.flipped ? "Shows the question" : "Shows the answer")
                    .accessibilityAction { run.flipped.toggle() }
                    // What's left of the pile, under it: two at most.
                    .background(alignment: .bottom) {
                        ZStack {
                            ForEach(1..<max(1, min(queue.count, 3)), id: \.self) { k in
                                RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Color.card.opacity(1 - Double(k) * 0.35))
                                    .padding(.horizontal, CGFloat(k) * 14).offset(y: CGFloat(k) * 10)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24)
                    // The next card comes in from the right and the one done with goes left, like a pile being
                    // worked through; under Reduce Motion they cross-fade.
                    .id(queue.count * 1000 + i)
                    .transition(still ? .opacity : .asymmetric(insertion: .offset(x: 40).combined(with: .opacity),
                                                              removal: .offset(x: -40).combined(with: .opacity)))
                if run.flipped {
                    HStack(spacing: 12) {
                        Button { next(queue, knew: false) } label: { Text("Again").frame(maxWidth: .infinity) }.quietButton()
                        Button { next(queue, knew: true) } label: { Text("Knew it").frame(maxWidth: .infinity) }
                            .mainButton()
                    }
                    .font(.headline).controlSize(.large).padding(.horizontal, 16)
                } else {
                    Text("Tap to flip").foregroundStyle(Color.quietInk).frame(height: 50)
                }
            } else {
                // The check bounces once as the pile runs out.
                ContentUnavailableView {
                    Label("All known", systemImage: "checkmark.circle").symbolEffect(.bounce, value: finished)
                } description: { Text(run.missed.isEmpty ? "First try." : "\(run.missed.count) took more than one go.") }
                .onAppear { finished += 1 }
                Button("Start over") { run = CardsRun() }.font(.headline).quietButton().controlSize(.large)
            }
        }
        .padding(.bottom)
        .symbolEffectsRemoved(still)
        .sensoryFeedback(.selection, trigger: run.seen)
    }

    /// The side that's up. One too long for the card scrolls, each side from its top.
    private func side(_ text: String) -> some View {
        let words = Text(text)
            .font(size: run.flipped ? 24 : 32, weight: run.flipped ? .regular : .semibold, relativeTo: .title).tracking(-0.4)
            .multilineTextAlignment(.leading).padding(28)
        return ViewThatFits(in: .vertical) {
            words
            ScrollView { words.frame(maxWidth: .infinity, alignment: .leading) }
                .contentMargins(.vertical, 32, for: .scrollIndicators)   // clear of the card's round corners
                .id(run.flipped)
        }
    }

    private func next(_ queue: [Int], knew: Bool) {
        let i = queue[0]
        withAnimation(still ? .easeInOut(duration: 0.2) : .snappy) {
            run.flipped = false
            if knew { run.known.insert(i); run.queue = Array(queue.dropFirst()) }
            else {
                // Three cards later, not the end of the pile: at the end it read as a skip.
                var rest = Array(queue.dropFirst())
                rest.insert(i, at: min(3, rest.count))
                run.missed.insert(i); run.queue = rest
            }
        }
    }
}

struct QuizRun: Codable, Equatable {
    var at = 0
    var answered: [Int: Int] = [:]
}

private struct QuizPane: View {
    let quiz: [StudySet.Question]
    @Binding var run: QuizRun
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var finished = 0

    var body: some View {
        ScrollView {
            // A ZStack, so the question going and the next coming overlap instead of stacking.
            ZStack(alignment: .topLeading) {
                Group {
                    if run.at < quiz.count { question(run.at) } else { score }
                }
                .id(run.at)
                // On to the next like a page turning sideways; under Reduce Motion a cross-fade.
                .transition(still ? .opacity : .asymmetric(insertion: .offset(x: 40).combined(with: .opacity),
                                                          removal: .offset(x: -40).combined(with: .opacity)))
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .symbolEffectsRemoved(still)
        // On the pane, which is there before any answer: on the Next button, which comes with the answer, it never fired.
        .sensoryFeedback(trigger: run.answered) { old, new in
            guard let (q, o) = new.first(where: { old[$0.key] == nil }) else { return nil }
            return quiz[q].answer == o ? .success : .error
        }
    }

    private func question(_ at: Int) -> some View {
        let q = quiz[at], picked = run.answered[at]
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                Segments(on: at + (picked == nil ? 0 : 1), of: quiz.count)
                Text("\(at + 1) of \(quiz.count)").font(.subheadline).foregroundStyle(Color.quietInk).monospacedDigit()
            }
            Text(q.q).font(size: 28, weight: .semibold, relativeTo: .title).tracking(-0.4).padding(.top, 14).padding(.bottom, 14)
            ForEach(q.options.indices, id: \.self) { o in
                Button { if picked == nil { withAnimation(.snappy) { run.answered[at] = o } } } label: {
                    HStack(spacing: 14) {
                        // Its letter, so an answer can be said as well as tapped.
                        Text(String(UnicodeScalar(UInt8(65 + o % 26)))).font(size: 15, weight: .semibold, relativeTo: .subheadline)
                            .frame(width: 32, height: 32).background(Color.raised, in: .rect(cornerRadius: 10, style: .continuous)).accessibilityHidden(true)
                        Text(q.options[o]).font(size: 17, weight: .medium, relativeTo: .body).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        // The right one's check draws itself in; the wrong pick gets a cross (and a shake, below).
                        if picked != nil, o == q.answer {
                            Image(systemName: "checkmark.circle").foregroundStyle(Color.greenInk)
                                .transition(still ? AnyTransition.opacity : AnyTransition(.symbolEffect(.drawOn)))
                        } else if o == picked {
                            Image(systemName: "xmark.circle").foregroundStyle(Color.redInk)
                                .transition(still ? AnyTransition.opacity : AnyTransition(.symbolEffect(.drawOn)))
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.leading, 12).padding(.trailing, 16).frame(minHeight: 60)
                    .background(fill(o, q, picked), in: .rect(cornerRadius: 20, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.press)
                // A wrong pick shakes its head, side to side and still, over 0.4 s. The red and the cross say it too.
                .keyframeAnimator(initialValue: CGFloat(0), trigger: picked == o && o != q.answer && !still) { row, x in
                    row.offset(x: x)
                } keyframes: { _ in
                    // The trigger only ever turns on (a new question is a new row), so this never plays backwards.
                    KeyframeTrack {
                        SpringKeyframe(-9, duration: 0.08, spring: .snappy)
                        SpringKeyframe(8, duration: 0.09, spring: .snappy)
                        SpringKeyframe(-5, duration: 0.09, spring: .snappy)
                        SpringKeyframe(0, duration: 0.14, spring: .smooth)
                    }
                }
                .accessibilityValue(picked == nil ? "" : o == q.answer ? "Correct" : o == picked ? "Wrong" : "")
                .rise(o)
            }
            if let picked {
                if let why = q.why { Text(why).foregroundStyle(Color.quietInk).padding(.top, 6).rise(0) }
                Button { withAnimation(.snappy) { run.at += 1 } } label: {
                    Text(at + 1 < quiz.count ? "Next" : "See score").font(.headline).frame(maxWidth: .infinity)
                }
                .mainButton().controlSize(.large)
                .padding(.top, 10)
                .rise(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var score: some View {
        let right = run.answered.filter { quiz[$0.key].answer == $0.value }.count
        return VStack {
            // The star (all right) or the list bounces once as the score comes up.
            ContentUnavailableView {
                Label("\(right) / \(quiz.count)", systemImage: right == quiz.count ? "star.fill" : "checklist")
                    .symbolEffect(.bounce, value: finished)
            } description: { Text("Done sends the result to Otto.") }
            .onAppear { finished += 1 }
            Button("Try again") { withAnimation(.snappy) { run = QuizRun() } }.font(.headline).quietButton().controlSize(.large).frame(maxWidth: .infinity)
        }
    }

    private func fill(_ o: Int, _ q: StudySet.Question, _ picked: Int?) -> Color {
        guard let picked else { return Color.panel }
        if o == q.answer { return .greenTint }
        return o == picked ? .redTint : Color.panel
    }
}

/// How far along: a segment for each, the ones behind you filled, each taking its colour a beat after the one before it.
struct Segments: View {
    let on: Int, of: Int
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(spacing: of > 24 ? 2 : 4) {
            ForEach(0..<max(of, 1), id: \.self) { i in
                Capsule().fill(i < on ? Color.primary : .raised).frame(height: 6)
                    .animation(still ? nil : .spring(duration: 0.3, bounce: 0).delay(Double(max(0, i - on + 1)) * 0.04), value: on)
            }
        }
        .accessibilityHidden(true)
    }
}
