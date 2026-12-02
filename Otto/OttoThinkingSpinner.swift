import SwiftUI

/// Otto's mark beside what it's doing (the thinking bubble, the step line above the composer): its own face, the
/// pip renderer's (Faces.swift), working while there's work and resting when there isn't. Small, so cached frames
/// that Core Animation moves: nothing is drawn per frame. The kind still names the work for VoiceOver.
struct OttoThinkingSpinner: View {
    /// idle, think, look, away (waiting on the web, a helper or you), do, or done.
    enum Kind: String { case idle, think, look, away, `do`, done }

    var kind: Kind
    var size: CGFloat = 20
    /// The Mac is out of reach: asleep, as the header's face is.
    var asleep = false
    /// The surface the mark sits on: the working badge's ring.
    var ring: Color = Color(.systemBackground)

    var body: some View {
        FaceView(look: .otto.with(asleep ? .asleep : kind == .idle || kind == .done ? .rest : .working), size: size, ring: UIColor(ring))
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel(kind.label)
            .accessibilityAddTraits(.isImage)
    }
}

extension OttoThinkingSpinner.Kind {
    var label: String {
        switch self {
        case .idle: "Otto"
        case .think: "Otto is thinking"
        case .look: "Otto is looking"
        case .away: "Otto is waiting"
        case .do: "Otto is working"
        case .done: "Otto is done"
        }
    }

    /// The kind of work a step label from the server (toolstatus.ts) describes, read off its leading words.
    /// nil for to-do bookkeeping, which keeps the mark that's showing. No step is plain thinking, and so is a
    /// step nothing here places.
    /// ponytail: word lists over the label; the server sending the kind beside it is the upgrade.
    init?(step: String?) {
        let s = (step ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let words = s.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
        guard let first = words.first, !first.isEmpty else { self = .think; return }
        if s.hasSuffix("to-do") || s.hasSuffix("to-do list") { return nil }
        // Waiting on the network, a subagent, a job or a pip, or on the owner.
        let away = ["searching the web", "searching a website", "reading a web", "opening ", "running a subagent",
                    "starting a subagent", "asking ", "waiting", "reconnecting", "checking the browser", "checking the website"]
        if away.contains(where: s.hasPrefix) { self = .away; return }
        if first == "reading", words.count == 2, Self.isHost(words[1]) { self = .away; return }
        // A tool's own name before a better label lands: "Code job", "Pip handoff", "Delegate".
        if !first.hasSuffix("ing"), words.prefix(4).contains(where: ["pip", "pips", "job", "jobs", "delegate", "relay"].contains) {
            self = .away; return
        }
        let look: Set = ["reading", "rereading", "searching", "looking", "checking", "remembering", "recalling", "finding",
                         "listing", "viewing", "inspecting", "comparing", "counting", "showing", "grepping", "locating",
                         "measuring", "verifying", "querying", "scanning", "diffing", "watching"]
        if look.contains(first) { self = .look; return }
        // Any other verb is doing something: running, writing, editing, building, saving, filling in a form.
        self = first != "thinking" && first.hasSuffix("ing") ? .do : .think
    }

    /// "developer.apple.com", not "README.md": the last label is a web TLD and not a file extension.
    private static func isHost(_ w: String) -> Bool {
        let parts = w.split(separator: ".")
        return parts.count > 1 && ["com", "org", "net", "io", "dev", "ai", "co", "edu", "gov", "it", "uk", "de", "fr", "eu", "us", "ca", "info"]
            .contains(String(parts[parts.count - 1]))
    }
}

#if DEBUG
/// The one runnable check: the step table.
/// Run with `-spinnerCheck`; it asserts, prints "spinner check ok" and carries on.
enum OttoThinkingSpinnerCheck {
    static func run() {
        typealias K = OttoThinkingSpinner.Kind
        let table: [(String?, K?)] = [
            (nil, .think), ("Thinking", .think), ("Toolbox call", .think),
            ("Reading app.css", .look), ("Reading README.md", .look), ("Reading jobs.ts", .look), ("Searching for job", .look),
            ("Looking for *.css", .look), ("Remembering", .look), ("Rereading the chat", .look), ("Checking mail", .look),
            ("Looking up Sam", .look), ("Checking your day", .look),
            ("Searching the web for tangerine", .away), ("Reading developer.apple.com", .away), ("Reading github.com", .away),
            ("Opening github.com", .away), ("Running a subagent: check the orb", .away), ("Reconnecting…", .away),
            ("Asking for your approval", .away), ("Code job", .away), ("Pip handoff", .away), ("Delegate", .away),
            ("Searching a website", .away), ("Opening a browser tab", .away),
            ("Editing thinking.jsx", .do), ("Writing notes.md", .do), ("Running tests", .do), ("Building the app", .do),
            ("Committing and pushing", .do), ("Running JavaScript on a website", .do), ("Filling in a form", .do),
            ("Noting that down", .do), ("Running tests for jobs", .do),
            ("Adding to the to-do list", nil), ("Ticking off a to-do", nil), ("Starting the next to-do", nil),
        ]
        for (step, want) in table { assert(K(step: step) == want, "\(step ?? "nil") → \(String(describing: K(step: step)))") }
        print("spinner check ok")
    }
}
#endif
