import AVFoundation
import SwiftUI

// Calls Otto places for you (callbot on the Mac), live: the transcript as it is
// spoken, the call's audio, and a hand on it — say a line, give the bot an
// instruction, end it, or have it transferred to your phone. All of it comes
// from the dashboard API's /app/dash/calls routes with the app's own token.
// A Mac without callbot answers those with an error, and then none of this shows.

// MARK: - Wire types (otto/dash-types.ts)

struct DashCall: Decodable, Identifiable, Equatable {
    struct Line: Decodable, Equatable { let role: String; let text: String }
    let id: String; let to: String; let task: String; let status: String; let seq: Int
    let createdAt: Double; let startedAt: Double?; let endedAt: Double?; let endedReason: String?
    let lines: [Line]; let partial: [String: String]; let takeover: Bool

    var live: Bool { status != "ended" }
    var created: Date { Date(timeIntervalSince1970: createdAt / 1000) }
    var started: Date? { startedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
    var ended: Date? { endedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// "Live", "Ringing", "Handed to you"…
    var statusLabel: String {
        switch status {
        case "in-progress": "Live"
        case "ringing": "Ringing"
        case "forwarding": "Transferring"
        case "ended": endedReason == "assistant-forwarded-call" ? "Handed to you" : "Ended"
        default: "Dialing"
        }
    }
}

struct DashCalls: Decodable { let calls: [DashCall] }
private struct ControlResult: Decodable { let ok: Bool; let error: String? }
private struct ListenTicket: Decodable { let url: String }

// MARK: - The call list, watched

/// Every call the Mac holds (live, or ended in the last two hours), re-read every
/// few seconds while the chat is on screen. `live` drives the banner.
@MainActor @Observable
final class CallWatch {
    var calls: [DashCall] = []
    /// False once the Mac has answered with an error: no callbot there, so stop asking often.
    var available = true
    var live: DashCall? { calls.first(where: \.live) }

    func run(_ backend: OttoBackend) async {
        while !Task.isCancelled {
            if let r: DashCalls = await backend.dash("calls") {
                calls = r.calls
                available = true
            } else {
                available = false
            }
            let wait: Duration = !available ? .seconds(60) : live != nil ? .seconds(3) : .seconds(8)
            try? await Task.sleep(for: wait)
        }
    }
}

/// The banner is for a chat in front: nothing is asked while it isn't, and it's read again at once on coming back.
struct WatchesCalls: ViewModifier {
    let calls: CallWatch
    @Environment(OttoStore.self) private var store
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.task(id: [store.connected, phase == .active]) { if phase == .active { await calls.run(store.backend) } }
    }
}

// MARK: - The banner over the chat

/// A FaceTime-style pill under the header while Otto is on a call. Tap to open it.
struct CallBanner: View {
    let call: DashCall
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            BannerRow(symbol: "phone.fill", tint: .greenInk, title: "Calling \(call.to)", line: call.task) { CallClock(call: call) }
        }
        .tint(.primary)
        .padding(.horizontal, 16)
        .accessibilityLabel("Otto is on a call to \(call.to). Open it.")
    }
}

/// Something live under the header: what it is, a line about it, and the clock that matters, large at the end.
struct BannerRow<Clock: View>: View {
    let symbol: String
    var tint: Color = .primary
    let title: String
    let line: String
    @ViewBuilder let clock: Clock
    var body: some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: symbol, tint: tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(size: 16, weight: .semibold, relativeTo: .callout).monospacedDigit()
                Text(line).font(size: 14, relativeTo: .subheadline).foregroundStyle(Color.quietInk)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            clock.font(size: 17, weight: .semibold, relativeTo: .headline).monospacedDigit().lineLimit(1).fixedSize()
        }
        .padding(.leading, 10).padding(.trailing, 18).padding(.vertical, 10)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
    }
}

/// "1:23" since the call connected, or the status before it does.
struct CallClock: View {
    let call: DashCall
    var body: some View {
        if let start = call.started {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let s = Int((call.ended ?? tl.date).timeIntervalSince(start))
                Text(String(format: "%d:%02d", s / 60, s % 60))
            }
        } else {
            Text(call.statusLabel)
        }
    }
}

// MARK: - What a talk, a call and a call Otto places share

/// The controls on one bar, each its glyph over its name, ending in the red one.
struct CallBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 4) { content }
            .padding(6)
            .glassEffect(.regular, in: .rect(cornerRadius: 30, style: .continuous))
            .frame(maxWidth: 460)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // three names share the width of a phone
    }
}

struct CallBarButton: View {
    let symbol: String
    let label: String
    /// A switch that's on now: the solid one.
    var on = false
    var end = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium)).frame(height: 25)
                Text(label).font(size: 13, weight: .medium, relativeTo: .footnote).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(end ? Color.white : on ? .onMain : .primary)
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 68)
            .background(end ? Color.hangUp : on ? .main : .clear, in: .rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.press)
        .accessibilityLabel(label)   // what it says, not the symbol's name
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Something said out loud, in the thread's own bubble: yours on the trailing side.
struct SpokenBubble<Content: View>: View {
    let mine: Bool
    /// Otto's side, where the page's own grey isn't what's behind it (on a panel).
    var other: Color = .incomingBubble
    @ViewBuilder let content: Content
    var body: some View {
        content
            .foregroundStyle(mine ? Color.onMine : .primary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Bubble.h).padding(.vertical, Bubble.v)
            .background(BubbleShape(mine: mine, tail: true).fill(mine ? Color.mine : other))
            .padding(mine ? .leading : .trailing, 40)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

// MARK: - One call

/// The call itself: transcript, Listen, and the controls. Long-polls the Mac while it is live.
struct CallSheet: View {
    @State var call: DashCall
    @Environment(OttoStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var note: String?
    @State private var handedOff = false
    @State private var confirmEnd = false
    @State private var confirmTakeover = false
    @State private var listener = CallListener()

    private var canAct: Bool { call.live && !handedOff }

    var body: some View {
        NavigationStack {
            // The controls float on a system bar over the transcript's soft edge, as the thread's composer does.
            transcript
                .safeAreaBar(edge: .bottom, spacing: 0) { if canAct { controls } }
            .navigationTitle(call.to)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(call.to).font(.headline).monospacedDigit()
                        HStack(spacing: 5) {
                            Text(call.statusLabel).fontWeight(.medium).foregroundStyle(call.live ? Color.greenInk : .quietInk)
                            if call.started != nil { CallClock(call: call).foregroundStyle(Color.quietInk) }
                        }
                        .font(.footnote).monospacedDigit()
                    }
                }
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
            }
        }
        .tint(.primary)
        .task(id: call.live) { await follow() }
        .onChange(of: call.live) { if !call.live { listener.stop() } }
        .onDisappear { listener.stop() }
        .confirmationDialog("End the call?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("Hang Up", role: .destructive) { Task { await send("end") } }
        }
        .confirmationDialog("Take over the call?", isPresented: $confirmTakeover, titleVisibility: .visible) {
            Button("Ring My Phone") { Task { await send("takeover") } }
        } message: { Text("Otto tells them to hold on and transfers the call to your number.") }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                // What Otto was asked to get done, before what was said to get there.
                Text(call.task).font(size: 24, weight: .semibold, relativeTo: .title2).tracking(-0.3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.top, 8).padding(.bottom, 16)
                let partial = ["user", "assistant"].compactMap { r in call.partial[r].map { DashCall.Line(role: r, text: $0) } }
                if call.lines.isEmpty && partial.isEmpty {
                    Text(call.live ? "Nobody has spoken yet." : "Nothing was said on this call.")
                        .foregroundStyle(Color.quietInk).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
                ForEach(Array(call.lines.enumerated()), id: \.offset) { i, l in
                    CallBubble(line: l, first: i == 0 || call.lines[i - 1].role != l.role)
                }
                ForEach(partial, id: \.role) { l in
                    CallBubble(line: l, first: call.lines.last?.role != l.role, partial: true)
                }
                if let note { Text(note).font(.subheadline).foregroundStyle(Color.quietInk).padding(.top, 12) }
                Color.clear.frame(height: 1).id("end")
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
        .background(Color.ground)
        .defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            // The thread composer's shape: the send pill inside the field, there once there's something to send.
            TextField("Something to say on the call", text: $draft, axis: .vertical)
                .lineLimit(1...4).tint(.otto)
                .padding(.leading, 20).padding(.trailing, 52).padding(.vertical, 14)
                .overlay(alignment: .bottomTrailing) {
                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Menu {
                            Button { Task { await say("say") } } label: { Label("Say it word for word", systemImage: "speaker.wave.2") }
                            Button { Task { await say("tell") } } label: { Label("Tell Otto what to do", systemImage: "text.bubble") }
                        } label: { SendArrow() } primaryAction: { Task { await say("say") } }
                        .padding(8)
                        .accessibilityLabel("Say it. Hold for more.")
                    }
                }
                .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
            CallBar {
                CallBarButton(symbol: listener.playing ? "speaker.wave.2.fill" : "headphones", label: listener.playing ? "Listening" : "Listen in", on: listener.playing) {
                    Task { await listener.toggle(call: call.id, backend: store.backend) }
                }
                .accessibilityLabel(listener.playing ? "Stop listening" : "Listen")
                // Only when the line can be handed over; a disabled one read as a broken button.
                if call.takeover { CallBarButton(symbol: "phone.arrow.right", label: "Take over") { confirmTakeover = true } }
                CallBarButton(symbol: "phone.down.fill", label: "End call", end: true) { confirmEnd = true }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
    }

    private func say(_ action: String) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if await send(action, text: text) { draft = "" }
    }

    @discardableResult
    private func send(_ action: String, text: String? = nil) async -> Bool {
        var body: [String: Any] = ["id": call.id, "action": action]
        if let text { body["text"] = text }
        guard let r: ControlResult = await store.backend.dash("calls/control", method: "POST", body: body) else {
            note = "Couldn’t reach your Mac."
            return false
        }
        if r.ok {
            note = ["say": "Said on the call.", "tell": "Told Otto.", "end": "Hanging up.", "takeover": "Ringing your phone."][action]
            if action == "end" || action == "takeover" { handedOff = true; listener.stop() }
        } else {
            note = r.error ?? "Otto couldn’t do that."
        }
        return r.ok
    }

    /// Waits on the Mac for each change while the call is live; a failed poll backs off.
    private func follow() async {
        var fails = 0
        while call.live && !Task.isCancelled {
            if let c: DashCall = await store.backend.dash("calls", query: ["id": call.id, "after": String(call.seq)]) {
                if c != call { withAnimation(.snappy) { call = c } }
                fails = 0
            } else {
                fails += 1
                try? await Task.sleep(for: .seconds(min(30, 1 << min(fails, 5))))
            }
        }
    }
}

private struct CallBubble: View {
    let line: DashCall.Line
    let first: Bool
    var partial = false
    /// Otto speaks for you, so its lines sit on your side.
    private var ours: Bool { line.role == "assistant" }

    var body: some View {
        VStack(alignment: ours ? .trailing : .leading, spacing: 4) {
            if first {
                Text(ours ? "Otto" : "Them").font(.footnote.weight(.medium)).foregroundStyle(Color.quietInk).padding(.horizontal, 12).padding(.top, 12)
            }
            // The thread's own bubbles: Otto's side as what you say, theirs as what's said to you.
            SpokenBubble(mine: ours) { Text(line.text) }.opacity(partial ? 0.55 : 1)
        }
        .frame(maxWidth: .infinity, alignment: ours ? .trailing : .leading)
    }
}

// MARK: - The contact card's list

/// Calls in the last two hours, newest first.
struct CallsScreen: View {
    @Environment(OttoStore.self) private var store
    @State private var open: DashCall?

    var body: some View {
        Loaded(path: "calls") { (r: DashCalls, reload) in
            PageScroll(spacing: 10) {
                ForEach(r.calls) { c in
                    Button { open = c } label: {
                        HStack(alignment: .top, spacing: 12) {
                            GlyphTile(symbol: c.live ? "phone.fill" : "phone", tint: c.live ? .greenInk : .primary, size: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(c.to).font(size: 17, weight: .semibold, relativeTo: .headline).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
                                    Text(ago(c.created)).font(.subheadline).foregroundStyle(Color.quietInk)
                                }
                                Text(c.task).font(size: 16, relativeTo: .callout).lineLimit(2)
                                Text(c.statusLabel).font(size: 14, weight: .medium, relativeTo: .subheadline).foregroundStyle(c.live ? Color.greenInk : .quietInk)
                            }
                            .multilineTextAlignment(.leading)
                        }
                        .foregroundStyle(.primary).panelBox()
                    }
                    .buttonStyle(.press)
                }
            }
            .emptyState(r.calls.isEmpty, "No recent calls",
                        "Calls from the last two hours. Ask Otto to call somewhere and it shows up here while it rings.")
            .refreshable { await reload() }
        }
        .pageTitle("Calls")
        .sheet(item: $open) { CallSheet(call: $0) }
    }
}

// MARK: - Listening

/// Plays a call's audio from a one-time socket the Mac hands out: raw 16-bit PCM
/// whose first text frame names the sample rate and channels (one side of the
/// call per channel). Both sides are mixed to mono into a player node.
@MainActor @Observable
final class CallListener {
    private(set) var playing = false
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var player: AVAudioPlayerNode?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Asked for, and not yet playing: the sheet can close, or the button be tapped again, before it is.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var asking = false

    func toggle(call id: String, backend: OttoBackend) async {
        if playing { stop(); return }
        guard !asking else { return }
        asking = true
        asked += 1
        let mine = asked
        defer { if asked == mine { asking = false } }
        guard let t: ListenTicket = await backend.dash("calls/listen", method: "POST", body: ["id": id]),
              let url = URL(string: t.url), asked == mine else { return }
        await Speaker.take(.call, mode: .spokenAudio)
        guard asked == mine else { return Speaker.give(.call) }
        start(url)
    }

    private func start(_ url: URL) {
        let socket = URLSession.shared.webSocketTask(with: url)
        self.socket = socket
        socket.resume()
        playing = true
        task = Task { [weak self] in
            var rate = 16_000.0, channels = 2
            while let self, !Task.isCancelled {
                guard let msg = try? await socket.receive() else { break }
                switch msg {
                case .string(let s):
                    if let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] {
                        rate = (j["sampleRate"] as? Double) ?? rate
                        channels = (j["channels"] as? Int) ?? channels
                    }
                case .data(let d):
                    self.play(d, rate: rate, channels: max(1, channels))
                @unknown default: break
                }
            }
            self?.stop()
        }
    }

    private func play(_ data: Data, rate: Double, channels: Int) {
        let frames = data.count / 2 / channels
        guard frames > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        if engine == nil {
            let e = AVAudioEngine(), p = AVAudioPlayerNode()
            e.attach(p)
            e.connect(p, to: e.mainMixerNode, format: format)
            engine = e; player = p
        }
        // Stopped, or not started: headphones in or out, a phone call. Playing on it then would crash.
        if let engine, !engine.isRunning {
            guard (try? engine.start()) != nil, engine.isRunning else { return }
            player?.play()
        }
        buf.frameLength = AVAudioFrameCount(frames)
        let out = buf.floatChannelData![0]
        data.withUnsafeBytes { raw in
            let pcm = raw.bindMemory(to: Int16.self)
            for i in 0..<frames {
                var s: Float = 0
                for c in 0..<channels { s += Float(Int16(littleEndian: pcm[i * channels + c])) }
                out[i] = s / Float(channels) / 32768
            }
        }
        player?.scheduleBuffer(buf)
    }

    func stop() {
        asked += 1; asking = false
        guard playing else { return }
        playing = false
        task?.cancel(); task = nil
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        player?.stop(); engine?.stop()
        player = nil; engine = nil
        Speaker.give(.call)
    }
}
