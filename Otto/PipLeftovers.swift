import Foundation

/// The app once had pips (helpers with threads of their own) and group conversations. This takes what they left on a
/// phone that had them, once, at the first launch without them: their folder, their drafts, and their lines in Otto's
/// saved thread. Words a pip sent into Otto's thread stay, as plain bubbles. Delete this file once every phone has run it.
enum PipLeftovers {
    /// The keys only their rows had.
    private struct Mark: Decodable {
        struct Link: Decodable {}
        let pip, handoffID, pipRef: String?
        let groupLink: Link?
    }

    /// `saved` as it should be shown: `data` is the file it was decoded from. The folder is what says there's anything to
    /// do, so it goes last, and only once the cleaned thread is on disk.
    static func clean(_ saved: [Message], from data: Data, file: URL, name: String) -> [Message] {
        let folder = file.deletingLastPathComponent().appending(path: "pips-\(name.lowercased().replacing(" ", with: "-"))")
        guard FileManager.default.fileExists(atPath: folder.path) else { return saved }
        guard let marks = try? JSONDecoder().decode([Mark].self, from: data), marks.count == saved.count else { return saved }
        let kept = zip(saved, marks).compactMap { m, mark -> Message? in
            // "Otto asked Code", "Otto made Fares": drawn now, they'd read as typed in the terminal. A group's link has nothing to open.
            if m.from == .terminal, mark.pip != nil || mark.handoffID != nil || mark.pipRef != nil { return nil }
            if mark.groupLink != nil { return nil }
            var m = m
            m.buttons.removeAll { $0.data?.hasPrefix("pip-button:") == true }   // the answer went to the pip
            return m
        }
        guard let lean = try? JSONEncoder().encode(kept), (try? lean.write(to: file, options: .atomic)) != nil else { return kept }
        let d = UserDefaults.standard
        d.removeObject(forKey: "pips.notifiedThrough")
        for key in d.dictionaryRepresentation().keys where key.hasPrefix("otto.draft.") && key != Composer.draftKey { d.removeObject(forKey: key) }
        try? FileManager.default.removeItem(at: folder)
        return kept
    }
}
