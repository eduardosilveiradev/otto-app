import AppIntents
import CoreLocation
import MapKit
import UIKit

/// "Hey Siri, ask Otto", and the same thing on the Action Button. App Intents need
/// no Siri entitlement; SiriKit's INSendMessageIntent would, and a free personal team
/// can't provision it. There's only one recipient, so nothing to resolve.
struct MessageOtto: AppIntent {
    static let title: LocalizedStringResource = "Message Otto"
    static let description = IntentDescription("Ask Otto something and hear the answer, without opening the app.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    // Siri now reads out the user's day, so a locked phone has to be unlocked first; a Face ID glance does that hands-free.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Message", requestValueDialog: "What should I tell Otto?")
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = OttoStore.shared
        let mine = Message(from: .me, text: text)
        if let a = await store.siri(mine, send: { await $0.ask(id: mine.wireID, text: text, via: "siri") }) {
            return .result(dialog: try await spoken(a))
        }
        let sent = await store.sendAndConfirm(mine.id)
        return .result(dialog: sent ? "Sent." : "Otto’s offline. It goes out next time the app connects.")
    }
}

/// For the Shortcuts "Transaction" automation: Wallet hands over each Apple Pay payment and
/// this passes it to Otto, who files it in money tracking. Runs locked and in the background,
/// says nothing, and never opens the app.
struct LogPayment: AppIntent {
    static let title: LocalizedStringResource = "Log Payment"
    static let description = IntentDescription("Send a Wallet payment to Otto’s money tracking.")
    static let supportedModes: IntentModes = [.background]
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Amount") var amount: String
    @Parameter(title: "Merchant", default: "") var merchant: String
    @Parameter(title: "Card", default: "") var card: String

    @MainActor
    func perform() async throws -> some IntentResult {
        // The payment as a money card in the thread, keyed with its id so Otto's 👍 lands on it.
        let title = merchant.isEmpty ? amount : "\(amount) · \(merchant)"
        let day = Date().formatted(.iso8601.year().month().day())
        let mine = Message(from: .me, text: card.isEmpty ? "Payment" : card,
                           recorded: [RecordedCard(kind: "money", id: UUID().uuidString, title: title, detail: day, body: nil, action: nil)],
                           wallet: ["amount": amount, "merchant": merchant, "card": card])
        let posted = await OttoStore.shared.siri(mine) { live in
            await live.logPayment(id: mine.wireID, amount: amount, merchant: merchant, card: card) ? LiveBackend.Answer(reply: nil) : nil
        }
        // Offline (a basement shop, the metro): kept pending and sent when the app next connects, never dropped.
        if posted == nil { _ = await OttoStore.shared.sendAndConfirm(mine.id) }
        return .result()
    }
}

/// A photo to file. It gets no AppShortcut phrase: Siri can't fill a photo parameter, and a camera
/// can't run headless. The only system camera outside the app is the Shortcuts "Take Photo" action,
/// so the user builds "Take Photo, then Snap to Otto" once.
struct SnapToOtto: AppIntent {
    static let title: LocalizedStringResource = "Snap to Otto"
    static let description = IntentDescription("Send Otto a photo to file: homework, a receipt, something to keep. Put Take Photo before it in a shortcut.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Photo", supportedContentTypes: [.image], inputConnectionBehavior: .connectToPreviousIntentResult)
    var photo: IntentFile

    @Parameter(title: "Note")
    var note: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let image = UIImage(data: photo.data), let jpeg = OttoStore.jpeg(image) else {
            return .result(dialog: "That isn’t a photo I can read.")
        }
        let words = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var mine = Message(from: .me, text: words, image: jpeg)
        mine.snap = true
        guard let a = await OttoStore.shared.siri(mine, send: { await $0.snap(jpeg, note: words, id: mine.wireID) }) else {
            // Unreachable: it goes up as a plain photo when the app next connects, pending until then.
            let sent = await OttoStore.shared.sendAndConfirm(mine.id)
            return .result(dialog: sent ? "Sent." : "Otto’s offline. The photo goes out next time the app connects.")
        }
        return .result(dialog: try await spoken(a))
    }
}

struct SaveThisPlace: AppIntent {
    static let title: LocalizedStringResource = "Save This Place"
    static let description = IntentDescription("Tell Otto where you are and what you think of it.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Comment")
    var comment: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var said = comment
        if said == nil { said = try? await $comment.requestValue("Anything about it?") }   // the optional voice comment
        let words = said?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var fix = await Here.location()
        if fix == nil {   // first use (the permission prompt) or not "in use" yet: once in the foreground
            LaunchMorph.skip()   // Siri opens the app on its question, not on the launch
            try await continueInForeground("Otto needs your location for this.", alwaysConfirm: false)
            fix = await Here.location()
        }
        guard let fix else { return .result(dialog: "Couldn’t get your location.") }
        let place = await Here.describe(fix)
        let mine = Message(from: .me, text: "📍 " + (words.isEmpty ? (place["name"] as? String ?? "here") : words))
        guard let a = await OttoStore.shared.siri(mine, send: { await $0.ask(id: mine.wireID, text: words, via: "here", place: place) }) else {
            OttoStore.shared.giveUp(mine.id)   // the place can't ride a later retry: say it didn't go
            return .result(dialog: "Otto’s offline, so that place isn’t saved.")
        }
        return .result(dialog: try await spoken(a))
    }
}

/// Where the phone is, and what it calls the place. Reverse geocoding happens on the phone,
/// so there's no key and no third party on the Mac.
enum Here {
    @MainActor static func location() async -> CLLocation? {
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        return await withTaskGroup(of: CLLocation?.self) { g in
            g.addTask {
                do {
                    for try await u in CLLocationUpdate.liveUpdates() {
                        if u.authorizationDenied || u.authorizationDeniedGlobally || u.authorizationRestricted || u.insufficientlyInUse { return nil }
                        if let l = u.location, (0...100).contains(l.horizontalAccuracy) { return l }
                    }
                } catch {}
                return nil
            }
            g.addTask { try? await Task.sleep(for: .seconds(8)); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
    }

    static func describe(_ l: CLLocation) async -> [String: Any] {
        var out: [String: Any] = ["lat": l.coordinate.latitude, "lon": l.coordinate.longitude, "accuracy": l.horizontalAccuracy]
        // MapKit's iOS 26 request: CLGeocoder is deprecated in the 26 SDK.
        if let req = MKReverseGeocodingRequest(location: l), let item = try? await req.mapItems.first {
            out.merge(["name": item.name, "address": item.address?.shortAddress,
                       "city": item.addressRepresentations?.cityName, "country": item.addressRepresentations?.regionName]
                .compactMapValues { $0 }) { _, new in new }
        }
        return out
    }
}

extension AppIntent {
    /// What Siri says back: Otto's first reply, or `late` while it's still coming. A reply with
    /// buttons is waiting on a tap (a write never happens from Siri), so the app opens on the thread.
    @MainActor func spoken(_ a: LiveBackend.Answer, late: IntentDialog = "Still on it. The answer will be in the chat.") async throws -> IntentDialog {
        guard let r = a.reply else { return late }
        if !r.buttons.isEmpty { LaunchMorph.skip(); try await continueInForeground(nil, alwaysConfirm: false) }
        return "\(r.text)"
    }
}

/// The Action Button's call: a web call with Otto, or, during one, its end, so one press starts it and
/// the next hangs up (in the background, without opening the app). Without web calls it does what the
/// header's phone button does: Otto's number, or the alert saying where to set one up.
struct CallOtto: AppIntent {
    static let title: LocalizedStringResource = "Call Otto"
    static let description = IntentDescription("Start a call with Otto over the internet, or hang up the one you're on.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    @MainActor
    func perform() async throws -> some IntentResult {
        if let call = CallManager.current, call.phase == .connecting || call.phase == .live {
            call.hangUp()
            return .result()
        }
        try await continueInForeground(nil, alwaysConfirm: false)
        Doors.open("call")
        return .result()
    }
}

/// "Ring my phone" from Shortcuts, the Action button, Control Center or an automation (leaving home): every message
/// rings this phone, Mac app open or not, until the Mac is used again. Over the socket, without opening the app.
struct RingMyPhone: AppIntent {
    static let title: LocalizedStringResource = "Ring My Phone"
    static let description = IntentDescription("Have Otto ring this phone for every message, even with your Mac open, until you use your Mac again. Or turn that off.")
    static let supportedModes: IntentModes = [.background]
    // A leaving-home automation runs on a locked phone, and a switch for where alerts go gives nothing away.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Ring my phone", default: .on) var state: RingSwitch
    static var parameterSummary: some ParameterSummary { Summary("Ring my phone: \(\.$state)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(await Self.answer(state == .on))")
    }

    /// What it says, in every case: done, can't reach the Mac, or a Mac whose Otto is too old for it.
    @MainActor static func answer(_ on: Bool) async -> String {
        let store = OttoStore.shared
        guard store.backend is LiveBackend else { return String(localized: "Otto isn’t set up on this phone yet, so nothing changed.") }
        switch await store.backend.ringPhone(on) {
        case .done(let r):
            store.showRing(r)
            return r.on ? String(localized: "Otto will ring this phone for everything until you use your Mac again.")
                : String(localized: "Ring my phone is off.")
        case .unknown: return String(localized: "The Otto on your Mac doesn’t have Ring my phone yet, so nothing changed.")
        case .unreachable: return String(localized: "Couldn’t reach your Mac, so nothing changed.")
        }
    }
}

enum RingSwitch: String, AppEnum {
    case on, off
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Ring My Phone"
    static let caseDisplayRepresentations: [RingSwitch: DisplayRepresentation] = [.on: "On", .off: "Off"]
}

struct OttoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: MessageOtto(),
                    // Not "message/tell Otto": Siri hands those to Messages, and there's a contact named Otto.
                    phrases: ["Ask \(.applicationName)", "Ping \(.applicationName)", "Talk to \(.applicationName)"],
                    shortTitle: "Message Otto", systemImageName: "message")
        AppShortcut(intent: SaveThisPlace(),
                    phrases: ["Save this place in \(.applicationName)", "Pin this place in \(.applicationName)", "\(.applicationName), save this place"],
                    shortTitle: "Save This Place", systemImageName: "mappin.and.ellipse")
        // Not "Call Otto": Siri hands that to the Phone app, and there's a contact named Otto.
        AppShortcut(intent: CallOtto(),
                    // No "hang up" phrase: said with no call live, it would place one.
                    phrases: ["Start a call with \(.applicationName)", "\(.applicationName) call"],
                    shortTitle: "Call Otto", systemImageName: "phone")
        AppShortcut(intent: OpenWalkie(),
                    // Not "Talk to Otto": that one is Message Otto's.
                    phrases: ["Talk with \(.applicationName)", "\(.applicationName) talk mode", "Start talk mode in \(.applicationName)"],
                    shortTitle: "Talk with Otto", systemImageName: "waveform")
        AppShortcut(intent: RingMyPhone(),
                    phrases: ["Ring my phone with \(.applicationName)", "Turn \(\.$state) ring my phone in \(.applicationName)",
                              "\(.applicationName), ring my phone \(\.$state)"],
                    shortTitle: "Ring My Phone", systemImageName: "iphone.radiowaves.left.and.right")
    }
}
