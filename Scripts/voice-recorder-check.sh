#!/bin/bash
# A voice note leaves the microphone alone until a touch, and other apps' sound too: the audio session is held ready only
# while nothing else plays, and in a way that stops nothing. First the sources are read for who may open what, then
# Otto/SessionHold.swift runs on the Mac against a stand-in session.
set -euo pipefail
cd "$(dirname "$0")/.."
F=Otto/VoiceRecorder.swift; H=Otto/SessionHold.swift
no() { echo "$1"; exit 1; }
# One function's lines: body <type> <name>
body() { awk -v t="final class $1" -v f="$2" '$0 ~ t {in_=1} in_ && $0 ~ "func " f "\\(" {on=1} on {print} on && /^    }$/ {exit}' "$F"; }
code() { grep -v '^ *///\?' "$1"; }
count() { code "$F" | grep -c -- "$1" || true; }
# The microphone: one place opens it, and only a note that a touch began gets there.
[ "$(count 'AudioComponentInstanceNew(')" = 1 ] && [ "$(count 'AudioUnitInitialize(')" = 1 ] && [ "$(count 'AudioOutputUnitStart(')" = 1 ] || no "an audio unit is made and set going only in MicUnit.init"
[ "$(count 'MicUnit(onto')" = 2 ] && [ "$(body NoteMic listen | grep -c 'MicUnit(onto')" = 2 ] || no "the microphone is opened only in NoteMic.listen()"
[ "$(count 'try listen()')" = 2 ] && body NoteMic start | grep -q 'try listen()' && body NoteMic stalled | grep -q 'try listen()' || no "NoteMic.listen() is called only by start() and stalled()"
[ "$(count 'mic.start()')" = 1 ] && body VoiceRecorder listen | grep -q 'mic.start()' || no "the microphone is started only by VoiceRecorder.listen()"
[ "$(count ' listen(backend)')" = 2 ] && body VoiceRecorder press | grep -q ' listen(backend)' && body VoiceRecorder begin | grep -q ' listen(backend)' || no "VoiceRecorder.listen() is called only by press() and begin()"
[ "$(count 'begin(backend)')" = 2 ] && [ "$(body VoiceRecorder start | grep -c 'begin(backend)')" = 2 ] || no "begin() is called only by start()"
! code "$F" | grep -q 'AVAudioEngine\|AVAudioRecorder\|prepareToRecord' || no "no engine or recorder: preparing one can start the microphone"
# A finger on the button presses; a tap, a hold and the DEBUG launch arguments start; nothing else does.
C=Otto/ChatView.swift; M=Otto/RecordingField.swift
[ "$(cat Otto/*.swift | grep -c 'recorder.press(')" = 1 ] && awk '/case .down/ {on=1} on {print} /case .up/ {exit}' $M | grep -q 'recorder.press(backend)' || no "press() is the finger landing on the mic"
[ "$(grep -c 'recorder.start(' $C)" = 2 ] && [ "$(grep -c 'recorder.start(' $M)" = 2 ] || no "a new caller of recorder.start(): it must be a tap or a hold"
# The microphone held: the note is on under the finger (the bar and the words with it), and lifting it is letting go only after
# a hold. Sooner it's a tap, which stays until Send. The button stays under the recording, as the field does.
grep -q 'if !Task.isCancelled, VoiceRecorder.allowed { letGo = hold() }' $M && grep -q 'duration(to: .now) >= Self.held { (letGo ?? hold())?() }' $M && grep -q 'else if inside { recorder.start(backend) }' $M || no "a held microphone records under the finger, and a tap stays on"
grep -q 'hold: { record(held: true) }, cancel: cancelVoice)' $C && [ "$(grep -c 'opacity(recording ? 0.001 : 1)' $C)" = 2 ] || no "the field and the microphone both stay under the recording"
# The field's long press: letting go sends what it recorded, or nothing if that was next to nothing, and only the note it
# began. The field stays under the recording, since its press would go with it. Cancelled (a call) isn't letting go. Asking for
# the microphone takes the finger off, so the answer starts nothing.
hold=$(awk '/private func record\(held/ {on=1} on {print} on && /^    }$/ {exit}' $C)
grep -q 'return record(held: finger)' $C || no "the field and the microphone let go by one rule"
grep -q 'if finger.onX || recorder.seconds' <<< "$hold" && [ "$(cat $C $M | grep -cE 'if letGo != nil \{ (parent\.finger\?|finger)\.moved\(to:')" = 2 ] || no "let go on the ✕, a held note is dropped, from the field and from the microphone"
# UIKit's long press can come on only as the finger lifts there: the field's hold keeps its own time.
# Moved off or lifted first, it starts nothing: the wait ends there and then.
rest=$(awk '/^final class RestingPress/ {on=1} on {print} on && /^}/ {exit}' $M)
grep -q 'hold = RestingPress' $C && ! grep -q 'UILongPressGestureRecognizer' $C && grep -q 'Task.sleep(for: Self.step)' <<< "$rest" || no "the field's note is on while the finger still rests on it"
grep -q 'func giveUp() { waiting?.cancel(); state = .failed }' <<< "$rest" && [ "$(grep -c 'state = .failed' <<< "$rest")" = 1 ] || no "a swipe or a tap on the field starts no note"
grep -q 'guard recorder.started == began' <<< "$hold" && grep -q 'recorder.seconds < VoiceRecorder.shortestHold { cancelVoice() } else { sendVoice() }' <<< "$hold" || no "letting go of the field sends the note it began, or drops a slip"
grep -q 'case .up: letGo?()' $C && grep -q '.opacity(recording ? 0.001 : 1)' $C || no "the field stays under the recording, and only letting go ends the note"
body VoiceRecorder start | grep -q 'else if !held { begin(backend) }' || no "a hold doesn't start by itself after iOS has asked for the microphone"
# Holding the session never makes a microphone, a player or an engine.
! code "$H" | grep -qE 'MicUnit|AudioUnit|AudioComponent|AVAudioEngine|AVAudioRecorder|AVAudioPlayer|AVCapture' || no "SessionHold must not open anything that hears or plays"
# The note's own session, for when something is playing: record-only, taken in listen(), put back as it was with the others told.
[ "$(count 'setActive(true')" = 1 ] && body NoteMic listen | grep -q 'setActive(true' || no "a note takes its own session only in listen()"
[ "$(count 'setCategory(')" = 2 ] && [ "$(count 'setCategory(.record, mode: .default)')" = 1 ] && body NoteMic giveBack | grep -q 'setCategory(prior.category' || no "the note's own session is record-only, and put back as it was"
[ "$(count 'setActive(false, options: .notifyOthersOnDeactivation)')" = 1 ] || no "one place gives the note's own session back"
for f in finish close; do body NoteMic $f | grep -q 'giveBack()' || no "$f() must give the session back"; done
body NoteMic giveBack | grep -q 'SessionHold.shared.done(' || no "giveBack() must tell SessionHold the note is over"

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed '/^import UIKit$/d; s/^import AVFoundation$/import Foundation/' "$H" > "$T/hold.swift"
cat > "$T/main.swift" <<'SWIFT'
import Foundation
// The iPhone's audio session, as far as SessionHold uses it, and the rest of the app it asks about.
final class AVAudioSession: @unchecked Sendable {
    enum Category { case soloAmbient, playAndRecord, playback, record }
    enum Mode { case `default`, voiceChat }
    enum InterruptionType: UInt { case ended, began }
    struct CategoryOptions: OptionSet { let rawValue: Int
        static let mixWithOthers = Self(rawValue: 1), defaultToSpeaker = Self(rawValue: 2), allowBluetoothA2DP = Self(rawValue: 4), allowAirPlay = Self(rawValue: 8) }
    static let silenceSecondaryAudioHintNotification = Notification.Name("hint"), interruptionNotification = Notification.Name("interruption")
    private static let one = AVAudioSession(); static func sharedInstance() -> AVAudioSession { one }
    var category = Category.soloAmbient, mode = Mode.default, categoryOptions: CategoryOptions = [], allowHapticsAndSystemSoundsDuringRecording = false
    var active = false, isOtherAudioPlaying = false, secondaryAudioShouldBeSilencedHint = false, refuses = false, log: [String] = []
    func setCategory(_ c: Category, mode m: Mode, options o: CategoryOptions) throws { category = c; mode = m; categoryOptions = o }
    func setAllowHapticsAndSystemSoundsDuringRecording(_ on: Bool) throws { allowHapticsAndSystemSoundsDuringRecording = on }
    func setActive(_ on: Bool) throws {
        if on, refuses { throw CocoaError(.featureUnsupported) }
        if on, !categoryOptions.contains(.mixWithOthers) { log.append("stopped the others") }
        active = on; log.append(on ? "on" : "off")
    }
}
let AVAudioSessionInterruptionTypeKey = "type"
final class AVAudioApplication: @unchecked Sendable { enum P { case granted, denied }; static let shared = AVAudioApplication(); var recordPermission = P.granted }
class UIViewController { var presentedViewController: UIViewController? }
@MainActor final class UIWindow { var rootViewController: UIViewController? = UIViewController() }
@MainActor class UIScene {}; @MainActor final class UIWindowScene: UIScene { var keyWindow: UIWindow? = UIWindow() }
@MainActor final class UIApplication { static let shared = UIApplication(); var connectedScenes: [UIScene] = [UIWindowScene()] }
@MainActor final class TalkLauncher { static let shared = TalkLauncher(); var open = false }
enum TalkSession { nonisolated(unsafe) static var active = false }
@MainActor enum CallManager { static var active = false }
@MainActor enum Dictation { static var active = false }
@MainActor final class AudioPlayer { static let shared = AudioPlayer(); var playing: String? }
enum NoteMic { static let queue = DispatchQueue(label: "check") }

@MainActor func run() {
    func ok(_ c: Bool, _ why: String) { if !c { print("session hold:", why, AVAudioSession.sharedInstance().log); exit(1) } }
    let s = AVAudioSession.sharedInstance(), h = SessionHold.shared, nc = NotificationCenter.default
    let root = (UIApplication.shared.connectedScenes.first as! UIWindowScene).keyWindow!.rootViewController!
    func look() { h.update(front: true); h.finish() }
    func away() { h.update(front: false); h.finish() }
    func ready() -> Bool { NoteMic.queue.sync { h.ready() } }
    func done(_ music: Bool) { NoteMic.queue.sync { h.done(stoppedMusic: music) } }
    func usual() -> Bool { s.category == .soloAmbient && s.categoryOptions == [] && !s.allowHapticsAndSystemSoundsDuringRecording }

    AVAudioApplication.shared.recordPermission = .denied; look(); ok(!s.active && usual(), "not before the microphone is allowed")
    AVAudioApplication.shared.recordPermission = .granted
    s.isOtherAudioPlaying = true; look(); ok(!s.active && usual(), "not while another app plays")
    s.isOtherAudioPlaying = false; s.secondaryAudioShouldBeSilencedHint = true; look(); ok(!s.active && usual(), "not while iOS says another app has the sound")
    s.secondaryAudioShouldBeSilencedHint = false
    root.presentedViewController = UIViewController(); look(); ok(!s.active, "not under a sheet"); root.presentedViewController = nil
    TalkSession.active = true; look(); ok(!s.active, "not during a talk"); TalkSession.active = false
    AudioPlayer.shared.playing = "clip"; look(); ok(!s.active, "not while Otto's clip plays"); AudioPlayer.shared.playing = nil

    look(); ok(s.active && s.categoryOptions.contains(.mixWithOthers), "held once the chat is in front and it's quiet, mixed")
    ok(s.category == .playAndRecord && s.allowHapticsAndSystemSoundsDuringRecording, "keyboard clicks, alert sounds and haptics go on")
    look(); ok(s.log == ["on"], "taken once")
    s.secondaryAudioShouldBeSilencedHint = true; nc.post(name: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil); h.finish()
    ok(!s.active && usual(), "given back as another app's sound starts, as it was")
    s.secondaryAudioShouldBeSilencedHint = false; look(); ok(s.active, "and held again once it stops")
    away(); ok(!s.active && usual(), "given back as the app leaves the front")

    look(); ok(ready(), "a touch finds it ready"); away(); ok(s.active, "a note keeps it when the app leaves the front")
    done(false); ok(!s.active && usual(), "and gives it back after")
    look(); s.isOtherAudioPlaying = true; ok(!ready() && !s.active && usual(), "music since: the note takes its own")
    s.isOtherAudioPlaying = false; done(true); look(); ok(!s.active, "left alone right after a note that stopped the music")
    usleep(5_100_000); look(); ok(s.active, "held again later")

    try! s.setCategory(.playAndRecord, mode: .voiceChat, options: []); TalkSession.active = true; look()
    ok(s.active, "a talk that has set the session up keeps it"); away(); ok(s.active, "even when the app leaves")
    TalkSession.active = false; try! s.setActive(false); try! s.setCategory(.soloAmbient, mode: .default, options: [])
    try! s.setAllowHapticsAndSystemSoundsDuringRecording(false); look(); ok(s.active, "held again after it")

    s.active = false   // the system took it back without a word
    ok(ready(), "it can't know"); NoteMic.queue.sync { h.stale() }; ok(usual() && !ready(), "the microphone didn't start: the note takes its own"); done(false)
    look(); nc.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: UInt(1)]); h.finish()
    ok(usual() && !ready(), "a phone call has it"); done(false); look(); ok(s.category == .soloAmbient, "and isn't asked for it back at once")
    ok(!s.log.contains("stopped the others"), "nobody was ever stopped")
}
MainActor.assumeIsolated { run() }
SWIFT
xcrun swiftc -D DEBUG -swift-version 5 "$T/main.swift" "$T/hold.swift" -o "$T/check" 2> "$T/log" || { grep error "$T/log"; exit 1; }
"$T/check"
echo "voice recorder: ok"
