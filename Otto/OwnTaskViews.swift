import SwiftUI

// The tasks Otto works on by himself (OwnTasks.swift), drawn: a row of the Tasks page, the box a goal goes in, the page of
// one with its conversation, and the line over a message in the thread that says which one it's about.

/// The box you hand Otto something in, or write to a task: Send comes in at its end once there's something to send.
struct TaskBox: View {
    let prompt: LocalizedStringKey
    let send: LocalizedStringKey
    /// Which draft it is: a task's id, or "" for a goal.
    let draft: String
    let go: (String) -> Void
    @Environment(OttoStore.self) private var store
    @State private var sent = 0
    var body: some View {
        let text = Binding(get: { store.work.drafts[draft] ?? "" }, set: { store.work.drafts[draft] = $0 })
        let empty = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(alignment: .bottom, spacing: 0) {
            TextField(prompt, text: text, axis: .vertical).lineLimit(1...6)
                .padding(.horizontal, 16).padding(.vertical, 13)
            Button { go(text.wrappedValue); text.wrappedValue = ""; sent += 1 } label: { SendArrow() }
                .buttonStyle(.press).padding(6)
                .disabled(empty).opacity(empty ? 0 : 1)
                .accessibilityLabel(send)
        }
        .background(Color.raised, in: .rect(cornerRadius: 24, style: .continuous))
        .animation(.easeOut(duration: 0.15), value: empty)
        .sensoryFeedback(.impact(weight: .light), trigger: sent)
    }
}

/// Where a task stands: its mark and the word for it. The word is always there, so nothing rests on the mark or its colour.
struct OwnState: View {
    let task: OwnTask
    var body: some View {
        HStack(spacing: 6) {
            if task.state == "working" { ProgressView().controlSize(.mini) } else { Image(systemName: task.symbol).font(size: 13, weight: .semibold, relativeTo: .footnote).accessibilityHidden(true) }
            Text(task.words).font(size: 15, weight: .semibold, relativeTo: .subheadline)
        }
        .foregroundStyle(Self.ink(task))
        .accessibilityElement(children: .combine)
    }
    static func ink(_ t: OwnTask) -> Color { t.question != nil ? .ottoInk : t.needsYou ? .greenInk : t.wrong ? .redInk : t.state == "working" ? .blueInk : .quietInk }
}

/// One of them on the Tasks page: its title, how it stands and since when, and a line of what there is to say.
struct OwnTaskRow: View {
    let task: OwnTask
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: task.title).lineLimit(type.isAccessibilitySize ? nil : 2)
                if task.priority == "high", task.state != "resolved" { Image(systemName: "chevron.up.2").font(size: 12, weight: .bold, relativeTo: .caption).foregroundStyle(Color.quietInk).accessibilityLabel("High priority") }
            }
            let line = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            line {
                OwnState(task: task)
                if let at = dashDate(task.updatedAt) {
                    TimelineView(.periodic(from: .now, by: 30)) { tl in Text(Self.since(at, now: tl.date)).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(1) }
                }
            }
            if !task.line.isEmpty { Text(verbatim: task.line).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(type.isAccessibilitySize ? 3 : 1) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
    /// "just now", "4 min ago", "yesterday".
    static func since(_ d: Date, now: Date = .now) -> String {
        now.timeIntervalSince(d) < 60 ? String(localized: "just now") : d.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

/// Words of yours that the Mac hasn't got: why, and what you can do about it.
struct TaskWaits: View {
    let s: SentToTask
    @Environment(OttoStore.self) private var store
    var body: some View {
        let off = store.asleep || !store.connected
        VStack(alignment: .leading, spacing: 4) {
            Text(s.no.map { s.task == nil ? "Not started: \($0)" : "Not delivered: \($0)" } ?? (off ? (s.task == nil ? "Starts when you’re back online" : "Sends when you’re back online") : "Sending…"))
                .font(.footnote).foregroundStyle(s.no == nil ? Color.quietInk : .redInk)
            if s.no != nil || off {
                HStack(spacing: 16) {
                    if s.no != nil { Button("Try again") { store.work.retry(s.op) } }
                    Button("Don’t send") { store.work.drop(s.op) }
                }
                .font(.footnote.weight(.semibold)).buttonStyle(.press).foregroundStyle(Color.actionInk).frame(minHeight: 32)
            }
        }
    }
}

/// Over a message in the thread: the task it's about, as it stands now, or as it stood then once it has left the list. A tap opens it.
struct AboutTask: View {
    let about: TaskRef
    @Environment(OttoStore.self) private var store
    @State private var open = false
    var body: some View {
        let now = store.work.row(about.id)
        Button { open = true } label: {
            HStack(spacing: 6) {
                Image(systemName: now?.symbol ?? "circle.dashed").foregroundStyle(now.map(OwnState.ink) ?? .quietInk).accessibilityHidden(true)
                Text(verbatim: now?.title ?? about.title).fontWeight(.semibold).lineLimit(1)
                if let now { Text(now.words).foregroundStyle(Color.quietInk).lineLimit(1).layoutPriority(1) }
                Image(systemName: "chevron.right").font(size: 10, weight: .semibold, relativeTo: .caption2).foregroundStyle(Color.faintInk).accessibilityHidden(true)
            }
            .font(size: 13, relativeTo: .footnote).foregroundStyle(Color.primary)
            .padding(.leading, Bubble.h)   // where the bubble's own words start
            .frame(minHeight: 28).contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityLabel("About the task \(now?.title ?? about.title). \(now?.words ?? "")")
        .accessibilityHint("Opens the task")
        .sheet(isPresented: $open) { OwnTaskSheet(id: about.id).environment(store) }
    }
}

/// A task over the thread, from a message about it or its notification.
struct OwnTaskSheet: View {
    let id: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            OwnTaskScreen(id: id)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationBackground(Color.ground)
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Its page

/// One task: where it stands, what it came to, what it did, and the conversation with it. `order` is the list it was opened
/// from, for the one before and the one after.
struct OwnTaskScreen: View {
    let order: [String]
    @State private var id: String
    init(id: String, order: [String] = []) { self.order = order; _id = State(initialValue: id) }

    @Environment(OttoStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var deleting = false
    @State private var things = false
    /// Why what you just asked couldn't be done.
    @State private var refused: String?

    private var page: OwnTaskPage? { store.work.pages[id] }
    private var task: OwnTask? { page?.task }

    var body: some View {
        Group {
            if store.work.hidden { NothingHere(title: "Hidden for now", line: "Show-off mode is on, so what Otto works on stays off screen.", asleep: false) { EmptyView() } }
            else if store.work.gone.contains(id) { NothingHere(title: "This task is gone", line: "It was deleted, or it was resolved more than 30 days ago.", asleep: false) { EmptyView() } }
            else if let page { OwnTaskBody(page: page, refused: $refused, act: act, things: { things = true }).id(id) }
            else if store.work.failed.contains(id) {
                NothingHere(title: store.noNetwork ? "You’re offline" : "Can’t reach your Mac", line: "The task is kept there, and shows here once it answers.", asleep: true) {
                    Button("Try again") { Task { await store.work.read(id) } }.quietButton()
                }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ground)
        .navigationTitle(task?.title ?? "Task").navigationBarTitleDisplayMode(.inline)
        .toolbar { bar }
        .safeAreaBar(edge: .bottom) {
            if page != nil, !store.work.hidden {
                TaskBox(prompt: task?.question != nil ? "Your answer" : "Write to this task", send: "Send", draft: id) { store.work.say($0, to: id) }
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .alert("Rename task", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { let n = name.trimmingCharacters(in: .whitespacesAndNewlines); if !n.isEmpty { act("rename", ["title": n]) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this task?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete task", role: .destructive) { act("delete") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(task?.state == "working" ? "It’s still at work, and stops. Its conversation and the files it made go with it, on every device." : "Its conversation and the files it made go with it, on every device.")
        }
        .navigationDestination(isPresented: $things) { if let page { TaskThings(id: id, links: page.links, files: page.files) } }
        // Read as it opens and once the Mac is back, and each minute in case a change was missed.
        .task(id: "\(id) \(store.connected)") {
            while !Task.isCancelled {
                await store.work.read(id)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // And when its count has gone up, once a second at most. One that left the list was resolved or deleted elsewhere.
        .task(id: "\(id) \(store.work.row(id)?.rev ?? -1)") {
            guard let page, store.work.rows != nil else { return }
            let row = store.work.row(id)
            guard row.map({ $0.rev > page.task.rev }) ?? (page.task.state != "resolved") else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await store.work.read(id) }
        }
        .onChange(of: "\(id) \(phase == .active)", initial: true) { if phase == .active { store.work.look(id) } else { store.work.left(id) } }
        .onDisappear { store.work.left(id) }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if order.count > 1, let i = order.firstIndex(of: id) {
                Button("Previous task", systemImage: "chevron.up") { turn(i - 1) }.disabled(i == 0)
                Button("Next task", systemImage: "chevron.down") { turn(i + 1) }.disabled(i == order.count - 1)
            }
            if let t = task, !store.work.hidden, !store.work.gone.contains(id) {
                Menu("More", systemImage: "ellipsis") { menu(t) }.disabled(store.work.busy.contains(id))
            }
        }
    }

    @ViewBuilder private func menu(_ t: OwnTask) -> some View {
        if t.state == "resolved" { Button("Open it again", systemImage: "arrow.uturn.backward") { act("reopen") } }
        else { Button("Mark as done", systemImage: "checkmark") { act("resolve") } }
        Button("Links and files", systemImage: "link") { things = true }
        Button("Rename", systemImage: "pencil") { name = t.title; renaming = true }
        Picker("Priority", systemImage: "chevron.up.chevron.down", selection: Binding(get: { t.priority }, set: { act("priority", ["priority": $0]) })) {
            Text("High").tag("high"); Text("Normal").tag("normal"); Text("Low").tag("low")
        }
        .pickerStyle(.menu)
        if t.rests { Button(t.state == "queued" ? "Start it anyway" : "Continue", systemImage: "play") { act("continue") } }
        if t.state == "working" || (t.state == "queued" && t.why != "limit") { Button("Pause", systemImage: "pause") { act("pause") } }
        if t.state == "working" || t.state == "queued" { Button("Stop", systemImage: "stop", role: .destructive) { act("stop") } }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = true }
    }

    private func turn(_ i: Int) { refused = nil; id = order[i] }
    private func act(_ verb: String) { act(verb, [:]) }
    private func act(_ verb: String, _ body: [String: String]) {
        refused = nil
        Task {
            let was = id
            let why = await store.work.act(was, verb, body)
            UINotificationFeedbackGenerator().notificationOccurred(why == nil ? .success : .error)
            guard id == was else { return }
            refused = why
            if let why { AccessibilityNotification.Announcement(why).post() } else if verb == "delete" { dismiss() }
        }
    }
}

private struct OwnTaskBody: View {
    let page: OwnTaskPage
    @Binding var refused: String?
    let act: (String) -> Void
    let things: () -> Void
    @Environment(OttoStore.self) private var store
    @State private var unfolded = false
    private var t: OwnTask { page.task }
    private var off: Bool { store.asleep || store.work.failed.contains(t.id) }

    var body: some View {
        let mine = store.work.waiting(for: t.id), said = Set(page.talk.compactMap(\.op))
        let waiting = mine.filter { !said.contains($0.op) }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    head
                    if let refused { Text("Couldn’t do that: \(refused)").font(.subheadline).foregroundStyle(Color.redInk) }
                    outcome
                    steps
                    if !page.links.isEmpty || !page.files.isEmpty {
                        Button(action: things) {
                            HStack(spacing: 10) {
                                Image(systemName: "link").foregroundStyle(Color.quietInk).accessibilityHidden(true)
                                Text(count)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.faintInk).accessibilityHidden(true)
                            }
                            .panelBox(14, corner: 18)
                        }
                        .buttonStyle(.press)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        bubble(page.goal, over: t.byOtto ? "Otto handed it over" : nil)
                        ForEach(page.talk.filter { $0.id != page.outcome?.id }) { say($0) }
                        ForEach(waiting) { s in
                            VStack(alignment: .trailing, spacing: 4) { bubble(s.text); TaskWaits(s: s).padding(.trailing, 4) }.frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        ForEach(page.jobs, id: \.self) { id in if let job = store.jobs.job(id) { JobCard(job: job, live: store.jobs.byID[id] != nil) } }
                        if t.state == "working" {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(verbatim: t.now?.isEmpty == false ? t.now! : "Working on it").foregroundStyle(Color.quietInk) }
                                .font(.subheadline).accessibilityElement(children: .combine)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
                .frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await store.work.read(t.id); await store.work.flush() }
            // What you've just written comes into view, wherever you were reading.
            .onChange(of: mine.last?.op) { _, new in if new != nil { withAnimation { proxy.scrollTo("end", anchor: .bottom) } } }
        }
        .task { if page.jobs.contains(where: { store.jobs.byID[$0] == nil }) { await store.refreshJobs() } }
    }

    private var count: String {
        let l = page.links.count, f = page.files.count
        return [l == 0 ? nil : l == 1 ? "1 link" : "\(l) links", f == 0 ? nil : f == 1 ? "1 file" : "\(f) files"].compactMap(\.self).joined(separator: ", ")
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: t.title).font(size: 26, weight: .semibold, relativeTo: .title).tracking(-0.4).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                OwnState(task: t)
                if let at = dashDate(t.updatedAt) { TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Changed \(OwnTaskRow.since(at, now: tl.date))").font(.subheadline).foregroundStyle(Color.quietInk) } }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !t.summary.isEmpty { SaidView(text: t.summary).font(size: 17, relativeTo: .body) }
            else if t.state == "working" || t.state == "queued" { Text(t.state == "working" ? "It has just started. Where it stands shows here." : "It hasn’t started yet.").foregroundStyle(Color.quietInk) }
            if off { Text("Couldn’t reach your Mac. This is as it was when it last answered.").font(.subheadline).foregroundStyle(Color.quietInk) }
        }
    }

    /// On top: what it came to, its question, or why it can't go on, with what you can do about it.
    @ViewBuilder private var outcome: some View {
        if let q = t.question {
            VStack(alignment: .leading, spacing: 14) {
                SaidView(text: q.text).font(size: 17, relativeTo: .body)
                if !q.options.isEmpty { VStack(spacing: 6) { ForEach(Array(q.options.enumerated()), id: \.offset) { _, a in AnswerRow(text: a) { store.work.say(a, to: t.id) } } } }
                Text(q.options.isEmpty ? "Write your answer below." : "Or write your own below.").font(.footnote).foregroundStyle(Color.quietInk)
            }
            .panelBox()
        } else if t.state == "ready" {
            let ask = page.outcome?.kind == "proposal"
            VStack(alignment: .leading, spacing: 14) {
                if ask { Text("It needs your yes").font(.headline) }
                if let r = page.outcome { SaidView(text: r.text).font(size: 17, relativeTo: .body).textSelection(.enabled) }
                if ask { Text("Otto asks you for it in the chat, and tells this task how it went.").font(.footnote).foregroundStyle(Color.quietInk) }
                ButtonRow {
                    if ask { big("Go to the chat") { Doors.open("chat") }.mainButton(); big("Mark as done") { act("resolve") }.quietButton() }
                    else { big("Mark as done") { act("resolve") }.mainButton() }
                }
                .controlSize(.large)
            }
            .panelBox().disabled(store.work.busy.contains(t.id))
        } else if t.state == "stopped" || (t.state == "queued" && t.why == "limit") {
            VStack(alignment: .leading, spacing: 14) {
                if let r = page.outcome { SaidView(text: r.text).font(size: 17, relativeTo: .body).textSelection(.enabled) }
                Text(t.state == "queued" ? "Little is left of your plan’s week, so it waits for the next one." : t.why == "paused" ? "All it has done is kept." : "All it has done is kept. Write to it below, or let it go on.").font(.subheadline).foregroundStyle(Color.quietInk)
                ButtonRow {
                    big(t.state == "queued" ? "Start it anyway" : "Continue") { act("continue") }.mainButton()
                    if t.state == "stopped" { big("Mark as done") { act("resolve") }.quietButton() }
                }
                .controlSize(.large)
            }
            .panelBox().disabled(store.work.busy.contains(t.id))
        } else if t.state == "queued" {
            Text("It starts by itself as soon as another task is through.").font(.subheadline).foregroundStyle(Color.quietInk).panelBox()
        } else if t.state == "resolved", let r = page.outcome {
            SaidView(text: r.text).font(size: 17, relativeTo: .body).textSelection(.enabled).panelBox()
        }
    }
    private func big(_ words: LocalizedStringKey, _ go: @escaping () -> Void) -> some View { Button(action: go) { Text(words).font(.headline).frame(maxWidth: .infinity) } }

    /// What it did, a line each, folded to the last one.
    @ViewBuilder private var steps: some View {
        if let last = page.steps.last {
            let n = page.steps.count - 1
            VStack(alignment: .leading, spacing: 12) {
                if n > 0 {
                    Button { withAnimation(.easeOut(duration: 0.2)) { unfolded.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).rotationEffect(.degrees(unfolded ? 90 : 0)).accessibilityHidden(true)
                            Text(unfolded ? "Hide the earlier steps" : n == 1 ? "1 earlier step" : "\(n) earlier steps")
                        }
                        .font(.subheadline).foregroundStyle(Color.quietInk).frame(minHeight: 32).contentShape(.rect)
                    }
                    .buttonStyle(.press)
                }
                ForEach(unfolded ? page.steps : [last]) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "checkmark").font(size: 12, weight: .semibold, relativeTo: .caption).foregroundStyle(Color.quietInk).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: s.text)
                            if let r = s.result, !r.isEmpty { Text(verbatim: r).font(.subheadline).foregroundStyle(Color.quietInk) }
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func say(_ s: OwnTaskPage.Say) -> some View {
        switch s.who {
        case "user":
            VStack(alignment: .trailing, spacing: 4) {
                bubble(s.text)
                if t.state == "working", s.read != true { Text("It reads this at its next step").font(.footnote).foregroundStyle(Color.quietInk).padding(.trailing, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case "otto": Text(verbatim: s.text).font(.subheadline).foregroundStyle(Color.quietInk)
        default: SaidView(text: s.text).font(size: 17, relativeTo: .body).textSelection(.enabled).accessibilityElement(children: .contain).accessibilityLabel("The task")
        }
    }
    /// Your words, as in the thread.
    private func bubble(_ words: String, over: LocalizedStringKey? = nil) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let over { Text(over).font(.footnote).foregroundStyle(Color.quietInk).padding(.trailing, 4) }
            Text(verbatim: words).foregroundStyle(Color.onMine).textSelection(.enabled)
                .padding(.horizontal, Bubble.h).padding(.vertical, Bubble.v)
                .background(Color.mine, in: .rect(cornerRadius: Bubble.radius, style: .continuous))
        }
        .padding(.leading, 48).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// The pages it found worth keeping and the files it made.
private struct TaskThings: View {
    let id: String
    let links: [OwnTaskPage.Link], files: [OwnTaskPage.File]
    @Environment(\.openURL) private var openURL
    var body: some View {
        List {
            if !files.isEmpty {
                Section { ForEach(files) { f in
                    NavigationLink { TaskFile(id: id, name: f.name) } label: { row("doc", f.name, f.size.map { $0.formatted(.byteCount(style: .file)) } ?? "") }
                }.openRows(6) } header: { PartTitle("Files", count: files.count).partHeader() }
            }
            if !links.isEmpty {
                Section { ForEach(links) { l in
                    Button { openURL(l.url) } label: { row("link", l.title, l.url.host() ?? "") }.buttonStyle(.press).accessibilityHint("Opens in your browser")
                }.openRows(6) } header: { PartTitle("Links", count: links.count).partHeader() }
            }
        }
        .pageList()
        .emptyState(links.isEmpty && files.isEmpty, "Nothing yet", "What it makes and the pages worth keeping show up here.")
        .pageTitle("Links and files")
    }
    private func row(_ symbol: String, _ title: String, _ line: String) -> some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) { Text(verbatim: title).lineLimit(2); if !line.isEmpty { Text(verbatim: line).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(1) } }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }
}

/// A file a task made. The Mac only gives its words, so that's what is drawn: nothing in it is run or loaded.
private struct TaskFile: View {
    let id: String, name: String
    @Environment(OttoStore.self) private var store
    @State private var text: String?
    @State private var why: String?
    /// As much as reads well in one piece.
    private static let most = 100_000
    var body: some View {
        Group {
            if let why { NothingHere(title: "Couldn’t open it", line: why, asleep: store.asleep) { Button("Try again") { Task { await read() } }.quietButton() } }
            else if let text {
                PageScroll {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text("There’s nothing in it.").foregroundStyle(Color.quietInk) }
                    else if name.lowercased().hasSuffix(".md"), text.count < Self.most { SaidView(text: text).textSelection(.enabled) }
                    else { Text(verbatim: String(text.prefix(Self.most))).font(.footnote.monospaced()).textSelection(.enabled) }
                    if text.count > Self.most { Text("The rest is on your Mac.").font(.footnote).foregroundStyle(Color.quietInk) }
                }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ground)
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .toolbar { if let text, !text.isEmpty { ToolbarItem(placement: .topBarTrailing) { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text } } } }
        .task { await read() }
    }
    private func read() async {
        why = nil
        switch await store.work.file(name, of: id) {
        case .done(let data): text = String(decoding: data, as: UTF8.self)
        case .gone: why = "It’s no longer on your Mac."
        case .refused(let words): why = words
        case .unreachable: why = "Your Mac didn’t answer."
        }
    }
}
