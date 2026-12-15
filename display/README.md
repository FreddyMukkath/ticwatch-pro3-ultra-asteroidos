# Always-on display fixes for the TicWatch Pro 3 Ultra (AsteroidOS)

Two problems with AsteroidOS's always-on screen on this watch, and what fixes them. Both come from the
AMOLED panel's (ICNA3310) low-power **idle mode**. Tested on AsteroidOS 2.2-nightly 20261130.

**Upstream:** the blink fix was submitted to AsteroidOS on 2026-12-14 as [meta-asteroid#363](https://github.com/AsteroidOS/meta-asteroid/pull/363)
(the plugin) and [meta-smartwatch#414](https://github.com/AsteroidOS/meta-smartwatch/pull/414) (turning it on for this watch). The
brightness jump is reported in [meta-smartwatch#413](https://github.com/AsteroidOS/meta-smartwatch/issues/413). Follow those links for their current state.

| Problem | Fix | Files |
|---|---|---|
| A brief **blink at every always-on update** (once or twice a minute) | the display plugin updates always-on frames in `DOZE` instead of `ON` | `patches/0008-*.patch`, `build.sh`, `qpa-test.sh` |
| Always-on starts at the main screen's brightness, then a split second later it gets **about twice as bright** (and dims again on wake) | a small root service switches the panel's idle mode straight back off | `idle-guard/` |

Both are reversible and change no AsteroidOS file: the plugin is loaded from the watch user's home, and the
service adds two new files.

**Known bug (found 2026-12-15):** patch 0008 can undo a wake-up. If you wake the watch while an always-on update is
being drawn, the plugin may put the display straight back into its always-on state. It needs a wake-up within a
fraction of a second, so it should be rare; sleeping and waking the watch again puts it right. A fix is written
and will be added here once it has run on the watch.

## 1. The blink

**Cause.** AsteroidOS sets `QPA_HWC2_FORCE_DOZE_UPDATE=1` for rubyfish
(`/var/lib/environment/compositor/20-device.conf`). With it, the hwcomposer QPA plugin switches the display to
`HWC2_POWER_MODE_ON` for every always-on frame and back to `DOZE_SUSPEND` (meta-asteroid patch
`0001-Add-ambient-mode-display-support.patch`). `ON` takes the panel out of idle mode (DCS 0x38) and back
(0x39), and that switch is the blink. Without the variable every always-on update fails
(`prepare: validate failed for display 0: 2`) and the face freezes. The kernel (msm mdss) keeps idle mode in
**both** doze states: LP1 (`HWC2_POWER_MODE_DOZE`) and LP2 (`DOZE_SUSPEND`).

**Change** (`patches/0008`, one file): `QPA_HWC2_DOZE_UPDATE_MODE=doze` makes the workaround update in
`HWC2_POWER_MODE_DOZE` instead of `ON`. Without the variable, always-on updates still go through `ON`, as in the
stock plugin.

One change applies with or without the variable: when an always-on update fails (validate or accept), the plugin
now returns to `DOZE_SUSPEND`. The stock code stayed in `ON`.

Measured (`qpa-test.sh measure`, always-on, stock Nordic face):

| Plugin | Panel idle switches | Frames reaching the panel | Failed updates |
|---|---|---|---|
| system plugin, or this build in stock mode | one off/on pair per frame | yes | none |
| this build, `doze` mode | **0** | yes (mdp `vsync` +1 at each minute) | none |
| variable unset | 0 | no: the face freezes | every update |

The stock-mode build has the same dynamic symbols and libraries as the watch's
`/usr/lib/plugins/platforms/libhwcomposer.so` (112196 vs 112212 bytes stripped), so the build matches.

## 2. The brightness jump

**Cause: the panel shows the same backlight value about twice as bright in its idle mode.** The kernel puts the
panel in idle mode a moment after the always-on face is drawn.
- Panel registers, read through the mdss debugfs (`/sys/kernel/debug/mdp/panel_off` + `panel_reg`):
  `0x0A` power mode 0x9c on → 0xdc in always-on (bit 6 = idle mode); `0x52` brightness 0x2b (43) in both.
  The backlight file stays 43 too. So the value doesn't change; the panel's response does.
- Register `0x63` (0xFF in the panel's init sequence) is **not** the idle brightness: alternating it between
  0x35 and 0xFF in always-on made no visible difference.
- mce's `[BrightnessLPM]` table isn't used on AsteroidOS (an override in `/etc/mce/` changed nothing), and
  Settings' "Always on brightness" slider has no effect on this image.

**First try, dropped: halving the backlight while dozing** (`patches/0009`–`0011`,
`QPA_HWC2_DOZE_BRIGHTNESS=<percent>`, off unless set). It needs write access to the backlight file for the
watch user (a udev rule giving the `video` group write access). It still flashed, and with the power button it ended dimmer than the main screen: mce first holds
a 1 s "LPM on" phase with the panel in normal mode, so the plugin's write and the kernel's idle switch land
on different panel frames. The patches stay so the build matches what was tested; leave the variable unset.

**Fix: `idle-guard/panel-idle-guard`** (C, root, about 10 KB) keeps the panel out of idle mode instead:
- It waits on the kernel's `sysfs_notify` of `/sys/class/graphics/fb0/show_blank_event`. When the display
  has just entered a low-power state, it sends DCS `38 00` (idle mode off, short write, type 0x15) through
  `/sys/kernel/debug/mdp/panel_reg`, then sets `panel_cmd_data_type` back to 0x39. It sends nothing else
  (`-n` = dry run: log only).
- The kernel only switches idle mode when its own flag changes (`mdss_dsi_panel_set_idle_mode`), so it doesn't
  resend 0x39 on minute updates or suspend. On wake it sends 0x38 itself, which changes nothing.
- Always-on then shows the main screen's brightness at every light level, with no brightness writes.
- **Wake lock:** the launcher's switch to always-on is often the last thing before the system suspends, so
  without one the guard sometimes reacted only ~1 s later (the panel sat in bright idle mode meanwhile). It
  holds wake lock `panel-idle-guard` while the display is on (mce keeps the system awake then anyway) and
  releases it right after sending idle-off; 1 h timeout, released on SIGTERM. Reaction measured: 4–7 ms after
  the kernel's `Idle (0->1)` log line.
- Battery, always-on with the CPU kept awake: idle mode 55/37/46/43/46 mA vs normal 62/40/41/41 mA, no
  difference within the noise. The suspended current couldn't be measured.
- Debug-interface details: a write needs at least 2 bytes (a lone `38` is refused with EFAULT), and a
  one-byte long write is never sent.
- Still seen now and then, more on some faces and wallpapers: a short flash, when the few milliseconds in
  idle mode straddle a panel frame. A faster trigger is possible: the kernel prints `Idle (0->1)` *before*
  it sends 0x39, so a `/dev/kmsg` reader could queue 0x38 right behind it.

## Build and install

Everything runs from the computer and reaches the watch through `../watchlink.sh`. `qpa-test.sh` and
`idle-guard/install.sh` default to `WATCH=wifi` (after `../wifi-debug.sh setup`); `WATCH=<serial>` uses USB.
Building needs the AsteroidOS SDK in `~/asteroidos-sdk` (`SDK=` for another folder).

1. **Android headers:** AsteroidOS builds rubyfish against `hybris-p-msm8909w.tar.gz`
   (https://dl.dropboxusercontent.com/s/2btck4hlowhronv/hybris-p-msm8909w.tar.gz, SHA-256
   `d7d91700007795aedcdf4fffa418552edf2b3fd41a0223367401906f4f4dfed3`). Extract its `include/` folder to
   `display/android-headers/include/`.
2. **The watch's libraries:** `./build.sh pull-libs` copies five libhybris libraries from the watch into
   `watch-libs/` (the SDK's `libhwc2.so` is an empty stub).
3. **Build:** `./build.sh doze` clones mer-hybris/qt5-qpa-hwcomposer-plugin at meta-asteroid's revision into
   `src/`, applies meta-asteroid's patches (0001–0007, as AsteroidOS ships them) and this repo's (0008–0011),
   and builds `build-doze/libhwcomposer.stripped.so`. `./build.sh stock` builds the plugin as shipped, to
   compare with the watch's.
4. **Plugin:** `./qpa-test.sh install`, then `./qpa-test.sh use doze`. That adds a launcher drop-in
   (`~ceres/.config/systemd/user/asteroid-launcher.service.d/workbench-qpa.conf`) with
   `QT_PLUGIN_PATH=/home/ceres/.local/lib/workbench-qt` and `QPA_HWC2_DOZE_UPDATE_MODE=doze`, and restarts the
   launcher. `./qpa-test.sh status` shows which plugin the launcher loaded; `./qpa-test.sh measure` counts
   idle switches and frames over a few minute changes. `QT_PLUGIN_PATH` is searched before
   `/usr/lib/plugins`; `QT_QPA_PLATFORM_PLUGIN_PATH` does not work for this in Qt 6 (it only adds a fallback
   folder, and the system plugin of the same name wins).
5. **Idle guard:** `idle-guard/install.sh install` builds it with the SDK and installs
   `/usr/sbin/panel-idle-guard` and `/etc/systemd/system/panel-idle-guard.service` (enabled, waits for
   debugfs, `Restart=on-failure`). `status` shows the service, its last log lines and the panel's power mode.

**Undo:** `./qpa-test.sh use off` (deletes the drop-in and restarts the launcher) and
`idle-guard/install.sh remove`. An AsteroidOS update that changes Qt or the plugin's patches needs a rebuild;
compare a stock build with the watch's plugin first.

## Still open
- The idle guard after a reboot (installed and tested, but not yet seen across a reboot).
- **Missed always-on frames** (also with the stock plugin): now and then an update moves the face and changes
  the time, but no frame reaches the panel, so always-on shows the previous minute until the next update. The
  launcher hides its window 200 ms after each update (`wallClockAmbientTimeout`), a likely suspect.
- A wake that lands on the launcher's first always-on update (~3.5 s after standby starts) went
  on → always-on → on within 0.35 s once.

Related, in the watch faces ([asteroid-watch-apps](https://github.com/FreddyMukkath/asteroid-watch-apps)):
a face that glides back from its always-on position on wake (`WakeGlide`), and one that shortens the
launcher's 5 s wait before it closes an open app when the screen goes off (`AppGrace`).
