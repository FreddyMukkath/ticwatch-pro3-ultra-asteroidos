# Essential mode, the second display and the pedometer (AsteroidOS on rubyfish) — 2026-12-13

## The Android files in /system/app and /system/priv-app
`/system` is a symlink to `/android-root/system`, which is the **Android `system` partition** (`mmcblk0p29`,
1.5 GB, mounted read-only). That is the stock Wear OS 2 image flashed before installing AsteroidOS (see `CHECKLIST.md`). AsteroidOS's own root
is the `userdata` partition (`mmcblk0p52`, 4.7 GB, 17 % used). `app` (154 MB) and `priv-app` (668 MB) hold
Wear OS's APKs.
- Deleting them frees **nothing** for AsteroidOS: it's a different partition, and it's read-only.
- libhybris needs `/system/lib`, `/system/bin/linker` and `/vendor`, and **`lcd-tools` loads
  `libmcutool.so`, Mobvoi's MCU library**. AsteroidOS ships its own copy in `/usr/libexec/hal-droid/system/lib`,
  but the same code also lives in `priv-app/TicMcuService`.
- The partition is also the way back to Wear OS (with a backup of the other partitions).

**Decision: leave it alone.** Reclaiming the space would mean repartitioning the eMMC, for 3.7 GB already free.

## Hardware: the MCU (nanohub)
- An STM32-class MCU on SPI runs Google's **nanohub** sensor-hub firmware with Mobvoi's apps. Device tree:
  `soc/spi@7AF8000/sensorhub@0`, `nanohub,nanohub_spi`. Firmware `/vendor/firmware/nanohub.full.rover_evb.22011110.bin`;
  `firmware_version` reports `variant ver: 22011110`.
- The MCU runs 27 nanoapps (`app_info`). Their IDs decode to the vendors Mobvo(i), STMic(roelectronics), PixAr(t),
  i.e. the PPG heart-rate sensor, and Googl(e). Mobvoi's include `MobvoiStepCount(Wakeup)`, `StepStatistics`, `ModeManager`
  and `LcdApi`, which drives the monochrome FSTN display, its colours and power mode.
- The kernel driver lives at `/sys/class/nanohub/nanohub/`. The MCU logs to dmesg as `nanohub: …`: fuel gauge,
  light sensor, `[STEP_STATUS]`, `[Time]`.
  - **Never write `lock` (it can brick the MCU, per the AsteroidOS wiki), `unlock`, `download_*`,
    `erase_*`, `reset` or `mode`.**
  - Read-only attributes read safely: `firmware_version`, `app_info`, `cmdline`, `lcd_mutex` (=1),
    `sensorhal_alive` (=1).
- On Wear OS, `TicMcuService` (priv-app) drives all of this through its native `libmcutool.so`. Its JNI
  functions are `nativeBandMode` (Essential mode, which Mobvoi calls "band mode"), `nativeGetBandModeData`, `nativeWipeBandModeData`,
  `nativeEnableLowPowerScreen`, `nativeAutoLowPowerScreen`, `nativeCutOffScreen`, `nativeEnableStepCounter`,
  `nativeSyncSteps`, `nativeSyncTime`, `nativeSyncDateFormat`, `nativeEnableHeartRate`, `nativeEnableMotion`,
  `nativeConfigOledColor`, `nativeEnableTheaterMode` and more. (Mobvoi's files are not in this repo; pull them from your own watch to study them.)

## AsteroidOS support: `lcd-tools`
[AsteroidOS/lcd-tools](https://github.com/AsteroidOS/lcd-tools) (installed) loads `libmcutool.so` through
libhybris and calls those JNI functions directly. Rubyfish code in its
`src/rubyfish-tools.cpp`. Commands on rubyfish:
`--sync-time`, `--prepare-timepiece` (Essential mode: `autoLowPowerScreen` on/off, `cutOffScreen`,
`wipeBandModeData`, `bandMode`; "You will then need to shut it down manually"), `--enable/disable-stepcounter`,
`--enable/disable-heartrate`, `--enable/disable-motion`.
- **Nothing in AsteroidOS calls `--prepare-timepiece` or `--enable-stepcounter`.** There is no Essential-mode
  entry anywhere (checked the watch and AsteroidOS's GitHub). The wiki lists rubyfish's dual display as "partial".
- Only `lcd-sync-time.timer` / `.service` and `lcd-session-restart.service` (user units) use it.
- AsteroidOS powers off through logind (`org.freedesktop.login1.Manager.PowerOff(false)`, as Settings → Power
  does), which the `ceres` user may call.

### Fixed: the time-sync storm (2026-12-13 13:53)
`lcd-sync-time.timer` had `OnClockChange=true`. The kernel reports a clock change on **every resume from suspend**,
and the watch wakes every few seconds for Wi-Fi. That made 4,782 clock changes this boot, each starting
`lcd-tools --sync-time` (libhybris + an MCU command) until systemd refused it ("Start request repeated too
quickly", `start-limit-hit`). The `[Time] sensorCfgDataTime` spam in dmesg was this.
- Fix, in the watch user's own config: `/home/ceres/.config/systemd/user/lcd-sync-time.timer.d/workbench.conf`
  sets `OnClockChange=false`, `OnBootSec=1min` and `OnCalendar=hourly` (`OnTimezoneChange` stays).
  The MCU keeps its own clock between syncs.
- Undo: delete the file, then `systemctl --user daemon-reload` (as ceres).
- Checked: no refused starts afterwards, and a manual sync succeeds.

### Essential mode: WORKS (tested 2026-12-13 14:05, off the charger)
`--prepare-timepiece` **needs root**. As `ceres`, time sync, step counter and `wipeBandModeData` work, because `ceres`
owns `/dev/nanohub`. `autoLowPowerScreen`, `cutOffScreen` and `bandMode` return -1 ("cannot open file"):
they write root-only files. From `libmcutool.so` (radare2) and Mobvoi's kernel source (`mobvoi/mobvoi-ticwatch-kernel`
at AsteroidOS's SRCREV `c428ef3`):

| libmcutool call | Writes | Kernel effect |
|---|---|---|
| `autoLowPowerScreen(x)` | `x` to `/sys/class/nanohub/nanohub/lcd_mutex` (root, 0660) | sets a flag in the nanohub driver only |
| `cutOffScreen()` | `0` to `/sys/class/graphics/fb0/msm_fb_lcd_loadswitch` (root, 0644) | AMOLED power GPIO (`disp_en`) low, and unblank refused (`-EPERM`) until `1` is written or a reboot (static flag) |
| `wipeBandModeData()` | over `/dev/nanohub` | clears the MCU's Essential-mode step data |
| `bandMode()` | `1` to `/sys/class/nanohub/nanohub/mode` (root, 0220) | GPIO command BAND to the MCU (4 mode pins + an interrupt pulse); the driver keeps it for shutdown |

- **`mode` is the MCU's command channel: 0 power off, 1 band, 2 ambient, 3 normal, 4 ERASE FLASH, 5/8 fuel
  gauge, 6/7 suspend/resume, 15 test.** Only ever write `1`, and only through `lcd-tools`.
- At shutdown the driver re-sends BAND if that was the last power-down mode set (else POWEROFF). At every boot it sends
  NORMAL (`main.c:2288`), so Essential mode ends by itself.
- The test (`mcu/essential-test.sh run`): `lcd-tools --prepare-timepiece` as root, then
  logind `PowerOff`. The watch left Wi-Fi about 9 s later.
- What it looked like:
  - The always-on face stayed up, and a few seconds later the Essential-mode screen appeared on top of it. The
    FSTN is a transparent LCD in front of the AMOLED.
  - A few seconds later the AMOLED image went away. The FSTN showed with its backlight for a moment, then
    the backlight went off.
  - Raising the wrist turns the backlight back on, so the MCU's motion wake works in this mode.
  - The step count doesn't update right away: it changes after a while. The MCU redraws that screen
    periodically, and `wipeBandModeData` starts this mode's count from 0.
- A long press on the power button booted AsteroidOS again (14:21, about 15 min later, battery still 88 %).
  - The shutdown was clean. The kernel logged `msm_fb_lcd_loadswitch_off: enable: 0`.
  - After the boot the MCU logged `[mode] apCmd: 3` (NORMAL). The AMOLED, launcher, sensorfwd, Wi-Fi and the
    lcd-sync-time timer were all fine (`mcu/essential-test.sh after` saves what the MCU and AsteroidOS logged).
- `lcd-tools` prints "ERROR autoLowPowerScreen: 4" and "ERROR bandMode: 4" even when they work. Those
  functions return the number of bytes written, and lcd-tools treats any non-zero value as an error (an upstream
  cosmetic bug). `wipeBandModeData` returned 1 as root and 0 as `ceres`.
- Not caused by the test: `underclock.service` fails on every boot, because `/usr/bin/underclock` writes
  `/sys/module/lpm_levels/system/cpu0/...` paths this kernel doesn't have. `usb-moded` fails too (known
  upstream).

**App: Essential (package `asteroid-essential`, in [asteroid-watch-apps](https://github.com/FreddyMukkath/asteroid-watch-apps)), 2026-12-13.**
It syncs the time as the watch user and shows a black screen, so the second display doesn't overlap the face. Then it starts the root unit
`asteroid-essential-mode.service`, which refuses on the charger, runs `--prepare-timepiece` and powers off.
A polkit rule lets the watch user start only that unit. Details: that repo's README. The notes below were the plan for it.
- **Tested 2026-12-13 15:01 from the watch: works.** The screen went black, then Essential mode
  came up. Log: confirm 15:01:50, root unit 15:01:53, band mode 15:01:57, power off 15:02:04, `apCmd: 3` at
  the next boot.
- The AsteroidOS logo showed through for a few seconds: the launcher draws its shutdown screen on
  logind's `PrepareForShutdown`. Fixed 15:10: the root helper now stops the launcher (as `ceres`) after
  `--prepare-timepiece` and before the power-off. Not yet seen on the watch.
- Also found: every root ssh login starts a systemd user manager for root, which ran `lcd-sync-time.timer` with
  `OnClockChange=true` (the storm again, and with root's 12/24 h setting). Masked for root only:
  `/root/.config/systemd/user/lcd-sync-time.timer -> /dev/null` (undo: `systemctl --user unmask` as root).

To polish for an app: blank the AMOLED first (mce display off) so the face and the FSTN don't overlap for a
few seconds. Steps: `lcd-tools --sync-time`, then `lcd-tools --prepare-timepiece` as root, then PowerOff.
A launcher app needs a root-side helper: a oneshot system unit plus a polkit rule letting `ceres` start only
that unit, the same pattern as Transfer's Classic Bluetooth switch.

### Ideas: steps in Essential mode, the second display as the always-on screen
`lcd-tools --prepare-timepiece` always wipes the Essential-mode step data, so that screen counts from 0.
`libmcutool` also has `nativeSyncSteps`, which may hand the day's total over; not tried.
`autoLowPowerScreen` and `enableLowPowerScreen` are how Wear OS shows the FSTN whenever the AMOLED is off.
If that works under AsteroidOS, with AsteroidOS's own AMOLED always-on turned off, it would remove the
always-on blink and save a lot of battery. `lcd-tools` has no command for it; the upstream code has
`enableLowPowerScreen` commented out. Needs a small test tool and someone looking at the watch.

## Pedometer
The chain: MCU step counter (`MobvoiStepCount`) → kernel `/dev/nanohub` → `libhubconnection.so` +
`sensors.nanohub.so` (Android HAL, inside `sensorfwd` via libhybris) → sensorfw `stepcounteradaptor` →
libsensorclient → QtSensors `StepCounterSensor`.

Findings:
1. **The MCU counts all day by itself.** It reports the total since its last reset: `[STEP_STATUS] Last step counts:
   696`, unchanged across about 100 on/off cycles while the watch sat on the charger. So the earlier note
   that steps count only while a face listens was wrong.
2. **The faces' helper had a bug, now fixed.** `watchfaces/faces/extras/StepsToday.qml` ([asteroid-watch-apps](https://github.com/FreddyMukkath/asteroid-watch-apps)) used `onReadingChanged`. In Qt 6
   that fires only when the reading object is replaced, not for new values, so the faces never stored a
   single reading and showed "–". It now listens to `reading.timestampChanged`.
   - Installed for the 5 step faces.
   - The launcher caches QML types, so changes to `extras/` need `systemctl --user restart
     asteroid-launcher` (or a reboot) to load.
3. **The current total reaches a new listener only once, then only on a step.** Each switch-on makes the
   MCU send its total, and the dmesg log shows it every time. But `sensorfwd` receives a `STEP_COUNTER` event only for the first
   switch-on after the daemon starts (seen twice). Later ones bring nothing while the count is unchanged.
   - Most likely `libhubconnection.so` drops a repeat of the same value.
   - Effect: a face that starts while you stand still shows its stored value, or "–" before the first step
     of the day, until the next step. Every step then delivers the full total.
   - `sensorfwd` keeps no last value for new clients either ("No initial data for step counter").
   - **To confirm: wear the watch and walk.**
4. Also found in sensorfw (0.15.1 + AsteroidOS patches):
   - Client sessions sometimes fail their socket handshake ("Socket connection for session N hasn't been
     estabilished"): the client sends its session id before the server listens for it. A client-side fix is in
     `mcu/sensorfw-0001-qt-api-send-the-session-id-only-after-the-server-s-t.patch` (for sensorfw's
     `qt-api`). **Not installed**: it did not change the step results.
   - **`kill -USR2 sensorfwd` (state dump) crashes sensorfwd** (SIGSEGV; systemd restarts it).
     `kill -USR1` toggles debug logging and is safe.

Tools (built with the SDK, run from `/tmp` on the watch, gone after a reboot):
- `mcu/stepprobe/`: prints step-counter readings. `stepprobe [seconds] [alwayson|restart]`.
- `mcu/qmlprobe/`: runs a non-visual QML file with the watch's QML modules, for testing sensor QML
  without restarting the launcher.
