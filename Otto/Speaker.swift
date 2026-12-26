import AVFoundation
import UIKit

/// The audio session while Otto plays something you listen to: a voice clip, a video, a call listened in on. Other
/// apps' sound stops for it, and is told to go on when the last of them ends.
///
/// Taken and given back on NoteMic.queue, as SessionHold and the voice notes are: the calls can block for a moment, and
/// never overlap there. Talk, calls, dictation and voice notes set the session up for themselves, over this one: then
/// it's theirs, and theirs to give back.
@MainActor enum Speaker {
    enum User { case clip, video, call }
    nonisolated(unsafe) private static var users: Set<User> = []
    /// Something that plays on with the phone locked: it keeps the app alive by itself, so the keepalive stays out of its session.
    nonisolated static var playsOn: Bool { users.contains(.clip) || users.contains(.call) }

    /// Back once the session is ready: then play.
    static func take(_ user: User, mode: AVAudioSession.Mode = .default) async {
        users.insert(user)
        await withCheckedContinuation { ready in
            NoteMic.queue.async {
                let s = AVAudioSession.sharedInstance()
                try? s.setCategory(.playback, mode: mode)
                try? s.setActive(true)
                ready.resume()
            }
        }
    }

    /// It ended, was paused or was closed. `again`: it may have been set going a second time by itself (a video's own controls).
    static func give(_ user: User, again: Bool = false) {
        guard users.remove(user) != nil || again, users.isEmpty else { return }
        NoteMic.queue.async {
            let s = AVAudioSession.sharedInstance()
            guard s.category == .playback, s.categoryOptions.isEmpty else { return }   // somebody else's by now
            try? s.setActive(false, options: .notifyOthersOnDeactivation)
        }
        // Ended with the phone locked: nothing else keeps the app alive now.
        Keepalive.update(background: UIApplication.shared.applicationState == .background)
    }

    /// A voice note takes the session next, and gives it back itself: nobody else's sound comes on in between.
    static func leave(_ user: User) { users.remove(user) }
}
