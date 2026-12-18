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
low-power mode, display off and keyboard off. User long → display toggle with an LED blink. This device
keeps lock-screen on power short until suspend is verified (plan Task 6).

## Suspend

Upstream supports suspend-to-RAM: the sleep hook unloads touch and the power drivers and disables the
keyboard over USB `authorized` on suspend, then restores them on wake. It needs the Raspberry Pi **beta**
kernel/firmware channel (`raspi-config nonint do_beta_mode B1`, the same thing pibrick-os does). Not enabled
on this device yet: on the stable kernel `/sys/power/state` is empty.
