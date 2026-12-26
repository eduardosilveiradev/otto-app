import Foundation

/// The hand-off between the share extension and the app: what was shared waits in the app
/// group's container and the app sends it as if typed. Builds without an app group (a free
/// Xcode team) fall back to `ShareDirect`.
enum ShareOutbox {
    /// Extension → app: something is waiting. App → extension: it's been taken.
    static let ping = "dev.otto.app.share"
    static let ack = "dev.otto.app.share.ack"

    private struct Item: Codable { var text: String; var image: String? }

    /// SideStore registers app groups under its own team and writes the real id into
    /// ALTAppGroups; the plain id is what Xcode builds and the simulator use.
    static var container: URL? {
        let group = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String])?.first ?? "group.dev.otto.app"
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    static var dir: URL? {
        guard let c = container else { return nil }
        let d = c.appending(path: "outbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// False when there's no shared container to write to.
    /// `id`: the item's id, the same one ShareDirect would send it under, so a share that falls
    /// back to the direct path after some items were queued isn't delivered twice.
    static func put(text: String, jpeg: Data?, id: UUID = UUID()) -> Bool {
        guard let dir else { return false }
        // The name sorts by time, so the app sends them in the order they were shared.
        let name = "\(Int(Date().timeIntervalSince1970 * 1000))-\(id.uuidString)"
        var item = Item(text: text)
        if let jpeg {
            guard (try? jpeg.write(to: dir.appending(path: name + ".jpg"))) != nil else { return false }
            item.image = name + ".jpg"
        }
        guard let data = try? JSONEncoder().encode(item) else { return false }
        return (try? data.write(to: dir.appending(path: name + ".json"), options: .atomic)) != nil
    }

    /// Hands over everything waiting, oldest first, each under the id in its file name, then
    /// removes the files once `saved` says the app has them on disk. If it doesn't, they stay and
    /// come round again under the same ids. Returns the count handed over.
    @discardableResult
    /// `photoLost`: the item named a photo whose file can't be read, so the caller shows it as not
    /// delivered rather than sending the caption alone (or nothing) as if that were the share.
    static func drain(_ handle: (_ id: UUID, _ text: String, _ jpeg: Data?, _ photoLost: Bool) -> Void, saved: () -> Bool) -> Int {
        guard let dir, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return 0 }
        var done: [URL] = [], n = 0
        for json in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? Data(contentsOf: json), let item = try? JSONDecoder().decode(Item.self, from: data) else {
                try? FileManager.default.removeItem(at: json)   // unreadable: nothing to hand over
                continue
            }
            let image = item.image.map { dir.appending(path: $0) }
            // Named "<ms>-<uuid>.json" by put.
            let id = UUID(uuidString: String(json.deletingPathExtension().lastPathComponent.drop { $0 != "-" }.dropFirst())) ?? UUID()
            let jpeg = image.flatMap { try? Data(contentsOf: $0) }
            handle(id, item.text, jpeg, image != nil && jpeg == nil)
            done += [json] + (image.map { [$0] } ?? [])
            n += 1
        }
        guard n > 0, saved() else { return n }
        for f in done { try? FileManager.default.removeItem(at: f) }
        return n
    }

    /// These went another way (ShareDirect): the app needn't send them again. If it has them already, the server knows by their ids.
    static func remove(_ ids: [UUID]) {
        guard let dir, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files where ids.contains(where: { f.lastPathComponent.contains($0.uuidString) }) { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: Darwin notifications — the one channel between two processes that needs no entitlement.

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    nonisolated(unsafe) private static var handlers: [String: () -> Void] = [:]

    /// Calls `handler` on the main queue each time `name` is posted, by any process.
    static func observe(_ name: String, _ handler: @escaping () -> Void) {
        handlers[name] = handler
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
            guard let key = name?.rawValue as String?, let h = ShareOutbox.handlers[key] else { return }
            DispatchQueue.main.async(execute: h)
        }, name as CFString, nil, .deliverImmediately)
    }
}
