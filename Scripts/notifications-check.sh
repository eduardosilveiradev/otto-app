#!/bin/bash
# Otto's banners, without an iOS host: what one carries, and that a message read elsewhere is taken down with its badge.
# And where a tapped one goes: Otto's thread on that message; one left from a pip or group thread, Otto's thread and
# nothing sent, whatever was typed into its Reply. And what that door closes on the way: the contact card and any sheet
# or cover over the thread, but not a talk, a call, an approval, or the code or boarding pass being read.
# In front, a banner shows only while something is over the thread, and without its sound while a microphone is open.
# Runs the real methods from Notifications.swift and DesktopSync.swift, and the doors in Otto/OttoApp.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
python3 - "$T/check.swift" <<'PY'
import pathlib, re, sys

def method(source, start):
    i = source.index(start)
    return source[i:source.index('\n    }', i) + len('\n    }')]

notifications = pathlib.Path('Otto/Notifications.swift').read_text()
sync = pathlib.Path('Otto/DesktopSync.swift').read_text().split('    static func tapFrame')[0] + '}'
# DesktopSync's other model operations are covered by desktop-sync-check.sh.
sync = re.sub(r'        @discardableResult func apply\(to messages: inout \[Message\]\) -> Bool \{.*?\n        \}', '', sync, flags=re.S)
# The doors themselves, behind one that notes which was opened.
app = pathlib.Path('Otto/OttoApp.swift').read_text()
doors = app[app.index('@MainActor enum Doors {'):]
doors = doors[:doors.index('\n}\n') + 3].replace('enum Doors', 'enum RealDoors')
shown = method(notifications, '    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent')
showing = re.search(r'^    var threadShowing: Bool .*$', app, re.M).group(0)
received = method(notifications, '    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive')
parts = ['import Foundation', '''
struct Message { var id = UUID(); var text = "Otto reply"; var words: String { text }; var thread: String?; var wireID = "otto-id"; var level: String?; var task: TaskRef? }
enum Pairing { static func setUp() -> Bool { true } }
struct TaskRef { let id: String }
enum LiveBackend { static func date(_ s: String) -> Date? { nil } }
enum CallManager { nonisolated(unsafe) static var active = false }
enum VoiceRecorder { static let active = false }
struct UNNotificationPresentationOptions: OptionSet { let rawValue: Int; static let banner = Self(rawValue: 1), list = Self(rawValue: 2), sound = Self(rawValue: 4) }
enum TalkSession { static let active = false; static func isReply(_ m: Message) -> Bool { false } }
final class UNMutableNotificationContent {
    var title = "", body = "", categoryIdentifier = "", threadIdentifier = ""
    var sound: Sound?; var userInfo: [AnyHashable: Any] = [:]; var relevanceScore = 0.0; var badge: NSNumber?
    enum Sound { case `default` }
}
struct UNNotificationRequest { let identifier: String; let content: UNMutableNotificationContent; let trigger: Int? }
struct UNNotification { let request: UNNotificationRequest }
class UNNotificationResponse {
    let notification: UNNotification, actionIdentifier: String
    init(_ r: UNNotificationRequest, _ action: String) { notification = UNNotification(request: r); actionIdentifier = action }
}
final class UNTextInputNotificationResponse: UNNotificationResponse {
    var userText = ""
}
let UNNotificationDefaultActionIdentifier = "default"
final class UNUserNotificationCenter: @unchecked Sendable {
    nonisolated(unsafe) static let shared = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { shared }
    var requests: [UNNotificationRequest] = []
    var delivered: [String] = [], pending: [String] = []
    func add(_ request: UNNotificationRequest) { requests.append(request) }
    func removeDeliveredNotifications(withIdentifiers ids: [String]) { delivered = ids }
    func removePendingNotificationRequests(withIdentifiers ids: [String]) { pending = ids }
    func getDeliveredNotifications(_ done: ([UNNotification]) -> Void) { done([]) }
    func setBadgeCount(_ count: Int) {}
}
@MainActor final class OttoStore {
    static let shared = OttoStore()
    var foreground = true
''' + showing + '''
    var landOn: String?, sent: [String] = []
    var openPage: String?, openPerson: String?, openTask: String?, otpDrawer: Message?, shownApproval: ApprovalRequest?, waitingApproval: ApprovalRequest?
    func reopenApproval(_ id: String) {}
    func send(_ text: String, id: UUID) { sent.append(text) }
    func saveNow() {}
    var reaches = true
    func sendAndConfirm(_ id: UUID) async -> Bool { reaches }
}
@MainActor enum Doors { static var cover: UIViewController? { RealDoors.cover }; static var opened: [String] = []; static func open(_ door: String, person: String? = nil) { opened.append(door); RealDoors.open(door, person: person) } }
// What can lie over the thread, as far as the doors look: pages, each presented by the one under it.
@MainActor class UIViewController {
    enum Style { case automatic, popover }
    static var closed: [String] = []
    let name: String, modalPresentationStyle: Style
    var presentedViewController: UIViewController?, presentingViewController: UIViewController?
    init(_ name: String, _ style: Style = .automatic) { self.name = name; modalPresentationStyle = style }
    func dismiss(animated: Bool) {
        guard let up = presentedViewController else { return }
        Self.closed.append(up.name)
        up.presentingViewController = nil; presentedViewController = nil
    }
}
final class UIAlertController: UIViewController {}
final class UIDocumentPickerViewController: UIViewController {}
final class PHPickerViewController: UIViewController {}
final class QLPreviewController: UIViewController {}
@MainActor final class UIWindow { var rootViewController: UIViewController? = UIViewController("thread") }
@MainActor class UIScene {}
@MainActor final class UIWindowScene: UIScene { var keyWindow: UIWindow? = UIWindow() }
@MainActor final class UIApplication { static let shared = UIApplication(); var connectedScenes: [UIScene] = [UIWindowScene()] }
struct ApprovalRequest { var id = "a1" }
struct OTPCode {}
''', re.search(r'    static func isID\(.*', pathlib.Path('Otto/OwnTasks.swift').read_text()).group(0).join(['enum OwnTask {\n', '\n}']), '''
@MainActor enum LaunchMorph { static func skip() {} }
@MainActor final class TalkLauncher { static let shared = TalkLauncher(); var open = false }
@MainActor final class CallLauncher { static let shared = CallLauncher(); var open = false; func start() {} }
@MainActor final class Dictation { static let active = false; static let shared = Dictation(); var showListening = false }
@MainActor final class ApprovalPresenter { static let shared = ApprovalPresenter(); var covering = false }
@MainActor final class GateWatch { static let shared = GateWatch(); var open = false }
@MainActor enum OTPDrawer { static var up: OTPCode? }
''', doors, sync, '''
final class Notifier: @unchecked Sendable {
    static let shared = Notifier()
    static let category = "OTTO_MESSAGE", replyAction = "OTTO_REPLY", unreadKey = "notifications-check-" + UUID().uuidString
    static let removals = DispatchQueue(label: "check")
''', method(notifications, '    func post(_ m: Message)'), method(notifications, '    func post(_ body: String'),
         method(notifications, '    func post(unsent text: String'), re.search(r'^    private static let unsent = .*\n    static func unsentID.*$', notifications, re.M).group(0),
         method(notifications, '    static func clear('), received, shown, '}', '''
let key = "notifications-sync-" + UUID().uuidString
let sync = DesktopSync(key: key)
defer {
    UserDefaults.standard.removeObject(forKey: key)
    UserDefaults.standard.removeObject(forKey: Notifier.unreadKey)
}
let center = UNUserNotificationCenter.current()
Notifier.shared.post(Message(level: "timeSensitive"))
let banner = center.requests.last!
assert(banner.identifier == "otto-id" && banner.content.title == "Otto" && banner.content.body == "Otto reply")
assert(banner.content.sound != nil && banner.content.categoryIdentifier == "OTTO_MESSAGE" && banner.content.userInfo.isEmpty)
assert(banner.content.threadIdentifier == "otto" && banner.content.relevanceScore == 1 && banner.content.badge == 1)

assert(sync.receive(Data(#"{"type":"notifications_read","ids":["otto-id"]}"#.utf8)))
Notifier.clear(sync.snapshot.notificationIDs(in: []))
Notifier.removals.sync {}
assert(center.pending == ["otto-id"] && center.delivered == ["otto-id"], "read on the Mac: gone here")

@MainActor func tap(_ r: UNNotificationRequest, _ action: String = UNNotificationDefaultActionIdentifier, typed: String? = nil) async -> (doors: [String], landOn: String?, sent: [String]) {
    let store = OttoStore.shared
    store.landOn = nil; store.sent = []; Doors.opened = []
    let response = typed == nil ? UNNotificationResponse(r, action) : UNTextInputNotificationResponse(r, action)
    if let typed { (response as! UNTextInputNotificationResponse).userText = typed }
    await withCheckedContinuation { c in Notifier.shared.userNotificationCenter(center, didReceive: response) { c.resume() } }
    return (Doors.opened, store.landOn, store.sent)
}
func left(_ info: [AnyHashable: Any]) -> UNNotificationRequest {
    let c = UNMutableNotificationContent(); c.userInfo = info
    return UNNotificationRequest(identifier: "left", content: c, trigger: nil)
}
let own = await tap(banner)
assert(own.doors == ["chat"] && own.landOn == "otto-id" && OttoStore.shared.openTask == nil, "Otto's own: its thread, on that message")
Notifier.shared.post(Message(task: TaskRef(id: "t0000000a")))
let about = await tap(center.requests.last!)
assert(about.doors == ["task"] && about.landOn == "otto-id" && OttoStore.shared.openTask == "t0000000a", "about a task: its page, over the thread")
OttoStore.shared.openTask = nil
let odd = await tap(left(["task": "../../jobs"]))
assert(odd.doors == ["chat"] && OttoStore.shared.openTask == nil, "one that names no task: the thread")
let reply = await tap(banner, "OTTO_REPLY", typed: " on my way ")
assert(reply.sent == ["on my way"] && reply.doors.isEmpty, "a Reply goes out")
assert(center.requests.last!.identifier == "otto-id", "and one that got there says nothing more")
OttoStore.shared.reaches = false
_ = await tap(banner, "OTTO_REPLY", typed: "yes")
let unsent = center.requests.last!
assert(unsent.identifier.hasPrefix("unsent-") && unsent.content.title == "Not sent yet" && unsent.content.body.contains("“yes”"), "one that didn't is said")
let yours = await tap(unsent)
assert(yours.doors == ["chat"] && Notifier.unsentID(yours.landOn ?? "") == unsent.identifier, "and opens on it")
OttoStore.shared.reaches = true
for id in ["code", "7C5A1F9E-group"] {
    let old = await tap(left(["conversation": id]))
    assert(old.doors == ["chat"] && old.landOn == nil && old.sent.isEmpty, "an old thread's banner opens Otto")
    let typed = await tap(left(["conversation": id]), "OTTO_REPLY", typed: "yes")
    assert(typed.sent.isEmpty && typed.doors == ["chat"], "a yes meant for someone else never reaches Otto")
}
let approval = await tap(left(["approval": "a1"]))
assert(approval.doors == ["approval"])
let reminder = await tap(left(["reminder": "r1"]))
assert(reminder.doors == ["chat"] && reminder.landOn == nil)

UserDefaults.standard.register(defaults: ["onboarded": true])   // the doors open nothing before setup
let store = OttoStore.shared, thread = (UIApplication.shared.connectedScenes[0] as! UIWindowScene).keyWindow!.rootViewController!
/// What a door closes with these pages over the thread, the first at the bottom.
@MainActor func closed(_ pages: UIViewController..., landOn: String? = "otto-id", door: String = "chat") -> [String] {
    var under = thread
    under.presentedViewController = nil; UIViewController.closed = []
    for p in pages { under.presentedViewController = p; p.presentingViewController = under; p.presentedViewController = nil; under = p }
    store.landOn = landOn
    Doors.open(door)
    return UIViewController.closed
}
/// What iOS is told to do with one that comes in while the app is in front.
@MainActor func inFront(_ info: [AnyHashable: Any] = [:]) async -> UNNotificationPresentationOptions {
    await withCheckedContinuation { c in Notifier.shared.userNotificationCenter(center, willPresent: UNNotification(request: left(info))) { c.resume(returning: $0) } }
}
let card = UIViewController("card"), sheet = UIViewController("sheet"), alert = UIAlertController("alert")
assert(closed().isEmpty && RealDoors.cover == nil)
assert(closed(card) == ["card"] && RealDoors.cover == nil, "a tapped message: the card closes")
assert(closed(card, sheet, alert) == ["alert", "sheet", "card"], "and what was over it, from the top")
assert(closed(sheet, landOn: nil) == ["sheet"], "a reminder, a widget: the thread too")
for door in ["packages", "person", "money", "approval", "walkie", "call"] {
    assert(closed(card, door: door).isEmpty && RealDoors.cover === card, "the \\(door) door closes nothing")
    TalkLauncher.shared.open = false
}
assert(closed(alert).isEmpty && RealDoors.cover == nil, "an alert on the thread stays, and hides nothing")
assert(closed(UIViewController("hint", .popover)).isEmpty && RealDoors.cover == nil, "so does a popover")
for picker in [UIDocumentPickerViewController("pdf"), PHPickerViewController("photos"), QLPreviewController("file")] {
    assert(closed(picker).isEmpty && RealDoors.cover === picker, "the system's own pages stay")
}
assert(closed(sheet, PHPickerViewController("photos")) == ["photos", "sheet"], "one over a sheet goes with it")

TalkLauncher.shared.open = true; assert(closed(sheet).isEmpty, "a talk stays"); TalkLauncher.shared.open = false
CallLauncher.shared.open = true; assert(closed(sheet).isEmpty, "a call stays"); CallLauncher.shared.open = false
Dictation.shared.showListening = true; assert(closed(sheet).isEmpty, "a dictation stays"); Dictation.shared.showListening = false
ApprovalPresenter.shared.covering = true; store.shownApproval = ApprovalRequest()
assert(closed(card, sheet).isEmpty, "an approval stays, and the page it is over")
store.shownApproval = nil
assert(closed(card) == ["card"], "one that has gone holds nothing up")
ApprovalPresenter.shared.covering = false

store.otpDrawer = Message()   // otto-id
assert(closed(card) == ["card"], "a code tapped, its drawer not up yet")
OTPDrawer.up = OTPCode()
assert(closed(sheet).isEmpty && closed(sheet, landOn: nil).isEmpty, "the drawer of the code tapped for stays")
assert(closed(sheet, landOn: "another") == ["sheet"], "another message's tap closes it")
OTPDrawer.up = nil; store.otpDrawer = nil
GateWatch.shared.open = true
assert(closed(sheet, landOn: nil).isEmpty, "the flight's Live Activity doesn't close the boarding pass")
assert(closed(sheet, card) == ["card", "sheet"], "a tapped message does")
GateWatch.shared.open = false

thread.presentedViewController = nil
assert(store.threadShowing)
var how = await inFront(); assert(how == [], "the thread is on screen: no banner")
how = await inFront(["reminder": "r1"]); assert(how == [.banner, .sound], "a reminder shows all the same")
for over in [card, sheet, UIViewController("call")] {
    thread.presentedViewController = over
    assert(!store.threadShowing)
    how = await inFront(); assert(how == [.banner, .list, .sound], "over the \\(over.name): a banner")
}
CallManager.active = true
how = await inFront(); assert(how == [.banner, .list], "without its sound in a call")
CallManager.active = false
for around in [alert, UIViewController("hint", .popover)] {
    thread.presentedViewController = around
    how = await inFront(); assert(store.threadShowing && how == [], "the thread shows around an alert or a popover")
}
thread.presentedViewController = nil
store.foreground = false; assert(!store.threadShowing, "in the background it isn't on screen"); store.foreground = true
print("notification checks passed")
''']
pathlib.Path(sys.argv[1]).write_text('\n'.join(parts))
PY
swift "$T/check.swift"
