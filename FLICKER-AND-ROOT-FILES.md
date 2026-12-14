# Watch-face flicker and the "Android files" in / (2026-12-13)

Notes from AsteroidOS 2.2-nightly 20261130 on a TicWatch Pro 3 Ultra. All checks were read-only; the one test
change (mce low power mode off for one minute) was switched back. The fixes that came out of this are in
[`display/`](display/README.md).

## 1. Flicker

### What was measured (kernel log since boot)
- Active face: `001-words-worte-palabras-mots.qml`. Always-on display: **on** (default, key
  `/org/asteroidos/settings/always-on-display` unset). Burn-in protection: **full** (key
  `/org/asteroidos/settings/burn-in-protection-level` unset; rubyfish's machine.conf has no
  `NEEDS_BURN_IN_PROTECTION`, and qml-asteroid defaults it to true).
- With the screen "off" the panel stays lit in low-power mode (`show_blank_event` = `panel_power_on = 3`,
  i.e. LP2/doze), which is how the always-on face is shown.
- **Every minute, on the minute, the panel leaves its low-power idle mode and re-enters it twice**
  (`mdss_dsi_panel_set_idle_mode: Idle (1->0)`, `(0->1)`, `(1->0)`, `(0->1)` within ~250 ms). This happened at
  every minute change since boot (255 toggles in ~65 min).
- With low power mode off: 0 toggles. No display errors, underruns or panel resets in the log;
  `msm_fb_panel_status` = alive.

### Why (asteroid-launcher `MainScreen.qml`, `onDisplayAmbientUpdate`)
Once a minute the launcher wakes the display for 200 ms (`wallClockAmbientTimeout`). In that window it
1. moves the whole face to a **random position** (burn-in protection). The words face asks for a 20 % range
   (`burnInProtectionManager.widthOffset = width * .2`), so the face can jump by up to ±45 px each minute;
2. lets the face update its time.
These arrive as two separate frames, and each one takes the panel out of idle mode and back. On this AMOLED
each idle-mode switch can show as a brief brightness blink. The face also renders through a full-screen
layer with a `DropShadow`, an extra off-screen pass on every redraw.

So the likely "sometimes": a blink and a jump **once a minute, only in the dim always-on mode**, which you
only notice if you happen to look at the minute change.

### What to try (all reversible, from the watch)
1. Confirm: watch the dim always-on face across a minute change. If it blinks or jumps then, this is it.
2. Settings → Display → **Burn-in Protection**: now High (the default, full range). **Low** is a quarter of
   the range (±11 px with this face instead of ±45 px); Off removes the jumps, at some burn-in risk for an
   always-on face.
3. Settings → Display → **Always on Display** off (or the quick panel's always-on toggle) removes the blink
   entirely and saves battery, but the screen goes black when idle.
4. Use a face built for always-on mode (one change per minute, no full-screen shadow layer, small burn-in
   range); see the faces in [asteroid-watch-apps](https://github.com/FreddyMukkath/asteroid-watch-apps).
Not fixable from a face: the second frame comes from the launcher, and the idle-mode switching is in the
kernel's panel driver.

### Always-on drift: measured, and set to Low (2026-12-13 afternoon)
The always-on face seemed to "drift off the screen quite a lot". Measured with `watchfaces/drift.sh` (asteroid-watch-apps):
always-on screenshots at each minute change, shifts from phase correlation. Face: stock Nordic analog.

| State | Burn-in level | Shift between minutes |
|---|---|---|
| right after a boot / launcher start | High (1.0, the default) | up to 70 px sideways, 57 px vertically; numerals cut off at the round edge |
| after switching faces | High | within about 10 px |
| right after a launcher start | **Low (0.25)** | within about 13 px |

- The launcher (`MainScreen.qml`, the same at the installed commit `30c4f3b066` and on master) moves the face
  by a random amount within each face's requested margin (Nordic asks 6 %, about ±14 px), times the level.
- **The launcher bug:** right after a start, a diagnostic face showed margins of **±45 px**
  (`widthOffset 90`, L/R/T/B 45). The face itself had asked for about ±14 px. 90 px is exactly what the stock
  Words face asks for (20 % of 454).
  - A face switch resets the margins to `Dims.w(2)` (9 px).
  - The new face's request only takes effect if it differs from the previous value.
  - So after a boot every face drifts by up to ±45 px; after a switch, ±9 px.
  - The exact source of the 90 at startup wasn't found. Worth an upstream issue.
- **Fix applied:** `/org/asteroidos/settings/burn-in-protection-level` = `0.25` (Settings → Display →
  Burn-in Protection: Low), as the watch user. Undo in Settings (High) or `dconf reset` that key.
  Low still moves the face every minute, so pixels aren't lit in the same place all the time.

### Where the always-on blink comes from (2026-12-13 afternoon)
- **Brightness is not it.** In always-on the panel keeps the same backlight value as with the screen on
  (`/sys/class/leds/lcd-backlight/brightness` 43/255 in both). mce on this image has no always-on brightness:
  `display_brightness_lpm` "does not exist", so Settings' "Always on brightness" slider does nothing here.
- **The panel's idle mode looks the same.** The panel is an ICNA3310 command-mode AMOLED. Its device tree sends DCS
  `0x39` (idle on) and `0x38` (idle off), and the kernel turns idle on in both doze states (LP1 and LP2).
  A test face with grey steps and colour bars looked the same in always-on as with the screen on (checked by
  eye), so idle mode changes neither colours nor brightness. (Later it turned out to change brightness, see below.)
- **The cause is the forced full-on update.** AsteroidOS sets `QPA_HWC2_FORCE_DOZE_UPDATE=1` for rubyfish
  (`/var/lib/environment/compositor/20-device.conf`, read through the launcher unit's `EnvironmentFile`).
  With it, the hwcomposer QPA plugin switches the display to `HWC2_POWER_MODE_ON` for every always-on frame,
  then back to `DOZE_SUSPEND` (meta-asteroid patch `0001-Add-ambient-mode-display-support.patch`).
  ON takes the panel out of idle mode: one `Idle (1->0)` / `(0->1)` pair per frame, which is the blink.
- **Tested without it** (user drop-in `UnsetEnvironment=`, removed again): the panel stayed in idle mode, but
  every update failed with `prepare: validate failed for display 0: 2`, so the always-on face would freeze.
  The workaround is needed as it is.
- **Fixed (2026-12-13 afternoon, confirmed by eye):** a rebuilt display plugin updates in `HWC2_POWER_MODE_DOZE`
  instead of `ON`. The panel stays in idle mode: 0 idle switches in always-on, frames still reach the panel.
  Loaded by the launcher alone from the watch user's home, no system file changed. Details, build, measurements
  and undo: [`display/README.md`](display/README.md).
- **Wake from always-on:** the launcher snaps the face from its burn-in offset back to the centre in one frame.
  The face `nordic-smooth` (stock Nordic + `extras/WakeGlide.qml`) glides back over 0.4 s instead.
  See asteroid-watch-apps' `watchfaces/README.md`.
- **Always-on brighter than the screen** (a split second after entering): the panel shows the same backlight
  value about twice as bright in its idle mode. Halving the backlight still flashed. A small
  root helper, `display/idle-guard/panel-idle-guard`, switches idle mode straight back off when always-on starts,
  so always-on uses the main screen's brightness (mostly fixed; a short flash now and then on some faces).
  Installed as a service, with a wake-lock fix for its occasional late reaction. Details: [`display/README.md`](display/README.md).
- Still open: some always-on updates never reach the panel (pre-existing), which leaves the previous minute on
  screen and makes the wake glide start with a small jump; and a wake that lands on the launcher's first
  always-on update can go on → always-on → on.

If it happens with the screen fully on, it's something else. Candidates: auto-brightness (ALS is on,
brightness 10 %, 1 s fades) or AMOLED PWM at low brightness.

## 2. The "Android files" in /

| Entry | What it is | Space on the root partition |
|---|---|---|
| `/android-root` | mount point of `mmcblk0p29`, the Android **system** partition (read-only, 1.3 GB used) | 0 (empty dir underneath) |
| `/system` | symlink → `/android-root/system/` | 0 |
| `/system/app`, `/system/priv-app` | Wear OS's apps on that read-only system partition (154 MB + 668 MB), not on AsteroidOS's partition; `priv-app/TicMcuService` holds the MCU library `lcd-tools` relies on. Details: [`ESSENTIAL-MODE-AND-PEDOMETER.md`](ESSENTIAL-MODE-AND-PEDOMETER.md) | 0 |
| `/vendor`, `/firmware` | mount points of `mmcblk0p30`, the **vendor** partition (read-only) | 0 |
| `/persist` | mount point of `mmcblk0p38`: **factory calibration** (sensors, Wi-Fi/BT MACs) | 0 |
| `/init.rc`, `/plat_property_contexts`, `/nonplat_property_contexts` | config read by the Android init that AsteroidOS runs (`/usr/libexec/hal-droid/system/bin/init`) | 7.4 KB |
| `/data/vendor/{bgdaemon,ssrdump}` | empty dirs used by vendor daemons | 16 KB |

- AsteroidOS runs on the Android hardware layer (libhybris): the display/GPU driver, Wi-Fi, Bluetooth,
  sensors and audio all come from `/system` and `/vendor`. Deleting these would leave the watch without a
  working display after the next boot, and would free **at most 23 KB** on the root partition.
- Root partition (`mmcblk0p52`): 684 MB used of 4.7 GB (15 %), 3.8 GB free. Biggest: `/usr` 510 MB,
  `/var` 89 MB, `/home` 15 MB, `/boot` 8 MB.
- Checked with a read-only bind mount of `/`: nothing hidden under the mount points.
- **Decision: nothing deleted.**
