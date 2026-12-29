import PassKit
import QuickLook
import SwiftUI

// Two pages behind the contact card: what's on the go, and what Otto made (otto-core's docs/app-api.md, "Tasks and made
// things"). The Mac puts both together from what it already keeps; here they're only read. Whatever a row can have done to
// it goes the way it always did. Their words may be somebody else's: shown as they are, never as markdown.

/// A row that doesn't read costs only itself, not the page.
private struct Maybe<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

/// GET /app/tasks.
struct DashTasks: Decodable {
    struct Open: Decodable, Equatable { let type: String; let id: String? }
    struct Reminder: Decodable, Equatable { let id: String; let at: String }
    struct Row: Decodable, Identifiable, Equatable {
        let id: String, kind: String, state: String, title: String
        let detail: String?
        /// All a loop says, when its title was cut.
        let text: String?
        /// A moment, or a calendar day when no time was given.
        let at: String?, day: String?
        /// When it goes by itself.
        let ends: String?
        let repeats: Bool?
        /// What will ring for this loop; it has no row of its own.
        let reminder: Reminder?
        let open: Open
    }
    let running: [Row], waiting: [Row], upcoming: [Row], done: [Row]
    /// What the Mac couldn't read just now: these lists may not be all there is.
    let missing: [String]
    /// The tasks Otto works on by himself, with the coding jobs among them (OwnTasks.swift). Nil from an Otto before them: then
    /// the four lists are all there is.
    let own: [OwnTask]?, resolved: [OwnTask]
    /// What he suggests and what he does on a schedule (Suggested.swift). Nil from an Otto without them.
    let suggested: [Suggestion]?, scheduled: [ScheduledRun]?
    /// Show-off mode is on.
    let hidden: Bool

    /// Asks for those as well. An older Otto answers with the four lists alone.
    static let query = ["v": "2"]

    private enum Key: String, CodingKey { case running, waiting, upcoming, done, missing, tasks, resolved, suggested, scheduled, hidden }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func rows(_ k: Key) throws -> [Row] { try c.decode([Maybe<Row>].self, forKey: k).compactMap(\.value) }
        suggested = ((try? c.decodeIfPresent([Lenient<Suggestion>].self, forKey: .suggested)) ?? nil)?.compactMap(\.value)
        let runs = ((try? c.decodeIfPresent([Lenient<ScheduledRun>].self, forKey: .scheduled)) ?? nil)?.compactMap(\.value)
        scheduled = runs
        running = try rows(.running); waiting = try rows(.waiting); done = try rows(.done)
        // What comes round again has a page of its own there.
        upcoming = try rows(.upcoming).filter { runs == nil || $0.repeats != true || $0.open.type != "trigger" }
        missing = (try? c.decode([String].self, forKey: .missing)) ?? []
        own = (try? c.decodeIfPresent([Maybe<OwnTask>].self, forKey: .tasks))?.map { $0.compactMap(\.value) }
        resolved = ((try? c.decodeIfPresent([Maybe<OwnTask>].self, forKey: .resolved)) ?? nil ?? []).compactMap(\.value)
        hidden = ((try? c.decodeIfPresent(Bool.self, forKey: .hidden)) ?? nil) ?? false
    }
    var isEmpty: Bool { running.isEmpty && waiting.isEmpty && upcoming.isEmpty && done.isEmpty }

    /// What stands at the end of its row on the contact card. `rows`: the tasks as the socket last had them.
    func news(_ rows: [OwnTask]? = nil) -> String? {
        let mine = OwnParts.live(own ?? [], rows)
        let waits = waiting.count + mine.count(where: \.needsYou), runs = running.count + mine.count { $0.state == "working" }
        return waits > 0 ? "\(waits) waiting" : runs > 0 ? "\(runs) running" : nil
    }
}

/// GET /app/made, a page of it.
struct DashMade: Decodable {
    struct Open: Decodable, Equatable { let type: String; let id: String?; let url: String? }
    struct Item: Decodable, Identifiable, Equatable {
        let id: String, kind: String, title: String, at: String
        /// The app message it came in.
        let message: String?
        let size: Int64?
        let open: Open
    }
    let items: [Item]
    /// There while there's more: the way to the next page.
    let next: String?

    private enum Key: String, CodingKey { case items, next }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        items = try c.decode([Maybe<Item>].self, forKey: .items).compactMap(\.value)
        next = try c.decodeIfPresent(String.self, forKey: .next)
    }
}

/// The line under a row's title.
enum TaskWords {
    /// `when`: a moment as it's said on the phone ("Today at 14:30", "Mon 28 Dec"), the time only when it has one.
    static func line(_ r: DashTasks.Row, when: (Date, Bool) -> String) -> String {
        let at = dashDate(r.at).map { ($0, true) } ?? dashDate(r.day).map { ($0, false) }
        let time = at.map { lower(when($0.0, $0.1)) }
        let ends = dashDate(r.ends).map { ", until \(lower(when($0, true)))" } ?? ""
        func with(_ word: String, _ lead: String = " ") -> String { time.map { word + lead + $0 } ?? word }
        let said: String = switch r.state {
        case "working": r.detail ?? with("Working", " since ")
        case "queued": r.detail ?? "In line"
        case "approve": "Needs your OK" + ends
        case "sign-in": "Waits for you to fill it in" + ends
        case "question": r.detail ?? "Has a question for you"
        case "review": r.detail.map { "\($0), ready for you to look at" } ?? "Ready for you to look at"
        case "paused": "Paused"
        case "overdue": with("Was due")
        case "due": with("Due") + (dashDate(r.reminder?.at).map { ", reminder \(lower(when($0, true)))" } ?? "")
        case "scheduled": r.repeats == true ? with("Repeats, next") : time ?? "Scheduled"
        case "done": with("Done")
        case "merged": with("Merged")
        case "stopped": with("Stopped")
        case "failed": r.detail.map { "Failed: \($0)" } ?? with("Failed")
        case "sent": with(r.kind == "reminder" ? "Reminded you" : "Ran")
        default: [r.detail, time].compactMap { $0 }.joined(separator: ", ")   // a state this build doesn't know: what there is to say about it, and no word for it
        }
        return said.capitalizedFirst
    }

    /// "Today" inside a sentence.
    private static func lower(_ s: String) -> String { ["Today", "Tomorrow", "Yesterday"].contains { s.hasPrefix($0) } ? s.prefix(1).lowercased() + s.dropFirst() : s }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "job": "apple.terminal"
        case "approval": "checkmark.shield"
        case "login": "key"
        case "loop": "circle"
        case "reminder": "alarm"
        case "run": "calendar.badge.clock"
        case "helper": "person.2"
        case "todo": "checklist"
        case "image": "photo"
        case "video": "film"
        case "audio": "waveform"
        case "page": "doc.richtext"
        case "file": "doc"
        default: "circle.dotted"
        }
    }

    /// What of the list isn't there, when the Mac couldn't read all of it. Never said as "nothing to do".
    static func missing(_ names: [String]) -> String? {
        let words = names.compactMap { ["jobs": "coding jobs", "work": "what Otto is doing now", "approvals": "approvals", "login": "logins", "triggers": "schedules", "loops": "loops"][$0] }
        guard !names.isEmpty else { return nil }
        return "This may not be everything. " + (words.isEmpty ? "Your Mac couldn’t read all of it just now." : "Your Mac couldn’t read \(words.formatted(.list(type: .and))) just now.")
    }
}

// MARK: - Tasks

struct TasksScreen: View {
    var body: some View {
        Loaded(path: "tasks", query: DashTasks.query) { (t: DashTasks, reload) in TasksList(t: t, reload: reload) }
            .pageTitle("Tasks")
    }
}

private struct TasksList: View {
    let t: DashTasks
    let reload: () async -> Void
    @Environment(OttoStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(\.pageKept) private var kept
    /// Flipped here at once, put back if the Mac doesn't take it.
    @State private var flipped: Set<String> = []
    @State private var job: String?
    /// A row whose approval or form was already over when it was tapped.
    @State private var over: String?
    @State private var readAt = ContinuousClock.now
    @State private var seen: Pulse?
    @Namespace private var zoom
    @State private var find = ""
    @AppStorage("otto.tasks.sort") private var sort = OwnSort.state
    @AppStorage("otto.tasks.resolved") private var unfolded = false
    @State private var tab = TasksTab.all
    /// The task a suggestion has just become.
    @State private var started: String?
    /// Why one couldn't be marked as done from here, by its id.
    @State private var refused: [String: String] = [:]

    /// What tells that the list has changed: the Mac sends no frame for it.
    private struct Pulse: Equatable { var approvals: [String], jobs: [String], helpers: [String], todos: [TodoItem], form: String?, own: Int?, ideas: Int?, runs: [ScheduledRun]?, front: Bool, connected: Bool }
    private var pulse: Pulse {
        Pulse(approvals: store.approvals.map(\.id), jobs: store.jobs.byID.values.map { "\($0.id) \($0.state)" }.sorted(), helpers: store.helpers.map { "\($0.id) \($0.state)" },
              todos: store.openTodos, form: store.own.form?.id, own: store.work.rows?.count, ideas: store.work.suggested?.count, runs: store.work.scheduled, front: phase == .active, connected: store.connected)
    }

    /// The open ones: the jobs as the Mac listed them, and the tasks as the socket has them, which is newer.
    private var mine: [OwnTask] { OwnParts.live(t.own ?? [], store.work.rows) }

    /// The socket's word on the two is newer than the page's.
    private var ideas: [Suggestion]? { t.suggested.map { store.work.suggested ?? $0 } }
    private var runs: [ScheduledRun]? { t.scheduled.map { store.work.scheduled ?? $0 } }
    /// The socket says it the moment show-off mode comes on, which is before this page has been read again.
    private var hidden: Bool { t.hidden || store.work.hidden }
    private var tabs: [TasksTab] { hidden ? [] : TasksTab.allCases.filter { $0 == .all || ($0 == .suggested ? ideas != nil : runs != nil) } }

    var body: some View {
        List {
            switch tabs.contains(tab) ? tab : .all {
            case .all: if t.own == nil { lists } else { whole }
            case .suggested: gaps; SuggestedPart(list: ideas ?? []) { started = $0 }
            case .scheduled: gaps; ScheduledPart(list: runs ?? [])
            }
        }
        .pageList()
        .modifier(PickTab(tabs: tabs, tab: $tab))
        .navigationDestination(item: $started) { OwnTaskScreen(id: $0) }
        .modifier(FindTasks(on: t.own != nil && !hidden && (tab == .all || !tabs.contains(tab)), find: $find, sort: $sort))
        // With something missing it isn't "nothing": the line above says what couldn't be read.
        .emptyState(t.own == nil && t.isEmpty && t.missing.isEmpty, "Nothing on the go", "What Otto is doing, what waits for you and what’s coming up show here.")
        .emptyState(hidden, "Hidden for now", "Show-off mode is on, so what Otto works on stays off screen.")
        .onChange(of: t.own, initial: true) { if let own = t.own, !t.hidden { store.work.tell(own, kept: kept) } }
        .onChange(of: t.suggested, initial: true) { if !t.hidden { store.work.tell(t.suggested, nil, kept: kept) } }
        .onChange(of: t.scheduled, initial: true) { if !t.hidden { store.work.tell(nil, t.scheduled, kept: kept) } }
        // Answered, by a Mac that says again what was kept here, or that nothing is hidden any more: that counts too.
        .onChange(of: [kept, t.hidden]) { if !kept, !t.hidden { if let own = t.own { store.work.tell(own) }; store.work.tell(t.suggested, t.scheduled) } }
        .refreshable { await read() }
        .sheet(isPresented: Binding(get: { job != nil }, set: { if !$0 { job = nil } })) {
            if let id = job { JobSheet(id: id).environment(store).navigationTransition(.zoom(sourceID: id, in: zoom)) }
        }
        // At most once every few seconds, however often something moves.
        .task(id: pulse) {
            let now = pulse
            guard let was = seen else { seen = now; return }   // the page has only just been read
            guard was != now, now.front, now.connected else { seen = now; return }
            try? await Task.sleep(for: max(.seconds(1), .seconds(4) - (ContinuousClock.now - readAt)))
            if Task.isCancelled { return }
            seen = now
            await read()
        }
    }

    private func read() async { over = nil; await reload(); readAt = .now }

    /// As an Otto from before the tasks answers.
    @ViewBuilder private var lists: some View {
        gaps
        part("Running now", t.running)
        part("Waiting for you", t.waiting)
        part("Coming up", t.upcoming)
        part("Done in the last week", t.done)
    }
    @ViewBuilder private var gaps: some View {
        if let words = TaskWords.missing(t.missing) { Section { Text(words).font(.subheadline).foregroundStyle(Color.quietInk).openRows(0) } }
    }

    /// What needs you, what works, what's queued or stopped, what's coming up, and what's done, folded. A box on top hands him more.
    @ViewBuilder private var whole: some View {
        let open = OwnParts.sorted(mine.filter { hit($0) }, by: sort), out = store.work.waiting(for: nil)
        let waiting = t.waiting.filter { hit($0) }, running = t.running.filter { hit($0) }, upcoming = t.upcoming.filter { hit($0) }
        let closed = t.resolved.filter { hit($0) && !store.work.gone.contains($0.id) && store.work.row($0.id) == nil }, done = t.done.filter { hit($0) }
        Section {
            TaskBox(prompt: "Give Otto something to work on", send: "Start on it", draft: "") { store.work.say($0) }.openRows(0)
            ForEach(out) { s in VStack(alignment: .leading, spacing: 4) { Text(verbatim: s.text).lineLimit(3); TaskWaits(s: s) }.openRows(6) }
        }
        gaps
        if sort == .state {
            mixed("Needs you", open.filter { OwnParts.part($0) == 0 }, waiting, in: open)
            mixed("Working", open.filter { OwnParts.part($0) == 1 }, running, in: open)
            mixed("Queued and stopped", open.filter { OwnParts.part($0) == 2 }, [], in: open)
        } else {
            part("Needs you", waiting)   // these come first however the rest is sorted
            mixed("Open", open, running, in: open)
        }
        part("Coming up", upcoming)
        if !closed.isEmpty || !done.isEmpty {
            let shown = unfolded || !find.isEmpty
            Section {
                if shown { ForEach(closed) { own($0, in: closed) }.openRows(6); ForEach(done) { row($0) }.openRows(6) }
            } header: {
                Button { withAnimation(.easeOut(duration: 0.2)) { unfolded.toggle() } } label: {
                    HStack(spacing: 8) {
                        PartTitle("Resolved", count: closed.count + done.count)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.quietInk).rotationEffect(.degrees(shown ? 90 : 0)).accessibilityHidden(true)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 36).contentShape(.rect)
                }
                .buttonStyle(.press).accessibilityValue(shown ? "Expanded" : "Collapsed").partHeader()
            }
        }
        if t.missing.isEmpty, open.isEmpty, waiting.isEmpty, running.isEmpty, upcoming.isEmpty, closed.isEmpty, done.isEmpty, out.isEmpty {
            Section {
                Text(find.isEmpty ? "Nothing on the go. Write above what you’d like done, like “find three quiet hotels near the station”. Otto works on it by himself while you go on texting him." : "Nothing with “\(find)”.")
                    .foregroundStyle(Color.quietInk).openRows(0)
            }
        }
    }

    private func hit(_ r: DashTasks.Row) -> Bool { find.isEmpty || OwnParts.holds(find, [r.title, r.text, r.detail]) }
    private func hit(_ r: OwnTask) -> Bool { find.isEmpty || OwnParts.holds(find, [r.title, r.summary, r.words]) }

    @ViewBuilder private func mixed(_ title: LocalizedStringKey, _ mine: [OwnTask], _ others: [DashTasks.Row], in open: [OwnTask]) -> some View {
        if !mine.isEmpty || !others.isEmpty {
            Section { ForEach(mine) { own($0, in: open) }.openRows(6); ForEach(others) { row($0) }.openRows(6) } header: { PartTitle(title, count: mine.count + others.count).partHeader() }
        }
    }

    /// `list`: the ones it stands among, for the one before and the one after on its page.
    private func own(_ r: OwnTask, in list: [OwnTask]) -> some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: r.job != nil ? "apple.terminal" : r.symbol)
            if let id = r.job {
                Button { job = id } label: { OwnTaskRow(task: r) }.buttonStyle(.press).matchedTransitionSource(id: id, in: zoom)
            } else {
                NavigationLink { OwnTaskScreen(id: r.id, order: list.filter { $0.job == nil }.map(\.id)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        OwnTaskRow(task: r)
                        if let why = refused[r.id] { Text("Couldn’t do that: \(why)").font(.footnote).foregroundStyle(Color.redInk) }
                    }
                }
            }
        }
        .swipeActions {
            if r.job == nil, r.state == "ready" || r.state == "stopped" { Button("Done") { resolve(r.id) }.tint(.green) }
        }
    }

    private func resolve(_ id: String) {
        refused[id] = nil
        Task {
            if let why = await store.work.act(id, "resolve") { refused[id] = why; AccessibilityNotification.Announcement(why).post() } else { await read() }
        }
    }

    @ViewBuilder private func part(_ title: LocalizedStringKey, _ rows: [DashTasks.Row]) -> some View {
        if !rows.isEmpty {
            Section { ForEach(rows) { row($0) }.openRows(6) } header: { PartTitle(title, count: rows.count).partHeader() }
        }
    }

    /// Whether it's done, as far as this phone knows.
    private func closed(_ r: DashTasks.Row) -> Bool { (r.state == "done") != flipped.contains(r.id) }

    private func row(_ r: DashTasks.Row) -> some View {
        HStack(spacing: 12) {
            if r.kind == "loop", let id = r.open.id {
                // As on the Loops page: the circle closes it, the words open it.
                Button { Task { await set(id, row: r.id, done: !closed(r)) } } label: {
                    LoopMark(closed: closed(r)).frame(width: 36).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.press)
                .padding(.horizontal, -4).padding(.vertical, -6)   // as wide as the tiles above and below it, the target goes round it
                .accessibilityLabel(closed(r) ? "Reopen" : "Done").accessibilityValue(r.title)
            } else { GlyphTile(symbol: TaskWords.symbol(r.kind)) }
            opens(r)
        }
        .swipeActions {
            if r.kind == "loop", let id = r.open.id {
                Button(closed(r) ? "Reopen" : "Done") { Task { await set(id, row: r.id, done: !closed(r)) } }.tint(closed(r) ? .gray : .green)
                // Otto moves its date, so this opens the composer on the words that ask it (as a schedule's Change does). By
                // a slug of its line: what's sent from here is sent as you, and its words could be anyone's.
                if !closed(r) { Button("Later") { store.prefill = "move \(MemoryDetailScreen.slug(r.title)) to " }.tint(.gray) }
            }
        }
    }

    /// The words, and where they lead. A kind of thing this build doesn't know leads nowhere.
    @ViewBuilder private func opens(_ r: DashTasks.Row) -> some View {
        switch (r.open.type, r.open.id) {
        case ("job", let id?):
            Button { job = id } label: { words(r) }.buttonStyle(.press).matchedTransitionSource(id: id, in: zoom)
        case ("approval", let id?):
            Button { if store.approvals.contains(where: { $0.id == id }) { store.reopenApproval(id) } else { gone(r) } } label: { words(r) }.buttonStyle(.press)
        case ("login", let id?):
            // The form is one card, in the chat.
            Button { if store.own.form?.id == id { Doors.open("chat") } else { gone(r) } } label: { words(r) }.buttonStyle(.press)
        case ("loop", let id?):
            NavigationLink { LoopPage(text: r.text ?? r.title, meta: line(r), closed: closed(r)) { await set(id, row: r.id, done: $0) } } label: { words(r) }
        case ("trigger", let id?):
            NavigationLink { ScheduleDetail(id: id) } label: { words(r) }
        case ("chat", _):
            Button { Doors.open("chat") } label: { words(r) }.buttonStyle(.press).accessibilityHint("Opens the chat")
        default: words(r).accessibilityElement(children: .combine)
        }
    }

    private func words(_ r: DashTasks.Row) -> some View {
        let done = r.kind == "loop" && closed(r)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: r.title).lineLimit(3).strikethrough(done).foregroundStyle(done ? Color.quietInk : .primary)
            let line = line(r)
            if !line.isEmpty {
                Text(verbatim: line).font(.subheadline).lineLimit(2)
                    .foregroundStyle(r.state == "overdue" && !done || r.state == "failed" ? Color.redInk : .quietInk)
            }
            if over == r.id { Text("This is already over.").font(.footnote).foregroundStyle(Color.quietInk) }
            if r.kind == "loop", let id = r.open.id, store.loopMissed == id { Text(OttoStore.loopMissedLine).font(.footnote).foregroundStyle(Color.redInk) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }

    private func line(_ r: DashTasks.Row) -> String { TaskWords.line(r) { moment($0, timed: $1) } }

    private func gone(_ r: DashTasks.Row) {
        Task {
            await read()   // it leaves the list; until then, and if the Mac doesn't answer, the row says so
            over = r.id
        }
    }

    @discardableResult private func set(_ id: String, row: String, done: Bool) async -> Bool {
        flipped.formSymmetricDifference([row])
        guard await store.setLoop(id, done: done) else { flipped.formSymmetricDifference([row]); return false }
        await read()
        flipped.remove(row)
        return true
    }
}

/// All, Suggested and Scheduled, over the list. None where there's only the one.
private struct PickTab: ViewModifier {
    let tabs: [TasksTab]
    @Binding var tab: TasksTab
    func body(content: Content) -> some View {
        if tabs.count > 1 {
            content.safeAreaBar(edge: .top) {
                Picker("Show", selection: $tab) { ForEach(tabs, id: \.self) { Text($0.words).tag($0) } }
                    .pickerStyle(.segmented).controlSize(.large).padding(.horizontal, 16).padding(.bottom, 6)
            }
        } else { content }
    }
}

/// The search field and the way it's sorted, on a page that has them.
private struct FindTasks: ViewModifier {
    let on: Bool
    @Binding var find: String
    @Binding var sort: OwnSort
    func body(content: Content) -> some View {
        content
            .searchable(if: on, text: $find, prompt: "Search tasks")
            .toolbar {
                if on {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Sort", systemImage: "arrow.up.arrow.down") {
                            Picker("Sort", selection: $sort) { ForEach(OwnSort.allCases, id: \.self) { Text($0.words).tag($0) } }
                        }
                    }
                }
            }
    }
}

// MARK: - Made

struct MadeScreen: View {
    var body: some View {
        Loaded(path: "made") { (m: DashMade, reload) in MadeList(m: m, reload: reload) }
            .pageTitle("Made")
    }
}

private struct MadeList: View {
    let m: DashMade
    let reload: () async -> Void
    @Environment(OttoStore.self) private var store
    @Environment(\.openURL) private var openURL
    /// The pages after the first, and the way to the one after them.
    @State private var more: [DashMade.Item] = []
    @State private var next: String?
    @State private var paged = false
    @State private var loading = false
    @State private var missed = false
    /// The file being fetched, and the ones that couldn't be: gone from the Mac, or no answer.
    @State private var fetching: String?
    @State private var lost: [String: String] = [:]
    @State private var preview: URL?
    @State private var pass: PKPass?

    private var items: [DashMade.Item] {
        var here = Set<String>()
        return (m.items + more).filter { here.insert($0.id).inserted }   // one that went out again meanwhile is on both pages
    }
    private var after: String? { paged ? next : m.next }

    var body: some View {
        List {
            Section { ForEach(items) { row($0) }.openRows(6) }
            if after != nil {
                Section {
                    VStack(spacing: 8) {
                        Button { Task { await page() } } label: { Text(loading ? "Loading…" : "Show older").frame(maxWidth: .infinity) }
                            .quietButton().controlSize(.large).disabled(loading)
                        if missed { Text("Your Mac didn’t answer. Try again.").font(.footnote).foregroundStyle(Color.redInk) }
                    }
                    .openRows(0)
                }
            }
        }
        .pageList()
        .emptyState(items.isEmpty, "Nothing yet", "Files and pages Otto makes for you show up here.")
        .refreshable { await reload(); more = []; paged = false; next = nil; missed = false; lost = [:] }
        .quickLookPreview($preview)
        .sheet(item: $pass) { AddPassSheet(pass: $0).ignoresSafeArea() }
    }

    private func row(_ i: DashMade.Item) -> some View {
        Button { open(i) } label: {
            HStack(spacing: 12) {
                GlyphTile(symbol: TaskWords.symbol(i.kind)).opacity(fetching == i.id ? 0 : 1).overlay { if fetching == i.id { ProgressView().controlSize(.small) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: i.title).lineLimit(2)
                    if let why = lost[i.id] { Text(why).font(.subheadline).foregroundStyle(Color.redInk) }
                    else { Text(verbatim: line(i)).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(2) }
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityHint(i.open.type == "url" ? "Opens in your browser" : "Opens the file")
        .swipeActions { if inChat(i) { Button("In chat") { show(i) }.tint(.gray) } }
        .contextMenu { if inChat(i) { Button("Show in Chat", systemImage: "bubble.left") { show(i) } } }
    }

    private func line(_ i: DashMade.Item) -> String {
        [i.size.map { $0.formatted(.byteCount(style: .file)) }, dashDate(i.at).map { moment($0) }].compactMap { $0 }.joined(separator: ", ")
    }

    /// Its message is in the thread on this phone, so there's a place to go to.
    private func inChat(_ i: DashMade.Item) -> Bool { i.message.map { id in store.messages.contains { $0.wireID == Message.wire(id) || $0.wireID == id } } ?? false }
    private func show(_ i: DashMade.Item) { store.landOn = i.message; Doors.open("chat") }

    private func open(_ i: DashMade.Item) {
        if i.open.type == "url" {
            if let url = i.open.url.flatMap(URL.init(string:)), url.scheme == "https" { openURL(url) }
            return
        }
        guard i.open.type == "file", let id = i.open.id, fetching == nil else { return }
        fetching = i.id; lost[i.id] = nil
        Task {
            defer { fetching = nil }
            do {
                // Never a path: the name is only what the file is called.
                let name = i.title.replacing("/", with: "-").replacing(":", with: "-")
                let file = RemoteFile(id: id, name: name.isEmpty || name.hasPrefix(".") ? "file\(name)" : name, kind: i.kind)
                if i.kind == "video" {
                    guard let url = try await MediaCache.url(file, from: store.backend) else { lost[i.id] = Self.gone; return }
                    preview = url; return
                }
                guard let data = try await MediaCache.load(file, from: store.backend) else { lost[i.id] = Self.gone; return }
                if file.name.lowercased().hasSuffix(".pkpass"), PKAddPassesViewController.canAddPasses(), let p = try? PKPass(data: data) { pass = p; return }
                let url = URL.temporaryDirectory.appending(path: file.name)
                try data.write(to: url)
                preview = url
            } catch { lost[i.id] = "Couldn’t load it. Tap to try again." }
        }
    }
    private static let gone = "No longer on your Mac."

    private func page() async {
        guard let after, !loading else { return }
        loading = true; defer { loading = false }
        guard let p: DashMade = await store.backend.dash("made", query: ["before": after]) else { missed = true; return }
        missed = false; more += p.items; next = p.next; paged = true
    }
}
