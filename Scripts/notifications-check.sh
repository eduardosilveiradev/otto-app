#!/bin/bash
# Otto's banners, without an iOS host: what one carries, and that a message read elsewhere is taken down with its badge.
# And where a tapped one goes: Otto's thread on that message; one left from a pip or group thread, Otto's thread and
# nothing sent, whatever was typed into its Reply. Runs the real methods from Notifications.swift and DesktopSync.swift.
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
sync = re.sub(r'        func apply\(to messages: inout \[Message\]\) \{.*?\n        \}', '', sync, flags=re.S)
received = method(notifications, '    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive')
parts = ['import Foundation', '''
struct Message { var id = UUID(); var text = "Otto reply"; var thread: String?; var wireID = "otto-id"; var level: String? }
enum LiveBackend { static func date(_ s: String) -> Date? { nil } }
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
    var landOn: String?, sent: [String] = []
    func send(_ text: String, id: UUID) { sent.append(text) }
    func saveNow() {}
    func sendAndConfirm(_ id: UUID) async -> Bool { true }
}
@MainActor enum Doors { static var opened: [String] = []; static func open(_ door: String) { opened.append(door) } }
''', sync, '''
final class Notifier: @unchecked Sendable {
    static let shared = Notifier()
    static let category = "OTTO_MESSAGE", replyAction = "OTTO_REPLY", unreadKey = "notifications-check-" + UUID().uuidString
    static let removals = DispatchQueue(label: "check")
''', method(notifications, '    func post(_ m: Message)'), method(notifications, '    func post(_ body: String'),
         method(notifications, '    static func clear('), received, '}', '''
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
assert(own.doors == ["chat"] && own.landOn == "otto-id", "Otto's own: its thread, on that message")
let reply = await tap(banner, "OTTO_REPLY", typed: " on my way ")
assert(reply.sent == ["on my way"] && reply.doors.isEmpty, "a Reply goes out")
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
print("notification checks passed")
''']
pathlib.Path(sys.argv[1]).write_text('\n'.join(parts))
PY
swift "$T/check.swift"
