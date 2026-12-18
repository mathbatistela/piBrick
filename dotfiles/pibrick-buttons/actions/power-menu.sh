#!/bin/bash

# Open DMS's power options menu (reboot/logout/power off/lock/suspend) via IPC.
# Runs as root (pibrick-button-service), so drop to the desktop user to reach DMS's
# own IPC socket - same runuser pattern as keyboard-toggle.sh.
user="mbatistela"
uid="$(id -u "$user")"

runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" dms ipc call powermenu open
