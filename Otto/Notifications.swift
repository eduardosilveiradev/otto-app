import AVFoundation
import BackgroundTasks
import UIKit
import UserNotifications

/// Notifications without APNs (free Apple IDs can't have the push entitlement).
/// Two paths, the same ones Ghost uses:
///  - the app posts a local notification itself when a reply lands while it's in
///    the background but iOS hasn't suspended it yet (the ~30s grace period);
///  - background app refresh: iOS wakes the app every so often (its timing, not
///    ours) and it pulls anything newer from the server's /app/history.
/// So "usually within a while", never real-time once fully suspended.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    static let refreshTask = "dev.otto.app.refresh"
    static let category = "OTTO_MESSAGE"
    private static let approvalCategory = "OTTO_APPROVAL"
    private static let replyAction = "OTTO_REPLY"

    /// Before launch finishes: notification delegate + reply action, background task handler.
    func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Unlock first: a "yes" typed on a locked phone can approve a draft or an install.
        let reply = UNTextInputNotificationAction(identifier: Self.replyAction, title: "Reply", options: [.authenticationRequired],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message Otto")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [reply], intentIdentifiers: [], options: []),
            // No actions: a yes is Face ID's, in the app, and the banner's tap goes there.
            UNNotificationCategory(identifier: Self.approvalCategory, actions: [], intentIdentifiers: [], options: []),
        ])

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: nil) { task in
            Self.scheduleRefresh()   // chain the next wake-up first
            let work = Task { @MainActor in
                await OttoStore.shared.backgroundSync()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Whether this phone may show Otto's banners at all: what the card and the Status page say, and act on.
    enum Allowed { case yes, no, notAsked }
    static func allowed() async -> Allowed {
        #if DEBUG
        // Screenshots: `-notificationsOff` is a phone that refused them; otherwise one that allowed them (the
        // simulator, launched with -noNotificationPrompt, has never been asked).
        if CommandLine.arguments.contains("-notificationsOff") { return .no }
        if CommandLine.arguments.contains("-noNotificationPrompt") { return .yes }
        #endif
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .denied: return .no
        case .notDetermined: return .notAsked
        default: return .yes
        }
    }

    /// What the server's otto_status shows about this phone (POST /app/health).
    @MainActor static func health(reason: String) async -> [String: Any] {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        let auth: String = switch s.authorizationStatus {
        case .authorized: "authorized"; case .denied: "denied"; case .notDetermined: "notDetermined"
        case .provisional: "provisional"; case .ephemeral: "ephemeral"; @unknown default: "unknown"
        }
        let bg: String = switch UIApplication.shared.backgroundRefreshStatus {
        case .available: "available"; case .denied: "denied"; case .restricted: "restricted"; @unknown default: "unknown"
        }
        let info = Bundle.main.infoDictionary
        var h: [String: Any] = [
            "reason": reason, "notifications": auth, "backgroundRefresh": bg,
            // Announce Notifications reads a banner aloud in Siri's voice, which sounds nothing like Otto's.
            "announce": s.announcementSetting == .enabled ? "enabled" : s.announcementSetting == .disabled ? "disabled" : "notSupported",
            "keepAwake": Keepalive.enabled, "shareConfigured": ShareDirect.load() != nil,
            "build": info?["CFBundleVersion"] as? String ?? "0",
            "version": info?["CFBundleShortVersionString"] as? String ?? "0",
            "ios": UIDevice.current.systemVersion,
        ]
        if let d = UserDefaults.standard.object(forKey: "lastRefresh") as? Date { h["lastRefresh"] = ISO8601DateFormatter().string(from: d) }
        return h
    }

    /// Ask iOS to wake the app again. 15 minutes is the floor we ask for; iOS decides.
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func post(_ m: Message) {
        // Said out loud by a talk in progress (Otto's replies): a banner's sound would land in its open microphone.
        // News (a `src` other than "chat") isn't said, so it still comes as a banner.
        guard !(TalkSession.active && TalkSession.isReply(m)) else { return }
        // Time Sensitive needs an entitlement a free team can't have, so urgency rides on the
        // relevance score instead: it orders the scheduled summary, and may inform Priority Notifications.
        // One subject per stack, so an Apple Intelligence summary of the stack is about one thing.
        post(m.words, thread: m.thread ?? "otto", id: m.wireID,
             relevance: m.level == "timeSensitive" ? 1 : m.thread == "chat" ? 0.8 : 0.5, task: m.task?.id)
    }

    /// `task`: the one it's about, which a tap on it opens.
    func post(_ body: String, thread: String, id: String, relevance: Double = 0.7, task: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = "Otto"
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.category
        content.threadIdentifier = thread
        content.relevanceScore = relevance
        if let task { content.userInfo["task"] = task }
        // The icon counts what came in while the app was away; opening it clears both (see clearAll).
        let unread = UserDefaults.standard.integer(forKey: Self.unreadKey) + 1
        UserDefaults.standard.set(unread, forKey: Self.unreadKey)
        content.badge = NSNumber(value: unread)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// An approval that arrived while the app was in the background: Otto's own alert, which opens its sheet.
    /// False when iOS won't show one (notifications off or never allowed) or didn't take it: the caller then
    /// tells the Mac nothing, and the Mac's own push goes out.
    func post(approval a: ApprovalRequest) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let status = settings.authorizationStatus
        guard status == .authorized || status == .provisional else { return false }
        // Allowed, but with banners and the Lock Screen both off (or delivered quietly), iOS takes the request and
        // shows nothing: that isn't an alert, and the Mac must not be told it was one.
        guard settings.alertSetting == .enabled || settings.lockScreenSetting == .enabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Otto needs your OK"
        content.body = a.ask
        content.sound = .default
        content.categoryIdentifier = Self.approvalCategory
        content.threadIdentifier = "approval"
        content.userInfo["approval"] = a.id
        content.relevanceScore = 1
        return (try? await center.add(UNNotificationRequest(identifier: Self.approvalID(a.id), content: content, trigger: nil))) != nil
    }
    static func approvalID(_ id: String) -> String { "approval-\(id)" }

    /// Your reply from a banner didn't get to the Mac: it waits in the thread, and without this it looked sent. Taken down
    /// once it goes (OttoStore.deliver).
    func post(unsent text: String, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Not sent yet"
        content.body = "“\(text.count > 120 ? String(text.prefix(119)) + "…" : text)” goes when your Mac is back."
        content.sound = .default
        content.threadIdentifier = "otto"
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.unsentID(id), content: content, trigger: nil))
    }
    private static let unsent = "unsent-"
    static func unsentID(_ id: String) -> String { unsent + id }

    /// The notification centre's removals wait on the system's notification service for an answer. Off the main
    /// thread, in order: a service that is slow or stuck then delays a badge, not the whole app. (Seen on the
    /// simulator: the main thread parked in removePendingNotificationRequests for good, the thread frozen with it.)
    private static let removals = DispatchQueue(label: "otto.notifications.removals")

    /// `recount`: with none to clear, still count what's left for the icon. Some may have been swiped away.
    static func clear(_ ids: [String], recount: Bool = false) {
        guard !ids.isEmpty || recount else { return }
        removals.async {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: ids)
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.getDeliveredNotifications { notifications in
                let remaining = notifications.filter { !ids.contains($0.request.identifier) }.count
                UserDefaults.standard.set(remaining, forKey: unreadKey)
                center.setBadgeCount(remaining)
            }
        }
    }

    private static let unreadKey = "unreadCount"
    static var unread: Int { UserDefaults.standard.integer(forKey: unreadKey) }
    /// Opening the app reads the thread: every notification of Otto's goes from Notification
    /// Center and the icon's count goes to zero, like Messages.
    static func clearAll() {
        UserDefaults.standard.set(0, forKey: unreadKey)
        removals.async {
            let center = UNUserNotificationCenter.current()
            center.removeAllDeliveredNotifications()
            center.setBadgeCount(0)
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Inline reply from the notification goes out like any typed message.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        // An approval's banner: Otto's thread, with the sheet over it (again, if it was put off with Later).
        if info["approval"] != nil {
            Task { @MainActor in Doors.open("approval"); done() }
            return
        }
        // A reminder (Reminders.swift) opens the thread, where its message lands once the Mac is up. So does a banner left
        // from before pips and groups went, whose own thread is gone. Words typed into that one's Reply aren't sent:
        // they answered someone else, and a "yes" reaching Otto can approve something.
        if info["conversation"] != nil || (info["reminder"] != nil && response.actionIdentifier == UNNotificationDefaultActionIdentifier) {
            Task { @MainActor in Doors.open("chat"); done() }
            return
        }
        // One of Otto's own messages: its thread, wherever the app was left (a card page).
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let named = response.notification.request.identifier   // the message's wire id (post)
            let id = named.hasPrefix(Self.unsent) ? String(named.dropFirst(Self.unsent.count)) : named
            // About a task: its page, over the thread.
            if let task = info["task"] as? String, OwnTask.isID(task) {
                Task { @MainActor in OttoStore.shared.landOn = id; Doors.open("task", person: task); done() }
                return
            }
            Task { @MainActor in OttoStore.shared.landOn = id; Doors.open("chat"); done() }
            return
        }
        if response.actionIdentifier == Self.replyAction,
           let text = (response as? UNTextInputNotificationResponse)?.userText.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            // On disk before iOS is told we're done: it may suspend the app the moment it hears that.
            Task { @MainActor in
                let id = UUID()
                OttoStore.shared.send(text, id: id); OttoStore.shared.saveNow()
                // A launch for a banner's Reply has no loop to send it once the socket is up (as Siri's has none):
                // it's delivered here, before iOS is told we're done, or left pending for the next time the app runs.
                let sent = await OttoStore.shared.sendAndConfirm(id)
                OttoStore.shared.saveNow()
                if !sent { await self.post(unsent: text, id: id.uuidString) }
                done()
            }
            return
        }
        done()
    }

    /// In front with the thread on screen, no banner is needed. Over the contact card, a sheet or a cover it shows. So does
    /// a reminder anywhere: with the Mac off, nothing lands in the chat for it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let reminder = notification.request.content.userInfo["reminder"] != nil
        Task { @MainActor in
            guard Doors.cover != nil else { return done(reminder ? [.banner, .sound] : []) }
            // Its sound would land in a microphone that is open.
            let recording = TalkSession.active || CallManager.active || VoiceRecorder.active || Dictation.active
            done(recording ? [.banner, .list] : [.banner, .list, .sound])
        }
    }
}

/// Leaving the app normally gets it suspended within seconds, so a reply to what
/// you just sent would land on a frozen socket. Asking iOS for background time
/// keeps it running for roughly 30s more: long enough for that reply to arrive and
/// become a banner. iOS ends it early whenever it likes; expiry just suspends us.
@MainActor
enum Grace {
    private static var task: UIBackgroundTaskIdentifier = .invalid

    static func update(background: Bool) {
        if background, task == .invalid {
            task = UIApplication.shared.beginBackgroundTask(withName: "otto-grace") { end() }
        } else if !background {
            end()
        }
    }

    private static func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// Background liveness without push: iOS keeps an app running while it plays audio,
/// so a silent loop (mixed with whatever else is playing) keeps the websocket open
/// and replies become banners within a second. Sideloaded only — App Review would
/// reject this. Costs some battery; Settings has an off switch ("stayAwake").
/// Never runs during a web call or a voice note, whose audio session it would take over
/// (switching to mixable playback lets music resume and kills the mic).
@MainActor
enum Keepalive {
    private static var player: AVAudioPlayer?
    /// The interruption observer's token: a block observer is only ever removed by it.
    private static var interruption: (any NSObjectProtocol)?

    static var enabled: Bool { UserDefaults.standard.object(forKey: "stayAwake") as? Bool ?? true }

    static func update(background: Bool) {
        // A dictation's mic already keeps the app alive, and owns the session. So does a clip or a call you're hearing.
        if background && enabled && !Speaker.playsOn && !CallManager.active && !VoiceRecorder.active && !Dictation.active && !TalkSession.active { start() } else { stop() }
    }

    private static func start() {
        guard player == nil else { return }
        SessionHold.shared.finish()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        player = try? AVAudioPlayer(data: silentWAV())
        player?.numberOfLoops = -1
        player?.volume = 0
        player?.play()
        // A phone call or Siri interrupts playback; pick it back up afterwards, if it's still wanted: in the
        // background, switched on, and with no call, voice note or dictation holding the audio session.
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            guard type == .ended else { return }
            MainActor.assumeIsolated {
                guard UIApplication.shared.applicationState == .background, enabled,
                      !CallManager.active, !VoiceRecorder.active, !Dictation.active, !TalkSession.active else { return }
                player?.play()
            }
        }
    }

    private static func stop() {
        guard let p = player else { return }
        p.stop()
        player = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        // Off the main thread, which it can block at each return to the app; and only what's still as it was taken above.
        NoteMic.queue.async {
            let s = AVAudioSession.sharedInstance()
            guard s.category == .playback, s.categoryOptions == [.mixWithOthers] else { return }
            try? s.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// One second of 8 kHz mono 16-bit silence.
    private static func silentWAV() -> Data {
        let rate: UInt32 = 8000, samples = rate, bytes = samples * 2
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes).littleEndian)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16).littleEndian)
        put(UInt16(1).littleEndian); put(UInt16(1).littleEndian)            // PCM, mono
        put(rate.littleEndian); put((rate * 2).littleEndian)                 // sample rate, byte rate
        put(UInt16(2).littleEndian); put(UInt16(16).littleEndian)           // block align, bits
        d.append(contentsOf: Array("data".utf8)); put(bytes.littleEndian)
        d.append(Data(count: Int(bytes)))
        return d
    }
}
