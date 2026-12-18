# pibrick-drivers — repo reference

[amarullz/pibrick-drivers](https://github.com/amarullz/pibrick-drivers): the hardware maker's kernel
drivers and userspace services for the piBrick Pocket-CM5. **In use on this device since 2026-12-18**,
pinned at commit `dddeca3`, and cloned at `~/pi_brick/pibrick-drivers`. It replaced
[lshaf/pibrick-driver](https://github.com/lshaf/pibrick-driver); see [`pibrick-driver.md`](pibrick-driver.md)
for that one, which is now historical. The migration plan and its findings are in
[`../superpowers/plans/2026-12-18-migrate-to-amarullz-drivers.md`](../superpowers/plans/2026-12-18-migrate-to-amarullz-drivers.md).
The same driver is what [amarullz/pibrick-os](https://github.com/amarullz/pibrick-os) bakes into its images.

## Install flow

`cd scripts && sudo bash ./install.sh` (and `uninstall.sh` to undo it). The installer:

- apt-installs `dkms`, `build-essential`, `device-tree-compiler` and the matching `linux-headers`;
- registers DKMS package **`pibrick-drivers/1.0.0`**. Modules land in `/lib/modules/$(uname -r)/updates/dkms/`
  and **rebuild automatically on kernel upgrades**: no per-boot build script, no auto-reboot;
- builds `dts/pibrick.dts` → `/boot/firmware/overlays/pibrick.dtbo`, appends `dtoverlay=pibrick` to `config.txt`
  (only if a bare `dtoverlay=pibrick` line isn't already there);
- writes `/etc/modules-load.d/pibrick.conf` (all six modules);
- installs `pibrick-button-service` (`/usr/sbin/`, systemd unit `pibrick-button-service.service`) and
  **overwrites `/etc/pibrick/`** with its default action scripts (`cp -a`, so they come out owned by
  whoever owns the checkout, not root);
- installs `/usr/local/bin/pibrick-kbd` and `pibrick-led` (keyboard and RGB LED helpers);
- installs the sleep hook `/usr/lib/systemd/system-sleep/pibrick-touchscreen` (runs
  `/etc/pibrick/on-suspend.sh` / `on-wakeup.sh`) and `pibrick-touchscreen-shutdown.service`;
- replaces the Plymouth `pix` splash, backing up the original under `/var/lib/pibrick-drivers/plymouth/`.

Its final status block reports `pibrick-button-service: not installed` even when the service is running:
it greps `systemctl list-unit-files` in a way that misses it. Check with `systemctl status` instead.

**After any reinstall, reapply this repo's overrides** (the installer clobbers them): run the playbook, or
at minimum the `buttons.yml` and `pibrick-drivers.yml` tasks of the `dotfiles` role.

## Modules

| Module | Hardware | On this board |
|---|---|---|
| `panel-pibrick` | AMOLED over DSI1, backlight `pibrick-backlight` (**0–65535**) | ✅ |
| `hyn_ts` | Hynitron CST66xx touch, I2C0 `0x5a` (also `edt_ft5x06` for the 5.48" panel) | ✅ |
| `pibrick-charger` | TI BQ25895 charger, I2C1 `0x6a`. Owns the unified `battery` power supply | ✅ |
| `pibrick-battery` | MAX17048 fuel gauge, I2C1 `0x36` | ❌ not populated, disabled (below) |
| `pibrick-stc3115` | STC3115 fuel gauge, I2C1 `0x70` | ❌ not populated, disabled (below) |
| `pibrick-mma8451` | MMA8451 accelerometer, I2C1 `0x1c` | ✅ (WHO_AM_I `0x1a`) |

The overlay also adds `pwm-leds` on RP1 `pwm0` (GPIO 12/13/19): `/sys/class/leds/usr-{red,green,blue}`.
The CPU fan is on a different PWM block (`1f0009c000.pwm`), so the two don't clash.

## Local adjustments this device needs

- **No fuel gauge.** `pibrick-battery` registers itself as the battery provider without checking that the
  chip answers, so every `capacity`/`voltage_now` read failed with `EREMOTEIO` and UPower/DMS showed 0%.
  `dotfiles/pibrick-drivers/pibrick-no-gauge.conf` → `/etc/modprobe.d/` sets `install pibrick_battery /bin/true`
  (and the same for `pibrick_stc3115`). It uses `install … /bin/true` rather than `blacklist`, because
  `modules-load.d` and `on-wakeup.sh` load these by name and ignore blacklists. With no provider,
  `pibrick-charger` falls back to its own BQ25895 voltage-based estimate.
- **Battery: plain `dtoverlay=pibrick`, no parameters.** The overlay's defaults already match this cell:
  5000 mAh and 4.20 V regulation (the BQ25895 programs 4.192 V; the old driver charged to 4.096 V). Keep the
  line bare: upstream `install.sh`/`uninstall.sh` only match `^dtoverlay=pibrick( |$)`. A line with
  `,param=…` gets duplicated on reinstall and orphaned on uninstall. If you ever need parameters
  (`battery_max_voltage_uv` accepts 4.2/4.3/4.4 V; stay within the cell's datasheet), fix that line by hand
  around any reinstall.
- **Fan.** The CM5 base DTBs ship `cooling_fan` disabled, and the firmware only enables it when it detects
  a fan at boot. After the migration that detection stopped happening, so `config.txt` now forces it, on
  the base DT:
  ```ini
  dtoverlay=
  dtparam=cooling_fan=on
  dtparam=fan_temp0_speed=100
  ```
  The empty `dtoverlay=` matters: a `dtparam` binds to the last `dtoverlay` above it. That would be
  `[pi5]`'s `nospi10`, since the CM5 matches `[pi5]`. `fan_temp0_speed` raises the level-1 duty from the default
  75/255, which **stalls this fan** (it kicks to ~120 rpm and stops, over and over), to 100. Measured from rest:
  75 stalls, 90 barely starts, 100 holds about 1640 rpm, 110 about 2360 rpm. Levels 2–4 keep their defaults
  (125/175/250).
- **Button actions.** This repo owns `/etc/pibrick/{power-short,user-short,user-long}.sh` and
  `actions/{brightness,lock-screen,power-menu}.sh` (`dotfiles/pibrick-buttons/`, `buttons.yml`, which also forces
  root ownership). `on-suspend.sh`/`on-wakeup.sh` and the other `actions/*` stay upstream's.

## Button service

`app/pibrick-button-service/pibrick-button-service.c` reads two separate GPIO lines through the GPIO v2
character-device API (no `gpiomon` polling): **power = `gpiochip10` line 20, user = `gpiochip0` line 23**.
A press shorter than 700 ms runs `*-short.sh` on release. Holding for 700 ms or more runs `*-long.sh`
immediately. There is no double-press. It runs as root, so action scripts that talk to the desktop drop
to the user with `runuser` (see `actions/lock-screen.sh`).

Upstream defaults, for reference: power short → suspend if `/sys/power/state` has `mem`, otherwise
low-power mode, display off and keyboard off. User long → display toggle with an LED blink.

This device: **power short → lock the screen (DMS), then suspend** (`dotfiles/pibrick-buttons/power-short.sh`,
tested by `tests/buttons/test-power-short.sh`). It only locks when there is no `mem` sleep state, or when the
system resumed less than 3 s ago (read from the journal's monotonic `Operation 'suspend' finished`), so the
press that woke it can't put it straight back to sleep. In practice the service doesn't seem to see the wake
press at all, so this is just a safeguard.

## Suspend

**Working since 2026-12-18** (Raspberry Pi suspend-to-RAM preview). It took three things:

1. **Beta kernel.** The stable 6.18.34 kernel has `CONFIG_SUSPEND` unset. The beta channel's 6.18.67 has it.
   Only the kernel, headers, `raspi-firmware` and `rpi-eeprom` were upgraded, not a `full-upgrade`. Enable the
   channel with `raspi-config nonint do_beta_mode B1`, which also points the EEPROM channel at `latest`.
2. **Bootloader ≥ 2026-12-02, fully rewritten.** An A/B update (the default on the 2712) installs the new
   version but leaves `/proc/device-tree/chosen/bootloader/suspend-to-ram` at `0`, and the kernel then lists
   no sleep states. Raspberry Pi's official route is the Imager "bootloader recovery" SD card. On this
   SD-booting CM5 Lite, staging the classic recovery update on the boot partition worked too, with no
   spare card:
   ```sh
   sudo RPI_EEPROM_IMMEDIATE_UPDATE=0 AB_EEPROM=0      rpi-eeprom-update -f /usr/lib/firmware/raspberrypi/bootloader-2712/latest/pieeprom-2026-12-02.bin
   sudo reboot   # ROM runs recovery.bin, rewrites the whole EEPROM; keeps the current EEPROM config
   ```
3. **Check:** `od -An -tx1 /proc/device-tree/chosen/bootloader/suspend-to-ram` → `00 00 00 01`,
   `cat /sys/power/state` → `mem`, `cat /sys/power/mem_sleep` → `[deep]`.

The driver's sleep hook (`/usr/lib/systemd/system-sleep/pibrick-touchscreen` → `/etc/pibrick/on-suspend.sh`
and `on-wakeup.sh`) unloads touch and the charger, turns the keyboard off over USB `authorized`, and dims the LEDs, then
restores them on wake. Wake sources: the power button (the CM5's own PWR_BUT, AON GPIO 20) and the RTC
(`echo +20 | sudo tee /sys/class/rtc/rtc0/wakealarm` before `systemctl suspend`, handy for unattended tests).

**DMS crash on resume (fixed locally).** DMS v1.5.0+git4238 rebuilt its bar surfaces on every resume, and that
segfaulted quickshell (exit 139). With the session locked before suspend, the crash took the lock client down
with it, and niri showed its solid-red "dead lock" screen. The local patch
`dms-patches/files/quickshell/ShellCore.qml` skips that recovery when the screen and surfaces are intact (the
DSI panel never disconnects). Upstream fixed it the same way in `6e8c49037` ("shell: stop rebuilding surfaces on
resume"), but only on top of its dux-qt-runtime rewrite, so the patch can go once DMS is updated past that
commit. Both the upstream driver and Raspberry Pi still call suspend a preview.
