# TicWatch Pro 3 Ultra (WH12018, `rubyfish`): AsteroidOS checklist

The checklist I followed on 2026-12-12, with my results ticked. Host: Linux (Ubuntu 24.04 base) with
`adb` and `fastboot` 34.0.4 from apt; `wait_for_watch.py` reports USB, kernel and adb/fastboot events.

Tick each box only on a real result. ⚠️ = irreversible, needs an explicit go-ahead first.

## A. Dock (bench, meter, no watch)
- [ ] Vbus–GND: open (a short flicker from the capacitor is OK)
- [ ] D+–GND: open (this was the old fault)
- [ ] D−–GND: open
- [ ] D+–D−: open
- [ ] Each pogo pin matches its USB-A pin: GND→4 (black), D−→2 (white), D+→3 (green), Vbus→1 (red)
- [ ] No loose shield strands near the cable jacket
- [ ] Plugged into the computer **without** the watch: dock stays cool, no new USB device appears

## B. Watch preparation (on Wear OS)
- [ ] Battery > 50 %
- [ ] Settings › System › About › tap Build number ×7 → Developer options on
- [ ] ADB debugging on (and "Debug over USB" if the menu offers it)
- [ ] Test all hardware on Wear OS now (screen, touch, buttons, HR, GPS, Wi-Fi/BT), so later faults are not blamed on AsteroidOS
- [ ] Clean the watch pads and the pogo tips with isopropyl alcohol

## C. Detection
- [ ] Start the watcher **before** pressing the dock on:
  `python3 wait_for_watch.py --keep`
- [ ] Use a port on the computer directly (not a keyboard hub); a USB 2.0 hub if available
- [ ] Press the dock on; hold it steady (tape or rubber band helps)
- [ ] Charging shows on the watch (power pins touch)
- [x] Watcher prints `USB +` (data pins work): 2026-12-12 01:50, high-speed, adb interface, held 3 s then dropped (contact)
- [ ] Watcher prints `ADB … unauthorized` → accept the prompt on the watch (tick "Always allow")
- [ ] Watcher prints `ADB … device` and the getprop dump (saved in `private/logs/`)
- [x] Vendor ID: `18d1:4ee7` (Google ID, "Mobvoi SDA429W-QRD"), already covered by `51-android.rules` (rw OK)

## D. Read-only facts before deciding anything
- [x] Build / security patch confirmed: RMRB.240228.002, Android 11, patch 2024-02-05 (dump 2026-12-12 02:21, `private/logs/`)
- [x] `ro.bootloader` = **`rubyfish-06.02.06.04.08`**, exactly the version the wiki warns bootloops. Downgrade question is now mandatory
- [x] Lock state: `flash.locked=1`, `vbmeta.device_state=locked`, verifiedboot `green`; no slot suffix (non-A/B)
- [ ] ⚠️ (reboots only, not destructive, but asks first) `adb -s <serial> reboot bootloader`, watcher shows `FASTBOOT` and the getvar dump
- [ ] Fastboot `version-bootloader` / `unlocked` / `current-slot` recorded

## E. If no `USB +` line appears
1. Re-check section A; wiggle-test: does the line come and go? (watcher counts disconnects = flaky contact)
2. Check the middle (data) pogo pins actually reach the pads: they can be shorter than the power pins
3. Check `D+`/`D−` continuity pogo tip → USB-A pin while the dock is pressed on (not just free)
4. Last resort: swap green and white
5. Fallback from issue #175: original 2-pin charger for power + bare green/white wires of a stripped USB cable held on the data pads
6. Kernel view: the watcher's `KERN` lines (from `journalctl -k -f`) show attempts that never connect:
   - `full-speed attach` + `error -71` = D+ and GND reach the watch, but D− is bad or the lines are loaded (seen 2026-12-12, port 1-2)
   - `low-speed attach` = D+ and D− swapped
   - `over-current` = Vbus short: unplug at once

## F. If `no permissions` appears
- [ ] Add a udev rule for the vendor ID from C (needs `sudo`), then unplug/replug.
  Qualcomm `05c6` and Google `18d1` are already covered by `51-android.rules`.

## G. Before anything is written — decisions
- [x] Downgrade researched: see `BOOTLOADER-RESEARCH.md`. Two users downgraded from `06.02.06.04.08` with the Kali zip and then installed AsteroidOS
- [ ] Decide: flash `tz`/`tzbak` (as the success reports did) or not (as `flash_all.sh`); skip `devinfo`
- [ ] Read-only before unlock: `uname -r`, partition map (`by-name`, `/proc/partitions`), `fastboot oem device-info` (critical unlock?)
- [ ] Never run Kali's `flash_all.sh` as-is (no `-s`, flashes `devinfo`, ignores errors); use a vetted script
- [ ] Download images into their own empty directory; verify `shasum -a 512`/`sha512sum -c SHA512SUMS`
- [ ] Plan a backup (temporary AsteroidOS boot + `asteroid-hosttools`, per wiki Backup Guide)

## H. ⚠️ Destructive steps (each one asked separately, never batched)
- [x] ⚠️ `oem unlock`: done 2026-12-12 03:44 (wiped; `unlocked: yes`, critical unlocked: true)
- [x] ⚠️ Downgrade: done 2026-12-12 03:52–03:57 with `flash_stock_wearos2.sh` (39/39 OK). Bootloader now `rubyfish-03.02.04.02.16`; Wear OS 2 boots to the pair screen
- [x] Full backup 2026-12-12 04:41–04:48: 51/51 partitions (all but userdata) verified, `private/backup-<date>/` (2.5 GB). Taken from AsteroidOS's shell in `recovery` (`fastboot boot` doesn't work; Wear OS 2 restores stock recovery on every boot)
- [ ] ~~Test AsteroidOS in dual-boot first~~ (skipped by choice)
- [x] ⚠️ Permanent install 2026-12-12 04:49–04:50 (AsteroidOS 2.2-nightly 20261130): `userdata` + `boot`; boots, launcher running. First boot: `usb-moded.service` failed: known upstream bug, fixed in open PRs meta-asteroid#344 + meta-smartwatch#387 (adb works)
- [ ] **Never relock the bootloader** once AsteroidOS is installed
- [ ] When meta-asteroid#344 and meta-smartwatch#387 are merged: update to a newer nightly (USB mode switching + NCM networking)
