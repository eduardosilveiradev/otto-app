#!/bin/bash
# Shoots Otto's iPhone screens and states from the DEBUG launch arguments, for a PR's review gallery
# (otto-core's otto/gallery.ts builds the page from <out-dir>).
#
#   Scripts/shoot.sh --list                  every screen-state name, nothing booted
#   Scripts/shoot.sh <out-dir> [regex]       the states whose "screen-state" matches (default: all)
#
# One simulator at a time, dark mode only (THEMES=light or "dark light" for more): two booted iOS 27
# simulators pushed the Mac's load past 300. A simulator someone already booted is reused and left
# running; one this script boots is shut down when it ends. APP=<Otto.app> skips the build.
set -uo pipefail
ID=dev.otto.app
THEMES=${THEMES:-dark}
LIST=0; [ "${1:-}" = --list ] && LIST=1
if [ $LIST = 0 ]; then
  OUT=${1:?usage: Scripts/shoot.sh <out-dir> [regex] | --list}
  FILTER="${2:-.}"
  mkdir -p "$OUT"
  TSV=$OUT/.manifest-${THEMES// /-}.tsv
  : > "$TSV.new"

  # One shooter at a time: a second run waits for the first rather than booting its own simulator.
  LOCK=${TMPDIR:-/tmp}/otto-shoot.lock
  until mkdir "$LOCK" 2>/dev/null; do
    kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null || { rm -rf "$LOCK"; continue; }
    echo "waiting for another shoot.sh ($(cat "$LOCK/pid"))" >&2; sleep 10
  done
  echo $$ > "$LOCK/pid"

  DEV=${DEV:-$(xcrun simctl list devices booted | grep -m1 -oE '\(([0-9A-F-]{36})\) \(Booted\)' | cut -c2-37)}
  BOOTED_HERE=0
  if [ -z "$DEV" ]; then
    # The newest iOS runtime's first iPhone.
    DEV=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
for rt in sorted((k for k in d if ".iOS-" in k), key=lambda k: [int(x) for x in k.rsplit(".iOS-", 1)[1].split("-")], reverse=True):
    phones = [x for x in d[rt] if x["name"].startswith("iPhone")]
    if phones: print(phones[0]["udid"]); break')
    [ -n "$DEV" ] || { echo "no iPhone simulator available" >&2; rm -rf "$LOCK"; exit 1; }
    xcrun simctl boot "$DEV" && BOOTED_HERE=1
    xcrun simctl bootstatus "$DEV" -b >/dev/null 2>&1
  fi
  done_() {
    xcrun simctl terminate "$DEV" $ID >/dev/null 2>&1
    [[ talk-lean-reduce-motion =~ $FILTER ]] && xcrun simctl spawn "$DEV" defaults write com.apple.Accessibility ReduceMotionEnabled -bool false
    [ $BOOTED_HERE = 1 ] && xcrun simctl shutdown "$DEV" >/dev/null 2>&1
    rm -rf "$LOCK"
  }
  trap done_ EXIT

  if [ -z "${APP:-}" ]; then
    DD=${DD:-$HOME/Library/Caches/otto-shoot/dd}
    (cd "$(dirname "$0")/.." && xcodebuild -project Otto.xcodeproj -scheme Otto -configuration Debug \
      -destination "platform=iOS Simulator,id=$DEV" -derivedDataPath "$DD" \
      -disableAutomaticPackageResolution -skipMacroValidation build -quiet) || { echo "build failed" >&2; exit 1; }
    APP=$DD/Build/Products/Debug-iphonesimulator/Otto.app
  fi
  # A phone's main thread has 1 MB of stack, a simulator's 8. The project builds the simulator's app with the phone's, so a
  # screen too deep for a phone crashes here too: the contact card looked fine in every film and crashed on the phone (#116).
  otool -l "$APP/Otto" | grep 'stacksize 1048576' >/dev/null || { echo "$APP isn't built with a phone's stack (stack_size in the project)" >&2; exit 1; }
  CRASHED=0
  # A fresh install is slow to open the first time: warm it up so the first shot is the app, not the home screen.
  xcrun simctl uninstall "$DEV" $ID >/dev/null 2>&1; xcrun simctl install "$DEV" "$APP"
  xcrun simctl launch "$DEV" $ID -onboarded YES -noNotificationPrompt >/dev/null; sleep 8; xcrun simctl terminate "$DEV" $ID >/dev/null 2>&1
  xcrun simctl status_bar "$DEV" override --time 9:41 --batteryLevel 100 --batteryState charged --cellularBars 4 --wifiBars 3 --dataNetwork wifi
  xcrun simctl privacy "$DEV" grant microphone $ID 2>/dev/null || true
fi

clean() {
  local data; data=$(xcrun simctl get_app_container "$DEV" $ID data 2>/dev/null) || return 0
  rm -rf "$data/Library/Application Support/"* "$data/Library/Caches/"* 2>/dev/null
  xcrun simctl spawn "$DEV" defaults delete $ID >/dev/null 2>&1
  # the phone button's hint pops on any launch more than two months after the last; only -phoneHint shows it
  xcrun simctl spawn "$DEV" defaults write $ID walkieHintAt -float "$(date +%s)" >/dev/null 2>&1
}

# shot <screen> <state> <wait> <note> [launch args...]
shot() {
  local screen=$1 state=$2 wait=$3 note=$4; shift 4
  [ $LIST = 1 ] && { echo "$screen-$state"; return 0; }
  [[ "$screen-$state" =~ $FILTER ]] || return 0
  for theme in $THEMES; do
    xcrun simctl ui "$DEV" appearance $theme
    xcrun simctl terminate "$DEV" $ID >/dev/null 2>&1
    sleep 0.5
    clean
    # -wipeDefaults: the app's own saved settings live in its container, where `defaults delete` above doesn't
    # reach; without it a draft or a pasted pairing link from one state shows up in the next.
    xcrun simctl launch "$DEV" $ID -wipeDefaults "$@" >/dev/null
    sleep "$wait"
    local f="$screen-$state-$theme.png"
    xcrun simctl io "$DEV" screenshot "$OUT/$f" >/dev/null 2>&1
    # A launch that hadn't drawn yet is a black frame of about 72 KB (the sparest real screen is 100): wait as long again and retake it.
    [ "$(stat -f%z "$OUT/$f" 2>/dev/null || echo 0)" -lt 85000 ] && { sleep "$wait"; xcrun simctl io "$DEV" screenshot "$OUT/$f" >/dev/null 2>&1; }
    # Crashed, it leaves the home screen in the picture. (Not grep -q: it stops reading, and pipefail takes that for a failure.)
    xcrun simctl spawn "$DEV" launchctl list 2>/dev/null | grep "UIKitApplication:$ID\[" >/dev/null || { echo "CRASHED: $screen-$state ($theme)" >&2; CRASHED=$((CRASHED + 1)); rm -f "$OUT/$f"; continue; }
    [ -f "$OUT/$f" ] && printf '%s\t%s\t%s\t%s\t%s\n' "$f" "$screen" "$state" "$theme" "$note" >> "$TSV.new"
    echo "$f"
  done
}

N=-noNotificationPrompt
B="-onboarded YES $N"
DEAD="-onboarded YES -serverURL http://127.0.0.1:9 -serverToken demo-token"

# --- First launch -----------------------------------------------------------------
shot onboarding hello 7 "Welcome page" -onboarding $N
shot onboarding connect 4 "Pair with the Mac (no camera in the simulator, so typing is the main button)" -onboarding -onboardingStep 1 $N
shot onboarding connect-manual 4 "Typed server address and token" -onboarding -onboardingStep 1 -connectManual $N
shot onboarding connect-error 4 "Pairing failed: Mac unreachable" -onboarding -onboardingStep 1 -connectManual -connectProblem $N
shot onboarding connect-again 4 "Signed out on the Mac: why it asks, and no sample data" -onboarding -otto.lastServer http://127.0.0.1:9 -otto.signedOut YES $N
shot onboarding notify 4 "Notifications step" -onboarding -onboardingStep 2 $N
shot onboarding talk 4 "Talk / Siri step" -onboarding -onboardingStep 3 $N
shot onboarding share 4 "Share-sheet step" -onboarding -onboardingStep 4 $N
shot onboarding awake 4 "Stay-connected step" -onboarding -onboardingStep 5 $N
shot onboarding done 4 "All set" -onboarding -onboardingStep 6 $N
shot launch connecting 4 "Splash while the Mac is being reached" $DEAD $N -holdSplash
# The cold launch held at one moment (-launchAt <ms>, LaunchMorph.swift); the greeting follows the clock.
shot launch wordmark 6 "Cold launch, 400 ms: the wordmark, Otto's face beside it" $B -demoThread -launchAt 400
shot launch greeting 6 "Cold launch, 1300 ms: the wordmark has opened into the greeting, the face above it" $B -demoThread -launchAt 1300
shot launch folding 6 "Cold launch, 1950 ms: the greeting folds into the composer, the face lifts to the header" $B -demoThread -launchAt 1950
shot launch landed 6 "Cold launch, 2400 ms: landed on the real placeholder and header face, the chat in around them" $B -demoThread -launchAt 2400

# --- Otto's thread -------------------------------------------------------------------
shot chat empty 6 "Fresh thread, nothing yet" $B -emptyThread
shot chat normal 6 "Everyday thread: brief, draft with buttons, voice notes" $B -demoThread
shot chat long-a 6 "Long thread, part 1: quote reply, draft buttons, voice both ways, photo with tapback, link, terminal line" $B -longThread a
shot chat long-b 6 "Long thread, part 2: card, schedule chip, recorded chips, file, code chip, failed and pending sends" $B -longThread b
shot chat deleted-quote 6 "Otto deleted the message a reply quotes: its bubble is gone and the quote reads Message deleted" $B -deleteDemo
shot chat actions 6 "Reply quote, long text, photo, voice note, link preview, tapbacks" $B -actionsLab
shot chat send-times 6 "Pulled left: each message's send time at the right edge; yours slide aside, Otto's stay" $B -actionsLab -revealTimes
shot chat cards-all 6 "Every card type (bottom of the thread)" $B -cardThread
shot chat cards-mixed 6 "Mixed card: stat, bars, list, progress, actions" $B -cardThread mixed
shot chat cards-table-timeline 6 "Table and timeline cards" $B -cardThread table,timeline
shot chat cards-checklist-keyvalue 6 "Checklist and key-value cards" $B -cardThread checklist,keyvalue
shot chat buttons-yesno 6 "Otto's buttons as pills: Yes and No, two replies in one row" $B -cardThread buttons-yesno
shot chat buttons-kinds 6 "Otto's buttons: a link, a copy and a reply, each marked for what a tap does" $B -cardThread buttons,image
shot chat buttons-short 6 "Otto's buttons in one row: a link, a copy and a reply with short labels" $B -cardThread buttons-short
shot chat buttons-long 6 "Otto's buttons: \"ok\", a very long label and an Arabic one" $B -cardThread buttons-long
shot chat cards-image-text 6 "Image and text cards" $B -cardThread image,text
shot chat schedule-recorded 6 "Schedule chip, recorded chips (money, loop, memory, place, calendar write), wallet passes" $B -scheduleThread
shot chat recorded-used 6 "A loop as long as you said it, and cards already used" $B -recordedThread
for c in long memory done; do
  shot chat "recorded-sheet-$c" 6 "A recorded card's sheet: $c" $B -recordedThread -openRecorded $c
done
# What the server writes by itself (ComponentSamples.swift): every kind as it usually is, and at its worst
for c in code login masked limit down back tidy rules prs restart update advisory service browsers charges week due chapters slower quiet pair done note; do
  shot chat "component-$c" 6 "Component: $c" $B -components $c
  shot chat "component-$c-worst" 6 "Component, worst case: $c" $B -components $c-worst
done
shot chat component-down-limit 6 "Component: down because the limit is used up, with when it's back" $B -components down-limit
shot chat component-service-back 6 "Component: a service that's back, in the row it was down in" $B -components service-back
shot chat component-note-tones 6 "Notes: for information, one that went well, one that didn't, and a topic this build doesn't know" $B -components note-tones
shot chat component-unknown 6 "A kind this build doesn't know, and one whose fields don't read: the text and the buttons" $B -components unknown
shot chat component-chapters-typing 7 "Typing the chapters into the card: it stays clear of the keyboard" $B -components chapters -componentType
shot sheet component-rules-all 7 "All fifty rules behind the press" $B -components rules-worst -componentOpen "Rules you don’t use"
shot sheet component-prs-all 7 "Every pull request behind the press" $B -components prs -componentOpen "Pull requests"
shot sheet component-service-why 7 "What happened to a service" $B -components service -componentOpen "Coding jobs"
shot sheet component-back-late 7 "What came late" $B -components back -componentOpen "Delayed items"
shot chat component-note-long 6 "A note that folds: a list of links" $B -components note-long
shot sheet component-note-all 7 "The whole of a long note behind the press, its links marked" $B -components note-long -componentOpen "Bread to try"
shot chat notes 6 "What Otto wrote down, one quiet line under its message" $B -components notes
shot chat notes-worst 6 "Eight notes on one message, an older row, one already forgotten" $B -components notes-worst
shot sheet note-one 7 "A note pressed: the words and its one action" $B -components notes -openRecorded not0
shot sheet note-many 7 "Several notes pressed" $B -components notes-worst -openRecorded all0
shot chat held 6 "The held label over a message that waited" $B -components held
shot chat held-worst 6 "Held: over a component, a reason this build doesn't know, nothing but the words" $B -components held-worst
shot sheet why 7 "Why Otto sent it, with the door to the schedule" $B -components why -whyOpen
shot sheet why-worst 7 "Why, at its longest" $B -components why-worst -whyOpen
shot chat long-bubbles 6 "Long wrapping bubbles, links, terminal line" $B -seedThread
shot chat thinking 6 "Otto working with no list: the step in the name's place, no bubble" $B -demoThread -thinking
shot chat step-short 6 "The server's short step in the header" $B -demoThread -thinking -thinkingShort "Reading ChatView"
shot chat step-long 6 "Worst case: a long step label from an older server, cut at the end in the header" $B -demoThread -thinking -thinkingStatus "Searching the mail for the receipt from the hardware shop last week"
shot chat step-emoji 6 "Worst case: a step in Japanese with an emoji; the header keeps its height" $B -demoThread -thinking -thinkingStatus "東京の旅行プランを読んでいます 🗺️✈️"
shot chat step-stopping 6 "A Stop on its way: the header says so" $B -demoThread -thinking -stopping
shot chat step-reconnecting 6 "Working with the Mac out of reach: the header says that, not the step" $B -demoThread -thinking -todos 9 -offline
shot chat composing 6 "Otto writing its message: the three dots" $B -demoThread -thinking -composing
shot chat pins-one 6 "One pinned message: the strip under the header, no count" $B -demoThread -pins one
shot chat pins-many 6 "The Mac's 20 pins: the newest in the strip, the count beside it" $B -demoThread -pins many
shot chat pins-worst 6 "Pins at their worst: a long unbroken newest pin over the thread" $B -demoThread -pins worst
shot chat pins-list 6 "The pins sheet: 20, newest first" $B -demoThread -pins many -pinsOpen all
shot chat pins-list-worst 6 "The pins sheet: long text, a photo, a PDF and a card the thread no longer has" $B -demoThread -pins worst -pinsOpen all
shot chat pins-detail 6 "A pin the thread no longer has, from the Mac's copy (here a long unbroken one)" $B -demoThread -pins worst -pinsOpen one
shot chat thinking-todos 6 "A to-do list of three: the bubble, no window" $B -demoThread -thinking -todos
shot chat todos-window-1 6 "A list of one" $B -demoThread -thinking -todos 1
shot chat todos-window-9 6 "Nine, the fifth in progress: a three-row window, both edges fading, the count" $B -demoThread -thinking -todos 9
shot chat todos-window-9-start 6 "Nine, the first in progress: only the bottom fades" $B -demoThread -thinking -todos 9 -todosAt 0
shot chat todos-window-9-end 6 "Nine, the last in progress: only the top fades" $B -demoThread -thinking -todos 9 -todosAt 8
shot chat todos-window-30 6 "Worst case: 30, the one in progress at the server's 120 characters, cut to its line" $B -demoThread -thinking -todos 30
shot chat todos-window-done 6 "Nine, all done: the last three" $B -demoThread -thinking -todos done
shot chat todos-working-nolist 6 "Otto working with no list: the step in the header, the open to-dos pill steps aside" $B -demoThread -thinking -openTodos
shot chat todos-window-composing 6 "The list over the dots" $B -demoThread -thinking -todos 9 -composing
shot chat spinner-think 6 "Header step: a plain Thinking step beside Otto's working face" $B -demoThread -thinking -thinkingStatus Thinking
shot chat spinner-look 6 "Header step: reading a file (the face works the same for every kind)" $B -demoThread -thinking -thinkingStatus "Reading ChatView.swift"
shot chat spinner-away 6 "Header step: waiting on the web" $B -demoThread -thinking -thinkingStatus "Searching the web for tangerine"
shot chat spinner-do 6 "Header step: running a command" $B -demoThread -thinking -thinkingStatus "Running tests"
shot chat todos-none 6 "No open to-dos: nothing over the composer" $B -demoThread
shot chat todos-two 6 "Two open to-dos while Otto is idle: the pill in the header, beside the phone" $B -demoThread -openTodos
shot chat todos-one 6 "A single open to-do" $B -demoThread -openTodos one
shot chat todos-many 6 "Worst case opened: 30 to-dos, a 120-character one in progress first; the list scrolls in its popover, clear of the field" $B -demoThread -openTodos many -todosOpen
shot chat todos-expanded 6 "To-do pill tapped open: a popover under it, the one in progress first" $B -demoThread -openTodos -todosOpen
shot chat todos-while-typing 6 "Otto working on a list: the list is in the bubble, the step in the header, the pill steps aside" $B -demoThread -thinking -todos -openTodos
shot chat browser-tile 6 "Otto in Chrome: the live page tile at the end of the thread" $B -demoThread -thinking -browserTile
shot chat browser-tile-private 6 "Sign-in page: caption only, no picture" $B -demoThread -thinking -browserTile private
shot chat browser-tile-long 6 "Worst case: the server's 100-character caption, two lines kept" $B -demoThread -thinking -todos -browserTile long
# Helpers (Helpers.swift): the rows in the thinking bubble, the capsule after the reply, and its sheet.
shot chat helpers-working 6 "Otto working with three helpers and no list: no bubble, the capsule over the composer" $B -demoThread -helpers live
shot chat helpers-working-todos 6 "Three helpers while Otto works through a list: a row each over the to-do window" $B -demoThread -helpers live -thinking -todos 9
shot chat helpers-after 6 "The reply is in, three helpers still at work: the capsule over the composer" $B -demoThread -helpers after
shot chat helpers-mixed 6 "One done (dimmed, leaving), one stopped, one at work: the capsule counts the last two" $B -demoThread -helpers mixed
shot chat helpers-sheet 6 "The capsule tapped: the same rows in a sheet" $B -demoThread -helpers mixed -helpersOpen
shot chat helpers-steps 6 "A row tapped in the sheet: its steps so far" $B -demoThread -helpers mixed -helpersOpen -helpersStepsOpen
shot chat helpers-one 6 "One helper left" $B -demoThread -helpers one
shot chat helpers-eight 6 "Eight helpers over a nine-item list in the bubble" $B -demoThread -helpers eight -thinking -todos 9
shot chat helpers-worst 6 "Worst case in the bubble: long names and steps, an hour-long run, a state this build doesn't know, no start time, Japanese" $B -demoThread -helpers worst -thinking -todos 9
shot chat browser-tile-idle 6 "Tile still up after the reply ended (done comes 20 s later)" $B -demoThread -browserTile
shot media browser-full 6 "Browser tile tapped: the page full screen" $B -demoThread -thinking -browserTile -browserOpen
shot media browser-take-over 6 "A page the Mac will hand over: Take over, behind Face ID" $B -demoThread -thinking -browserTile control -browserOpen
shot media browser-holding 6 "The page in your hands: taps go to it, with typing, keys and Hand back" $B -demoThread -thinking -browserTile control -browserOpen -browserHold
# Otto's own browser (OwnBrowser.swift): its card, the page full screen, and the form for a login or a code.
shot chat own-browser 6 "Otto's own browser: the card with the address, who has the page, the live picture, Open and Take control" $B -demoThread -ownBrowser working
shot chat own-browser-idle 6 "The same with nobody using it" $B -demoThread -ownBrowser idle
shot chat own-browser-control 6 "The card while you have control: Open and Hand back" $B -demoThread -ownBrowser warning
shot chat own-browser-elsewhere 6 "Your other device has control: only Open" $B -demoThread -ownBrowser other
shot chat login-form 6 "Otto needs a login: the site's real address, the fields, and that Otto doesn't see it" $B -demoThread -loginForm login
shot chat login-code 6 "Otto needs a code" $B -demoThread -loginForm code
shot media own-browser-watch 6 "The page full screen, one big Take control" $B -demoThread -ownBrowser working -ownBrowserOpen
shot media own-browser-taking 6 "Taking control: the page blurred until it's yours" $B -demoThread -ownBrowser taking -ownBrowserOpen
shot media own-browser-yours 6 "You're in control: keyboard, back, paste and Hand back" $B -demoThread -ownBrowser control -ownBrowserOpen
shot media own-browser-warning 6 "Control is about to end: the time left and Still here" $B -demoThread -ownBrowser warning -ownBrowserOpen
shot media own-browser-choice 7 "A drop-down of the page, as a list" $B -demoThread -ownBrowser ask -ownBrowserOpen
shot chat voice-speed 6 "A voice reply paused part-way: the speed button (1x, 1.5x, 2x) beside its length" $B -demoThread -voicePaused
shot chat draft-unnamed 6 "A draft the Mac sent without saying who it goes to: the card says so above Send" $B -demoThread -draftBare
shot chat offline 9 "Server unreachable: Otto asleep, reconnecting" $B -demoThread -offline
shot chat no-network 9 "This phone has no network at all: the header says so, not that the Mac is out of reach" $B -demoThread -offline -noNetwork
shot chat offline-pending 13 "Dead server with a send waiting: Will send when back online" $DEAD $N -longThread b
shot chat offline-empty 15 "Real dead server: empty thread, asleep" $DEAD $N -emptyThread
shot chat update-available 6 "Update button in the header" $B -demoThread -fakeUpdate
shot chat phone-hint 7 "The phone button's hint: hold for Call Otto or Talk" $B -demoThread -phoneHint
shot chat phone-talk 6 "Talk picked last from the phone button's menu: a tap opens talk, and the button says so" $B -demoThread -phoneButton talk
shot chat call-row 6 "A call with Otto that just ended: its line in the thread, with how long it ran" $B -demoThread -callRow
shot sheet call-transcript 7 "The call's line tapped: what was said" $B -demoThread -callRow -callTranscript
shot chat flight-banner 6 "Flight-day card under the header" $B -demoThread -mockGate
shot chat call-banner 7 "Live call banner under the header" $B -demoThread -mockCalls
shot composer focused 6 "Composer focused with text" $B -demoThread -kbdDemo "running 10 min late, start without me"
shot composer empty 6 "Composer empty, keyboard up: the mic, no send button" $B -demoThread -kbdDemo ""
shot composer one-line 6 "One line typed: the send circle centred in the field" $B -demoThread -kbdDemo "running 10 min late"
shot composer four-lines 6 "Four lines typed: the send circle stays pinned to the bottom" $B -demoThread -kbdDemo "$(printf 'Pick up the dry cleaning\nCall the plumber back\nBook the boiler service\nRunning 10 min late')"
shot composer long-draft 6 "Composer grown by a long draft" $B -demoThread -seedDraft
shot composer attachments 6 "Two photos waiting in the composer" $B -demoThread -seedAttachments
shot composer recording 6 "Recording a voice note, with a server that can't show the words" $B -demoThread -recordDemo
shot composer live-words-line 6 "Live words: the first few, in a row of their own over the time and Send" $B -demoThread -recordDemo -spokenWords "Ciao Otto, remind me"
shot composer live-words 6 "Live words over a few lines, two languages in one sentence" $B -demoThread -recordDemo -spokenWords "Allora Otto, I just talked to Marco e mi ha detto che la riunione è spostata"
shot composer live-words-long 6 "A long note: the newest five lines" $B -demoThread -recordDemo -spokenWords "Allora stavo pensando che per il viaggio di sabato potremmo partire presto, così evitiamo il traffico sulla tangenziale. Then we stop for breakfast at that place near the lake your brother liked so much, e dopo andiamo direttamente a casa dei nonni senza passare dal centro. Remind me to charge the car on Friday night."
shot composer live-words-large 6 "Live words at an accessibility text size" $B -demoThread -recordDemo -spokenWords "Allora Otto, I just talked to Marco e mi ha detto che la riunione è spostata" -UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityL

# --- Sheets over the thread -----------------------------------------------------------
shot sheet otp-drawer 6 "One-time code drawer" $B -demoThread -otpDemo
shot sheet payment 6 "Payment approval" $B -demoThread -paymentDemo
shot sheet payment-receipt 6 "Payment approved: printed receipt" $B -demoThread -paymentDemo -receiptDemo
shot sheet change-approval 6 "Approve a change to Otto's core" $B -demoThread -approvalDemo
shot sheet change-approval-detail 6 "A change whose detail is its lines, not a git stat (the memory clean-up)" $B -demoThread -approvalDemo diet
shot sheet approval-scopes 6 "An ask the Mac will take a wider yes for: just this once is picked" $B -demoThread -approvalDemo scopes
shot sheet approval-out-of-reach 6 "An ask while the Mac is out of reach: the buttons are off and a line says nothing can be sent yet" $B -demoThread -approvalDemo scopes -offline
shot sheet schedule 7 "A schedule's page from its chip: when it runs, what Otto will do, and Change or Stop (asked for in the chat)" $B -scheduleThread -scheduleOpen
shot sheet approval-over-card 8 "An approval raised while the contact card is up: its sheet shows over the card, not behind it" $B -details -approvalDemo scopes
shot sheet approval-scopes-always 6 "Always picked: what it means in words, before Face ID" $B -demoThread -approvalDemo scopes -approvalScope always
shot sheet approval-scopes-worst 6 "Worst case: the longest rule a server might name, at an accessibility text size" $B -demoThread -approvalDemo scopes-worst -approvalScope always -UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityL
shot sheet approval-draft 6 "An email Otto wants to send in your name: every recipient and every word" $B -demoThread -approvalDemo draft
shot sheet approval-draft-worst 6 "Worst case: fourteen recipients, an unbreakable address, no subject, a channel this build can't name" $B -demoThread -approvalDemo draft-worst
shot chat approval-waiting 6 "A payment put off with Later: waiting over the composer, with its time left" $B -demoThread -paymentDemo -approvalLater
shot chat approval-waiting-todos 6 "A change put off with Later waits over the composer; the to-dos stay in the header" $B -demoThread -approvalDemo -approvalLater -openTodos
shot chat approval-waiting-worst 6 "Worst case: a long payee and a five-figure total, at an accessibility text size" $B -demoThread -approvalWorst -approvalLater -UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityL
shot chat approval-waiting-two 6 "Two put off with Later: the pill shows the newest and says two are waiting" $B -demoThread -paymentDemo -approvalDemo -approvalLater
shot chat approval-lapsed 6 "It lapsed on the Mac before an answer: the pill says Expired until tapped away" $B -demoThread -paymentDemo -approvalLapsed
shot sheet boarding-pass 11 "Flight-day boarding pass" $B -demoThread -mockGate -openGate
shot sheet live-call 8 "A call Otto is placing, live transcript" $B -demoThread -mockCalls -openCall
shot media viewer 6 "Full-screen photo viewer" $B -mediaThread -media
shot study bubble 6 "Study set Otto sent, in the thread" $B -studyThread
shot study cards 7 "Study set open on its cards" $B -studyThread -studyOpen cards
shot study flipped 7 "A card turned over: Again or Knew it" $B -studyThread -studyOpen flipped
shot study quiz 7 "Quiz with a wrong answer picked" $B -studyThread -studyOpen quiz
shot chat jobs 6 "Coding jobs under Otto's messages: one at work, one waiting on an answer" $B -jobsThread
shot sheet job 7 "Job detail sheet: a job up for review, with its pull request" $B -jobsThread -jobOpen demo-review
shot chat jobs-worst 6 "Worst case: a long title and question with five answers, a state this build doesn't know, a job the Mac no longer lists" $B -jobsThread worst
shot sheet job-worst 7 "Worst case opened: a failure with a long error, thirty steps and a pull request in the thousands" $B -jobsThread worst -jobOpen worst-failed
shot talk listening 7 "Talk, listening: nothing said yet" $B -demoThread -talk -talkState listening
shot talk hearing 7 "Talk, your turn: your words as the Mac hears them, the last one still a guess" $B -demoThread -talk -talkState hearing
shot talk missed 7 "Talk, the Mac heard nothing it could write down" $B -demoThread -talk -talkState missed
shot talk thinking 7 "Talk, thinking: what you said, once the Mac has written it down" $B -demoThread -talk -talkState thinking
shot talk speaking 7 "Talk, Otto speaking: its words light up as it says them" $B -demoThread -talk -talkState speaking
shot talk cut-in 7 "Talk, you cut in: Otto stopped where it was, and your words come in under it" $B -demoThread -talk -talkState cutin
shot talk working 7 "Talk, Otto working: its steps and the page it has open" $B -demoThread -talk -talkState working -thinking -browserTile
shot talk working-private 7 "Talk, working on a sign-in page: caption only" $B -demoThread -talk -talkState working -thinking -browserTile private
shot talk long 7 "Worst case: a long answer, part said" $B -demoThread -talk -talkState long
shot talk muted 7 "Talk, muted" $B -demoThread -talk -talkState muted
shot talk share 7 "Talk with your screen shared: Otto sees it, and the chip at the top stops it" $B -demoThread -talk -talkState share
shot talk share-stopped 7 "Sharing just stopped (the red pill, the chip, or Share): said for a few seconds" $B -demoThread -talk -talkState share-stopped
shot talk share-refused 7 "A Mac that can't take your screen yet: Share is off, the talk carries on" $B -demoThread -talk -talkState share-refused
shot talk lean-left 7 "Talk in silence, the screen turned 30° to your right: the ring leans left, back toward you (-talkLean fakes the turn)" $B -demoThread -talk -talkState listening -talkLean 30
shot talk lean-centre 7 "Talk in silence, the phone held as it was when the talk started: no lean" $B -demoThread -talk -talkState listening -talkLean 0
shot talk lean-right 7 "Talk while Otto thinks, the screen turned 30° to your left: the ring leans right" $B -demoThread -talk -talkState thinking -talkLean -30
shot talk lean-speaking 7 "Talk while Otto speaks, the screen turned 30° to your left: the ring leans right" $B -demoThread -talk -talkState speaking -talkLean -30
shot talk lean-working 7 "Talk while Otto works, the screen turned 30° to your right: the small ring leans left" $B -demoThread -talk -talkState working -thinking -browserTile -talkLean 30
# Reduce Motion on for this one shot only, and off again however the run ends (done_ resets it).
[ $LIST = 0 ] && [[ talk-lean-reduce-motion =~ $FILTER ]] && xcrun simctl spawn "$DEV" defaults write com.apple.Accessibility ReduceMotionEnabled -bool true
shot talk lean-reduce-motion 7 "Talk with Reduce Motion on: the same 30° turn, and the ring doesn't lean" $B -demoThread -talk -talkState listening -talkLean 30
[ $LIST = 0 ] && [[ talk-lean-reduce-motion =~ $FILTER ]] && xcrun simctl spawn "$DEV" defaults write com.apple.Accessibility ReduceMotionEnabled -bool false
shot talk lost 7 "Talk with the Mac out of reach: what you say waits" $B -demoThread -talk -talkState listening -offline
shot talk mic-blocked 7 "Talk with the microphone switched off for Otto" $B -demoThread -talk -talkState mic
shot talk paused 7 "Talk paused by a phone call or Siri" $B -demoThread -talk -talkState paused
shot talk mic-failed 7 "The microphone wouldn't start" $B -demoThread -talk -talkState failed
shot talk ended 7 "Talk ended: what was said, with where you cut in" $B -demoThread -talk -talkState ended
shot call web-call-failed 25 "Web call that couldn't connect" $B -demoThread -call -vapiPublicKey demo -vapiAssistantId demo -vapiHost 127.0.0.1

# --- Search ---------------------------------------------------------------------------
shot search pulled-open 6 "Search bar pulled down, keyboard up" $B -demoThread -searchFocus -search ""
shot search results 6 "Matches for a word" $B -demoThread -search tuesday
shot search results-typing 6 "Matches while typing" $B -demoThread -searchFocus -search boiler
shot search older 7 "Matches from further back than the thread, found by the Mac, above the thread's own" $B -demoThread -search boiler -olderMatches 3
shot search older-full 7 "The Mac's newest 20 matches: a line over the oldest says to add a word" $B -demoThread -search boiler -olderMatches 20
shot search older-page 9 "One from further back tapped: the whole message on its own page" $B -demoThread -search boiler -olderMatches 3 -searchJump
shot search no-results 6 "Nothing matches" $B -demoThread -search unicorno
shot search jumped 9 "Tapped a match: thread scrolled to it, lit up" $B -actionsLab -farQuote -search boiler -searchJump

# --- Contact card (details) -------------------------------------------------------------
shot details card 6 "Contact card: today, sections, settings, server" $B -details
shot details snoozed 6 "Snoozed, with what's held" $B -details -snoozed
shot details pair-link-pasted 16 "A pairing link pasted into the address: both fields filled and checked at once; the call keys it carried wait for a Mac that answers" $B -details -pasteLink 'otto://pair?server=http://127.0.0.1:9&token=demo-token&vapiKey=pk_demo&vapiAssistant=asst_demo'
shot details notifications-off 9 "Notifications refused on this phone: the card says so beside its settings, with the way to turn them on" $B -details -notificationsOff
shot details ring-on 6 "Ring my phone on, as the Mac says it: every message rings this phone until the Mac is used" $B -details -ringPhone on
shot details ring-off 6 "Ring my phone off. A Mac from before the switch says nothing, and the row isn't there (details-card)" $B -details -ringPhone off
shot details ring-turned-off 12 "On at launch, then the Mac turns it off 8 s in (it was used again): the open card's switch follows" $B -details -ringPhone later
shot details server-check-failed 13 "Server check under the token: can't reach" $DEAD $N -details -checkServer
for s in Tasks Made Loops Schedules Calls Memory People Money Health Sleep Trips Passport Packages Status Devices Rules Glasses Settings; do
  l=$(echo $s | tr A-Z a-z)
  extra=""; [ $s = Calls ] && extra=-mockCalls
  shot "$l" list 6 "$s screen" $B -details -screen $s $extra
done
for t in Unasked Changes Jobs Triggers; do
  shot activity "$(echo $t | tr A-Z a-z)" 6 "Activity, $t tab" $B -details -screen Activity -activityTab $t
done
for s in Tasks Made Loops Schedules Calls Memory People Trips Packages Rules; do
  shot "$(echo $s | tr A-Z a-z)" empty 6 "$s with nothing in it" $B -details -screen $s -emptyDash
done
shot health battery 6 "Health, Body battery: the day's range on the dial with a dot for now, two weeks of lows and highs" $B -details -screen "Body battery"
shot health steps 6 "Health, Steps: the ring against the goal, two weeks, the walks" $B -details -screen Steps
shot health heart 6 "Health, Heart: resting heart rate, and the day's readings" $B -details -screen Heart
shot health stale 6 "The watch hasn't synced: the numbers stay, named for their day, with the waiting mark" $B -details -screen Health -healthStale
shot health worst 6 "Worst case: no sleep, no readings, a long activity name, not synced since Friday" $B -details -screen Health -healthWorst
shot sleep worst 6 "No sleep recorded, and gaps in the two weeks" $B -details -screen Sleep -healthWorst
shot health battery-worst 6 "No body battery reading, and a gap in the two weeks" $B -details -screen "Body battery" -healthWorst
shot health steps-worst 6 "No steps, a goal tripled two weeks ago, a long activity name" $B -details -screen Steps -healthWorst
shot health heart-worst 6 "No resting heart rate and no readings" $B -details -screen Heart -healthWorst
shot rules worst 6 "Worst case: the longest rule, one used once, one used 1,284 times, one with no dates" $B -details -screen Rules -rulesWorst
# What's new: the change log (WhatsNew.swift). The sample is a nightly copy, this week's changes on top.
shot whatsnew list 6 "What's new on a nightly copy: this week's changes, not released yet, then the releases" $B -details -screen WhatsNew
shot whatsnew empty 6 "No releases yet" $B -details -screen WhatsNew -emptyDash
shot whatsnew one 6 "One release" $B -details -screen WhatsNew -changelog one
shot whatsnew long 6 "A year of weekly releases: the newest month in full, older ones folded by month, then by year (2025 holds one)" $B -details -screen WhatsNew -changelog long
shot whatsnew quiet 6 "A release that was behind the scenes only, and one with only the Mac's lines" $B -details -screen WhatsNew -changelog quiet
shot whatsnew wordy 6 "A very long sentence, an address with no spaces and a two-letter line" $B -details -screen WhatsNew -changelog wordy
shot whatsnew nightly-empty 6 "Nightly with nothing since the release: no this-week group" $B -details -screen WhatsNew -changelog nightlyEmpty
shot whatsnew loading 4 "The log on its way" $B -details -screen WhatsNew -changelog loading
shot whatsnew error 12 "Can't reach your Mac, with Try again" $DEAD $N -details -screen WhatsNew
shot chat whatsnew-card 6 "The what's-new card in the thread; its button opens What's new" $B -cardThread whatsnew
shot activity jobs-empty 6 "No background jobs" $B -details -screen Activity -activityTab Jobs -emptyDash
shot calls error 6 "Can't reach your Mac (no callbot)" $B -details -screen Calls
shot loops stale 6 "A refresh that failed: the page keeps what it had and says how old it is" $B -details -screen Loops -staleDash
shot settings error 13 "Settings when the Mac doesn't answer" $DEAD $N -details -screen Settings
shot loops error 12 "Can't reach your Mac (dead server)" $DEAD $N -details -screen Loops

# --- System prompts ---------------------------------------------------------------------
if [ $LIST = 1 ]; then echo permissions-notifications
elif [[ "permissions-notifications" =~ $FILTER ]]; then
  for theme in $THEMES; do
    xcrun simctl ui "$DEV" appearance $theme
    xcrun simctl uninstall "$DEV" $ID; xcrun simctl install "$DEV" "$APP"
    xcrun simctl launch "$DEV" $ID -onboarded YES -demoThread >/dev/null
    sleep 14
    f=permissions-notifications-$theme.png
    xcrun simctl io "$DEV" screenshot "$OUT/$f" >/dev/null 2>&1 && printf '%s\t%s\t%s\t%s\t%s\n' "$f" permissions notifications $theme "A fresh install opened straight into the thread: no system alert here, notifications are asked for in onboarding" >> "$TSV.new"
    echo $f
  done
fi

[ $LIST = 1 ] && exit 0
[ -f "$TSV" ] && grep -v -F -f <(cut -f1 "$TSV.new") "$TSV" >> "$TSV.new"
mv "$TSV.new" "$TSV"
echo "$(grep -c . "$TSV") shots in $OUT"
[ $CRASHED = 0 ] || { echo "$CRASHED states crashed" >&2; exit 1; }
