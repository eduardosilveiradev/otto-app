import SwiftUI

/// The same switches as Telegram's /settings, one tap each. They all live on the Mac.
struct SettingsView: View {
    @Environment(OttoStore.self) private var store
    @State private var page: SettingsPage?
    @State private var busy = false
    /// The Mac didn't answer: with no page yet that's the whole screen; with one, a line over what loaded before.
    @State private var failed = false
    /// The switch whose flip got no answer, so it's still as it was: said under it, by name.
    @State private var unchanged: String?
    /// A flip on its way to the Mac: the switch moves at once, under the finger, and the Mac's answer settles it.
    @State private var flipping: (id: String, on: Bool)?
    /// A flip that didn't take, felt as it slides back.
    @State private var bounced = 0

    private static let sections = [("otto", "Otto"), ("recurring", "Recurring"), ("connectors", "Connectors")]

    var body: some View {
        List {
            if page == nil && !failed { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            // With switches on screen, a line over them; with nothing to show, the whole-page state below.
            if failed, page != nil {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Couldn’t reach your Mac. These are as they were when it last answered.")
                        Button("Try again") { Task { await load() } }.font(.subheadline.weight(.semibold)).quietButton()
                    }
                    .padding(.vertical, 8).panelRows()
                }
            }
            ForEach(Self.sections, id: \.0) { key, title in
                let ts = page?.toggles.filter { $0.section == key } ?? []
                if !ts.isEmpty {
                    Section {
                        ForEach(ts) { t in
                            let name = t.label.prefix(1).capitalized + t.label.dropFirst()
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(name, isOn: Binding(get: { flipping?.id == t.id ? flipping!.on : t.on }, set: { _ in flip(t.id, to: !t.on) }))
                                    .tint(.green).disabled(busy)
                                if unchanged == t.id {
                                    Text("Didn’t change: your Mac didn’t answer. Try again.").font(.subheadline).foregroundStyle(Color.redInk)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.vertical, 6)
                            .animation(.spring(duration: 0.3, bounce: 0), value: unchanged)
                            .panelRows()
                        }
                    } header: { PartTitle("\(title)").partHeader() } footer: {
                        if key == "connectors" { Text("A change applies from the next session.").font(.subheadline).foregroundStyle(Color.quietInk).padding(.top, 6) }
                    }
                }
            }
            if let note = page?.note, note.hasPrefix("couldn't") {
                Section { Text(note).foregroundStyle(Color.quietInk).panelRows() }
            }
        }
        .pageList()
        // Nothing loaded: the state every other card page shows (Loaded), in the same words.
        .overlay {
            if page == nil && failed {
                ContentUnavailableView {
                    Label { Text(store.noNetwork ? "You’re offline" : "Can’t reach your Mac") } icon: { OttoAvatar(size: 88, asleep: true).padding(.bottom, 8) }
                } description: {
                    Text(store.noNetwork ? "Connect to Wi-Fi or mobile data."
                         : store.backend is MockBackend ? "This page needs your Mac. You’re looking at sample data."
                         : store.backend.isLive ? "Otto didn’t answer. Try again in a moment." : "Check it’s awake and on Tailscale.")
                } actions: {
                    if !(store.backend is MockBackend) { Button("Try again") { Task { await load() } }.quietButton() }
                }
                .background(Color.ground)
            }
        }
        .pageTitle("Settings")
        .refreshable { await load() }
        .task { await load() }
        .sensoryFeedback(.warning, trigger: bounced)
    }

    private func load() async {
        let fresh = await store.backend.settings(flip: nil)
        if let fresh { page = fresh; unchanged = nil }
        failed = fresh == nil
    }

    /// The Mac answers with the whole page as it is now, so a refused flip just shows unflipped (with its
    /// note). No answer at all leaves the switch where it was, and says so under it.
    /// The switch slides over straight away; if the Mac refuses, or doesn't answer, it slides back, with a buzz.
    private func flip(_ id: String, to on: Bool) {
        busy = true
        flipping = (id, on)
        Task {
            let fresh = await store.backend.settings(flip: id)
            withAnimation(.spring(duration: 0.3, bounce: 0)) {
                if let fresh { page = fresh; failed = false }
                unchanged = fresh == nil ? id : nil
                flipping = nil
            }
            if fresh?.toggles.first(where: { $0.id == id })?.on != on { bounced += 1 }
            if fresh == nil { AccessibilityNotification.Announcement("Didn’t change: your Mac didn’t answer.").post() }
            busy = false
        }
    }
}
