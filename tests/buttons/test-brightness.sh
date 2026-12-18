#!/usr/bin/env bash
# tests/buttons/test-brightness.sh — fake backlight dir, no root.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../../dotfiles/pibrick-buttons/actions/brightness.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
run() { echo "$1" > "$T/brightness"; echo "$2" > "$T/max_brightness"
        PIBRICK_BACKLIGHT="$T" bash "$SCRIPT" >/dev/null; cat "$T/brightness"; }
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got $2 want $3"; fail=1; fi; }

check "steps up (new scale)"  "$(run 8192 65535)"  "16384"
check "wraps to min step"     "$(run 65535 65535)" "8192"
check "old scale still works" "$(run 128 1023)"    "256"
check "old scale wraps"       "$(run 1023 1023)"   "128"
check "last step hits max"    "$(run 57344 65535)" "65535"
check "old scale hits max"    "$(run 896 1023)"    "1023"
exit $fail
