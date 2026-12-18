#!/bin/bash
# Cycle the panel brightness up in 8 steps, wrapping to the lowest step (never 0).
dir="${PIBRICK_BACKLIGHT:-/sys/class/backlight/pibrick-backlight}"
max=$(cat "$dir/max_brightness")
cur=$(cat "$dir/brightness")
step=$(( (max + 1) / 8 ))
new=$(( cur + step ))
[ "$new" -gt "$max" ] && new=$step
echo "$new" > "$dir/brightness"
