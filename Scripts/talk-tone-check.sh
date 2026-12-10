#!/bin/bash
# Talk's route decision, extracted from production, without an iOS host. True uses the
# existing playAndRecord session (plays on silent); false keeps silent-aware system sounds.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
{
  # AVAudioSession is iOS-only; stand in for its port constants on the Mac.
  cat <<'SWIFT'
enum AVAudioSession {
    enum Port {
        case builtInSpeaker, builtInReceiver, headphones, bluetoothHFP, bluetoothA2DP,
             bluetoothLE, airPlay, carAudio, usbAudio, lineOut, unknown
    }
}
enum TalkTone {
SWIFT
  sed -n '/^    static func ignoresSilentSwitch(/,/^    }/p' Otto/Talk.swift
  cat <<'SWIFT'
}
for port: AVAudioSession.Port in [.builtInSpeaker, .builtInReceiver, .unknown] {
    assert(!TalkTone.ignoresSilentSwitch(on: [port]), "phone/unknown route must respect silent")
}
for port: AVAudioSession.Port in [.headphones, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE,
                                .airPlay, .carAudio, .usbAudio, .lineOut] {
    assert(TalkTone.ignoresSilentSwitch(on: [port]), "external route must play on silent")
    assert(!TalkTone.ignoresSilentSwitch(on: [port, .builtInSpeaker]), "never bypass silent on the phone")
}
assert(!TalkTone.ignoresSilentSwitch(on: []))
print("talk tone route checks passed")
SWIFT
} > "$T/check.swift"
swift "$T/check.swift"
