#!/bin/bash
# Scripts/open-check.sh <simulator udid> <out-dir> [pips|todos|all], with a Debug build installed on that simulator.
# Opening threads, and the to-dos pill in the header:
#   pips:  each pip and group thread (empty, short, long) opens and the app is still running 6 s later.
#   todos: the idle to-dos pill with 1, 3 and 9 items opens its list on a tap and a tap outside closes it
#          (agent-device), also after a send and Otto's reply; while Otto works (-thinking) it is neither drawn nor in the
#          accessibility tree, and the text field stays where it was (the pill is in the bar, so nothing bobs).
set -uo pipefail
DEV=$1; ID=dev.otto.app
AD="npx -y agent-device@0.21.37"
OUT=$2; WHAT=${3:-all}; mkdir -p "$OUT"; FAIL=0
launch() { xcrun simctl terminate "$DEV" $ID >/dev/null 2>&1; sleep 1; xcrun simctl launch "$DEV" $ID -onboarded YES -noNotificationPrompt "$@" >/dev/null; }
alive() { local l; l=$(xcrun simctl spawn "$DEV" launchctl list 2>/dev/null); [[ "$l" == *"UIKitApplication:$ID"* ]]; }
if [ "$WHAT" != todos ]; then
  for s in pip-empty pip-short pip-long group-empty group-short group-long; do
    # From nothing: the app keeps each thread it has opened (Pips.swift), so a shorter run's messages would show too.
    xcrun simctl terminate "$DEV" $ID >/dev/null 2>&1
    DATA=$(xcrun simctl get_app_container "$DEV" $ID data 2>/dev/null)
    [ -n "$DATA" ] && [ -d "$DATA" ] && rm -rf "$DATA/Library/Application Support/"pips-*
    launch -pipsFixture -pipsScreen $s; sleep 6
    xcrun simctl io "$DEV" screenshot "$OUT/$s.png" >/dev/null 2>&1
    if alive; then echo "PASS $s open, running"; else echo "FAIL $s: not running"; FAIL=1; fi
    if [ $s = group-short ]; then
      $AD open $ID --platform ios --udid "$DEV" >/dev/null 2>&1
      $AD press "$($AD snapshot --udid "$DEV" 2>&1 | grep -m1 'text-view' | grep -o '@e[0-9]*')" --udid "$DEV" >/dev/null 2>&1
      $AD type "Sent from the check" --udid "$DEV" >/dev/null 2>&1
      $AD press "$($AD snapshot --udid "$DEV" 2>&1 | grep -m1 '"Send"' | grep -o '@e[0-9]*')" --udid "$DEV" >/dev/null 2>&1; sleep 2
      $AD snapshot --udid "$DEV" > "$OUT/group-send.txt" 2>&1
      xcrun simctl io "$DEV" screenshot "$OUT/group-send.png" >/dev/null 2>&1
      $AD close >/dev/null 2>&1
      last=$(grep -o '"[^"]*Message 4 of 4[^"]*"\|"[^"]*Sent from the check[^"]*"' "$OUT/group-send.txt" | tail -1)
      if [[ "$last" == *"Sent from the check"* ]]; then echo "PASS group-short: a send lands at the end"; else echo "FAIL group-short: the send isn't the last message ($last)"; FAIL=1; fi
    fi
  done
fi
if [ "$WHAT" != pips ]; then
  xcrun simctl privacy "$DEV" grant microphone $ID >/dev/null 2>&1
  $AD close >/dev/null 2>&1
  # Taps the button labelled $1 (or, for "outside", the thread under the list), then waits up to
  # ~6 s for "To-do 1 of" to be $3 (shown/hidden) in snapshot $4. Prints the tap's own report, so a tap that never
  # landed shows as such.
  tap_until() {
    # By label, not by a snapshot's @e ref: a ref only says where that row was in that snapshot.
    if [ "$1" = outside ]; then echo "  tap outside: $($AD press 20 560 --udid "$DEV" 2>&1 | tail -1)"
    else echo "  tap $1: $($AD press "label=\"$1\"" --udid "$DEV" 2>&1 | tail -1)"; fi
    for _ in 1 2 3 4; do
      $AD snapshot --udid "$DEV" > "$4" 2>&1
      if grep -q "To-do 1 of" "$4"; then [ "$3" = shown ] && return 0; else [ "$3" = hidden ] && return 0; fi
      sleep 0.5
    done
    xcrun simctl io "$DEV" screenshot "${4%.txt}-failed.png" >/dev/null 2>&1
    return 1
  }
  for n in 1 3 9; do
    [ $n = 1 ] && label="1 to-do" || label="$n to-dos"
    launch -openTodos $n; sleep 4
    $AD open $ID --platform ios --udid "$DEV" >/dev/null 2>&1
    [ $n = 3 ] && $AD snapshot -i --json --udid "$DEV" > "$OUT/idle.json" 2>&1
    $AD snapshot --udid "$DEV" > "$OUT/todos$n-0.txt" 2>&1
    if grep -q "To-do 1 of" "$OUT/todos$n-0.txt"; then echo "FAIL todos $n: open before any tap"; FAIL=1; fi
    if tap_until "$label" "$OUT/todos$n-0.txt" shown "$OUT/todos$n-1.txt"; then
      xcrun simctl io "$DEV" screenshot "$OUT/todos$n-open.png" >/dev/null 2>&1
      if tap_until outside "$OUT/todos$n-1.txt" hidden "$OUT/todos$n-2.txt"; then echo "PASS todos $n: tap opens, a tap outside closes"
      else echo "FAIL todos $n: the tap outside didn't close it"; FAIL=1; fi
    else echo "FAIL todos $n: the first tap didn't open it"; FAIL=1; fi
    $AD close >/dev/null 2>&1
  done
  # The owner's way: type, send, Otto works and replies, the keyboard goes down, then the pill.
  launch -openTodos 3 -quickReply; sleep 4
  $AD open $ID --platform ios --udid "$DEV" >/dev/null 2>&1
  $AD snapshot --udid "$DEV" > "$OUT/cycle-0.txt" 2>&1
  $AD press "$(grep -m1 -i 'text-view\|textview\|text field\|textfield' "$OUT/cycle-0.txt" | grep -o '@e[0-9]*')" --udid "$DEV" >/dev/null 2>&1
  $AD type "Is the boiler booked?" --udid "$DEV" >/dev/null 2>&1
  $AD snapshot --udid "$DEV" > "$OUT/cycle-1.txt" 2>&1
  $AD press "$(grep -m1 '"Send"' "$OUT/cycle-1.txt" | grep -o '@e[0-9]*')" --udid "$DEV" >/dev/null 2>&1
  sleep 6
  $AD press 200 200 --udid "$DEV" >/dev/null 2>&1; sleep 1.5   # the thread: the keyboard goes down
  $AD snapshot --udid "$DEV" > "$OUT/cycle-2.txt" 2>&1
  $AD press 'label="3 to-dos"' --udid "$DEV" >/dev/null 2>&1; sleep 1
  $AD snapshot --udid "$DEV" > "$OUT/cycle-3.txt" 2>&1
  xcrun simctl io "$DEV" screenshot "$OUT/cycle-open.png" >/dev/null 2>&1
  $AD close >/dev/null 2>&1
  if grep -q "To-do 1 of 3" "$OUT/cycle-3.txt"; then echo "PASS after a send and a reply: tap opens"; else echo "FAIL after a send and a reply: the list didn't open"; FAIL=1; fi
  launch -openTodos 3 -thinking; sleep 4
  $AD open $ID --platform ios --udid "$DEV" >/dev/null 2>&1
  $AD snapshot --udid "$DEV" > "$OUT/todos-working.txt" 2>&1
  $AD snapshot -i --json --udid "$DEV" > "$OUT/working.json" 2>&1
  xcrun simctl io "$DEV" screenshot "$OUT/todos-working.png" >/dev/null 2>&1
  $AD close >/dev/null 2>&1
  if grep -q '"3 to-dos"' "$OUT/todos-working.txt"; then echo "FAIL working: the pill is in the accessibility tree"; FAIL=1; else echo "PASS working: pill not in the tree (todos-working.png: not drawn)"; fi
  fieldy() { python3 -c 'import json, sys
s = open(sys.argv[1]).read(); d = json.loads(s[s.find("{"):])
def walk(o):
    if isinstance(o, dict):
        if o.get("kind") == "text-view": return o["rect"]["y"]
        o = list(o.values())
    for v in o if isinstance(o, list) else []:
        r = walk(v)
        if r is not None: return r
print(walk(d))' "$1" 2>/dev/null; }
  for k in idle0 working0; do
    [ $k = idle0 ] && launch || launch -thinking; sleep 4
    $AD open $ID --platform ios --udid "$DEV" >/dev/null 2>&1
    $AD snapshot -i --json --udid "$DEV" > "$OUT/$k.json" 2>&1
    $AD close >/dev/null 2>&1
  done
  z0=$(fieldy "$OUT/idle0.json"); z1=$(fieldy "$OUT/working0.json")
  if [ -n "$z0" ] && [ "$z0" != None ] && [ "$z0" = "$z1" ]; then echo "PASS no to-dos: the field stays at y $z0 when Otto starts working"; else echo "FAIL no to-dos: field at $z0 idle, $z1 working"; FAIL=1; fi
  yi=$(fieldy "$OUT/idle.json"); yw=$(fieldy "$OUT/working.json")
  if [ -n "$yi" ] && [ "$yi" != None ] && [ "$yi" = "$yw" ]; then echo "PASS working: the field stays at y $yi (the pill is in the bar)"; else echo "FAIL working: field at $yi idle, $yw working"; FAIL=1; fi
fi
exit $FAIL
