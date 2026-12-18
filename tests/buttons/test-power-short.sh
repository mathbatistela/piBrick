#!/usr/bin/env bash
# tests/buttons/test-power-short.sh — stubs lock/suspend, fakes clocks and /sys/power/state.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../../dotfiles/pibrick-buttons/power-short.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=1; fi; }
# run <power-state> <now> <last-resume|""> → prints the actions taken, in order
run() {
  : > "$T/log"; printf '%s\n' "$1" > "$T/state"
  PIBRICK_POWER_STATE="$T/state" PIBRICK_NOW="$2" PIBRICK_LAST_RESUME="$3" PIBRICK_LOCK_DELAY=0 \
  PIBRICK_LOCK_CMD="echo lock >> $T/log" PIBRICK_SUSPEND_CMD="echo suspend >> $T/log" \
    bash "$SCRIPT"
  tr '\n' ' ' < "$T/log" | sed 's/ $//'
}
check "locks then suspends"            "$(run mem 500 300)"  "lock suspend"
check "never resumed: suspends"        "$(run mem 500 '')"   "lock suspend"
check "just woke (<3s): only locks"    "$(run mem 301 300)"  "lock"
check "no suspend support: only locks" "$(run '' 500 300)"   "lock"
check "freeze only: only locks"        "$(run freeze 500 '')" "lock"
exit $fail
