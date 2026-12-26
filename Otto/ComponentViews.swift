import SwiftUI
import UniformTypeIdentifiers

// How a component is drawn (Components.swift): one card for all of them, in the thread where the bubble would be. Each
// has one main thing on it, at most two lines of small text and at most one filled button; a status is an icon and a
// word. Long lists show their first three and open the rest on a sheet.

struct ComponentView: View {
    let message: Message
    let kind: Component.Kind
    let press: (ActionButton) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { inner }
            .padding(16)
            .ottoCard(width: nil)
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var inner: some View {
        let buttons = message.buttons
        switch kind {
        case let .code(from, code, expires): CodeCard(from: from, code: code, expires: expires)
        case let .login(from, opens, expires): LoginCard(from: from, opens: opens, expires: expires, buttons: buttons, press: press)
        case let .masked(from): CodeCard(from: from, code: "", expires: .distantPast)   // as the code's own card is once it ran out
        case let .limit(provider, window, left, resets): LimitCard(provider: provider, window: window, left: left, resets: resets)
        case let .down(why, resets, kept, detail): DownCard(why: why, resets: resets, kept: kept, detail: detail)
        case let .back(from, to, late): BackCard(from: from, to: to, late: late)
        case let .tidy(merged, rewritten, removed, _): TidyCard(merged: merged, rewritten: rewritten, removed: removed, see: buttons.first, press: press)
        case let .rules(total, unused): RulesCard(total: total, rules: unused, others: rowless(buttons).filter(\.deletes), message: message, press: press)
        case let .prs(count, items): PullsCard(count: count, items: items, message: message, press: press)
        case let .restart(steps): RestartCard(steps: steps)
        case let .update(why): UpdateCard(why: why)
        case let .advisory(items): AdvisoryCard(items: items, press: press)
        case let .service(name, up, since, detail): ServiceCard(name: name, up: up, since: since, detail: detail)
        case let .browsers(count, gb): BrowsersCard(count: count, gb: gb)
        case let .charges(filed, open, categories): ChargesCard(filed: filed, open: open, categories: categories, message: message, press: press)
        case let .week(from, stats, items): WeekCard(from: from, stats: stats, items: items)
        case let .due(title, when, timed, place, amount): DueCard(title: title, when: when, timed: timed, place: place, amount: amount)
        case let .chapters(subject, _, date, says): ChaptersCard(subject: subject, date: date, says: says, message: message)
        case let .slower(title, quietRuns, _): SlowerCard(title: title, quietRuns: quietRuns)
        case let .quiet(now, suggested): QuietCard(now: now, suggested: suggested)
        case let .pair(code, app, access, expires): PairCard(code: code, app: app, access: access, expires: expires, buttons: buttons, press: press)
        case let .done(what): Text(what)   // drawn as a line of the thread (DoneLine)
        case let .note(about, topic, tone, text): NoteCard(about: about, topic: topic, tone: tone, text: text)
        }
        // Whatever the rows or the card above didn't place: the first commits, the rest stand back.
        let left = loose(buttons)
        if !left.isEmpty { Choices(buttons: left, press: press) }
    }

    /// The buttons no part of the component has taken.
    private func loose(_ all: [ActionButton]) -> [ActionButton] {
        switch kind {
        case .login, .tidy, .pair, .charges: []
        case .rules: rowless(all).filter { !$0.deletes }   // on the card's own sheet
        case .prs: rowless(all)
        default: all
        }
    }
    /// The ones about no row of it.
    private func rowless(_ all: [ActionButton]) -> [ActionButton] { all.filter { message.component?.row(of: $0.data ?? "") == nil } }
}

/// Something settled, as a quiet line down the middle of the thread: "Kept as it is".
struct DoneLine: View {
    let what: String
    let time: String
    /// Right under a Stamp, which already has the spacing above.
    let afterStamp: Bool
    var symbol = "checkmark"
    /// Whose doing, for VoiceOver; nil when the line says so.
    var from: String? = "Otto"
    var body: some View {
        Text("\(Text(Image(systemName: symbol)).fontWeight(.semibold)) \(Text(verbatim: what.capitalizedFirst))")
            .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
            .multilineTextAlignment(.center).lineLimit(4)
            .frame(maxWidth: .infinity).padding(.horizontal, 24)
            .padding(.top, afterStamp ? 2 : 12).padding(.bottom, 8)
            .accessibilityLabel("\(from.map { "\($0): " } ?? "")\(what), \(time)")
    }
}

/// Over a message that waited for you: why it did.
struct HeldLine: View {
    let held: Held
    var body: some View {
        Text("\(Text(Image(systemName: icon)))\u{00A0} \(held.words)")
            .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk)
            .padding(.leading, Bubble.h)   // where the bubble's own words start
    }
    private var icon: String {
        switch held.reason { case "talking": "phone"; case "away": "moon.zzz"; default: "clock" }
    }
}

// MARK: - Shared pieces

private func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

/// "Today at 14:30", "Tomorrow", "Tue 15 Dec at 9:00": a moment as you'd say it, its time only when it has one.
private func moment(_ d: Date, timed: Bool = true) -> String {
    let cal = Calendar.current
    let day = cal.isDateInToday(d) ? "Today" : cal.isDateInTomorrow(d) ? "Tomorrow" : cal.isDateInYesterday(d) ? "Yesterday"
        : d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    return timed ? "\(day) at \(d.formatted(date: .omitted, time: .shortened))" : day
}
/// The same inside a sentence.
private func said(_ d: Date, timed: Bool = true) -> String {
    let m = moment(d, timed: timed)
    return ["Today", "Tomorrow", "Yesterday"].contains { m.hasPrefix($0) } ? m.prefix(1).lowercased() + m.dropFirst() : m
}

/// "14:02" for a time today, the day with it for any other: "since 14:02", "from yesterday at 23:10".
private func clock(_ d: Date) -> String { Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : said(d) }

/// A component's buttons: the one that commits filled, the rest quiet beside it while they fit. A third goes under the
/// first with the second, so the filled one is never squeezed.
private struct Choices: View {
    let buttons: [ActionButton]
    /// None of them filled, where saying yes shouldn't be the easy tap (PairCard).
    var plain = false
    let press: (ActionButton) -> Void
    var body: some View {
        VStack(spacing: 8) {
            if buttons.count == 2 {
                ButtonRow { one(buttons[0], main: true); one(buttons[1]) }
            } else {
                if let first = buttons.first { one(first, main: true) }
                let rest = Array(buttons.dropFirst())
                if rest.count == 2 {
                    ButtonRow { one(rest[0]); one(rest[1]) }
                } else {
                    ForEach(rest) { one($0) }
                }
            }
        }
        .padding(.top, 2)
    }
    @ViewBuilder private func one(_ b: ActionButton, main: Bool = false) -> some View {
        let button = Button { press(b) } label: { Text(b.words).frame(maxWidth: .infinity) }
            .font(size: 16, weight: .semibold, relativeTo: .callout).controlSize(.large).accessibilityHint(b.tapHint)
        if b.refuses || b.deletes { button.quietButton(ink: .redInk) } else if main, !plain { button.mainButton() } else { button.quietButton() }
    }
}

private extension ActionButton {
    /// Takes a rule away for good.
    var deletes: Bool { data?.hasPrefix("delete rule ") == true }
    /// Turns an app away that asks to connect: never the filled one, and in red.
    var refuses: Bool { data?.hasPrefix("pair no ") == true }
}

/// A row's own small button, quiet however many rows there are.
private struct SmallButton: View {
    let text: String
    var symbol: String? = nil
    var ink = Color.primary
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(text)
                if let symbol { Image(systemName: symbol).font(size: 12, weight: .semibold, relativeTo: .caption).contentTransition(.symbolEffect(.replace)) }
            }
            .font(size: 15, weight: .medium, relativeTo: .subheadline).foregroundStyle(ink)
            .multilineTextAlignment(.leading).padding(.horizontal, 14).padding(.vertical, 7).frame(minHeight: 36).background(Color.raised, in: .capsule)
            .padding(.vertical, 4).contentShape(.rect).padding(.vertical, -4)
        }
        .buttonStyle(.press)
    }
}

/// What became of a row you answered.
private struct Settled: View {
    let label: String
    var body: some View {
        Text("\(Text(Image(systemName: "checkmark")).fontWeight(.semibold)) \(Text(verbatim: words))")
            .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
    }
    /// Otto carries it out after the tap, so it was asked for, not done.
    private var words: String {
        switch label.lowercased().split(whereSeparator: { " :".contains($0) }).first {
        case nil: "Answered"   // on another device: history says only that it was
        case "delete": "Asked to delete it"
        case "merge": "Asked to merge it"
        case "close": "Asked to close it"
        case "keep": "Asked to keep it"
        default: label
        }
    }
}

/// A line that opens the rest on a sheet.
private struct Behind<Content: View>: View {
    let label: String
    let title: String
    @ViewBuilder let content: Content
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 6) {
                Text(label).font(size: 15, weight: .medium, relativeTo: .subheadline).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                Image(systemName: "chevron.right").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(Color.faintInk).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.vertical, 8).contentShape(.rect).padding(.vertical, -8)
        }
        .buttonStyle(.press)
        #if DEBUG
        // `-componentOpen <title>`: the sheet up from the start, for screenshots.
        .onAppear { if UserDefaults.standard.string(forKey: "componentOpen") == title { open = true } }
        #endif
        .sheet(isPresented: $open) {
            NavigationStack {
                PageScroll(spacing: 22) { content }
                    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { open = false }.tint(.primary) } }
            }
            .readingSheet()
            .presentationDragIndicator(.visible)
        }
    }
}

/// Words behind a press, as they came.
private struct Paragraph: View {
    let text: AttributedString
    init(_ text: String) { self.text = AttributedString(text.capitalizedFirst) }
    /// With its links marked.
    init(linked text: AttributedString) { self.text = text }
    var body: some View {
        Text(text).font(size: 17, relativeTo: .body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The first three of a list, and the whole of it a press away. Four are shown as four: a sheet for one more is no saving.
private struct FirstFew<Item: Identifiable, Line: View>: View {
    let items: [Item]
    let title: String
    @ViewBuilder let line: (Item) -> Line
    var body: some View {
        VStack(alignment: .leading, spacing: 18) { ForEach(items.prefix(items.count > 4 ? 3 : 4)) { line($0) } }
        if items.count > 4 { Behind(label: "Show all \(items.count)", title: title) { ForEach(items) { line($0) } } }
    }
}

/// Draws one way until a moment, and the other from that second on.
private struct Until<Content: View>: View {
    let end: Date?
    @ViewBuilder let content: (Bool) -> Content
    @State private var past = false
    var body: some View {
        content(past || end.map { $0 <= .now } ?? false)
            .task(id: end) {
                past = false
                guard let end, end > .now else { return }
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
                if !Task.isCancelled { past = true }
            }
    }
}

/// How long something still holds.
struct TimeLeft: View {
    let end: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { c in
            Text(verbatim: words(Int(end.timeIntervalSince(c.date).rounded(.up))))
        }
        .font(size: 14, relativeTo: .subheadline).monospacedDigit().foregroundStyle(Color.quietInk)
    }
    private func words(_ left: Int) -> String {
        if left <= 0 { return "Expired" }
        if left < 60 { return "\(left) s left" }
        return left < 3600 ? "\((left + 59) / 60) min left" : "Until \(said(end))"
    }
}

/// A code as you read it off: large, its digits in two halves.
private struct Figure: View {
    let code: String
    var body: some View {
        Text(shown).font(size: 38, weight: .semibold, relativeTo: .largeTitle).monospacedDigit().tracking(0.5)
            .lineLimit(1).minimumScaleFactor(0.4)
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
    private var shown: String {
        guard code.allSatisfy(\.isNumber), (6...8).contains(code.count), code.count.isMultiple(of: 2) else { return code }
        return "\(code.prefix(code.count / 2)) \(code.suffix(code.count / 2))"
    }
}

// MARK: - Each of them

private struct CodeCard: View {
    let from: String?, code: String, expires: Date?
    @Environment(\.dynamicTypeSize) private var type
    @State private var copied = 0
    @State private var fresh = false
    var body: some View {
        Until(end: expires) { over in
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(from.map { "Code from \($0)" } ?? "Your code").font(size: 16, weight: .semibold, relativeTo: .callout)
                        .lineLimit(type.isAccessibilitySize ? nil : 2)
                    // Run out, it isn't left lying in the thread to be read.
                    Figure(code: over ? "••••••" : code).foregroundStyle(over ? Color.faintInk : .primary).accessibilityHidden(over)
                    if let expires { TimeLeft(end: expires) }
                }
                if !over {
                    Button {
                        // Gone from the clipboard with the code, in two minutes at most, and never synced to the Mac's (as the drawer copies it).
                        let until = min(expires ?? .distantFuture, Date().addingTimeInterval(120))
                        UIPasteboard.general.setItems([[UTType.plainText.identifier: code]], options: [.expirationDate: until, .localOnly: true])
                        copied += 1
                    } label: {
                        Label(fresh ? "Copied" : "Copy code", systemImage: fresh ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace)).frame(maxWidth: .infinity)
                    }
                    .font(size: 16, weight: .semibold, relativeTo: .callout).controlSize(.large).mainButton()
                    .sensoryFeedback(.success, trigger: copied)
                    .task(id: copied) {
                        guard copied > 0 else { return }
                        withAnimation(.snappy) { fresh = true }
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation(.snappy) { fresh = false }
                    }
                }
            }
        }
    }
}

/// A sign-in link out of a mail. The site it opens is the part to read, so it's never cut. The link is only in the message's
/// button: a message without one has lost it, and there's no time left to tell.
private struct LoginCard: View {
    let from: String?, opens: String, expires: Date
    let buttons: [ActionButton]
    let press: (ActionButton) -> Void
    var body: some View {
        Until(end: expires) { over in
            VStack(alignment: .leading, spacing: 14) {
                CardHead(symbol: "key.fill", title: from.map { "Sign-in link from \($0)" } ?? "Sign-in link") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Opens \(opens)").font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                        if over || !buttons.isEmpty { TimeLeft(end: expires) }
                    }
                }
                if !over, !buttons.isEmpty { Choices(buttons: buttons, press: press) }
            }
        }
    }
}

private struct LimitCard: View {
    let provider: String?, window: String?, left: Double, resets: Date?
    var body: some View {
        CardHead(symbol: "gauge.with.dots.needle.50percent", title: ([provider, window].compactMap { $0 } + ["limit"]).joined(separator: " ").capitalizedFirst,
                 line: resets.map { $0 > .now ? "Resets \(said($0))" : "Past the reset time" })
        VStack(alignment: .leading, spacing: 10) {
            // Rounded down, never up: "1% left" with nothing left would be wrong the one way that matters.
            Text("\(Int((left * 100).rounded(.down)))% left").font(size: 30, weight: .semibold, relativeTo: .largeTitle).monospacedDigit()
            Meter(share: left, height: 10)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DownCard: View {
    let why: Component.Down, resets: Date?, kept: Bool, detail: String?
    var body: some View {
        let (symbol, title) = switch why {
        case .limit: ("hourglass", "Otto reached its limit")
        case .error: ("exclamationmark.triangle", "Otto hit a problem")
        case .offline: ("wifi.slash", "Otto is offline")
        }
        let line = [kept ? "Your message is kept." : nil, resets.flatMap { $0 > .now ? "Limit resets \(said($0))." : nil }].compactMap { $0 }.joined(separator: " ")
        CardHead(symbol: symbol, title: title, line: line)
        if let detail { Behind(label: "What happened", title: "What happened") { Paragraph(detail) } }
    }
}

private struct BackCard: View {
    let from: Date, to: Date, late: [String]
    var body: some View {
        let long = Duration.seconds(to.timeIntervalSince(from)).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2, fractionalPart: .hide(rounded: .down)))
        let sameDay = Calendar.current.isDate(from, inSameDayAs: to)
        CardHead(symbol: "checkmark.circle", title: "Otto is back after \(long)",
                 line: "Offline from \(clock(from)) to \(sameDay ? to.formatted(date: .omitted, time: .shortened) : said(to))")
        if !late.isEmpty {
            Behind(label: plural(late.count, "delayed item", "delayed items"), title: "Delayed items") {
                ForEach(Array(late.enumerated()), id: \.offset) { Paragraph($0.element) }
            }
        }
    }
}

private struct TidyCard: View {
    let merged: Int, rewritten: Int, removed: Int
    let see: ActionButton?
    let press: (ActionButton) -> Void
    @Environment(OttoStore.self) private var store
    var body: some View {
        let parts = [(merged, "merged"), (rewritten, "rewritten"), (removed, "removed")].filter { $0.0 > 0 }.map { "\($0.0.formatted()) \($0.1)" }
        // The Mac lists the changes when asked; once it has been, the memories themselves.
        Button { if let see { press(see) } else { store.openPage = "Memory" } } label: {
            HStack(spacing: 8) {
                CardHead(symbol: "brain", title: "Otto tidied its memory", line: parts.isEmpty ? "No changes needed" : parts.joined(separator: ", "))
                Image(systemName: "chevron.right").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(Color.faintInk).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityHint("Shows the changes")
    }
}

private struct RulesCard: View {
    let total: Int?, rules: [Component.Rule]
    /// Delete on rules you do use, which the full review brings along.
    let others: [ActionButton]
    let message: Message
    let press: (ActionButton) -> Void
    var body: some View {
        let title = rules.count == 1 ? "A rule you don’t use any more" : "\(rules.count) rules you don’t use any more"
        CardHead(symbol: "text.badge.xmark", title: title, line: total.map { "Out of \($0.formatted())" })
        FirstFew(items: rules, title: "Rules you don’t use") { rule in
            row(rule.title, [rule.scope?.capitalizedFirst, rule.lastUsed.map { "last used \(said($0, timed: false))" } ?? "never used"].compactMap { $0 }.joined(separator: ", ").capitalizedFirst) {
                if let used = message.used?[rule.id] { Settled(label: used) }
                else {
                    HStack(spacing: 8) {
                        ForEach(message.buttons.about(rule.id)) { b in
                            SmallButton(text: b.verb, ink: b.deletes ? .redInk : .primary) { press(b) }
                                .accessibilityLabel("\(b.verb): \(rule.title)")
                        }
                    }
                }
            }
        }
        if !others.isEmpty {
            Behind(label: "Rules you do use", title: "Rules you do use") {
                ForEach(others) { b in
                    row(b.label.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? b.label, nil) {
                        SmallButton(text: b.verb, ink: .redInk) { press(b) }.accessibilityLabel(b.words)
                    }
                }
            }
        }
    }
    private func row(_ title: String, _ line: String?, @ViewBuilder _ foot: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title.capitalizedFirst).font(size: 16, relativeTo: .callout).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                if let line { Text(line).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk) }
            }
            foot()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PullsCard: View {
    let count: Int, items: [Component.Pull]
    let message: Message
    let press: (ActionButton) -> Void
    var body: some View {
        CardHead(symbol: "arrow.triangle.branch", title: count == 1 ? "A pull request is waiting" : "\(count.formatted()) pull requests are waiting",
                 line: count > items.count ? "Showing the oldest \(items.count)" : nil)
        FirstFew(items: items, title: "Pull requests") { p in
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title).font(size: 16, relativeTo: .callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    line(p).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
                }
                if let used = message.used?[p.id] { Settled(label: used) }
                else {
                    let all = message.buttons.about(p.id)
                    if let main = all.first(where: { $0.data == p.action }) ?? all.first {
                        HStack(spacing: 8) {
                            SmallButton(text: main.verb) { press(main) }.accessibilityLabel("\(main.verb): \(p.title)")
                            // Merge shows, and Close waits a press further in.
                            let rest = all.filter { $0 != main }
                            if !rest.isEmpty {
                                Menu { ForEach(rest) { b in Button(b.verb) { press(b) } } } label: {
                                    Image(systemName: "ellipsis").font(size: 15, weight: .medium, relativeTo: .subheadline).foregroundStyle(Color.primary)
                                        .frame(minWidth: 44, minHeight: 36).background(Color.raised, in: .capsule)
                                        .padding(.vertical, 4).contentShape(.rect).padding(.vertical, -4)
                                }
                                .accessibilityLabel("More for \(p.title)")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func line(_ p: Component.Pull) -> Text {
        let facts = "\(p.repo) #\(p.n)" + (p.days.map { ", \(plural($0, "day", "days")) old" } ?? "")
        guard let state = p.state?.capitalizedFirst else { return Text(facts) }
        let s = state.lowercased()
        let icon = s.contains("conflict") || s.contains("fail") ? "exclamationmark.triangle" : s.contains("clean") || s.contains("ready") || s.contains("pass") ? "checkmark.circle" : "circle.dotted"
        return Text("\(Text(Image(systemName: icon))) \(Text(verbatim: "\(state), \(facts)"))")
    }
}

private struct RestartCard: View {
    let steps: [String]
    var body: some View {
        CardHead(symbol: "arrow.clockwise", title: "Otto needs a restart", line: steps.count == 1 ? nil : "\(steps.count) steps on your Mac")
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in Step(n: i + 1, text: step) }
        }
    }

    private struct Step: View {
        let n: Int, text: String
        @State private var copied = false
        /// What to type: the words in backticks, or a slash command.
        private var command: String? {
            if let m = text.firstMatch(of: /`([^`\n]+)`/) { return String(m.output.1) }
            // "In my terminal, type /mcp." A path has more slashes in it, and isn't one.
            return text.firstMatch(of: /(?:^|\s)(\/[A-Za-z][\w:\-]*)(?=[\s.,;]|$)/).map { String($0.output.1) }
        }
        private var words: Text {
            guard let command, let r = text.range(of: text.contains("`") ? "`\(command)`" : command) else { return Text(text) }
            return Text("\(Text(verbatim: String(text[..<r.lowerBound])))\(Text(verbatim: command).font(.system(.callout, design: .monospaced)).fontWeight(.semibold))\(Text(verbatim: String(text[r.upperBound...])))")
        }
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(n, format: .number).font(size: 14, weight: .semibold, relativeTo: .subheadline).monospacedDigit().foregroundStyle(Color.quietInk)
                    .frame(minWidth: 16, alignment: .leading)
                words.font(size: 16, relativeTo: .callout).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if let command {
                    Button {
                        UIPasteboard.general.string = command
                        withAnimation(.snappy) { copied = true }
                        Task { try? await Task.sleep(for: .seconds(2)); withAnimation(.snappy) { copied = false } }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(size: 15, weight: .medium, relativeTo: .subheadline).foregroundStyle(Color.primary)
                            .contentTransition(.symbolEffect(.replace)).frame(width: 28, height: 24)
                            .padding(10).contentShape(.rect).padding(-10)
                    }
                    .buttonStyle(.press)
                    .sensoryFeedback(.success, trigger: copied) { _, on in on }
                    .accessibilityLabel(copied ? "Copied" : "Copy \(command)")
                }
            }
        }
    }
}

private struct UpdateCard: View {
    let why: [String]
    var body: some View {
        CardHead(symbol: "exclamationmark.triangle", title: "The update failed")
        if !why.isEmpty {
            Behind(label: why.count == 1 ? "What went wrong" : "\(why.count) problems", title: "What went wrong") {
                ForEach(Array(why.enumerated()), id: \.offset) { Paragraph($0.element) }
            }
        }
    }
}

private struct AdvisoryCard: View {
    let items: [Component.Advisory]
    let press: (ActionButton) -> Void
    var body: some View {
        CardHead(symbol: "shield.lefthalf.filled", title: items.count == 1 ? "Security risk in one package" : "Security risks in \(items.count) packages")
        FirstFew(items: items, title: "Security risks") { a in
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text([a.package, a.version].compactMap { $0 }.joined(separator: " ")).font(size: 16, weight: .semibold, relativeTo: .callout).lineLimit(2)
                    grade(a).font(size: 14, relativeTo: .subheadline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                if let url = a.url {
                    SmallButton(text: "Read more on \(url.host() ?? "the web")", symbol: "arrow.up.forward") { press(ActionButton(label: "Read about it", data: nil, url: url.absoluteString)) }
                        .accessibilityLabel("Read the notice about \(a.package)").accessibilityHint("Opens in your browser")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    /// How bad, by icon and word, then the one line on it.
    private func grade(_ a: Component.Advisory) -> Text {
        let bad = ["critical", "high"].contains(a.severity.lowercased())
        let mark = Text("\(Text(Image(systemName: bad ? "exclamationmark.octagon.fill" : "exclamationmark.triangle"))) \(Text(verbatim: a.severity.capitalizedFirst))")
            .fontWeight(.semibold).foregroundStyle(bad ? Color.redInk : .primary)
        guard let s = a.summary else { return mark }
        return Text("\(mark)\(Text(verbatim: ". \(s.capitalizedFirst)").foregroundStyle(Color.quietInk))")
    }
}

/// Changes where it is when the service comes back (an edit of the same message), with no second message.
private struct ServiceCard: View {
    let name: String, up: Bool, since: Date?, detail: String?
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        // The name is the title and the state the line, so a plural name reads right in both.
        let state = up ? "Working again" : "Not responding"
        HStack(alignment: .top, spacing: 12) {
            GlyphTile(symbol: up ? "checkmark.circle" : "exclamationmark.triangle", tint: up ? .greenInk : .redInk)
                .contentTransition(still ? .opacity : .symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(name.capitalizedFirst).font(size: 16, weight: .semibold, relativeTo: .callout).lineLimit(3)
                Text(since.map { "\(state) since \(clock($0))" } ?? state).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
            }
            .contentTransition(.opacity)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .animation(.snappy, value: up)
        .accessibilityElement(children: .combine)
        if !up, let detail { Behind(label: "What happened", title: name.capitalizedFirst) { Paragraph(detail) } }
    }
}

private struct BrowsersCard: View {
    let count: Int, gb: Double?
    var body: some View {
        CardHead(symbol: "macwindow.on.rectangle", title: count == 1 ? "A browser was left open" : "\(count.formatted()) browsers were left open",
                 line: gb.map { "Using \($0.formatted(.number.precision(.fractionLength(0...1)))) GB of memory" })
    }
}

/// What each charge was: a merchant a row with its own choice, one choice for all of them, and one button that files them.
private struct ChargesCard: View {
    let filed: [Component.Merchant], open: [Component.Merchant], categories: [String]
    let message: Message
    let press: (ActionButton) -> Void
    @Environment(OttoStore.self) private var store
    @State private var picks: [Int: String] = [:]

    /// The message's button that files them all as `category` ("all food").
    private func all(_ category: String) -> ActionButton? {
        message.buttons.first { [category.lowercased(), "all \(category.lowercased())"].contains($0.label.lowercased()) }
    }
    private var others: [ActionButton] { message.buttons.filter { b in !categories.contains { all($0) == b } } }

    var body: some View {
        let n = open.reduce(0) { $0 + $1.count }
        CardHead(symbol: "creditcard", title: open.isEmpty ? "Sorted charges from \(plural(filed.count, "place", "places"))" : n == 1 ? "What was this charge for?" : "What were these \(n.formatted()) charges for?")
        if !open.isEmpty {
            FirstFew(items: open, title: "Charges to sort") { m in
                let used = message.used?["charges"]
                row(m.name.capitalizedFirst, m.count > 1 ? "\(m.count.formatted()) charges" : nil) {
                    if used == nil, !categories.isEmpty {
                        choice(picks[m.id] ?? "Choose") { picks[m.id] = $0 }.accessibilityLabel("\(m.name): \(picks[m.id] ?? "choose a category")")
                    }
                }
            }
            if let sent = message.used?["charges"] { Settled(label: sent.lowercased().hasPrefix("skip") ? "Skipped" : sent.capitalizedFirst) }
            else if !message.buttons.isEmpty || !categories.isEmpty { foot }
        }
        if !filed.isEmpty {
            Behind(label: "Automatically sorted charges from \(plural(filed.count, "place", "places"))", title: "Sorted automatically") {
                ForEach(filed) { m in
                    row(m.name.capitalizedFirst, m.count > 1 ? "\(m.count.formatted()) charges" : nil) { Text(m.category?.capitalizedFirst ?? "").foregroundStyle(Color.quietInk) }
                }
            }
        }
    }

    @ViewBuilder private var foot: some View {
        if open.count > 1, !categories.isEmpty {
            let same = Set(open.map { picks[$0.id] })
            row("All charges", nil, bold: true) {
                choice(same.count == 1 ? (same.first ?? nil) ?? "Choose" : "Mixed") { c in for m in open { picks[m.id] = c } }.accessibilityLabel("All of them")
            }
        }
        ButtonRow { commit }.font(size: 16, weight: .semibold, relativeTo: .callout).controlSize(.large)
    }

    @ViewBuilder private var commit: some View {
        if !categories.isEmpty {
            Button(action: file) { Text(picks.isEmpty ? "Save" : "Save \(picks.count)").frame(maxWidth: .infinity) }.mainButton().disabled(picks.isEmpty)
        }
        ForEach(others) { b in Button { press(b) } label: { Text(b.words).frame(maxWidth: .infinity) }.quietButton() }
    }

    private func row(_ name: String, _ line: String?, bold: Bool = false, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(size: 16, weight: bold ? .semibold : nil, relativeTo: .callout).lineLimit(2)
                if let line { Text(line).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing().font(size: 15, relativeTo: .subheadline)
        }
        .frame(minHeight: 36)
    }
    private func choice(_ shown: String, _ pick: @escaping (String) -> Void) -> some View {
        Menu { ForEach(categories, id: \.self) { c in Button(c.capitalizedFirst) { pick(c) } } } label: { MenuCapsule(text: shown.capitalizedFirst) }
            .layoutPriority(1)
    }

    /// All the same and all of them is the server's own button; anything else goes back in words, a merchant each.
    private func file() {
        let chosen = open.compactMap { m in picks[m.id].map { (m, $0) } }
        if chosen.count == open.count, Set(chosen.map(\.1)).count == 1, let b = chosen.first.flatMap({ all($0.1) }) { return press(b) }
        store.answer(chosen.map { "\($0.0.key): \($0.1)" }.joined(separator: ", "), on: message.id, row: "charges")
    }
}

private struct WeekCard: View {
    let from: Date?, stats: [Component.Figure], items: [Component.Highlight]
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        CardHead(symbol: "calendar", title: "How your week went", line: from.flatMap { f in
            Calendar.current.date(byAdding: .day, value: 6, to: f).map { (f..<$0).formatted(.interval.day().month(.wide)) }
        })
        if !stats.isEmpty {
            // One under the other when a figure needs the room: an amount is never cut.
            let across = type.isAccessibilitySize || stats.contains { $0.value.count > 8 } ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            across {
                ForEach(stats.prefix(3)) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.value).font(size: 24, weight: .semibold, relativeTo: .title2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                        Text(s.label).font(size: 13, relativeTo: .footnote).foregroundStyle(Color.quietInk).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        if !items.isEmpty {
            FirstFew(items: items, title: "Your week") { i in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(i.title).font(size: 16, relativeTo: .callout).lineLimit(3)
                        if let d = i.detail { Text(d.commas.capitalizedFirst).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let v = i.value { Text(v).font(size: 16, weight: .semibold, relativeTo: .callout).monospacedDigit().fixedSize() }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct DueCard: View {
    let title: String, when: Date, timed: Bool, place: String?, amount: String?
    var body: some View {
        // A day without a time is due until it's over.
        let late = timed ? when < .now : when < Calendar.current.startOfDay(for: .now)
        CardHead(symbol: late ? "exclamationmark.circle" : "clock", title: title.capitalizedFirst, line: late ? "Was due \(said(when, timed: timed))" : moment(when, timed: timed)) {
            if place != nil || amount != nil {
                Text([place, amount].compactMap { $0 }.joined(separator: ", ")).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).lineLimit(2)
            }
        }
    }
}

private struct ChaptersCard: View {
    let subject: String, date: Date, says: String?
    let message: Message
    @Environment(OttoStore.self) private var store
    @Environment(\.threadScroller) private var scroller
    @Environment(ComposerUI.self) private var ui: ComposerUI?
    @State private var text = ""
    @FocusState private var typing: Bool
    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var body: some View {
        CardHead(symbol: "book", title: "Which chapters for \(subject), \(said(date, timed: false))?", line: says.map { "The agenda says “\($0)”" })
        if let told = message.used?["chapters"] {
            Settled(label: told)
        } else {
            HStack(spacing: 8) {
                TextField("Chapters", text: $text, axis: .vertical).lineLimit(1...3).focused($typing)
                    .font(size: 16, relativeTo: .callout).submitLabel(.send)
                    .padding(.leading, 14).padding(.vertical, 11)
                    // Enter sends: a field this small has no use for a second line you typed.
                    .onChange(of: text) { _, t in if t.contains("\n") { text = t.replacingOccurrences(of: "\n", with: ""); send() } }
                Button(action: send) { SendArrow() }.buttonStyle(.press).disabled(!ready).opacity(ready ? 1 : 0)
                    .accessibilityLabel("Send the chapters").accessibilityHidden(!ready)
                    .padding(.trailing, 4)
            }
            .background(Color.raised, in: .rect(cornerRadius: 22, style: .continuous))
            .animation(.snappy(duration: 0.2), value: ready)
            .contentShape(.rect).onTapGesture { typing = true }
            // The keyboard comes up over the thread: the card is brought clear of it.
            .onChange(of: typing) { _, on in
                ui?.cardField = on
                if on { scroller?.jump(to: message.id.uuidString) }
            }
            .onDisappear { ui?.cardField = false }
            #if DEBUG
            .onAppear { if ProcessInfo.processInfo.arguments.contains("-componentType") { typing = true } }
            #endif
        }
    }
    private func send() {
        guard ready else { return }
        typing = false
        store.answer(text.trimmingCharacters(in: .whitespacesAndNewlines), on: message.id, row: "chapters")
    }
}

private struct SlowerCard: View {
    let title: String, quietRuns: Int?
    var body: some View {
        CardHead(symbol: "eye", title: "Check “\(title)” less often?", line: quietRuns.map { $0 == 1 ? "Nothing new last time" : "Nothing new in the last \($0.formatted()) checks" })
    }
}

/// Both spans on one bar, noon to noon so a night is in one piece.
private struct QuietCard: View {
    let now: Component.Span, suggested: Component.Span
    var body: some View {
        CardHead(symbol: "moon", title: "Change your quiet hours?")
        VStack(alignment: .leading, spacing: 6) {
            Canvas { ctx, box in
                let lane = (box.height - 9) / 2
                for (i, s) in [now, suggested].enumerated() {
                    let y = 3 + CGFloat(i) * (lane + 3)
                    for (a, b) in Self.pieces(s) {
                        // Never shorter than it's high, and never past the bar's end for it.
                        let long = max((b - a) * (box.width - 6), lane)
                        let r = CGRect(x: min(3 + a * (box.width - 6), box.width - 3 - long), y: y, width: long, height: lane)
                        ctx.fill(Path(roundedRect: r, cornerRadius: lane / 2, style: .continuous), with: .color(i == 0 ? .faintInk : .primary))
                    }
                }
            }
            .frame(height: 29)
            .background(Color.raised, in: .rect(cornerRadius: 9, style: .continuous))
            // Three where five would touch: larger text on a 12-hour clock.
            ViewThatFits(in: .horizontal) { hours([12, 18, 0, 6, 12]); hours([12, 0, 12]) }
                .font(size: 11, relativeTo: .caption2).monospacedDigit().foregroundStyle(Color.quietInk).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
            key("Suggested quiet hours", suggested, .primary)
            key("Quiet hours now", now, .faintInk)
        }
    }
    private func hours(_ marks: [Int]) -> some View {
        HStack(spacing: 0) {
            ForEach(marks.indices, id: \.self) { i in
                if i > 0 { Spacer(minLength: 8) }
                Text(Component.Span.clock(marks[i] * 60)).lineLimit(1).fixedSize()
            }
        }
    }

    private func key(_ name: String, _ s: Component.Span, _ ink: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Capsule().fill(ink).frame(width: 14, height: 6).offset(y: -3).accessibilityHidden(true)
            Text("\(name), \(s.words)").font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
    /// Where a span sits from noon to noon, 0 to 1; one that runs over noon is two pieces.
    static func pieces(_ s: Component.Span) -> [(CGFloat, CGFloat)] {
        let a = CGFloat((s.from + 720) % 1440) / 1440, b = CGFloat((s.to + 720) % 1440) / 1440
        return a < b ? [(a, b)] : b == 0 ? [(a, 1)] : [(a, 1), (0, b)]
    }
}

/// An app asking to be let in. What it calls itself is only its claim and is said as one, all that it would get is
/// spelled out, and every way of saying yes keeps its own words. No button is filled, as on the Mac, and approving asks once
/// more.
private struct PairCard: View {
    let code: String, app: String?, access: String?, expires: Date?
    let buttons: [ActionButton]
    let press: (ActionButton) -> Void
    @State private var asking: ActionButton?
    /// "an app that says it is "Notes"", "a browser claiming to be "https://…"; it gave no name": what's asking, and what it
    /// says of itself, kept as only that.
    private var claim: (what: String, says: String?) {
        guard let app else { return ("An app", nil) }
        for what in ["an app ", "a browser "] where app.hasPrefix(what) {
            let rest = String(app.dropFirst(what.count))
            let title = String(what.dropLast()).capitalizedFirst
            if rest.hasPrefix("that ") { return (title, "It \(rest.dropFirst(5))") }
            if rest.hasPrefix("claiming to be ") { return (title, "It claims to be \(rest.dropFirst(15))") }
        }
        return ("An app", "It calls itself “\(app)”")
    }
    /// The server's words on what it would get, and its warning on its own, which is the part to read.
    private var terms: (gets: String?, warning: String) {
        let own = "Approve only if you see this code on your own screen now."
        guard let all = access?.commas else { return (nil, own) }
        guard let r = all.range(of: "Approve only if") else { return (all, own) }
        let gets = all[..<r.lowerBound].trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ".")))
        return (gets.isEmpty ? nil : gets, String(all[r.lowerBound...]))
    }
    var body: some View {
        Until(end: expires) { over in
            VStack(alignment: .leading, spacing: 14) {
                CardHead(symbol: "lock.shield", title: "\(claim.what) wants to connect to Otto") {
                    VStack(alignment: .leading, spacing: 2) {
                        if let says = claim.says { Text(says.replacing(/"([^"]*)"/) { "“\($0.output.1)”" }) }
                        // The server's own words, in the text's own colour: what the app says of itself stays grey above them.
                        if let gets = terms.gets { Text(verbatim: "It would get \(gets)").foregroundStyle(Color.primary) }
                    }
                    .font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Figure(code: code).foregroundStyle(over ? Color.faintInk : .primary)
                    if let expires { TimeLeft(end: expires) }
                }
                if !over, !buttons.isEmpty {
                    Text(terms.warning).font(size: 16, relativeTo: .callout).fixedSize(horizontal: false, vertical: true)
                    Choices(buttons: buttons.filter { !$0.refuses } + buttons.filter(\.refuses), plain: true) { b in if b.refuses { press(b) } else { asking = b } }
                }
            }
        }
        .confirmationDialog("Is \(code) on your screen?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible, presenting: asking) { b in
            Button(b.words) { press(b) }
            if let deny = buttons.first(where: \.refuses) { Button(deny.words, role: .destructive) { press(deny) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("If you didn’t start this, deny it.") }
    }
}

/// Any line the server says by itself that has no kind of its own: what it's about, and its words. They're the whole
/// message, so a long one shows its start and the rest is a press away, never cut.
private struct NoteCard: View {
    let about: String, topic: String, tone: Component.Tone, text: String
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let title = about.capitalizedFirst
        let long = Component.folds(text, perLine: type.isAccessibilitySize ? 14 : 36)
        CardHead(symbol: Component.symbol(topic), title: title)
        marked.font(size: 16, relativeTo: .callout).tint(.actionInk).lineLimit(long ? 5 : nil).fixedSize(horizontal: false, vertical: true)
        if long { Behind(label: "Show all", title: title) { Paragraph(linked: words).tint(.actionInk) } }
    }
    /// How it went, as a mark before the words that say it: the tile is gone at the largest text sizes, and colour alone isn't enough.
    private var marked: Text {
        switch tone {
        case .info: Text(words)
        case .good: Text("\(mark("checkmark.circle", .greenInk, "Went well"))\u{00A0}\(Text(words))")
        case .bad: Text("\(mark("exclamationmark.triangle", .redInk, "Problem"))\u{00A0}\(Text(words))")
        }
    }
    private func mark(_ symbol: String, _ ink: Color, _ says: String) -> Text {
        Text(Image(systemName: symbol)).accessibilityLabel(Text(says)).fontWeight(.semibold).foregroundStyle(ink)
    }
    /// The links a bubble would have, less any that isn't a web page.
    private var words: AttributedString {
        var a = Pin.linked(text.capitalizedFirst)
        for run in a.runs { if let url = run.link, Component.safe(url.absoluteString) == nil { a[run.range].setAttributes(AttributeContainer()) } }
        return a
    }
}

// MARK: - Why Otto sent it

/// The real thing behind a message Otto sent unasked: the watch, the mail, the agent, and what in it set it off.
struct WhySheet: View {
    let why: String
    let src: String?
    let less: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// Fits what's in it, so a large text size grows the sheet instead of clipping the button.
    @State private var height: CGFloat = 260

    private var trigger: String? { src.flatMap { $0.hasPrefix("trigger:") ? String($0.dropFirst(8)) : nil } }
    private var icon: String {
        let s = src ?? ""
        return s.hasPrefix("trigger") ? "eye" : s.contains("mail") ? "envelope" : s.contains("remind") || s.contains("nudge") ? "bell"
            : s.contains("agent") || s.contains("job") ? "hammer" : s.contains("calendar") ? "calendar" : "text.bubble"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 14) {
                        GlyphTile(symbol: icon, size: 44)
                        Text(why.capitalizedFirst).font(size: 20, relativeTo: .title3).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    VStack(spacing: 8) {
                        if let trigger {
                            NavigationLink { ScheduleDetail(id: trigger) } label: { Text("See the schedule").frame(maxWidth: .infinity) }.quietButton()
                        }
                        Button { dismiss(); less() } label: { Text("Less of this").frame(maxWidth: .infinity) }.quietButton()
                    }
                    .font(size: 17, weight: .semibold, relativeTo: .body).controlSize(.large)
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 + 64 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Why this?").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.height(height), .large]).presentationBackground(Color.ground)
        .presentationDragIndicator(.visible)
    }
}
