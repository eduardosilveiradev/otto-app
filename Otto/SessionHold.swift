import AVFoundation
import UIKit
import os

/// The audio session, held ready while the chat is in front and nothing else is playing, so that a touch on the mic has
/// only the microphone left to start. Having the session handed over is what takes iOS a third of a second.
///
/// Nobody should notice. It's mixed with others, so it stops nothing that is playing and nothing that starts, and it's
/// given back once something does, or once the chat isn't in front. The microphone is never on for it: NoteMic opens
/// that, on a touch (Scripts/voice-recorder-check.sh holds this). Not the record-only session a note takes for itself:
/// that one silences keyboard clicks and alert sounds for as long as it's active, microphone or not.
///
/// Talk, calls, dictation and clips set the session up as they need it, over this one: then it's theirs.
final class SessionHold: @unchecked Sendable {
    static let shared = SessionHold()
    private static let log = Logger(subsystem: "dev.otto.app", category: "voice-note")
    /// The speaker or whatever is plugged in, AirPods as they are for music, and the phone's own microphone.
    static let options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay]

    // The main thread's.
    @MainActor private var front = false
    @MainActor private var clock: Timer?
    @MainActor private var watching = false

    // NoteMic.queue's, as every call that takes or gives back the session for a note is: they never overlap.
    private var wanted = false
    private var held = false
    private var inNote = false
    private var notBefore: ContinuousClock.Instant?
    /// The session as it was, to put back.
    private var prior: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions, sounds: Bool)?

    /// The app came to the front, or is leaving it.
    @MainActor func update(front now: Bool) {
        front = now
        clock?.invalidate()
        clock = nil
        if now {
            watch()
            // Music stopping, a sheet closing, a clip ending: nothing says so in one place, and none of it is urgent.
            clock = .scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { SessionHold.shared.look() } }
            clock?.tolerance = 0.3
        }
        look()
    }

    @MainActor private func look() {
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        let may = front && root != nil && root?.presentedViewController == nil && !TalkLauncher.shared.open && !TalkSession.active
            && !CallManager.active && !Dictation.active && AudioPlayer.shared.playing == nil
        NoteMic.queue.async { self.wanted = may; self.settle() }
    }

    @MainActor private func watch() {
        guard !watching else { return }
        watching = true
        let nc = NotificationCenter.default
        // Another app's sound started: give way now, not at the next look.
        nc.addObserver(forName: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil, queue: nil) { _ in
            NoteMic.queue.async { self.settle() }
        }
        // A phone call, an alarm, Siri: the system has taken the session already.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { n in
            guard n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            NoteMic.queue.async { self.letGo(); self.notBefore = .now + .seconds(3) }
        }
    }

    // MARK: On NoteMic.queue

    private func settle() {
        guard !inNote else { return }
        if held, !mine { held = false; prior = nil }   // theirs to give back
        let may = wanted && quiet && AVAudioApplication.shared.recordPermission == .granted
        if may, !held, notBefore.map({ .now >= $0 }) ?? true { take() }
        if !may, held { release() }
    }

    /// Still as it was taken: nothing in Otto has set the session up for itself since.
    private var mine: Bool {
        let s = AVAudioSession.sharedInstance()
        return s.category == .playAndRecord && s.mode == .default && s.categoryOptions == Self.options
    }

    /// No other app is making sound, by either of iOS's two ways to say so.
    private var quiet: Bool {
        #if DEBUG
        if let f = Self.otherAudio, FileManager.default.fileExists(atPath: f) { return false }
        #endif
        let s = AVAudioSession.sharedInstance()
        return !s.isOtherAudioPlaying && !s.secondaryAudioShouldBeSilencedHint
    }

    private func take() {
        let s = AVAudioSession.sharedInstance()
        prior = (s.category, s.mode, s.categoryOptions, s.allowHapticsAndSystemSoundsDuringRecording)
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: Self.options)
            // The bump that says a note has begun comes as the microphone does, and iOS would hold it back.
            try? s.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try s.setActive(true)
            held = true
            Self.log.notice("session held")
        } catch {
            Self.log.notice("session not held: \(String(describing: error), privacy: .public)")
            letGo()
            notBefore = .now + .seconds(2)   // the app may still be opening
        }
    }

    /// Nobody was stopped for it, so nobody is told to go on: a player you had paused stays paused.
    private func release() {
        try? AVAudioSession.sharedInstance().setActive(false)
        letGo()
        Self.log.notice("session given back")
    }

    /// It isn't active any more: only its set-up is left to put back.
    private func letGo() {
        held = false
        guard let prior else { return }
        self.prior = nil
        guard mine else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(prior.category, mode: prior.mode, options: prior.options)
        try? s.setAllowHapticsAndSystemSoundsDuringRecording(prior.sounds)
    }

    /// A note wants its microphone. True when the session is there for it and nothing has started to play meanwhile;
    /// otherwise it's given back, and the note takes its own, which stops what's playing.
    func ready() -> Bool {
        inNote = true
        if held, !mine { held = false; prior = nil }
        if held, !quiet { release() }
        return held
    }

    /// The microphone wouldn't start on it: the system had taken it back without a word.
    func stale() { if held { release() } }

    /// The note is over. After one that stopped another app's music, that app gets time to go on.
    func done(stoppedMusic: Bool) {
        inNote = false
        if stoppedMusic { notBefore = .now + .seconds(5) }
        settle()
    }

    /// Waits for what's under way: the background keepalive takes the session next, and a late giving back would end it.
    @MainActor func finish() { NoteMic.queue.sync {} }

    #if DEBUG
    /// `-otherAudio <file>`: another app plays for as long as the file is there. The simulator has no other apps' sound.
    private static let otherAudio = UserDefaults.standard.string(forKey: "otherAudio")
    #endif
}
