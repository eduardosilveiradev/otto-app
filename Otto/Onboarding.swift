import AVFoundation
import SwiftUI
import UserNotifications
import VisionKit

/// First launch: meet Otto, pair with the Mac, then the few switches that make it useful.
/// Runs before OttoStore exists, so the store starts on the server it just paired with.
/// An otto://pair link: what the Mac's `apptokens.ts new` prints as a QR code. It may also carry what a call
/// inside the app needs. Anything that isn't one, or names a server that isn't http(s), is nil.
struct PairingLink: Equatable {
    let server: String, token: String
    var callKey: String? = nil, callAssistant: String? = nil
    var host: String { URL(string: server)?.host() ?? server }
    /// A link can come from anyone (a message, a web page, another app), so nothing it carries is used before
    /// the owner has read this and said yes: which Mac, and whether calls change too.
    var question: String { "Connect Otto to \(host)?" }
    var consequence: String {
        callKey != nil && callAssistant != nil ? "Otto will talk to this Mac, and calls inside the app will use the call service this link names. Only connect to a link you made on your own Mac."
            : "Otto will talk to this Mac. Only connect to a link you made on your own Mac."
    }

    init?(_ text: String) {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme == "otto", c.host == "pair" else { return nil }
        func item(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let s = item("server"), let t = item("token"),
              let u = URL(string: s), ["http", "https"].contains(u.scheme), u.host() != nil else { return nil }
        server = s; token = t; callKey = item("vapiKey"); callAssistant = item("vapiAssistant")
    }

    /// Whether that Mac takes this token: the request onboarding and the card make before they keep a pair.
    /// Nil is yes. A yes from the owner isn't enough on its own: a link naming their own Mac with a made-up
    /// token and someone else's call keys would read as theirs, and must change nothing.
    func problem() async -> ServerProblem? {
        guard let url = URL(string: server) else { return .unreachable }
        var req = URLRequest(url: url.appending(path: "app/settings"), timeoutInterval: 10)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (body, answer) = try await URLSession.shared.data(for: req)
            let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { return ServerProblem(status: code, error: nil) ?? .server(code) }
            return ServerProblem.isOtto(body) ? nil : .notOtto
        } catch { return ServerProblem(status: nil, error: error) ?? .unreachable }
    }

    /// Saved as the app reads them at launch (LiveBackend.fromDefaults, CallManager). Only ever after a yes,
    /// and after `problem()` has come back nil.
    func save() {
        Pairing.keep(server: server, token: token)
        saveCallKeys()
    }
    /// Both or neither: half a pair would leave a new key calling an old assistant.
    func saveCallKeys() {
        guard let callKey, let callAssistant else { return }
        UserDefaults.standard.set(callKey, forKey: "vapiPublicKey")
        UserDefaults.standard.set(callAssistant, forKey: "vapiAssistantId")
    }
}

/// A pairing link opened from outside the app (the Camera's QR banner, AirDrop, a message) before the app
/// knew what to do with it: onboarding's pairing step takes it, or the main screen asks first.
@MainActor @Observable final class PairInbox {
    static let shared = PairInbox()
    var link: PairingLink?
}

/// Whether this phone is set up, and what undoes it. A paired phone stays paired through any network failure
/// (no signal, a Mac asleep or out of reach, a timeout): it opens on the thread and keeps trying. Only the Mac
/// refusing its token sends it back to setup.
enum Pairing {
    /// As OttoApp's @AppStorage reads it: never written means set up already if there's a server (an install
    /// from before onboarding existed). bool(forKey:) also takes a launch argument's "YES", which arrives as a string.
    /// Nor is a phone that was paired once and has lost its pair: it asks for a Mac, it never opens on sample data.
    static func setUp(_ d: UserDefaults = .standard) -> Bool {
        (d.object(forKey: "onboarded") == nil ? d.string(forKey: "serverURL")?.isEmpty == false : d.bool(forKey: "onboarded"))
            && (last(d) == nil || pair(d) != nil)
    }

    /// The pair as it's kept: `serverURL` (e.g. "https://mac.tailnet.ts.net" or "http://100.x.y.z:4589") and
    /// `serverToken`. Nil when either is missing.
    static func pair(_ d: UserDefaults = .standard) -> (server: URL, token: String)? {
        guard let s = d.string(forKey: "serverURL")?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
              let url = URL(string: s), url.host != nil,
              let t = d.string(forKey: "serverToken")?.trimmingCharacters(in: .whitespaces), !t.isEmpty
        else { return nil }
        return (url, t)
    }

    /// The one place a pair is saved: only ever one the Mac has just answered Connected to. True when it's a new one.
    @discardableResult static func keep(server: String, token: String, in d: UserDefaults = .standard) -> Bool {
        let same = d.string(forKey: "serverURL") == server && d.string(forKey: "serverToken") == token
        d.set(server, forKey: "serverURL"); d.set(token, forKey: "serverToken")
        d.set(server, forKey: "otto.lastServer")
        d.removeObject(forKey: "otto.signedOut")
        return !same
    }

    /// The Mac this phone was last paired with, also once its pair is gone: whose thread is on the phone.
    static func last(_ d: UserDefaults = .standard) -> URL? { d.string(forKey: "otto.lastServer").flatMap(URL.init(string:)) }
    /// A phone paired by an older build: from now on it counts as paired once. Not a pair that only came as launch
    /// arguments (the scripts').
    static func noteLast() {
        let d = UserDefaults.standard
        guard d.string(forKey: "otto.lastServer") == nil, pair(d) != nil, let id = Bundle.main.bundleIdentifier,
              let s = d.persistentDomain(forName: id)?["serverURL"] as? String, !s.isEmpty else { return }
        d.set(s, forKey: "otto.lastServer")
    }
    /// The Mac turned its token down, and it hasn't been paired since.
    static var signedOut: Bool { UserDefaults.standard.bool(forKey: "otto.signedOut") }

    /// A server's address as it was typed, whole: without its scheme it's https, or http for a bare IP address, which has no
    /// certificate to show. Nil when it can't be one.
    static func address(_ typed: String) -> String? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let bareIP = t.prefix { $0 != ":" && $0 != "/" }.allSatisfy { $0.isNumber || $0 == "." }
        let s = t.contains("://") ? t : (bareIP ? "http://" : "https://") + t
        guard let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host(), !host.isEmpty else { return nil }
        return s
    }

    /// Refusals in a row before the pair is forgotten (about seven seconds of retries): the Mac refuses every token
    /// for as long as it can't read its token file, and a moment's blip there mustn't cost a token shown only once.
    static let refusalsToForget = 3

    /// The socket's handshake turned down with a 401 or 403, or the socket closed for a token revoked while it
    /// was open (otto/server.ts closes with 4401). Not a timeout, a lost network or any other status.
    static func refused(status: Int?, close: Int) -> Bool {
        ServerProblem(status: status, error: nil) == .refused || close == 4401 || close == 4403
    }

    /// Posted once a refused pair is forgotten: OttoApp then opens setup.
    static let forgotten = Notification.Name("otto.pairingForgotten")
    /// Posted once the app has let go of the Mac (or the sample data) it was on: OttoApp then starts on the new pair.
    static let renewed = Notification.Name("otto.pairingRenewed")

    /// The Mac refused `token`: forget the pair, so the next launch opens setup too. Not when a newer pair has been
    /// saved since (a pairing link's Connect), which the Mac hasn't refused. True when it forgot.
    @discardableResult static func forget(token: String, in d: UserDefaults = .standard) -> Bool {
        guard d.string(forKey: "serverToken")?.trimmingCharacters(in: .whitespaces) == token else { return false }
        d.removeObject(forKey: "serverURL"); d.removeObject(forKey: "serverToken"); d.set(false, forKey: "onboarded")
        d.set(true, forKey: "otto.signedOut")
        return true
    }
}

struct OnboardingFlow: View {
    let finish: () -> Void
    /// Paired before: all that's missing is the Mac, so it opens there, and that's all it asks.
    @State private var again = Pairing.last() != nil
    @State private var step = Pairing.last() == nil ? Step.hello : .connect
    @State private var forward = true
    /// Reduce Motion: pages cross-fade instead of sliding.
    @Environment(\.accessibilityReduceMotion) private var still

    enum Step: Int, CaseIterable { case hello, connect, notify, talk, share, awake, done }

    var body: some View {
        VStack(spacing: 0) {
            // Held on every step, so the picture stands at the same height on all of them.
            Segments(on: step.rawValue, of: Step.allCases.count - 2).padding(.top, 14).padding(.bottom, 14).padding(.horizontal, 24)
                .opacity(step == .hello || step == .done || again ? 0 : 1)
                .animation(.easeOut(duration: 0.2), value: step)
            ZStack {
                page(step)
                    .id(step)
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .offset(x: forward ? 40 : -40).combined(with: .opacity),
                        removal: .offset(x: forward ? -40 : 40).combined(with: .opacity)))
            }
            .frame(maxHeight: .infinity)
        }
        .background(Color.ground)
        .tint(.primary)
        // A pairing link tapped outside the app goes straight to the pairing step, which asks about it by name.
        .onChange(of: PairInbox.shared.link, initial: true) { _, link in
            if link != nil, step != .connect { forward = true; withAnimation { step = .connect } }
        }
        #if DEBUG
        .onAppear {
            // `-onboardingStep 3` opens on that page, for screenshots.
            let n = UserDefaults.standard.integer(forKey: "onboardingStep")
            if UserDefaults.standard.object(forKey: "onboardingStep") != nil, let s = Step(rawValue: n) { step = s }
        }
        #endif
    }

    private func go(_ s: Step) {
        forward = s.rawValue > step.rawValue
        withAnimation(.smooth(duration: 0.35)) { step = s }
    }
    private func next() { if let s = Step(rawValue: step.rawValue + 1) { go(s) } }

    @ViewBuilder private func page(_ s: Step) -> some View {
        switch s {
        case .hello: HelloPage(next: next)
        case .connect: ConnectPage(again: again, next: again ? finish : next)
        case .notify: NotifyPage(next: next)
        case .talk: TalkPage(next: next)
        case .share: SharePage(next: next)
        case .awake: AwakePage(next: next)
        case .done: DonePage(finish: finish)
        }
    }
}

// MARK: - Shared pieces

/// The page's picture on a panel across the top, the headline and a line under it, then anything the page asks of you,
/// and the button that moves on. A form or a list comes after the words that explain it, for the eye and VoiceOver.
private struct Page<Hero: View, Content: View, Footer: View>: View {
    let title: String
    let line: String
    /// How much of the page the picture takes.
    var share: CGFloat = 0.44
    @ViewBuilder let hero: Hero
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        // Fills the page; scrolls only once large text no longer fits on it.
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack { hero }
                        .frame(maxWidth: .infinity).frame(height: max(150, g.size.height * share))
                        .background(Color.panel, in: .rect(cornerRadius: 36, style: .continuous))
                        .clipShape(.rect(cornerRadius: 36, style: .continuous))
                        .padding(.horizontal, 12)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title).font(size: 34, weight: .bold, relativeTo: .largeTitle).tracking(-0.9)
                            .accessibilityAddTraits(.isHeader)
                        Text(line).font(size: 17, relativeTo: .body).foregroundStyle(Color.quietInk)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.top, 28)
                    if Content.self != EmptyView.self { content.padding(.horizontal, 24).padding(.top, 24) }
                    Spacer(minLength: 28)
                    // Room for one link under the button on every step, so the button doesn't jump between them:
                    // a hidden button and link set the height, at whatever size the text is.
                    ZStack(alignment: .top) {
                        VStack(spacing: 6) { Primary(label: " ") {}; Secondary(label: " ") {} }.hidden()
                        VStack(spacing: 6) { footer }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity, minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

extension Page where Content == EmptyView {
    init(title: String, line: String, share: CGFloat = 0.44, @ViewBuilder hero: () -> Hero, @ViewBuilder footer: () -> Footer) {
        self.init(title: title, line: line, share: share, hero: hero, content: { EmptyView() }, footer: footer)
    }
}

private struct Primary: View {
    let label: String
    var busy = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Text(label).opacity(busy ? 0 : 1)
                if busy { ProgressView() }
            }
            .font(size: 17, weight: .semibold, relativeTo: .headline)
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .mainButton().controlSize(.large)
        .disabled(busy)
    }
}

private struct Secondary: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(label, action: action)
            .font(size: 16, weight: .medium, relativeTo: .callout)
            .foregroundStyle(Color.quietInk).frame(maxWidth: .infinity)
            // As tall as its words, 44pt to tap: up across the 6pt to the button and no further, the rest down.
            // (At a full 44 it held the page's one button 92pt off the bottom edge.)
            .padding(.top, 6).padding(.bottom, 18).contentShape(.rect).padding(.top, -6).padding(.bottom, -18)
    }
}

// MARK: - The pictures: the app's own pieces, each showing what its page is about

/// The Mac and this phone, with the line between them. Lit, dots run along it, both ways.
private struct Line: View {
    var lit = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "macbook").font(.system(size: 76, weight: .thin))
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !lit || still)) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate * 5
                HStack(spacing: 7) {
                    ForEach(0..<6, id: \.self) { i in
                        let on = lit ? (still ? 1 : 0.25 + 0.75 * pow(max(0, cos(t - Double(i) * 0.9)), 3)) : 0.25
                        Circle().fill(lit ? Color.otto : .primary).opacity(on).frame(width: 7, height: 7)
                    }
                }
            }
            Image(systemName: "iphone").font(.system(size: 64, weight: .thin))
        }
        .accessibilityHidden(true)
    }
}

/// What a notification from Otto looks like, a few of them landing one after another.
private struct Notices: View {
    private let lines = ["Leave by 14:10 for the dentist.", "The electric bill is due tomorrow.", "Your package is out for delivery."]
    var body: some View {
        VStack(spacing: 10) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                HStack(spacing: 12) {
                    OttoAvatar(size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Otto").font(.system(size: 15, weight: .semibold))
                        Text(line).font(.system(size: 15)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12).background(Color.raised, in: .rect(cornerRadius: 22, style: .continuous))
                .rise(i * 4 + 4)
            }
        }
        .padding(.horizontal, 24)
        .accessibilityHidden(true)
    }
}

/// The kind of thing Otto writes, one at a time over its head: each leaves upwards as the next comes in under it.
private struct Says: View {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var i = 0
    private let lines = ["Your 11:30 moved to 11:45.", "The bike shop says your bike is ready.", "Leave by 14:10 for the dentist."]
    var body: some View {
        ZStack {
            // The tallest of them holds the place, so the face never moves.
            SpokenBubble(mine: false) { Text(lines[1]) }.hidden()
            if on {
                Text(lines[i])
                    .padding(.horizontal, Bubble.h).padding(.vertical, Bubble.v)
                    .background(BubbleShape(mine: false, tail: true).fill(Color.raised))   // a step up from the panel it's on
                    .id(i)
                    .transition(still ? .opacity : .asymmetric(insertion: .offset(y: 18).combined(with: .scale(scale: 0.9, anchor: .bottom)).combined(with: .opacity),
                                                               removal: .offset(y: -18).combined(with: .opacity)))
            }
        }
        .font(.system(size: 17)).lineLimit(1).minimumScaleFactor(0.8)
        .animation(still ? .easeOut(duration: 0.25) : .spring(duration: 0.5, bounce: 0.2), value: i)
        .animation(still ? .easeOut(duration: 0.25) : .spring(duration: 0.5, bounce: 0.2), value: on)
        .task(id: on) {
            while on, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2.8)) } catch { return }
                i = (i + 1) % lines.count
            }
        }
        .accessibilityHidden(true)
    }
}

/// Asked out loud, answered out loud.
private struct Asked: View {
    var body: some View {
        VStack(spacing: 8) {
            SpokenBubble(mine: true) { Text("What’s next today?") }.rise(4)
            SpokenBubble(mine: false, other: .raised) { Text("The dentist at 14:30. Leave in twenty minutes.") }.rise(12)
        }
        .font(.system(size: 17)).padding(.horizontal, 24)
        .accessibilityHidden(true)
    }
}

/// Things from other apps, on their way to Otto.
private struct Handed: View {
    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 12) {
                ForEach(Array(["link", "photo", "doc.text", "receipt"].enumerated()), id: \.offset) { i, symbol in
                    Image(systemName: symbol).font(.system(size: 24, weight: .medium))
                        .frame(width: 62, height: 62).background(Color.raised, in: .rect(cornerRadius: 18, style: .continuous))
                        .rise(i * 2 + 4)
                }
            }
            Image(systemName: "arrow.down").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.quietInk).rise(14)
            OttoAvatar(size: 72)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Pages

private struct HelloPage: View {
    let next: () -> Void
    @State private var awake = false

    var body: some View {
        Page(title: "Hi, I’m Otto.",
             line: "One chat that keeps track of the rest: your mail, your calendar, what you said you’d do, and what you asked me to remember.") {
            VStack(spacing: 20) {
                Says(on: awake)
                // Asleep, a tap wakes it; awake, a tap makes it hop and smile.
                OttoAvatar(size: 176, asleep: !awake, pokeable: awake)
                    .onTapGesture { withAnimation(.spring) { awake = true } }
            }
            .task { try? await Task.sleep(for: .seconds(1.2)); withAnimation(.spring) { awake = true } }
        } footer: {
            Primary(label: "Get started", action: next)
        }
    }
}

/// Pairs with the Mac: a QR code from `bun otto/apptokens.ts new <name> --server <url>`,
/// the same otto://pair link pasted, or the two fields typed in. Checked against the server
/// before it's saved, so a typo shows here rather than as an Otto that never wakes up.
private struct ConnectPage: View {
    let again: Bool
    let next: () -> Void
    @State private var server = ""
    @State private var token = ""
    @State private var manual = false
    @State private var scanning = false
    @State private var checking = false
    @State private var problem: String?
    /// Paste only when there's something to paste; the system draws an empty one dimmed, like a broken button.
    /// Reading `hasStrings` doesn't trigger the paste prompt.
    @State private var canPaste = UIPasteboard.general.hasStrings

    private var canScan: Bool { DataScannerViewController.isSupported }
    private static let noScanner = "The scanner isn’t available right now. Paste the link, or type it in."

    /// Why a phone that was paired is here again.
    private var why: String {
        !again ? "" : Pairing.signedOut ? "Your Mac signed this phone out. Pair it again to carry on; your messages are still here. "
            : "This phone isn’t connected to a Mac. Pair it to carry on; your messages are still here. "
    }

    /// Right under what it's about (the fields, or the command and Paste), not under a link or down by the
    /// buttons. Its line is always held, so the page doesn't re-centre and jump when an error arrives.
    private var problemLine: some View {
        Text(problem ?? " ").font(.subheadline).foregroundStyle(Color.redInk).frame(maxWidth: .infinity, alignment: .leading)
            .opacity(problem == nil ? 0 : 1)
            .accessibilityHidden(problem == nil)
    }

    var body: some View {
        Page(title: "Connect to your Mac",
             line: why + (manual ? "The server address and the app token from your Mac."
                                 : "In your Otto folder on your Mac, run this, then scan the code it opens."),
             share: 0.2) {
            Line(lit: checking)
        } content: {
            VStack(spacing: 12) {
                if manual {
                    // Two fields with a hairline between, so filled in they still read as two.
                    VStack(spacing: 0) {
                        TextField("https://your-mac.your-tailnet.ts.net", text: $server)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .accessibilityLabel("Server address")   // the placeholder is an example, not a name
                            .padding(16)
                        Rectangle().fill(Color.hairline).frame(height: 0.5).padding(.leading, 16)
                        SecureField("App token", text: $token)
                            .padding(16)
                    }
                    .textFieldStyle(.plain)
                    .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
                    problemLine
                    Secondary(label: "Scan a code instead") { withAnimation { manual = false; problem = nil } }
                } else {
                    // The whole command, as it runs: a shell line continuation keeps "--server" in one piece,
                    // and the address is an example to swap for the Mac's own.
                    Text(verbatim: "bun otto/apptokens.ts new iPhone \\\n  --server \\\n  https://your-mac.your-tailnet.ts.net")
                        .font(size: 13, design: .monospaced, relativeTo: .footnote)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
                    Text("Put your Mac’s own address in place of the last line: Tailscale’s menu on the Mac shows it. Tailscale has to be on, on the Mac and on this phone.")
                        .font(.subheadline).foregroundStyle(Color.quietInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The same pairing link, pasted: with the command it pairs, not down among the buttons.
                    if canPaste {
                        PasteButton(payloadType: String.self) { strings in
                            guard let s = strings.first else { return }
                            Task { @MainActor in await take(s) }
                        }
                        .buttonBorderShape(.capsule)
                        .labelStyle(.titleAndIcon)
                        .tint(Color(white: 0.32))   // the system draws it filled, with white words: a grey, beside the main button
                    }
                    problemLine
                    // The other way in, beside the one it replaces; with no camera it's the big button instead.
                    if canScan { Secondary(label: "Type it in") { withAnimation { manual = true; problem = nil } } }
                }
            }
        } footer: {
            if manual {
                Primary(label: "Connect", busy: checking) { Task { await connect(server, token) } }
            } else if canScan {
                Primary(label: "Scan code", busy: checking) {
                    // Denied, the scanner opens black with no word why: say so here instead.
                    if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) {
                        problem = "Otto can’t use the camera. Turn it on in Settings, or type it in."
                    } else { scanning = true }
                }
            } else {
                // No camera scanner: typing it in is the main way, so it gets the big button.
                Primary(label: "Type it in") { withAnimation { manual = true; problem = nil } }
            }
            // Not on a phone with a conversation of its own: sample data in its place would read as having lost it.
            if !again { Secondary(label: "Look around with sample data") { next() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in canPaste = UIPasteboard.general.hasStrings }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in canPaste = UIPasteboard.general.hasStrings }
        #if DEBUG
        // `-connectManual` opens the typed form; `-connectProblem` with it shows the error line.
        .onAppear {
            if CommandLine.arguments.contains("-connectManual") { manual = true; server = "https://mac.example.ts.net"; token = "demo-token" }
            if CommandLine.arguments.contains("-connectProblem") { problem = "Can’t reach the Mac. Is Tailscale on?" }
        }
        #endif
        // One opened from outside the app (PairInbox) is asked about first, by name: scanning or pasting here is
        // the owner's own act, a link that opened the app is not.
        .alert(PairInbox.shared.link?.question ?? "", isPresented: Binding(get: { PairInbox.shared.link != nil }, set: { if !$0 { PairInbox.shared.link = nil } }),
               presenting: PairInbox.shared.link) { link in
            Button("Connect") { Task { await take(link) } }
            Button("Cancel", role: .cancel) {}
        } message: { link in Text(link.consequence) }
        .sheet(isPresented: $scanning) {
            QRScanner { code in
                scanning = false
                Task { await take(code) }
            } failed: {
                scanning = false
                problem = Self.noScanner
            }
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                Button("Cancel", systemImage: "xmark") { scanning = false }
                    .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding()
            }
            .presentationDetents([.large])
        }
    }

    /// An otto://pair link from the scanner or the clipboard.
    private func take(_ text: String) async {
        guard let link = PairingLink(text) else { problem = "That isn’t an Otto pairing code."; return }
        await take(link)
    }

    /// The call keys are kept only once the Mac has answered: a link whose server never did changes nothing.
    private func take(_ link: PairingLink) async {
        server = link.server; token = link.token
        if await connect(link.server, link.token) { link.saveCallKeys() }
    }

    /// True once the Mac has taken the token and the pair is saved.
    @discardableResult private func connect(_ s: String, _ t: String) async -> Bool {
        let t = t.trimmingCharacters(in: .whitespaces)
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty, !t.isEmpty else { problem = "Fill in both."; return false }
        guard let s = Pairing.address(s), let url = URL(string: s) else { problem = "That isn’t an address. It looks like https://your-mac.your-tailnet.ts.net."; return false }
        checking = true; problem = nil
        defer { checking = false }
        var req = URLRequest(url: url.appending(path: "app/settings"), timeoutInterval: 10)
        req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        do {
            let (body, res) = try await URLSession.shared.data(for: req)
            switch (res as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200..<300 where ServerProblem.isOtto(body):
                Pairing.keep(server: s, token: t)
                OttoStore.renew()   // one may be there already: from before this phone was signed out, or a background launch
                next()
                return true
            case 401, 403: problem = "The Mac didn’t accept that token."
            case let code where code >= 500: problem = ServerProblem.server(code).message
            default: problem = "Reached something, but it isn’t Otto."
            }
        } catch {
            // Which of the three it is: no network on the phone, a Mac that's slow, or one that isn't there.
            switch ServerProblem(status: nil, error: error) {
            case .offline?: problem = ServerProblem.offline.message
            case .timedOut?: problem = "The Mac took too long to answer. Is it awake?"
            default: problem = "Can’t reach the Mac. Is Tailscale on?"
            }
        }
        return false
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    /// The camera couldn't be started, or stopped being available (another app took it, a restriction): the
    /// sheet would otherwise sit there black with no word why.
    var failed: () -> Void = {}

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        do { try vc.startScanning() } catch { let failed = failed; DispatchQueue.main.async { failed() } }
        return vc
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(found: found, failed: failed) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        let failed: () -> Void
        private var done = false
        init(found: @escaping (String) -> Void, failed: @escaping () -> Void) { self.found = found; self.failed = failed }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { failed() }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in items {
                guard !done, let s = b.payloadStringValue else { continue }
                done = true
                scanner.stopScanning()
                found(s)
            }
        }
    }
}

private struct NotifyPage: View {
    let next: () -> Void
    var body: some View {
        Page(title: "Let me tap you on the shoulder",
             line: "Replies, reminders you set, and the odd thing that can’t wait. Everything else waits for a quiet moment.") {
            Notices()
        } footer: {
            Primary(label: "Allow notifications") {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                    Task { @MainActor in next() }
                }
            }
            Secondary(label: "Not now", action: next)
        }
    }
}

private struct TalkPage: View {
    let next: () -> Void
    var body: some View {
        Page(title: "Talk to me anywhere",
             line: "You don’t have to open the app.", share: 0.3) {
            Asked()
        } content: {
            VStack(alignment: .leading, spacing: 18) {
                row("mic", "\u{201C}Hey Siri, ask Otto\u{2026}\u{201D}", "I answer out loud.")
                row("button.horizontal.top.press", "The Action Button", "Settings → Action Button → Shortcut → Message Otto.")
                row("waveform", "Talk", "Hold the phone button in the chat, then Talk.")
            }
        } footer: {
            Primary(label: "Continue", action: next)
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            GlyphTile(symbol: icon, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(size: 17, weight: .semibold, relativeTo: .headline)
                Text(detail).font(.subheadline).foregroundStyle(Color.quietInk)
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SharePage: View {
    let next: () -> Void
    var body: some View {
        Page(title: "Send me anything",
             line: "Links, photos, PDFs, a receipt. Share from any app and pick Otto. If it isn’t in the row, tap More and add it.") {
            Handed()
        } footer: {
            Primary(label: "Continue", action: next)
        }
    }
}

private struct AwakePage: View {
    let next: () -> Void
    /// Read by Keepalive.enabled.
    @AppStorage("stayAwake") private var stayAwake = true
    var body: some View {
        Page(title: "Stay connected",
             line: "Keeps the line to your Mac open in the background, so messages arrive the moment I send them. Costs a little battery. Without it, iOS lets me check in now and then, and anything urgent comes through Bark if your Mac has it set up.") {
            Line(lit: true)
        } footer: {
            // Asked like notifications are: a yes and a not now, no switch to read first.
            Primary(label: "Stay connected") { stayAwake = true; next() }
            Secondary(label: "Not now") { stayAwake = false; next() }
        }
    }
}

private struct DonePage: View {
    let finish: () -> Void
    @AppStorage("serverURL") private var server = ""
    @State private var cheered = 0
    var body: some View {
        Page(title: "All set",
             line: server.isEmpty ? "You’re on sample data. Pair with your Mac any time from my contact card."
                                  : "Say hi whenever. I’ll be here.") {
            // Set up at last: a beat of joy as the page lands (once; the user's taps can have more).
            OttoAvatar(size: 196, joys: cheered, pokeable: true)
                .task { try? await Task.sleep(for: .seconds(0.5)); cheered = 1 }
        } footer: {
            Primary(label: "Say hi", action: finish)
        }
    }
}
