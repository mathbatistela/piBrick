#!/bin/bash
# Power short press: lock the screen (DMS), then suspend to RAM.
# Waking (power button) lands on the lock screen.
#
# Falls back to lock only when:
#  - the kernel offers no "mem" sleep state (stable kernel, or the bootloader
#    reports suspend-to-ram = 0; see docs/hardware/pibrick-drivers.md);
#  - the system resumed less than 3 s ago, so a press that also woke the device
#    can't put it straight back to sleep.
#
# The PIBRICK_* variables exist only for tests/buttons/test-power-short.sh.

state_file="${PIBRICK_POWER_STATE:-/sys/power/state}"
lock_cmd="${PIBRICK_LOCK_CMD:-bash /etc/pibrick/actions/lock-screen.sh}"
suspend_cmd="${PIBRICK_SUSPEND_CMD:-systemctl suspend}"
lock_delay="${PIBRICK_LOCK_DELAY:-1}"   # let the lock surface draw before sleeping

eval "$lock_cmd"

grep -qw mem "$state_file" 2>/dev/null || exit 0

# Seconds (CLOCK_MONOTONIC, which pauses while suspended) since the last resume.
now="${PIBRICK_NOW:-$(python3 -c 'import time; print(time.clock_gettime(time.CLOCK_MONOTONIC))')}"
last_resume="${PIBRICK_LAST_RESUME-$(journalctl -b -o short-monotonic --no-pager -n 1 \
  -g "Operation 'suspend' finished" _COMM=systemd-logind 2>/dev/null |
  sed -n 's/^\[ *\([0-9.]*\)\].*/\1/p')}"
if [ -n "$last_resume" ] && awk -v n="$now" -v r="$last_resume" 'BEGIN { exit !(n - r < 3) }'; then
  exit 0
fi

sleep "$lock_delay"
eval "$suspend_cmd"
