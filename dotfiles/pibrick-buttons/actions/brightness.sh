#!/bin/bash
# Cycle the panel brightness up in eighths of the range, ending exactly at full,
# then wrap to the lowest step (never 0).
dir="${PIBRICK_BACKLIGHT:-/sys/class/backlight/pibrick-backlight}"
max=$(cat "$dir/max_brightness")
cur=$(cat "$dir/brightness")
step=$(( (max + 1) / 8 ))
if [ "$cur" -ge "$max" ]; then
  new=$step                       # at full: wrap to the lowest step
else
  new=$(( cur + step ))
  [ "$new" -gt "$max" ] && new=$max   # last step lands exactly on full
fi
echo "$new" > "$dir/brightness"
