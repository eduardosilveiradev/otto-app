import SwiftUI

// The two pages beside all the tasks: what Otto suggests, which does nothing until you start it, and what he does on a
// schedule, with what came of each run. What they show is in Suggested.swift. Their words can repeat a mail or a web page:
// shown as they are, never as markdown.

/// Which of the three is on screen.
enum TasksTab: String, CaseIterable {
    case all, suggested, scheduled
    var words: LocalizedStringKey { switch self { case .all: "All"; case .suggested: "Suggested"; case .scheduled: "Scheduled" } }
}

/// What he thinks you may want done.
struct SuggestedPart: View {
    let list: [Suggestion]
    let started: (String) -> Void
    @Environment(OttoStore.self) private var store
    /// Why one couldn't be started or taken off, by its id.
    @State private var refused: [String: String] = [:]
    @State private var open: String?

    var body: some View {
        if list.isEmpty {
            Section { Text("No suggestions. When Otto comes across something you may want done, it waits here for a week. Nothing happens until you start it.").foregroundStyle(Color.quietInk).openRows(0) }
        }
        ForEach(list) { s in Section { card(s).openRows(0) } }
    }

    private func card(_ s: Suggestion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: s.title).font(.headline).accessibilityAddTraits(.isHeader)
                if !s.why.isEmpty { Text(verbatim: s.why).foregroundStyle(Color.quietInk) }
                let from = s.origin, until = dashDate(s.expires).map { "Here until \($0.formatted(.dateTime.day().month(.abbreviated)))" }
                if from != nil || until != nil { Text(verbatim: [from, until].compactMap(\.self).joined(separator: ", ")).font(.footnote).foregroundStyle(Color.quietInk) }
            }
            Button { withAnimation(.easeOut(duration: 0.2)) { open = open == s.id ? nil : s.id } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).rotationEffect(.degrees(open == s.id ? 90 : 0)).accessibilityHidden(true)
                    Text("What he would do")
                }
                .font(.subheadline).foregroundStyle(Color.quietInk).frame(minHeight: 32).contentShape(.rect)
            }
            .buttonStyle(.press).accessibilityValue(open == s.id ? "Expanded" : "Collapsed")
            if open == s.id {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: s.goal)
                    if !s.brief.isEmpty {
                        Text("What the task is told").font(.footnote.weight(.semibold)).foregroundStyle(Color.quietInk)
                        Text(verbatim: s.brief).foregroundStyle(Color.quietInk)
                    }
                }
                .font(.subheadline).textSelection(.enabled)
            }
            ButtonRow {
                Button { act(s, "start") } label: { Text("Start").font(.headline).frame(maxWidth: .infinity) }.mainButton()
                Button { act(s, "dismiss") } label: { Text("No thanks").font(.headline).frame(maxWidth: .infinity) }.quietButton()
            }
            .controlSize(.large).disabled(store.work.busy.contains(s.id))
            if let why = refused[s.id] { Text("Couldn’t do that: \(why)").font(.footnote).foregroundStyle(Color.redInk) }
        }
        .multilineTextAlignment(.leading)
        .panelBox()
    }

    private func act(_ s: Suggestion, _ verb: String) {
        refused[s.id] = nil
        Task {
            let (id, why) = await store.work.idea(s.id, verb)
            UINotificationFeedbackGenerator().notificationOccurred(why == nil ? .success : .error)
            if let why { refused[s.id] = why; AccessibilityNotification.Announcement(why).post() }
            if let id { started(id) }
        }
    }
}

/// What he does again and again. The paused ones are folded under Not running.
struct ScheduledPart: View {
    let list: [ScheduledRun]
    @AppStorage("otto.tasks.notrunning") private var unfolded = false

    var body: some View {
        let on = list.filter { !$0.paused }, off = list.filter(\.paused)
        if list.isEmpty {
            Section { Text("Nothing on a schedule. Ask Otto to do something every morning or every week, and it shows here with what came of each run.").foregroundStyle(Color.quietInk).openRows(0) }
        }
        if !on.isEmpty { Section { ForEach(on) { row($0) }.openRows(6) } header: { PartTitle("Runs by itself", count: on.count).partHeader() } }
        if !off.isEmpty {
            Section {
                if unfolded { ForEach(off) { row($0) }.openRows(6) }
            } header: {
                Button { withAnimation(.easeOut(duration: 0.2)) { unfolded.toggle() } } label: {
                    HStack(spacing: 8) {
                        PartTitle("Not running", count: off.count)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.quietInk).rotationEffect(.degrees(unfolded ? 90 : 0)).accessibilityHidden(true)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 36).contentShape(.rect)
                }
                .buttonStyle(.press).accessibilityValue(unfolded ? "Expanded" : "Collapsed").partHeader()
            }
        }
    }

    private func row(_ r: ScheduledRun) -> some View {
        NavigationLink { ScheduledScreen(id: r.id, title: r.title) } label: {
            HStack(spacing: 12) {
                GlyphTile(symbol: r.symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.title).lineLimit(2)
                    Text(verbatim: r.when).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(2)
                    Text(verbatim: r.line { moment($0) }).font(.subheadline).foregroundStyle(r.last?.how == "failed" && !r.working ? Color.redInk : .quietInk).lineLimit(2)
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
    }
}

/// One of them: when it runs, what he does each time, and its last twenty runs.
struct ScheduledScreen: View {
    let id: String
    /// Until the Mac has answered.
    let title: String
    @Environment(OttoStore.self) private var store
    @State private var page: ScheduledPage?
    @State private var failed = false
    @State private var gone = false
    @State private var refused: String?

    /// The row as the socket last had it, which is newer than the page.
    private var row: ScheduledRun? { store.work.scheduled?.first { $0.id == id } ?? page?.row }

    var body: some View {
        Group {
            if store.work.hidden { NothingHere(title: "Hidden for now", line: "Show-off mode is on, so what Otto works on stays off screen.", asleep: false) { EmptyView() } }
            else if gone { NothingHere(title: "This is gone", line: "Otto doesn’t do it any more.", asleep: false) { EmptyView() } }
            else if let page, let row { whole(page, row) }
            else if failed {
                NothingHere(title: store.noNetwork ? "You’re offline" : "Can’t reach your Mac", line: "What came of each run is kept there, and shows here once it answers.", asleep: true) {
                    Button("Try again") { Task { await read() } }.quietButton()
                }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ground)
        .navigationTitle(row?.title ?? title).navigationBarTitleDisplayMode(.inline)
        // Read as it opens, once the Mac is back, and whenever its row says something new.
        .task(id: "\(store.connected) \(row.map { "\($0.working) \($0.paused) \($0.last?.at ?? "") \($0.last?.how ?? "")" } ?? "")") { await read() }
    }

    private func whole(_ page: ScheduledPage, _ row: ScheduledRun) -> some View {
        PageScroll(spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                GlyphTile(symbol: row.symbol, size: 48)
                Text(verbatim: row.title).font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).accessibilityAddTraits(.isHeader)
                Text(verbatim: row.when)
                Text(verbatim: row.line { moment($0) }).font(.subheadline).foregroundStyle(Color.quietInk)
                if failed { Text("Couldn’t reach your Mac. This is as it was when it last answered.").font(.subheadline).foregroundStyle(Color.quietInk) }
            }
            VStack(alignment: .leading, spacing: 8) {
                ButtonRow {
                    if row.canRun { Button { act("run") } label: { Text(row.working ? "At it now" : "Run now").font(.headline).frame(maxWidth: .infinity) }.quietButton().disabled(row.working) }
                    Button { act(row.paused ? "resume" : "pause") } label: { Text(row.paused ? "Resume" : "Pause").font(.headline).frame(maxWidth: .infinity) }.quietButton()
                }
                .controlSize(.large).disabled(store.work.busy.contains(id))
                if let refused { Text("Couldn’t do that: \(refused)").font(.subheadline).foregroundStyle(Color.redInk) }
            }
            if !page.does.isEmpty { Part("What Otto does", spacing: 8) { Text(verbatim: page.does).textSelection(.enabled) } }
            Part("Last runs", spacing: 14) {
                if page.runs.isEmpty { Text(row.last == nil ? "None yet." : "Otto kept no list of its runs before this version.").foregroundStyle(Color.quietInk) }
                ForEach(page.runs) { run($0) }
            }
            NavigationLink { ScheduleDetail(id: id) } label: { Text("Change or stop it").font(.headline).foregroundStyle(Color.actionInk).frame(minHeight: 44) }.buttonStyle(.press)
        }
        .refreshable { await read() }
    }

    private func run(_ r: ScheduledPage.Run) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: r.words).foregroundStyle(r.how == "failed" ? Color.redInk : .primary)
            if let d = dashDate(r.times > 1 ? r.end ?? r.at : r.at) { Text(verbatim: moment(d)).font(.footnote).foregroundStyle(Color.quietInk) }
            if !r.text.isEmpty { Text(verbatim: r.text).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(4) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func read() async {
        switch await store.backend.ask("scheduled", id, nil) {
        case .done(let data): if let p = ScheduledPage.read(data) { page = p; failed = false } else { failed = true }
        case .gone: gone = true
        default: if !Task.isCancelled { failed = true }   // broken off by a newer read or by leaving, it says nothing about the Mac
        }
    }
    private func act(_ verb: String) {
        refused = nil
        Task {
            refused = await store.work.schedule(id, verb)
            UINotificationFeedbackGenerator().notificationOccurred(refused == nil ? .success : .error)
            if let refused { AccessibilityNotification.Announcement(refused).post() } else { await read() }
        }
    }
}
