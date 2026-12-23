#!/bin/bash
# Runs the Scripts/*-check.sh that read a file this branch changes, and the checks it changes itself.
#   Scripts/changed-checks.sh [base]   base is origin/main unless given; `all` runs every one
# A check names the sources it reads by path, so that's how they're matched. open-check.sh needs a simulator with the
# app on it, so it's left out.
set -uo pipefail
cd "$(dirname "$0")/.."
BASE=${1:-origin/main}; FAILED=(); RAN=0
[ "$BASE" = all ] || CHANGED=$(git diff --name-only "$(git merge-base "$BASE" HEAD)") || exit 1
for check in Scripts/*-check.sh; do
  [ "$check" = Scripts/open-check.sh ] && continue
  if [ "$BASE" != all ]; then
    grep -qxF "$check" <<< "$CHANGED" || grep -qFf <(grep '\.swift$' <<< "$CHANGED" || echo '//') "$check" || continue
  fi
  RAN=$((RAN + 1))
  echo "::group::$check"
  bash "$check"; CODE=$?
  echo "::endgroup::"
  if [ $CODE = 0 ]; then echo "ok   $check"; else echo "FAIL $check"; FAILED+=("$check"); fi
done
echo "$RAN checks run, ${#FAILED[@]} failed"
[ ${#FAILED[@]} = 0 ]
