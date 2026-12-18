#!/usr/bin/env bash
# tests/fan/test-pibrick-fan-sysfs.sh — runs on any machine, no root, fake sysfs.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/../../dotfiles/fan/pibrick-fan-sysfs.sh"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=1; fi; }

mk() { mkdir -p "$1"; printf '%s\n' "$2" > "$1/$3"; }

# Layout seen after the new drivers load: battery nodes take the low indexes.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk "$T/class/hwmon/hwmon0" cpu_thermal name
mk "$T/class/hwmon/hwmon3" battery name
mk "$T/class/hwmon/hwmon5" pwmfan name
mk "$T/class/thermal/cooling_device0" pibrick-charger type
mk "$T/class/thermal/cooling_device1" pwm-fan type
mk "$T/class/thermal/thermal_zone0" battery type
mk "$T/class/thermal/thermal_zone2" cpu-thermal type

( PIBRICK_SYSFS="$T"; source "$LIB"; pibrick_fan_resolve
  check hwmon "$HWMON" "$T/class/hwmon/hwmon5"
  check cooling "$CD" "$T/class/thermal/cooling_device1"
  check zone "$ZONE" "$T/class/thermal/thermal_zone2"
  exit $fail ) || fail=1

# Missing fan must fail loudly, never silently pick another node.
rm -rf "$T/class/hwmon/hwmon5"
if ( PIBRICK_SYSFS="$T"; source "$LIB"; pibrick_fan_resolve ) 2>/dev/null; then
  echo "FAIL missing-fan: resolve succeeded"; fail=1
else
  echo "ok   missing-fan fails"
fi
exit $fail
