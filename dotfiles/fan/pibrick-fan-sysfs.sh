# dotfiles/fan/pibrick-fan-sysfs.sh — sourced by pibrick-fan and pibrick-fan-hold.
# Finds the fan's sysfs nodes by name: indexes (hwmonN, cooling_deviceN,
# thermal_zoneN) shift when other drivers (e.g. the piBrick charger/fuel gauges)
# register their own nodes first.
pibrick_fan_find() { # <class dir> <attr file> <wanted value>
  local d
  for d in "$1"/*; do
    [ "$(cat "$d/$2" 2>/dev/null)" = "$3" ] && { echo "$d"; return 0; }
  done
  return 1
}

pibrick_fan_resolve() {
  local s="${PIBRICK_SYSFS:-/sys}"
  HWMON=$(pibrick_fan_find "$s/class/hwmon" name pwmfan) ||
    { echo "pibrick-fan: no hwmon named pwmfan" >&2; return 1; }
  CD=$(pibrick_fan_find "$s/class/thermal" type pwm-fan) ||
    { echo "pibrick-fan: no cooling device of type pwm-fan" >&2; return 1; }
  ZONE=$(pibrick_fan_find "$s/class/thermal" type cpu-thermal) ||
    { echo "pibrick-fan: no thermal zone of type cpu-thermal" >&2; return 1; }
}
