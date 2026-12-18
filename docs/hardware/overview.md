# piBrick Pocket-CM5 — hardware overview

This device is the [amarullz/piBrick](https://github.com/amarullz/piBrick) **Pocket-CM5**: a
smartphone-sized handheld PC built around a **Raspberry Pi Compute Module 5**. This doc summarizes how
its interactable hardware works and which driver owns each piece — findings from directly inspecting
the running device (kernel driver source, device tree, live `/proc/bus/input/devices`) rather than from
the upstream docs alone.

## Specs (from the upstream README)

- Core: Raspberry Pi CM5
- Display: 3.92" AMOLED multitouch, MIPI/DSI, 1080×1240 @ 90Hz, 16M colors, 450 nits
- HID: BBQ20 QWERTY keyboard w/ integrated trackpad, side rotary encoder(s) with push switch, 5 side
  user buttons
- Battery: 5000 mAh LiPo
- Audio: internal speaker + amp, mic (via the BBQ20 keyboard), 3.5mm jack
- Accelerometer, front MIPI/CSI camera, M.2 NVMe (2230/2242, PCIe 2/3 x1 — electrical detail in
  [`schematics/README.md`](schematics/README.md)), internal eMMC/microSD

## Where the driver code lives

Three separate upstream repos, each owning a different layer:

| Repo | Owns | Repo-structure reference |
|---|---|---|
| [amarullz/piBrick](https://github.com/amarullz/piBrick) | Hardware design: PCB/schematic links, 3D case files, product docs | [`piBrick-hw-repo.md`](piBrick-hw-repo.md) |
| [amarullz/pibrick-drivers](https://github.com/amarullz/pibrick-drivers) | Linux kernel drivers (DKMS): display panel, touchscreen, charger, accelerometer, RGB LEDs, plus the side-button service. **In use since 2026-12-18** | [`pibrick-drivers.md`](pibrick-drivers.md) |
| [lshaf/pibrick-driver](https://github.com/lshaf/pibrick-driver) | The previous driver tree (historical: removed from the device 2026-12-18). Several subsections below still describe its sources where noted | [`pibrick-driver.md`](pibrick-driver.md) |
| [amarullz/pibrick_pocketcm5_keyboard](https://github.com/amarullz/pibrick_pocketcm5_keyboard) | QMK/Vial firmware for the BBQ20 keyboard module (keys, trackpad, scroll wheel) | — (see the "Keyboard module" section below) |

On the device itself, both are checked out under `~/pi_brick/` (`piBrick/`, `pibrick-drivers/`,
`pibrick_pocketcm5_keyboard/`; the old `pibrick-driver/` checkout is still there, no longer installed). This repo (`piBrick` admin repo) does **not** vendor or reimplement
their install steps — see "Relationship to this repo" below.

## Display — Visionox VTDR6110 AMOLED over DSI1

> File names in this section and the touchscreen one refer to the old `lshaf/pibrick-driver` tree. The
> current driver's equivalents are `panel/panel-pibrick.c`, `touch/hyn_ts/` and `dts/pibrick.dts` (see
> [`pibrick-drivers.md`](pibrick-drivers.md)).

- `panel-pibrick-used.c` implements a standard Linux `drm_panel` driver for a **Visionox VTDR6110**
  AMOLED panel (function names are literally `visionox_vtdr6110_*`), wired to the CM5's DSI1 MIPI port.
  The device tree overlay (`dts/vc4-kms-dsi-pibrick.dts`) binds it: `target = <&dsi1>`, compatible
  `pibrick,amoled`.
- Reset/TE GPIOs declared in the dts are dummy/unused — panel power sequencing happens over the DSI
  command bus itself (`.prepare`/`.unprepare` in the drm_panel ops), not discrete GPIO toggling.
- Backlight is a standard Linux `backlight_device` named `pibrick-backlight`
  (`/sys/class/backlight/pibrick-backlight/brightness`, **0–65535** with the current driver; it was 0–1023 under the old one).
- A custom (non-standard) sysfs attribute, `pibrick_display_enable`, fully powers the panel on/off via
  `drm_panel_enable`/`drm_panel_disable` — found by `find /sys -name pibrick_display_enable`.

## Touchscreen — Hynitron CST66xx over I2C0

- Device tree fragment@2 instantiates `hynitron@5A`, `compatible = "hyn,66xx"`, at I2C address `0x5A`
  on `i2c0`. Interrupt-driven: `irq-gpio = GPIO4`, `reset-gpio = GPIO17`.
- `display-coords = <0 0 1080 1240>` matches the panel resolution exactly; `pos-swap = <1>` corrects for
  how the digitizer is physically rotated relative to the panel.
- Linked to the panel node (`panel = <&pibrick>`) so touch reporting can sync with DRM power state.
- Driver source: `hyn_driver_release_qm/` (multi-chip Hynitron family driver, `hyn_cst66xx.c` etc.).
- Note: `fts/ft5x06.c` (FocalTech) also exists in the repo but isn't referenced by any dts fragment —
  appears to be a leftover from an earlier panel revision, not what's actually in use.

## Battery charger — TI BQ25895 over I2C1 (no fuel gauge on this board)

- `pibrick-charger` drives the BQ25895 at `0x6a` on `i2c1` and owns the unified `battery` power supply
  (plus `bq25890-charger-0`). Charge target is the overlay's default: 4.20 V (programmed as 4.192 V)
  and 4 A. The old driver charged to 4.096 V.
- The overlay also declares MAX17048 (`0x36`) and STC3115 (`0x70`) fuel gauges, but **neither is fitted
  on this board**. Their modules are disabled through `/etc/modprobe.d/pibrick-no-gauge.conf`, so the
  percentage is the charger's voltage-based estimate. See [`pibrick-drivers.md`](pibrick-drivers.md).
- Also on `i2c1`: an MMA8451 accelerometer at `0x1c` (`pibrick-mma8451`).

## CPU fan — standard in-tree `pwm-fan`, entirely kernel-managed

Unlike the other subsystems above, the fan needs **no piBrick driver code at all** (only
`dtparam=cooling_fan=on` in `config.txt`, since the CM5 DTBs ship the node disabled, plus
`dtparam=fan_temp0_speed=100`, because the default level-1 duty of 75 stalls this fan) — it's the
mainline Linux `pwm_fan.ko` hwmon driver plus the generic thermal framework, both already built into
the stock kernel. Full investigation notes, the manual-override tool, and the safety gotcha below are
in [`docs/setup/fan-control.md`](../setup/fan-control.md); this section is just the hardware facts.

- **`hwmonN` named `pwmfan`** (index varies between boots and drivers: it was `hwmon3`, became `hwmon4`
  after the 2026-12-18 driver swap; `pibrick-fan` finds it by name), driven by `pwmchip0`: `pwm1` (0–255 duty), `pwm1_enable`, `fan1_input`
  (tachometer RPM). Bound as **`cooling_device0`** (`type: pwm-fan`) to **`thermal_zone0`**
  (`cpu-thermal`) via the device tree's `cooling_fan` node (`compatible = "pwm-fan"`) — this binding
  isn't set through `config.txt` `dtparam=`/`dtoverlay=` lines, it's baked into the base overlay/dtb.
- **Cooling curve** (from the `cooling_fan` node's `cooling-levels`): 5 states (0–4) → PWM duty
  `0 / 100 / 125 / 175 / 250` (of 255; level 1 raised from the default 75 by `fan_temp0_speed=100`, since 75 stalls this fan), mapped to `thermal_zone0`'s 4 **active** trip points at
  `50 / 60 / 67.5 / 75 °C`, each with `5 °C` hysteresis, plus a `110 °C` **critical** trip that triggers
  an independent system shutdown — evaluated directly by the thermal core, not through the cooling
  device/governor path, so it still fires even while the fan is manually pinned.
- Governed by the thermal framework's `step_wise` governor (the only one compiled in —
  `thermal_zone0/available_policies` lists just `step_wise`, no `user_space` governor available).
- **Two sysfs surfaces control the same hardware, and they are not equivalent**: `hwmon3/pwm1` is a raw
  duty register that the driver's own background loop continuously smooths back toward whatever
  `cooling_device0/cur_state` says (within about a second) — writing it directly is not a reliable
  override. `cooling_device0/cur_state` (0–4) is what the governor and driver actually treat as the
  source of truth, and is what genuinely holds when written externally.
- **Confirmed quirk**: `cur_state` on this zone only ever steps *upward* in response to a genuine
  hardware trip-crossing interrupt — a plain sysfs write (even rewriting a trip point to force
  re-evaluation) does not make the governor re-sync upward. Downward correction is comparatively lazy
  and happens without a fresh crossing. Practical effect: if `cur_state` is ever written externally to
  something lower than the current temperature warrants, it can stay there indefinitely — confirmed by
  forcing `cur_state=0` at 58–60 °C (above the 50 °C trip) and watching it sit there for 10+ seconds
  with zero self-correction.
- **`thermal_zone0/mode`** (`enabled`/`disabled`) looks like an auto/manual switch but isn't a safe one
  on this hardware: disabling it and re-enabling it left the zone's governor permanently unreactive to
  temperature changes until a full reboot — don't use it for manual fan control.
- For manual control, use the `pibrick-fan` CLI (installed by this repo's `dotfiles`/`fan` role — see
  `docs/setup/fan-control.md`), not raw sysfs writes.

## Carrier-board buttons (power + 1 user button) — userspace polling, not a kernel driver

> **Historical (old driver).** Since 2026-12-18 the buttons are handled by upstream's
> `pibrick-button-service`: separate lines (power `gpiochip10`/20, user `gpiochip0`/23), short/long at
> 700 ms, no double-press. Actions: power short → lock screen + suspend, user short → brightness (an eighth of the
> range per step), user long → display toggle. See [`pibrick-drivers.md`](pibrick-drivers.md#button-service).
> The rest of this section describes the old `pibrickbtn` and is kept for its hardware lessons (the noisy
> power contacts, the PMIC forced shutdown).

Note: this is a **different physical pair** from the keyboard module's own 5 "User Buttons" + rotary
encoder covered below — these two are wired directly to the CM5 carrier board itself.

`button/pibrickbtn.c`, run by `pibrick.service` (`ExecStart=/usr/local/bin/pibrickbtn`):

- Both the power button and the user button share **one GPIO line**, `gpiochip0` pin 23 — polled via
  `gpiomon --edges=falling`.
- To disambiguate which button was pressed, it reads a second GPIO at press time, `gpiochip10` pin 20
  (`gpiosel_btn()`); that line's level selects power-vs-user.
- **Power button** — deliberately **not** timing-disambiguated: any press (regardless of duration)
  triggers `actions/lock-screen.sh` (`dms ipc call lock lock`). Calls `dms` via `runuser -u mbatistela --
  env XDG_RUNTIME_DIR=/run/user/1000 dms ipc call ...`, since `pibrickbtn` runs as root (refuses to run
  `dms` as root directly) and needs the desktop user's session to reach DMS's IPC socket — same pattern
  `actions/keyboard-toggle.sh` already used for D-Bus.
  - **Short/long/double disambiguation was attempted and abandoned** (see `docs/hardware/pibrick-driver.md`
    for the full investigation): this button's physical contacts are noisy enough that a fixed-timeout
    classification scheme proved unreliable in practice — direct GPIO event tracing showed genuine
    presses misclassified in multiple different ways (short read as long, double undetected even at
    900ms windows, and debounce filtering making it worse, not better). Kept simple and robust instead.
  - **Confirmed hardware fact, learned the hard way**: holding the power button too long triggers an
    independent PMIC-level (likely bq25890) forced shutdown that bypasses this Linux software entirely
    — the device powered off mid-testing. That abrupt power loss also corrupted the compiled
    `pibrickbtn` binary once (truncated to 0 bytes, `Exec format error` on next boot) — see the
    recovery steps in `docs/hardware/pibrick-driver.md` if this happens again.
- **User button**, disambiguated by timing windows (`wait_release` 700ms, `wait_second_press` 350ms):
  - short press → `actions/brightness.sh` (steps backlight ±64/1023, wraps)
  - long press (never released in time) → `actions/display-on-off.sh` (toggles `pibrick_display_enable`)
  - double press → `actions/keyboard-toggle.sh` (toggles the **squeekboard** on-screen keyboard over
    D-Bus — a software keyboard, unrelated to the physical BBQ20 one. **Currently a no-op**: squeekboard's
    autostart is disabled on this device, see `docs/setup/niri-dms-setup.md`, so its D-Bus name doesn't exist
    and this action silently does nothing)
- At startup it does `rmmod gpio_keys; rmmod hyn_ts; modprobe hyn_ts` — unloading the generic kernel
  `gpio_keys` driver so it doesn't race with the userspace poller for the same GPIO lines.
- Live customizable copies of the action scripts run from `/etc/pibrick/` (installed there by
  `pibrick-driver`'s `install.sh`); the versions under `button/etc/pibrick/` in the driver repo are the
  source templates.

## Keyboard module — RP2040 running QMK/Vial, all one USB-HID device, no Pi-side driver

The BBQ20 keyboard module (key matrix, trackpad, 5 user buttons, rotary encoder + push switch, RGB
indicators, backlight) is its own standalone computer: a **Raspberry Pi RP2040**, running
[amarullz/pibrick_pocketcm5_keyboard](https://github.com/amarullz/pibrick_pocketcm5_keyboard), a
QMK/[Vial](https://vial.rocks) firmware. It needs **zero kernel driver on the Pi CM5 side** — the RP2040
turns all physical input into standard USB-HID reports, and the Pi's generic in-kernel `usbhid` module
just picks it up. Confirmed live via `/proc/bus/input/devices`, which shows it enumerating as **4
separate HID interfaces**, all tagged `Uniq=vial:f64c2b3c` (the Vial firmware's serial):

| Interface | Handler | Purpose |
|---|---|---|
| `piBrick PocketCM5 Keyboard` | `event5` | regular key matrix |
| `piBrick PocketCM5 Keyboard Mouse` | `event6` | trackpad (`REL_X`/`REL_Y`) **and** the rotary encoder acting as a scroll wheel (`REL_HWHEEL`/`REL_WHEEL`/hi-res variants) — same interface, composited by the firmware |
| `piBrick PocketCM5 Keyboard System Control` | `event7` | HID "System Control" usage page (power/sleep/wake keys) |
| `piBrick PocketCM5 Keyboard Consumer Control` | `event8` | HID "Consumer Control" usage page (media keys) |

Because it's standard HID, it works out of the box under X11, labwc, or niri/Wayland — no udev rules or
custom driver needed for normal use. The one udev rule that *does* exist
(`/etc/udev/rules.d/99-vial.rules`, installed by the old `pibrick-driver`'s `install.sh`; **not present on
the device as of 2026-12-18**, and the current driver doesn't install it) only relaxes
`/dev/hidraw*` permissions for the logged-in user, so Vial's browser-based WebHID configurator can remap
keys without running as root.

### RP2040 GPIO pinout (from the firmware's `keyboard.json` / README)

| Function | GPIO |
|---|---|
| Key matrix columns | GP8, GP9, GP10, GP11, GP12, GP13 |
| Key matrix rows | GP1–GP7 (`COL2ROW` diode direction) |
| User Button 1 (left top) | GP24 |
| User Button 2 (left bottom) | GP17 |
| User Button 3 (right top) | GP0 |
| User Button 4 (right bottom) | GP15 |
| User Button 5 (rotary push switch) | GP20 |
| BBQ20 End/Hangup button | GP14 |
| Rotary encoder A / B | GP19 / GP21 (`resolution: 2`, i.e. 2 pulses per detent) |
| Keyboard backlight | GP25 (8 levels) |
| Panel/arrow-mode backlight indicator | GP29 |
| RGB indicator (R/G/B) | GP26 / GP27 / GP28 |
| Trackpad reset | GP16 |
| Trackpad motion (interrupt) | GP22 |
| Trackpad I2C (SCL/SDA) | GP23 / GP18 |

`rules.mk` enables `POINTING_DEVICE_ENABLE = yes` with `POINTING_DEVICE_DRIVER = custom` — a
custom QMK pointing-device driver for the BBQ20's I2C trackpad — plus `OLED_ENABLE`/`HAL_USE_I2C` on
the same I2C bus.

### Default keymap behavior (`keymaps/default/`)

Four layers, switched with a `SYM` key (single-shot: tap for one character then auto-return to Layer 0,
or hold to stay):

- **Layer 0** (default): letters. `LGui`/Super lives on the top panel. Modifiers (`ALT`/`CTRL`/`SHIFT`)
  use One-Shot-Mod (`OSM`) — tap once then press another key, or hold simultaneously. The trackpad's
  **Green/Call** button drag-scrolls, **Red/Hangup** right-clicks. The **Back** key is a tap-dance:
  tap → `ESC`, tap-and-hold → toggles the trackpad between mouse mode (static indicator) and arrow-key
  mode (blinking indicator, trackpad click becomes `ENTER`).
- **Layer 1**: symbols/numbers printed on the keycaps. `SYM` again → Layer 2, `Right Shift` → Layer 3.
- **Layer 2**: extended characters. Reachable directly from Layer 0 by double-tapping `SYM`.
- **Layer 3**: function/navigation keys. Reachable directly from Layer 0 via `SYM` then `Right Shift`.
- The rotary encoder changes keyboard backlight brightness when double-tap-and-held on `SYM`.

Fully remappable via [vial.rocks](https://vial.rocks) (talks to the `hidraw` device over WebHID); a
factory-default `.vil` keymap file ships in the firmware repo's `docs/` to restore from if a remap goes
wrong.

### Flashing (only needed to update/reflash the firmware itself)

Power off → hold **User Button 1** → plug the bottom USB-C port into a PC → device enumerates as a
`RPI-RP2` mass-storage drive (RP2040's native UF2 bootloader) → drag the built `.uf2` onto it → it
reboots automatically back into HID mode. `make pibrick_pocketcm5_keyboard:default` builds it (standard
QMK build).

## Relationship to this repo

This repo does not vendor or re-run `pibrick-drivers`' `install.sh` (DKMS modules, dtbo install,
`/boot/firmware/config.txt` edits, button service) — that repo is the source of truth for the hardware
layer. The exception is a few small overrides layered on top (button actions, the fuel-gauge modprobe file),
listed in [`pibrick-drivers.md`](pibrick-drivers.md#local-adjustments-this-device-needs). This repo's Ansible
automation (`ansible/`) only manages the desktop/OS layer on top: dotfiles, VNC, and apt packages. See
[`docs/setup/niri-dms-setup.md`](../setup/niri-dms-setup.md) for how the niri + DankMaterialShell desktop stack
on top of this hardware was built.
