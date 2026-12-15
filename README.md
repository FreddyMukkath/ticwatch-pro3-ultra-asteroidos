# AsteroidOS on the TicWatch Pro 3 Ultra (`rubyfish`) from Wear OS 3.5

[![checks](https://github.com/FreddyMukkath/ticwatch-pro3-ultra-asteroidos/actions/workflows/checks.yml/badge.svg)](https://github.com/FreddyMukkath/ticwatch-pro3-ultra-asteroidos/actions/workflows/checks.yml)

Notes and tools from moving a TicWatch Pro 3 Ultra (WH12018) that had taken the Wear OS 3.5 update to
[AsteroidOS](https://asteroidos.org). AsteroidOS's install guide doesn't cover 3.5. On the 3.5
bootloader (`rubyfish-06.02.06.04.08`), AsteroidOS and TWRP both bootloop. The way through is a full
downgrade to stock Wear OS 2 first, and that includes the boot chain, which can hard-brick the watch.

- [`BOOTLOADER-RESEARCH.md`](BOOTLOADER-RESEARCH.md): why AsteroidOS can't run on 3.5 (it reuses the
  watch's own Android 9 partitions), the reports of people who got through, what is wrong with the
  stock package's `flash_all.sh`, the anti-rollback question, and measurements from my watch before and
  after.
- [`CHECKLIST.md`](CHECKLIST.md): the step-by-step checklist I followed (dock, detection, read-only
  checks, unlock, downgrade, backup, install), with my results.

It worked: unlocked, downgraded (39/39 partitions), full backup of 51 partitions, AsteroidOS
2.2-nightly installed for good. **Do this at your own risk.** The downgrade writes `sbl1`, `aboot`
and `tz`, and there is no public Qualcomm EDL loader for this watch, so a failure there may be permanent.

## After the install: fixes and notes

- [`display/`](display/README.md): **always-on display fixes.** A rebuilt display plugin (patch for
  AsteroidOS's qt6-qpa-hwcomposer-plugin) removes the blink at every always-on update, and a small root
  service, `panel-idle-guard`, stops always-on from turning about twice as bright a moment after it starts.
  Both come from the panel's low-power idle mode. Build script, test script, installer and measurements.
  The blink fix is submitted to AsteroidOS: [meta-asteroid#363](https://github.com/AsteroidOS/meta-asteroid/pull/363)
  and [meta-smartwatch#414](https://github.com/AsteroidOS/meta-smartwatch/pull/414).
- [`ESSENTIAL-MODE-AND-PEDOMETER.md`](ESSENTIAL-MODE-AND-PEDOMETER.md): the sensor hub (nanohub MCU) and the
  second, monochrome display. Mobvoi's **Essential mode** works on AsteroidOS through AsteroidOS's own
  `lcd-tools` (it needs root); a time-sync storm fixed; how steps reach a watch face. Tools in `mcu/`:
  `essential-test.sh` (the test, refuses on the charger), `stepprobe/` (prints step-counter readings),
  `qmlprobe/` (runs a non-visual QML file with the watch's modules) and a sensorfw client patch.
- [`FLICKER-AND-ROOT-FILES.md`](FLICKER-AND-ROOT-FILES.md): where the always-on blink and drift come from (a
  launcher bug makes every face drift by up to ±45 px after a boot), and what the Android folders in `/` are
  (needed; deleting them frees almost nothing).

## Tools

All of them name the device with `-s <serial>` on every command and refuse any serial listed in
`PROTECTED_SERIALS` (for example your own phone). Settings come from `private/local.conf`; copy
[`local.conf.example`](local.conf.example) there. `private/` is git-ignored and is also where logs,
backups and the ssh key go.

| Script | Does |
|---|---|
| `wait_for_watch.py` | **Read-only.** Waits for the watch on USB and reports USB, kernel (`error -71`, low-speed = swapped data lines) and adb/fastboot events, then saves `getprop`, the partition map and `getvar all`. Good for finding a bad dock contact. |
| `flash_stock_wearos2.sh` | ⚠️ **Writes partitions.** Flashes the Kali stock Wear OS 2 fastboot images safely: `-s` on every line, checks `product=rubyfish` and `unlocked=yes`, verifies the images' SHA-256 first, stops on the first error, big partitions first (as a link test) and the boot chain last, also writes `tz`/`tzbak`, never writes `devinfo`, `sec`, `persist`, `modemst*` or `fsg`, never reboots. `--dry-run` shows the plan; `--from <partition>` resumes. Expects the extracted zip's `images/` plus a `SHA256SUMS-images.txt` you make with `sha256sum` right after extracting. |
| `backup_partitions.py` | **Read-only on the watch.** Dumps every partition except `userdata` over `adb exec-out dd` from a root shell (TWRP, or AsteroidOS's start-up shell), and compares each copy's SHA-256 with one computed on the watch. Without a `by-name` map it uses the map `wait_for_watch.py` saved and checks every size first. |
| `watchlink.sh` | Shell helpers that reach the watch over USB (adb) or Wi-Fi (ssh with a pinned host key). |
| `wifi-debug.sh` | Sets up ssh over Wi-Fi from USB (key logins only, password logins off), finds the watch on the LAN by its MAC, shows status, keeps it awake, and undoes all of it. |

The stock images aren't here (they're Mobvoi's): they're on Kali's NetHunter server, see the research
notes for the file name and its SHA-256.

## Security note

Stock AsteroidOS lets the watch user `ceres` log in over ssh with an empty password and use `sudo`
with it. That is AsteroidOS's documented developer default and fine on USB, but not on a shared Wi-Fi
network. `wifi-debug.sh setup` turns password logins off and installs a key.

## Sources

- [AsteroidOS/meta-smartwatch issue #175](https://github.com/AsteroidOS/meta-smartwatch/issues/175)
  (the reports of the downgrade working)
- [Kali NetHunter on the TicWatch Pro 3](https://www.kali.org/docs/nethunter/installing-nethunter-on-the-ticwatch-pro-3/)
- [AsteroidOS wiki: Rubyfish](https://wiki.asteroidos.org/index.php/Rubyfish)

The apps, watch faces and round keyboard I wrote for the watch afterwards are in separate repos:
[asteroid-watch-apps](https://github.com/FreddyMukkath/asteroid-watch-apps) (Recorder, Files, Gallery,
Transfer with the watch as a network drive, Essential, Player, and 21 watch faces) and
[asteroid-roundkeyboard](https://github.com/FreddyMukkath/asteroid-roundkeyboard).

## Licence

GPL-3.0-only (see `LICENSE`), except `display/patches/`: patches to mer-hybris/qt5-qpa-hwcomposer-plugin
(LGPL-2.1), where 0001–0007 are meta-asteroid's (by their authors) and 0008–0011 are mine under the
plugin's licence; and `mcu/sensorfw-*.patch`, a patch to sensorfw (LGPL-2.1).

Made with Claude Code (Anthropic) as a pair programmer.
