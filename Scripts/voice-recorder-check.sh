#!/bin/bash
# A voice note leaves the microphone and other apps' sound alone until the tap. Reads
# Otto/VoiceRecorder.swift: everything it does with the audio session and the microphone is in NoteMic.listen(), which
# only start() (the tap) and stalled() (a note already going) call.
set -euo pipefail
cd "$(dirname "$0")/.."
F=Otto/VoiceRecorder.swift
# One function's lines: body <type> <name>
body() { awk -v t="final class $1" -v f="$2" '$0 ~ t {in_=1} in_ && $0 ~ "func " f "\\(" {on=1} on {print} on && /^    }$/ {exit}' "$F"; }
count() { grep -v '^ *///\?' "$F" | grep -c -- "$1" || true; }
[ "$(count 'setActive(true')" = 1 ] && body NoteMic listen | grep -q 'setActive(true' || { echo "setActive(true) must appear once, in listen()"; exit 1; }
[ "$(count 'MicUnit(onto')" = 1 ] && body NoteMic listen | grep -q 'MicUnit(onto' || { echo "the microphone must be opened once, in listen()"; exit 1; }
! grep -v '^ *///\?' "$F" | grep -q 'AVAudioEngine\|AVAudioRecorder\|prepareToRecord' || { echo "no engine or recorder: preparing one can start the session"; exit 1; }
[ "$(count 'setCategory(')" = 2 ] && body NoteMic giveBack | grep -q 'setCategory(prior.category' && [ "$(count 'setCategory(.record, mode: .default)')" = 1 ] || { echo "the session must be record-only, set once, and put back as it was"; exit 1; }
[ "$(count 'listen()')" = 3 ] && body NoteMic start | grep -q 'listen()' && body NoteMic stalled | grep -q 'listen()' || { echo "listen() is called only by start() and stalled()"; exit 1; }
[ "$(count 'mic.start()')" = 1 ] && body VoiceRecorder begin | grep -q 'mic.start()' || { echo "the microphone is started only by begin()"; exit 1; }
[ "$(count 'begin(backend)')" = 2 ] && [ "$(body VoiceRecorder start | grep -c 'begin(backend)')" = 2 ] || { echo "begin() is called only by start()"; exit 1; }
[ "$(count 'AudioComponentInstanceNew(')" = 1 ] && [ "$(count 'AudioUnitInitialize(')" = 1 ] && [ "$(count 'AudioOutputUnitStart(')" = 1 ] || { echo "an audio unit is made and set going only in MicUnit.init"; exit 1; }
# Nothing else in the app starts a note but a tap, a long press and the DEBUG launch arguments.
[ "$(grep -c 'recorder.start(store.backend)' Otto/ChatView.swift)" = 3 ] || { echo "a new caller of recorder.start(): it must be a tap"; exit 1; }
# Finishing hands the session back, so the music resumes.
[ "$(count 'setActive(false, options: .notifyOthersOnDeactivation)')" = 1 ] || { echo "one place gives the session back"; exit 1; }
for f in finish close; do body NoteMic $f | grep -q 'giveBack()' || { echo "$f() must give the session back"; exit 1; }; done
echo "voice recorder: ok"
