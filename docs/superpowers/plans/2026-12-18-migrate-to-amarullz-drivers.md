# Migrate piBrick drivers: lshaf/pibrick-driver → amarullz/pibrick-drivers

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the stale `lshaf/pibrick-driver` (last commit 2026-06-19) on the live device with the
hardware maker's actively maintained `amarullz/pibrick-drivers`, keeping the current Raspberry Pi OS +
niri/DMS install intact, so the device gains suspend-to-RAM support, the STC3115/MAX17048 fuel gauges,
the accelerometer and RGB-LED control.

**Architecture:** In-place driver swap, no reflash. First make our own tooling robust to sysfs renumbering
and move the button-action customizations into this repo (Ansible-managed), so nothing we depend on lives
only inside the old driver tree. Then remove the old driver's footprint, run the new DKMS-based installer,
reboot, verify, and reapply our config. Suspend (needs the Raspberry Pi **beta** kernel channel) is a
separate, later, optional phase.

**Tech Stack:** bash, DKMS, device-tree overlays (`/boot/firmware/config.txt`), systemd, Ansible
(`ansible/` in this repo).

**Spec:** this conversation (2026-12-18). Upstream: <https://github.com/amarullz/pibrick-drivers> pinned at
`dddeca39f3c6eee11fc764b0202e19b5cf54c63f`. Reference consumer: <https://github.com/amarullz/pibrick-os>
(`guest/minimal-install.sh` shows how it drives the same installer).

## Global Constraints

- Device: `mbatistela@192.168.1.99`, hostname `piBrick`, kernel `6.18.34+rpt-rpi-2712`, root on `mmcblk0p2`,
  boot on `mmcblk0p1` (`/boot/firmware`).
- Pin the new driver at commit `dddeca39f3c6eee11fc764b0202e19b5cf54c63f`; do not track `main` blindly.
- **Per `docs/agents/scope-and-safety.md`: ask the user before every step that edits
  `/boot/firmware/config.txt`, touches kernel modules or reboots.** Those steps are marked 🔒 below.
- Battery: the old driver programs `CONSTANT_CHARGE_VOLTAGE=4096000` µV and `CONSTANT_CHARGE_CURRENT=3968000` µA,
  with `CHARGE_FULL_DESIGN=5000000` µAh. The new driver's default is **4.20 V** (BQ25895 actual 4.208 V) and
  4000 mA. The user must pick the voltage target before Task 4 (see Decision D1).
- Never leave the device in a state with **neither** driver installed across a reboot.
- Keep `/etc/pibrick/fan-level` (owned by `pibrick-fan`, not by either driver).

## Decisions required from the user (before Task 4)

- **D1. Battery charge voltage.** Recommended: `battery_max_voltage_uv=4200000` (standard Li-po, the
  driver's lowest supported target, about 0.1 V above today's conservative 4.096 V). Only choose 4.30/4.40 V
  if the cell's datasheet allows it. Resulting line:
  `dtoverlay=pibrick,battery_capacity=5000,battery_max_voltage_uv=4200000`
- **D2. Power-button short press.** Recommended: keep **lock screen** (current behavior) until suspend is
  verified in Task 6, then optionally switch to suspend.
- **D3. Beta kernel channel (suspend).** Recommended: defer. Do Tasks 1–5 on stable, run for a few days,
  then Task 6.

## What the old driver installed (removal inventory, verified on device 2026-12-18)

| Item | Path |
|---|---|
| systemd unit (autobuild + `pibrickbtn`; **reboots on kernel change**) | `/etc/systemd/system/pibrick.service` |
| driver tree copy | `/usr/lib/pibrick/` |
| button daemon | `/usr/local/bin/pibrickbtn` |
| build marker | `/etc/pibrick.lastbuild` |
| modules (installed into the **in-tree** paths) | `/lib/modules/$(uname -r)/kernel/drivers/gpu/drm/panel/panel-pibrick.ko`, `.../input/touchscreen/hyn_ts.ko`, `.../power/supply/bq25890_battery.ko` |
| overlay | `/boot/firmware/overlays/vc4-kms-dsi-pibrick.dtbo` |
| config.txt lines | `ignore_lcd=1`, `dtoverlay=vc4-kms-dsi-pibrick` |
| action scripts | `/etc/pibrick/{power-short,user-short,user-long}.sh`, `/etc/pibrick/actions/*` |

The new installer adds: DKMS package `pibrick-drivers/1.0.0` (`panel-pibrick`, `pibrick-charger`,
`pibrick-battery`, `pibrick-stc3115`, `pibrick-mma8451`, `hyn_ts`), `/boot/firmware/overlays/pibrick.dtbo`,
`dtoverlay=pibrick`, `/etc/modules-load.d/pibrick.conf`, `pibrick-button-service.service` +
`/usr/sbin/pibrick-button-service`, `/usr/local/bin/pibrick-{kbd,led}`, the sleep hook
`/usr/lib/systemd/system-sleep/pibrick-touchscreen`, `pibrick-touchscreen-shutdown.service`, and it
replaces the Plymouth `pix` splash (with a backup under `/var/lib/pibrick-drivers/plymouth/`).

**Compatibility, already checked:** the battery `power_supply` keeps the name `battery`; the backlight
keeps `pibrick-backlight` but **`max_brightness` goes from 1023 to 65535**; the new overlay claims RP1
`pwm0` (GPIO 12/13/19, RGB LEDs) while the fan is on `pwm1` (`1f0009c000.pwm`, `pwm-3`), so no PWM clash;
the new charger/gauges add `power_supply`, `hwmon` and `thermal_zone` nodes, **so `hwmon3`, `cooling_device0`
and `thermal_zone0` may be renumbered**. `pibrick-fan` hardcodes all three (Task 1 fixes that).

## Review Focus

1. **hwmon/thermal renumbering after the new drivers load**: `pibrick-fan status`/`set` must still hit the
   pwm-fan and CPU zone, never a battery node (Task 1 test).
2. **Brightness scale change (1023 → 65535)**: the user button must still step the brightness visibly and
   wrap around, never write 0 (a black screen) (Task 2 test).
3. **Display not coming up after the reboot in Task 4**: recovery must work without the screen, over SSH
   from the Mac (Task 3 rehearsal).
4. **`install-config` overwriting `/etc/pibrick`** on any future driver reinstall: our button scripts must
   come back with one playbook run, and `fan-level` must survive (Task 2 + Task 5 checks).
5. **Old in-tree `.ko` files shadowing the DKMS modules** (same `panel-pibrick`/`hyn_ts` names): after
   Task 4, `modinfo -n` must point under `updates/dkms` (Task 4 check).

---

### Task 1: Make `pibrick-fan` find its sysfs nodes by name, not by index

**Files:**
- Create: `dotfiles/fan/pibrick-fan-sysfs.sh` (sourced helper)
- Modify: `dotfiles/fan/pibrick-fan:21-23`, `dotfiles/fan/pibrick-fan-hold:12`
- Modify: `ansible/roles/dotfiles/tasks/fan.yml` (install the helper)
- Create: `tests/fan/test-pibrick-fan-sysfs.sh`

**Interfaces:**
- Produces: `pibrick_fan_resolve` (bash function). It reads `$PIBRICK_SYSFS` (default `/sys`) and sets
  `CD`, `ZONE` and `HWMON` to the directories whose `type`/`name` are `pwm-fan`, `cpu-thermal` and
  `pwmfan`. It exits non-zero with a message on stderr if any of them is missing.

- [ ] **Step 1: Write the failing test**

```bash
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
  check zone "$ZONE" "$T/class/thermal/thermal_zone2" ) || fail=1

# Missing fan must fail loudly, never silently pick another node.
rm -rf "$T/class/hwmon/hwmon5"
if ( PIBRICK_SYSFS="$T"; source "$LIB"; pibrick_fan_resolve ) 2>/dev/null; then
  echo "FAIL missing-fan: resolve succeeded"; fail=1
else
  echo "ok   missing-fan fails"
fi
exit $fail
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/fan/test-pibrick-fan-sysfs.sh`
Expected: FAIL (`dotfiles/fan/pibrick-fan-sysfs.sh: No such file or directory`).

- [ ] **Step 3: Write the helper**

```bash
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
```

- [ ] **Step 4: Run the test and confirm it passes**

Run: `bash tests/fan/test-pibrick-fan-sysfs.sh`
Expected: four `ok` lines, exit 0.

- [ ] **Step 5: Wire the helper into both scripts**

In `dotfiles/fan/pibrick-fan`, replace lines 21–23 (`CD=…`, `ZONE=…`, `HWMON=…`) with:

```bash
source /usr/local/lib/pibrick-fan/sysfs.sh
pibrick_fan_resolve
```

In `dotfiles/fan/pibrick-fan-hold`, replace `CD=/sys/class/thermal/cooling_device0` with the same two lines.
Change the header comment of `pibrick-fan` from `(hwmon3/pwmfan, cooling_device0)` to
`(the pwmfan hwmon + pwm-fan cooling device, found by name)`.

Add to `ansible/roles/dotfiles/tasks/fan.yml`, **before** the "Install pibrick-fan CLI" task:

```yaml
- name: Install pibrick-fan sysfs helper
  become: true
  ansible.builtin.copy:
    src: "{{ playbook_dir }}/../dotfiles/fan/pibrick-fan-sysfs.sh"
    dest: /usr/local/lib/pibrick-fan/sysfs.sh
    mode: "0644"
```

(`copy` creates `/usr/local/lib/pibrick-fan/`.)

- [ ] **Step 6: Verify on the live device (still on the old driver)**

Run: `cd ansible && ansible-playbook -i inventory.ini site.yml --limit local --check --diff`, then 🔒 ask the
user and apply for real. Then run `sudo pibrick-fan status`.
Expected: same output as before (`cur_state=… pwm=… rpm=… temp=…C`). `sudo pibrick-fan set low` followed by
`sudo pibrick-fan auto` round-trips without errors.

- [ ] **Step 7: Commit**

```bash
git add dotfiles/fan tests/fan ansible/roles/dotfiles/tasks/fan.yml
git commit -m "fix(fan): resolve fan sysfs nodes by name instead of fixed index"
```

---

### Task 2: Move button actions into this repo (Ansible-managed)

**Files:**
- Create: `dotfiles/pibrick-buttons/power-short.sh`, `user-short.sh`, `user-long.sh`
- Create: `dotfiles/pibrick-buttons/actions/lock-screen.sh`, `actions/power-menu.sh`, `actions/brightness.sh`
- Create: `ansible/roles/dotfiles/tasks/buttons.yml`; Modify: `ansible/roles/dotfiles/tasks/main.yml`
- Create: `tests/buttons/test-brightness.sh`

**Interfaces:**
- Consumes: the new driver's `pibrick-button-service`, which calls `/etc/pibrick/{power-short,power-long,user-short,user-long}.sh` as root.
- Produces: the files above, copied into `/etc/pibrick/` **without deleting anything else there**
  (`fan-level`, the driver's own `on-suspend.sh`/`on-wakeup.sh`/`actions/*`).

`on-suspend.sh` and `on-wakeup.sh` are **not** taken over: they unload/reload driver modules and must
track upstream.

- [ ] **Step 1: Write the failing brightness test**

```bash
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
exit $fail
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/buttons/test-brightness.sh`
Expected: FAIL (script missing).

- [ ] **Step 3: Write the scripts**

`dotfiles/pibrick-buttons/actions/brightness.sh`. It uses an eighth of `max_brightness` as the step, so it
works on both 1023 and 65535 and never writes 0:

```bash
#!/bin/bash
# Cycle the panel brightness up in 8 steps, wrapping to the lowest step (never 0).
dir="${PIBRICK_BACKLIGHT:-/sys/class/backlight/pibrick-backlight}"
max=$(cat "$dir/max_brightness")
cur=$(cat "$dir/brightness")
step=$(( (max + 1) / 8 ))
new=$(( cur + step ))
[ "$new" -gt "$max" ] && new=$step
echo "$new" > "$dir/brightness"
```

`dotfiles/pibrick-buttons/actions/lock-screen.sh`: copy the device's current
`/etc/pibrick/actions/lock-screen.sh` verbatim (`cp /etc/pibrick/actions/lock-screen.sh dotfiles/pibrick-buttons/actions/`).
`dotfiles/pibrick-buttons/actions/power-menu.sh`: the same, from `/etc/pibrick/actions/power-menu.sh`.

`dotfiles/pibrick-buttons/power-short.sh` (D2 default: lock):

```bash
#!/bin/bash
# Power short press: lock the screen (DMS). Switch to
# `bash /etc/pibrick/actions/suspend.sh` once suspend is verified (plan Task 6).
bash /etc/pibrick/actions/lock-screen.sh
```

`dotfiles/pibrick-buttons/user-short.sh`:

```bash
#!/bin/bash
# User short press: cycle brightness.
bash /etc/pibrick/actions/brightness.sh
```

`dotfiles/pibrick-buttons/user-long.sh`:

```bash
#!/bin/bash
# User long press: toggle the panel on/off (display-on-off.sh ships with the driver).
bash /etc/pibrick/actions/display-on-off.sh
```

- [ ] **Step 4: Run the test and confirm it passes**

Run: `bash tests/buttons/test-brightness.sh`
Expected: four `ok` lines.

- [ ] **Step 5: Add the Ansible task**

`ansible/roles/dotfiles/tasks/buttons.yml`:

```yaml
---
# Our overrides on top of the driver's /etc/pibrick. Copies files only: never
# deletes what the driver (on-suspend.sh, on-wakeup.sh, actions/*) or
# pibrick-fan (fan-level) put there.
- name: Install piBrick button action overrides
  become: true
  ansible.builtin.copy:
    src: "{{ playbook_dir }}/../dotfiles/pibrick-buttons/"
    dest: /etc/pibrick/
    mode: "0755"
    directory_mode: "0755"
```

Append to `ansible/roles/dotfiles/tasks/main.yml`, after the fan entry:

```yaml
- name: Apply piBrick button action overrides
  ansible.builtin.include_tasks: buttons.yml
```

- [ ] **Step 6: Dry-run only (do not apply yet: the old `pibrickbtn` still runs)**

Run: `cd ansible && ansible-playbook -i inventory.ini site.yml --limit local --check --diff`
Expected: the diff shows only `/etc/pibrick/{power-short,user-short,user-long}.sh` and `actions/brightness.sh`
changing; `lock-screen.sh`/`power-menu.sh` unchanged.

- [ ] **Step 7: Commit**

```bash
git add dotfiles/pibrick-buttons tests/buttons ansible/roles/dotfiles/tasks
git commit -m "feat(buttons): track piBrick button actions in the repo"
```

---

### Task 3: Pre-flight backup and recovery rehearsal (read-only plus copies)

**Files:** none in the repo. Backups go to `~/pibrick-migration-backup/` on the device and are pulled to the Mac.

- [ ] **Step 1: Snapshot the current state**

```bash
B=~/pibrick-migration-backup; mkdir -p $B
sudo cp /boot/firmware/config.txt $B/config.txt
sudo cp /boot/firmware/overlays/vc4-kms-dsi-pibrick.dtbo $B/
sudo tar czf $B/old-driver.tgz /usr/lib/pibrick /usr/local/bin/pibrickbtn /etc/pibrick \
  /etc/systemd/system/pibrick.service /etc/pibrick.lastbuild \
  /lib/modules/$(uname -r)/kernel/drivers/gpu/drm/panel/panel-pibrick.ko \
  /lib/modules/$(uname -r)/kernel/drivers/input/touchscreen/hyn_ts.ko \
  /lib/modules/$(uname -r)/kernel/drivers/power/supply/bq25890_battery.ko
cat /sys/class/power_supply/battery/uevent > $B/battery-uevent.before
for h in /sys/class/hwmon/*; do echo "$h $(cat $h/name)"; done > $B/hwmon.before
for t in /sys/class/thermal/*/type; do echo "$t $(cat $t)"; done > $B/thermal.before
lsmod > $B/lsmod.before
sudo pibrick-fan status > $B/fan.before
```

- [ ] **Step 2: Copy the backup off the device**

From the Mac: `scp -r mbatistela@192.168.1.99:pibrick-migration-backup ~/pibrick-migration-backup`

- [ ] **Step 3: Rehearse the recovery path**

Confirm from the Mac that `ssh mbatistela@192.168.1.99 'sudo true && echo ok'` works **without a
password**. That is the lifeline if the panel stays dark after Task 4. Write down the rollback, which needs
only SSH:

```bash
sudo cp ~/pibrick-migration-backup/config.txt /boot/firmware/config.txt
sudo cp ~/pibrick-migration-backup/vc4-kms-dsi-pibrick.dtbo /boot/firmware/overlays/
sudo bash ~/pi_brick/pibrick-drivers/scripts/uninstall.sh   # if the new install got that far
sudo tar xzf ~/pibrick-migration-backup/old-driver.tgz -C /
sudo depmod -a && sudo systemctl daemon-reload && sudo systemctl enable pibrick.service
sudo reboot
```

Last resort, without SSH: edit `config.txt` on the boot partition from another machine (eMMC via
`rpiboot`, per the piBrick wiki), or use the UART console on the bottom USB-C.

---

### Task 4: 🔒 Swap the drivers (ask the user first; requires D1)

- [ ] **Step 1: Stage the new driver at the pinned commit**

```bash
git clone https://github.com/amarullz/pibrick-drivers ~/pi_brick/pibrick-drivers
git -C ~/pi_brick/pibrick-drivers checkout dddeca39f3c6eee11fc764b0202e19b5cf54c63f
```

- [ ] **Step 2: 🔒 Remove the old driver (no reboot in between)**

```bash
sudo systemctl disable --now pibrick.service
sudo rm -f /etc/systemd/system/pibrick.service /usr/local/bin/pibrickbtn /etc/pibrick.lastbuild
sudo rm -rf /usr/lib/pibrick
K=/lib/modules/$(uname -r)/kernel/drivers
sudo rm -f $K/gpu/drm/panel/panel-pibrick.ko $K/input/touchscreen/hyn_ts.ko $K/power/supply/bq25890_battery.ko
sudo rm -f /boot/firmware/overlays/vc4-kms-dsi-pibrick.dtbo
sudo sed -i '/^dtoverlay=vc4-kms-dsi-pibrick$/d' /boot/firmware/config.txt
sudo systemctl daemon-reload && sudo depmod -a
```

Keep `ignore_lcd=1`: it stops the firmware probing the official DSI panel and doesn't conflict with the
new overlay.

- [ ] **Step 3: 🔒 Run the new installer**

```bash
cd ~/pi_brick/pibrick-drivers/scripts && sudo bash ./install.sh
```

Expected: `show_status` lists all six modules as `installed`, plus `/boot/firmware/overlays/pibrick.dtbo`,
`pibrick-button-service: installed, running` and `pibrick-kbd: installed`.

- [ ] **Step 4: 🔒 Apply D1 to the overlay line**

```bash
sudo sed -i 's/^dtoverlay=pibrick$/dtoverlay=pibrick,battery_capacity=5000,battery_max_voltage_uv=4200000/' /boot/firmware/config.txt
grep -n 'pibrick' /boot/firmware/config.txt
```

Expected: exactly one `dtoverlay=pibrick,...` line, no `vc4-kms-dsi-pibrick`.

- [ ] **Step 5: 🔒 Reboot and verify**

`sudo reboot`, then check over SSH:

```bash
dkms status                                  # pibrick-drivers/1.0.0 ... installed
modinfo -n panel-pibrick hyn_ts              # both under .../updates/dkms/
lsmod | grep -E 'panel_pibrick|hyn_ts|pibrick_(charger|battery|stc3115|mma8451)'
cat /sys/class/power_supply/battery/uevent   # CONSTANT_CHARGE_VOLTAGE ≈ 4208000, capacity is sane
cat /sys/class/backlight/pibrick-backlight/max_brightness   # 65535
systemctl is-active pibrick-button-service   # active
sudo pibrick-fan status                      # works, temp plausible
ls /sys/class/leds | grep usr-               # usr-red/green/blue
```

Then by hand on the device: the screen shows the niri/DMS desktop, touch works, keyboard and trackpad
work, and the DMS battery widget shows a percentage. If the display or touch fails, use the Task 3
rollback.

---

### Task 5: Reapply our config and update the docs

**Files:**
- Modify: `docs/agents/scope-and-safety.md` (kernel-driver ownership → amarullz/pibrick-drivers)
- Modify: `README.md` (Kernel driver section)
- Modify: `docs/hardware/overview.md` (driver/module names, battery gauges, RGB LEDs, accelerometer)
- Create: `docs/hardware/pibrick-drivers.md` (repo-structure reference for the new driver, in the style of
  `pibrick-driver.md`); add a header to `docs/hardware/pibrick-driver.md` marking it **historical
  (replaced 2026-12-18)**. Keep that file: it documents the custom double-press work.
- Modify: `scripts/sync-reference-repos.sh` (add `[pibrick-drivers]="https://github.com/amarullz/pibrick-drivers.git"`;
  keep the lshaf entry for history).

- [ ] **Step 1: 🔒 Apply the playbook (ask the user)**

`cd ansible && ansible-playbook -i inventory.ini site.yml --limit local --check --diff`, then the real run.
Expected: `/etc/pibrick/{power-short,user-short,user-long}.sh` and `actions/brightness.sh` are replaced;
`fan-level`, `on-suspend.sh` and `on-wakeup.sh` are untouched.

- [ ] **Step 2: Test the buttons by hand**

Power short press → DMS lock screen. User short press → brightness steps up visibly and wraps to dim.
User long press → panel off, again → on. Check `journalctl -u pibrick-button-service -n 30` for errors.

- [ ] **Step 3: Update the docs listed above and commit**

```bash
git add docs README.md scripts/sync-reference-repos.sh
git commit -m "docs: switch kernel driver ownership to amarullz/pibrick-drivers"
```

---

### Task 6 (optional, later): 🔒 Suspend-to-RAM via the beta channel (requires D3)

- [ ] **Step 1:** 🔒 `sudo raspi-config nonint do_beta_mode B1 && sudo apt update && sudo apt full-upgrade`.
  This is the same command pibrick-os runs. Note the new kernel version.
- [ ] **Step 2:** Confirm DKMS rebuilt for the new kernel: `dkms status` shows `installed` for the new
  `uname -r` **before** rebooting. If it didn't, run `sudo dkms autoinstall -k <new>`.
- [ ] **Step 3:** 🔒 Reboot. `grep -w mem /sys/power/state` should print `mem`.
- [ ] **Step 4:** `sudo systemctl suspend`, then wake with the power button. Check the display, touch,
  keyboard, battery reading and Wi-Fi. Repeat 5 times, then once more with a long suspend (over 30 min).
- [ ] **Step 5:** If all of that is stable, switch `dotfiles/pibrick-buttons/power-short.sh` to
  `bash /etc/pibrick/actions/suspend.sh`, apply the playbook and commit.
