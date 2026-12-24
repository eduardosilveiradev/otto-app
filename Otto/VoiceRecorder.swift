import AVFoundation
import SwiftUI
import Synchronization
import os

/// Tap the mic to record, tap send to upload; or hold the mic or the message field, and let go to send. AAC at 16 kHz mono:
/// Whisper needs no more.
///
/// The microphone starts to open as the finger lands (`press`), on a queue of its own (NoteMic), and the bar turns over
/// as it lifts (`start`), with everything heard since. `open` says when it hears. Most of what opening takes is iOS
/// handing over the audio session, so that is held ready while nothing else is playing (SessionHold). While something
/// is, the touch takes it, and that stops the music. The microphone itself is never on before a touch
/// (Scripts/voice-recorder-check.sh holds this).
@MainActor @Observable
final class VoiceRecorder {
    /// True while a note is recording, so the background keepalive leaves the mic's session alone.
    static var active = false
    /// When this note's bar came up; nil while there isn't one.
    private(set) var started: Date?
    /// The microphone is hearing: false for the moment it takes to open, and while a phone call has it.
    private(set) var open = false
    /// Why the last try didn't start, until it's read: the microphone is switched off for Otto, or it wouldn't record.
    enum Problem { case denied, failed }
    var problem: Problem?
    /// What's being said, as it's said (WordStream): nil when Otto's server can't, or isn't there. It and `seconds` stay
    /// until the next note, for the field to close on.
    private(set) var words: SpokenWords?
    @ObservationIgnored private var stream: WordStream?
    @ObservationIgnored private var mic: NoteMic?
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var recorded = 0.0

    /// The finger is on the mic. Nothing shows for it, and one that slides off again leaves nothing (`lift`). Over a clip
    /// of Otto's it waits for the tap: only that should stop him.
    func press(_ backend: any OttoBackend) {
        guard mic == nil, !asking, Self.allowed, AudioPlayer.shared.playing == nil else { return }
        listen(backend)
    }

    /// The finger is off it, or the button is gone from under it. After a tap the note is on, or about to be.
    func lift() {
        guard started == nil, let mic else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            if started == nil, self.mic === mic { over(); mic.close() }
        }
    }

    /// iOS lets Otto use the microphone: it doesn't have to ask first.
    static var allowed: Bool { AVAudioApplication.shared.recordPermission == .granted }

    /// A hold let go with less than this recorded, in seconds, was a slip: nothing is sent.
    static let shortestHold = 0.5

    /// The tap, or a hold on the microphone or the field. The words come from `backend`; the recording needs nothing from it.
    /// `held`: a finger has to stay on it. The first time, iOS asks for the microphone and takes that finger off, so
    /// nothing starts by itself on the answer.
    func start(_ backend: any OttoBackend, held: Bool = false) {
        guard started == nil, !asking else { return }
        problem = nil
        switch AVAudioApplication.shared.recordPermission {
        case .granted: begin(backend)
        case .denied: problem = .denied
        default:
            asking = true
            Task {
                let yes = await AVAudioApplication.requestRecordPermission()
                asking = false
                if !yes { problem = .denied } else if !held { begin(backend) }
            }
        }
    }

    private func begin(_ backend: any OttoBackend) {
        if mic == nil { listen(backend) }   // not opened by `press`: VoiceOver, a hold on the field, or over a clip of Otto's
        mic?.say("bar up")
        #if DEBUG
        // `-spokenWords <text>`: already said, for screenshots.
        if let said = UserDefaults.standard.string(forKey: "spokenWords") { words = SpokenWords(); words?.show(said, at: 0) }
        #endif
        started = .now
    }

    /// Opens the microphone. Only a touch gets here.
    private func listen(_ backend: any OttoBackend) {
        let touched = mach_absolute_time()
        // Felt before the microphone is on: iOS holds haptics back while it is.
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        AudioPlayer.shared.hold()   // Otto's voice stops for yours, and waits where it was
        let w = SpokenWords()
        stream = backend.hearWords { [weak w] in w?.show($0) }
        words = stream == nil ? nil : w
        recorded = 0
        Self.active = true
        // A screen that auto-locks mid-note backgrounds the app and the recording dies with it.
        UIApplication.shared.isIdleTimerDisabled = true
        let mic = NoteMic(touched: touched, sound: stream.map { s in { @Sendable in s.hear($0) } })
        self.mic = mic
        mic.onChange = { [weak self, weak mic] now in
            Task { @MainActor in
                guard let self, let mic, self.mic === mic else { return }   // cancelled or sent meanwhile
                switch now {
                case .hearing: self.open = true
                case .waiting: self.open = false
                case .failed:
                    let shown = self.started != nil
                    self.over(); mic.close()
                    if shown { self.problem = .failed }   // say so instead of doing nothing; before the tap, that tries again
                }
            }
        }
        mic.start()
    }

    /// The bar goes back at once. The note's file is ready a moment later, with the last word in it (`finish`).
    func stop() -> NoteMic? {
        defer { over() }
        return mic
    }

    func cancel() {
        guard let mic else { return }
        over()
        mic.close()
    }

    private func over() {
        stream?.end()
        stream = nil
        recorded = seconds
        mic = nil
        started = nil
        open = false
        Self.active = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// How much is recorded, in seconds.
    var seconds: Double { mic?.seconds ?? recorded }

    /// Linear 0–1 loudness for the glow. Read off the recording's own sound, not a second mic tap: the
    /// library's own meter opens a mixable session, which lets music back in mid-note.
    func level() -> Double {
        guard let l = mic?.level() else { return 0 }
        #if DEBUG
        // `-recordDemo`: a talking-shaped level, since the simulator's mic hears a quiet room.
        if Self.demo { return Self.demoLevel }
        #endif
        // The average is smoothed flat; part of the peak puts the punch of each word back.
        return max(l.average, l.peak * 0.6)
    }

    #if DEBUG
    private static let demo = ProcessInfo.processInfo.arguments.contains("-recordDemo") && NoteMic.fake == nil
    private static var demoLevel: Double {
        let t = Date.now.timeIntervalSinceReferenceDate
        return 0.06 + 0.1 * abs(sin(t * 5)) * abs(sin(t * 1.3))
    }
    #endif
}

/// One voice note's microphone and file, on a queue of its own.
///
/// On a session held ready (SessionHold) there is only the microphone to start. Without one the note takes its own,
/// record-only as the keyboard's dictation is, and other sound pauses until the note is over. The microphone is RemoteIO, what an AVAudioEngine is built on, with less to set
/// up around it. Sound is kept from the first sample it gives; the file is made after that, so nothing waits for it.
final class NoteMic: @unchecked Sendable {
    enum Now: Sendable { case hearing, waiting, failed }
    /// Told on the queue.
    var onChange: (@Sendable (Now) -> Void)?

    static let rate = 16_000.0
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    /// One queue for every note, so one started right after another waits for it to let go of the microphone.
    static let queue = DispatchQueue(label: "dev.otto.app.voice-note", qos: .userInteractive)
    private static let log = Logger(subsystem: "dev.otto.app", category: "voice-note")

    private let touched: UInt64
    private let sound: (@Sendable ([Float]) -> Void)?
    private let url = URL.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).m4a")

    // The queue's.
    private let tape = MicTape()
    private var unit: MicUnit?
    private var file: AVAudioFile?
    private var reader: (any DispatchSourceTimer)?
    private var watching: [any NSObjectProtocol] = []
    private var over = false
    private var hearing = false
    /// Something else has the microphone, a phone call or Siri: not to be fought for.
    private var taken = false
    private var lastTry: UInt64 = 0
    /// The session as it was before the note took its own, to put back: left record-only, a clip played next would make
    /// no sound. nil on the one held ready.
    private var prior: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions, haptics: Bool)?

    // Read from the main thread too.
    private let lock = NSLock()
    private var count = 0
    private var loud = Level()

    struct Level { var average = 0.0, peak = 0.0 }

    init(touched: UInt64, sound: (@Sendable ([Float]) -> Void)?) {
        self.touched = touched
        self.sound = sound
    }

    func start() {
        Self.queue.async { [self] in
            guard !over else { return }
            do {
                try listen()
                file = try AVAudioFile(forWriting: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1,
                    AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
                ], commonFormat: .pcmFormatFloat32, interleaved: false)
                watch()
                let t = DispatchSource.makeTimerSource(queue: Self.queue)
                t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
                t.setEventHandler { [weak self] in self?.read() }
                t.resume()
                reader = t
            } catch {
                Self.log.error("voice note didn't start: \(String(describing: error), privacy: .public)")
                onChange?(.failed)
            }
        }
    }

    /// Takes the session and the microphone. Also after a phone call gives them back.
    private func listen() throws {
        let t0 = mach_absolute_time()
        lastTry = t0
        unit = nil
        if prior == nil, SessionHold.shared.ready() {
            do {
                unit = try MicUnit(onto: tape)
                Self.log.notice("queue \(Self.ms(self.touched, t0), privacy: .public) ms after the touch, session held, microphone \(Self.ms(t0, mach_absolute_time()), privacy: .public) ms")
                return
            } catch {
                Self.log.notice("the held session wouldn't do: \(String(describing: error), privacy: .public)")
                SessionHold.shared.stale()
            }
        }
        let s = AVAudioSession.sharedInstance()
        if prior == nil { prior = (s.category, s.mode, s.categoryOptions, s.allowHapticsAndSystemSoundsDuringRecording) }
        try s.setCategory(.record, mode: .default)
        try? s.setAllowHapticsAndSystemSoundsDuringRecording(true)   // the bump of a finger reaching the ✕ (HeldFinger)
        try s.setActive(true)
        let t1 = mach_absolute_time()
        unit = try MicUnit(onto: tape)
        Self.log.notice("queue \(Self.ms(self.touched, t0), privacy: .public) ms after the touch, session \(Self.ms(t0, t1), privacy: .public) ms, microphone \(Self.ms(t1, mach_absolute_time()), privacy: .public) ms")
    }

    /// Every 20 ms: what the microphone put on the tape, into the file and on to the words.
    private func read() {
        var x = tape.take()
        guard !x.isEmpty else { return stalled() }
        #if DEBUG
        if let fake = Self.fake { x = x.indices.map { count + $0 < fake.count ? fake[count + $0] : 0 } }
        #endif
        let sum = x.reduce(0) { $0 + $1 * $1 }, top = x.reduce(0) { max($0, abs($1)) }
        let level = Level(average: Double(sum / Float(x.count)).squareRoot(), peak: Double(top))
        let first = lock.withLock { defer { count += x.count; loud = level }; return count == 0 }
        if first { say("first sound", at: tape.first) }
        if !hearing { hearing = true; onChange?(.hearing) }
        if let file, let b = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(x.count)) {
            b.frameLength = b.frameCapacity
            x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
            do { try file.write(from: b) } catch { Self.log.error("voice note write: \(String(describing: error), privacy: .public)") }
        }
        sound?(x)
    }

    /// Nothing for half a second: the microphone was taken, or went with the AirPods. The note waits with what it has,
    /// and once a second it asks again, unless a phone call or Siri has it.
    private func stalled() {
        let now = mach_absolute_time()
        func since(_ t: UInt64) -> Double { now > t ? AVAudioTime.seconds(forHostTime: now - t) : 0 }   // the last sample can end a moment from now
        guard !over, since(max(tape.last, lastTry)) > 0.5 else { return }
        if hearing { hearing = false; lock.withLock { loud = Level() }; onChange?(.waiting) }
        guard !taken, since(lastTry) > 1 else { return }
        do { try listen() } catch { Self.log.notice("voice note still waiting: \(String(describing: error), privacy: .public)") }
    }

    private func watch() {
        let nc = NotificationCenter.default
        watching = [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] n in
                let began = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                Self.queue.async { [weak self] in self?.taken = began }
            },
            // An interruption isn't promised an end: back in front counts as one.
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                Self.queue.async { [weak self] in self?.taken = false }
            },
        ]
    }

    // MARK: The end

    /// Closes the note and hands over its file, with everything said up to now: the microphone's last few hundredths
    /// of a second are still on their way when send is tapped. The session is given back after, so sending doesn't
    /// wait for it.
    func finish() async -> URL? {
        let end = mach_absolute_time()
        say("sent", at: end)
        for _ in 0..<20 where tape.first != 0 && tape.last < end { try? await Task.sleep(for: .milliseconds(5)) }
        return await withCheckedContinuation { k in
            Self.queue.async { [self] in
                let had = file != nil && (count > 0 || tape.first != 0)
                quiet()
                k.resume(returning: had ? url : nil)
                giveBack()
            }
        }
    }

    /// Closes the note and forgets it.
    func close() {
        Self.queue.async { [self] in
            quiet()
            say("dropped")
            try? FileManager.default.removeItem(at: url)
            giveBack()
        }
    }

    private func quiet() {
        guard !over else { return }
        over = true
        reader?.cancel()
        reader = nil
        unit = nil   // before deactivating: a session with I/O still running won't let go
        if tape.last != 0 { read() }
        file?.close()
        file = nil
        watching.forEach(NotificationCenter.default.removeObserver)
        watching = []
    }

    private func giveBack() {
        if let prior {
            let s = AVAudioSession.sharedInstance()
            try? s.setActive(false, options: .notifyOthersOnDeactivation)
            try? s.setCategory(prior.category, mode: prior.mode, options: prior.options)
            try? s.setAllowHapticsAndSystemSoundsDuringRecording(prior.haptics)
        }
        SessionHold.shared.done(stoppedMusic: prior != nil)
    }

    /// How long after the touch: in Console (subsystem dev.otto.app, category voice-note), on any build.
    func say(_ what: String, at: UInt64 = mach_absolute_time()) {
        let ms = Self.ms(touched, at)
        Self.log.notice("\(what, privacy: .public) \(ms, privacy: .public) ms after the touch")
        #if DEBUG
        print("voice note: \(what) \(ms) ms after the touch"); fflush(stdout)
        #endif
    }

    // MARK: Read from the main thread

    var seconds: Double { Double(lock.withLock { count }) / Self.rate }
    func level() -> Level { lock.withLock { loud } }

    private static func ms(_ a: UInt64, _ b: UInt64) -> Int {
        b >= a ? Int(AVAudioTime.seconds(forHostTime: b - a) * 1000) : -Int(AVAudioTime.seconds(forHostTime: a - b) * 1000)
    }

    #if DEBUG
    /// `-fakeVoice <file>`: 16 kHz mono 32-bit floats, no header, heard in place of the microphone from its first sample
    /// and at its pace. The simulator's microphone is the Mac's, and a room has nothing to say.
    static let fake: [Float]? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-fakeVoice"), a.indices.contains(i + 1) else { return nil }
        return (try? Data(contentsOf: URL(filePath: a[i + 1])))?.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }()
    #endif
}

/// The microphone, running for as long as this is alive: RemoteIO's input side alone, which hands over 16 kHz mono
/// whatever the phone's microphone or a headset records at.
private final class MicUnit {
    private let unit: AudioUnit
    private let tape: MicTape

    private static func check(_ s: OSStatus) throws { if s != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(s)) } }

    init(onto tape: MicTape) throws {
        self.tape = tape
        var kind = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_RemoteIO,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &kind) else { throw CocoaError(.featureUnsupported) }
        try Self.check(AudioComponentInstanceNew(component, &made))
        let u = made!
        unit = u
        func set<T>(_ property: AudioUnitPropertyID, _ scope: AudioUnitScope, _ bus: AudioUnitElement, _ value: T) throws {
            try withUnsafePointer(to: value) { try Self.check(AudioUnitSetProperty(u, property, scope, bus, $0, UInt32(MemoryLayout<T>.size))) }
        }
        do {
            // Bus 1 is the microphone, bus 0 the speaker.
            try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
            try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
            try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, NoteMic.format.streamDescription.pointee)
            try set(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, UInt32(MicTape.most))
            tape.unit = u
            try set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, AURenderCallbackStruct(
                inputProc: { tape, flags, time, _, frames, _ in Unmanaged<MicTape>.fromOpaque(tape).takeUnretainedValue().record(flags, time, frames) },
                inputProcRefCon: Unmanaged.passUnretained(tape).toOpaque()))
            try Self.check(AudioUnitInitialize(u))
            try Self.check(AudioOutputUnitStart(u))
        } catch {
            AudioComponentInstanceDispose(u)
            throw error
        }
    }

    deinit {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        tape.unit = nil
    }
}

/// Four seconds of sound going round between the microphone's real-time thread, which writes, and the note's queue,
/// which reads. That thread must never wait, so there's no lock and nothing is allocated on it.
private final class MicTape: @unchecked Sendable {
    /// The most samples one call may bring.
    static let most = 4_096
    private static let size = 1 << 16
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: MicTape.size)
    private let page = UnsafeMutablePointer<Float>.allocate(capacity: MicTape.most)
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0)
    private let begin = Atomic<UInt64>(0), end = Atomic<UInt64>(0)
    /// Set before the unit starts, cleared after it stops.
    nonisolated(unsafe) var unit: AudioUnit?

    /// When the first sample was heard, and the last (host time; 0 before there is one).
    var first: UInt64 { begin.load(ordering: .acquiring) }
    var last: UInt64 { end.load(ordering: .acquiring) }

    deinit { ring.deallocate(); page.deallocate() }

    /// On the real-time thread.
    func record(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard let unit, frames <= Self.most else { return noErr }
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: page))
        let s = AudioUnitRender(unit, flags, time, 1, frames, &list)
        guard s == noErr else { return s }
        let n = Int(frames), w = written.load(ordering: .relaxed)
        guard w + n - taken.load(ordering: .acquiring) <= Self.size else { return noErr }   // not read for four seconds
        for i in 0..<n { ring[(w + i) & (Self.size - 1)] = page[i] }
        written.store(w + n, ordering: .releasing)
        let at = time.pointee.mHostTime
        if begin.load(ordering: .relaxed) == 0 { begin.store(at, ordering: .releasing) }
        end.store(at + AVAudioTime.hostTime(forSeconds: Double(n) / NoteMic.rate), ordering: .releasing)
        return noErr
    }

    /// On the queue: everything since last time.
    func take() -> [Float] {
        let r = taken.load(ordering: .relaxed), w = written.load(ordering: .acquiring)
        guard w > r else { return [] }
        let x = (r..<w).map { ring[$0 & (Self.size - 1)] }
        taken.store(w, ordering: .releasing)
        return x
    }
}
