# Bootloader `rubyfish-06.02.06.04.08` and the Wear OS 3.5 → 2 downgrade: research

Date: 2026-12-12. Tags: `[V]` verified (source read / measured), `[I]` my inference, `[?]` unverified.

## 0. Short answer

- **The downgrade is needed, and it isn't just a bootloader question.** AsteroidOS for rubyfish is built on Wear OS 2 (Android 9 "Pie"), and at boot it mounts the watch's own Android partitions. On Wear OS 3.5 those partitions hold Android 11, and the 3.5 bootloader also refuses to boot the older images. `[V]` source + reports, mechanism `[I]`
- **The downgrade has worked for at least two people starting from exactly our bootloader version.** In June 2026, with `rubyfish-06.02.06.04.08`, they flashed every image from Kali's `RUBYFISH_STOCK_FASTBOOT_PMRB.220703.001.zip`, then installed AsteroidOS. `[V]` (GitHub issue #175). I found no report of a brick (for example a watch stuck in Qualcomm EDL mode) from this path. `[V]` searched, none found
- **The package's `flash_all.sh` has flaws**, so don't run it as-is (§4). Write a vetted script with `-s <serial>`, and decide on `devinfo` and `tz` first.
- **The real hard-brick risk is the USB contact**, not anti-rollback. A drop while `sbl1`/`aboot` is being written could leave the watch in EDL mode, and there is no public Qualcomm recovery loader ("firehose") for this watch. `[I]`

## 1. Why AsteroidOS bootloops on 3.5: what the source shows

From `AsteroidOS/meta-smartwatch`, `meta-rubyfish/` (cloned 2026-12-12, last layer commit 2026-12-07):

| Fact | Where | Tag |
|---|---|---|
| Kernel **4.9.232**, Mobvoi branch `mobvoi-android-msm-rover-4.9`, SRCREV `c428ef36` | `recipes-kernel/linux/linux-rubyfish_p.bb` | `[V]` |
| This is the **only** rover/rubyfish branch Mobvoi published (no 4.14 / Wear OS 3 source) | `git ls-remote mobvoi/mobvoi-ticwatch-kernel` | `[V]` |
| Android userspace for libhybris is `armv7+pie64` (Android 9) | `conf/machine/rubyfish.conf` | `[V]` |
| The initramfs mounts the **watch's own system partition `/dev/mmcblk0p29`** read-only and uses `ld.config.28.txt` (API 28 = Android 9) | `init.machine.sh` | `[V]` |
| It also uses the watch's vendor and firmware `mmcblk0p30`, modem `mmcblk0p1`, persist `mmcblk0p38`, userdata `mmcblk0p52`, all **by partition number** | `machine.conf`, `fstab` | `[V]` |
| Our watch runs kernel **4.14.206-perf+** (built 2023-08-21) on 3.5 | `uname -a`, adb layout dump | `[V]` |
| The watch's partition table (52 partitions) matches every number AsteroidOS hard-codes: modem p1, system p29, vendor p30, persist p38, userdata p52 | same log | `[V]` |

What this means `[I]`: AsteroidOS runs a Pie kernel and Pie userspace on top of the Wear OS system, vendor and modem partitions already on the watch. After the 3.5 update those are Android 11 with a 4.14 kernel underneath. Even if it booted, hybris would load the wrong libraries. That alone justifies restoring the full stock Wear OS 2, not just the bootloader.

**Field reports** (GitHub issue #175) `[V]`:
- 2026-04-12: after unlocking and flashing `userdata` + `boot`, the watch returns to the bootloader. **TWRP flashed to recovery does the same.** So the 3.5 bootloader won't boot older 4.9-era images at all. Why is unknown `[?]` (perhaps the boot-image header or device-tree format, or a board/MSM ID mismatch in the device tree).
- 2026-05-29: bootloader `rubyfish-06.02.06.04.08`, unlocked, `userdata` + `boot` flash fine, bootloop. Stock recovery shows "No command".
- 2026-06-04: same user: *rolled back to Wear OS 2 with the Kali stock images by flashing every `.img`*, then AsteroidOS installed and mostly works.
- 2026-06-12: a second user confirms ("reflashed WearOS 2 … could successfully flash AsteroidOS").
- 2026-08-10: the Kali maintainer (yesimxev) says the fastboot zip had been uploaded without its scripts. The zip on the server is now dated **2026-06-26** and contains `flash_all.sh`/`.bat` (§3).

## 2. Downgrade sources

| Source | What | Status |
|---|---|---|
| Kali: `RUBYFISH_STOCK_FASTBOOT_PMRB.220703.001.zip` | Fastboot images + scripts, 983,670,664 B, Last-Modified 2026-06-26 | **Recommended.** Proven by 2 reports `[V]` |
| Kali: `RUBYFISH_STOCK_PMRB.220703.001.zip` (2022) | Older packaging of the same build | Not inspected |
| XDA "Complete Stock TWRP Backup" (PMRB.220111.001) | TWRP restore | Needs TWRP to boot, which fails on the 3.5 bootloader (above). Not usable from 3.5 `[I]` |
| Kali `rubyfish_recovery.img` (TWRP, 2022) | Recovery | Use **after** the downgrade for backups (§6) |
| asteroidos.org `watches/rubyfish.md` (repo HEAD 2026-12-08) | Install page | **No mention** of 3.5 or the downgrade; only the wiki warns `[V]` |

There is no published checksum for the Kali zip. Only the per-file CRC32 inside the zip is available (`unzip -t`). `[V]`

## 3. Contents of the stock fastboot zip

I read the zip's index and its two scripts remotely, without downloading the 938 MB. `[V]`

Images: `aboot`, `abootbak`, `apdp`, `boot`, `btlver`, `cmnlib(64)(bak)`, `config`, `devcfg(bak)`, `devinfo`, `dip`, `dpo`,
`dsp(bak)`, `dtbo(bak)`, `fsc`, `keymaster(bak)`, `keystore`, `limits`, `mcfg`, `mdtp(bak)`, `misc`, `modem`, `msadp`,
`recovery`, `rpm(bak)`, `sbl1(bak)`, `sec`, `splash`, `system` (1.5 GiB), `tz(bak)`, `vbmeta(bak)`, `vendor` (512 MiB).

**Not in the zip, so these stay untouched:** `persist`, `modemst1`, `modemst2`, `fsg`, `userdata`. These hold the per-device
calibration and radio data. `[V]` (They aren't backed up either; see §6.)

## 4. Problems in `flash_all.sh` `[V]`

1. **No `-s <serial>`**: it would flash whatever fastboot device answers. With a second Android device plugged in (a phone, say), that is a disaster waiting to happen.
2. **Flashes `devinfo`.** On Qualcomm's bootloader this partition stores the **bootloader-unlocked flag** `[I]`. The stock image may
   relock the bootloader at the next reboot `[?]`. Stock Wear OS 2 is signed, so it should still boot. But if anything fails to verify, a
   locked watch can't be flashed again. **Suggest skipping `devinfo`.** `[I]`
3. **Skips `tz` and `tzbak`**, even though both are in the zip, while it does flash the old `sbl1`, `rpm`, `aboot`, `devcfg`, `keymaster` and
   `cmnlib`. That leaves the 3.5 TrustZone running under an old boot chain. The two successful users flashed *every* image, `tz` included. **Open decision:** flash `tz`/`tzbak` too, as in the success reports (my lean), or follow the script. `[?]`
4. Typo `flash adpdp` (the partition is `apdp`): that line fails, harmlessly. Also, the zip holds `cmlibbak.img`, but the script
   flashes `images/cmnlibbak.img`, which doesn't exist, so `cmnlibbak` keeps its 3.5 version. Checked against the watch's real
   partition list on 2026-12-12: the script also never writes `tz`, `tzbak`, `apdp`, `sec`, `mdtp`, `mdtpbak`, `cache`, `DDR` or `ssd`. `[V]`
5. `fsg.img` and `oem.img` are referenced but missing from the zip: those lines fail, harmlessly. (Good that `fsg`, which holds radio data, isn't written.)
6. There is no `set -e`, so every error is ignored and the script just carries on.
7. The order puts `aboot` first and `sbl1` near the end. With an unreliable dock, the boot-critical writes should happen only when the link is proven stable.

## 5. Anti-rollback (ARB) and other open risks

- **Qualcomm anti-rollback** (a version burned into one-time fuses): if the 3.5 update had burned it, old `sbl1`/`tz` would fail signature checks and the watch would drop to EDL `[I]`. **Evidence against:** two users flashed the old `sbl1`/`tz`/`aboot` over `06.02.06.04.08` and booted. That's strong evidence but not proof for every unit. `[V]`/`[I]`
- **Android Verified Boot rollback index:** not enforced while the bootloader is unlocked, and the downgrade happens unlocked. `[I]`
- **"Critical" partitions:** some Qualcomm bootloaders refuse `sbl1`/`aboot`/`tz` writes unless `fastboot flashing unlock_critical` was used.
  Whether Mobvoi's does is unknown `[?]`. Check with the read-only `fastboot -s <serial> oem device-info` (it prints "critical unlocked") or `getvar all`. If critical writes are refused, `system`/`vendor` would be Pie but `aboot` still 3.5. That can be recovered over fastboot, but it isn't a working setup. `[I]`
- **EDL recovery:** no public recovery loader for the SDA429W TicWatch was found, so a dead `sbl1` is a real brick (board swap or a paid service). `[V]` searched, `[I]` consequence
- **Partition numbers:** AsteroidOS hard-codes p1, p29, p30, p38 and p52. **Checked 2026-12-12: all match** on this watch (on 3.5). The stock zip doesn't repartition. `[V]`

## 5b. Measured on this watch, 2026-12-12 (`fastboot getvar all`, `oem device-info`) `[V]`

- `getvar`: `unlocked:no`, **`secure:no`**, `version-bootloader:rubyfish-06.02.06.04.08`, `battery-voltage:4385242` (µV), `max-download-size:0x1feffc00`.
  `secure:no` suggests secure boot isn't enforced by the fuses, which would make signature and anti-rollback rejection of the old boot chain unlikely `[I]`.
- `oem device-info`: `Device unlocked: false`, **`Device critical unlocked: true`**, `tampered: false`. So once `oem unlock` is done, critical-partition writes should be allowed.
- All 39 planned writes are an **exact size match** with the watch's partitions.
- Zip `SHA-256 f99d3368028176fb9977131b06c45ba48dd2447fc3134ba450fb9e54356fb368`, `unzip -t` clean.
- The zip's `abootbak`/`dtbobak`/`vbmetabak`/`dspbak` are an **older 2020 build**: the abootbak signing certificate is from 2020-08-19 vs 2021-04-21 for aboot, and abootbak lacks the ICNA3310 panel driver. The script writes each `…bak` partition from its main image instead (my decision). `boot.img`: header v1, Android 9.0.0, patch 2021-10. vbmeta rollback index 0.

## 5c. After the downgrade (2026-12-12) `[V]`

- Wear OS 2 boots. The bootloader reports `rubyfish-03.02.04.02.16`, and Wear OS 2 shows up as `18d1:4ee1` (file transfer, kernel 4.9) even with debugging off.
- **`fastboot boot` doesn't run images on this bootloader.** Kali TWRP (04:14) and the verified AsteroidOS `boot.img` (04:22) both gave `Booting OKAY`
  (11.86 s each), then a USB disconnect, then a normal Wear OS boot about 61 s later. Nothing was written. Whether the bootloader ignores the RAM image
  or both kernels reset at once is unknown `[?]`. AsteroidOS's own guide flashes `recovery` instead of using `fastboot boot`.

- **Wear OS 2 rewrites `recovery` with stock recovery on every normal boot** (the red "No command" screen). After flashing `recovery`, go straight from the bootloader menu to Recovery mode.
- Backup taken from AsteroidOS's start-up shell (root adb, nodes `/dev/mmcblk0pN`, no `by-name`): 51/51 verified. 9 partitions are byte-identical to the stock zip images.
- Permanent AsteroidOS install 04:50: root on `mmcblk0p52` (grown to 4.6 GB on first boot), `/vendor` p30, `/persist` p38, modem p1, as the source says.

## 6. Backups

- Before unlocking, nothing can be dumped without root, and `oem unlock` wipes userdata anyway. Save the read-only facts we already
  have: the getprop dump, plus a partition map from `ls -l /dev/block/bootdevice/by-name` and `/proc/partitions`. `[I]`
- After the downgrade (Wear OS 2 bootloader): `fastboot -s <serial> boot rubyfish_recovery.img` (TWRP, temporary, nothing written), then
  dump **every** partition, especially `persist`, `modemst1`, `modemst2`, `fsg` and `devinfo`, plus the clean Pie partitions. That becomes the
  restore point before AsteroidOS. `[I]`

## 7. Proposed safe sequence (every ⚠️ step needs a separate yes)

1. Mechanically stable dock. Prove it with a long read-only test (e.g. 10 min of `adb get-state` / `fastboot getvar` with no drop).
2. Read-only: `uname -r`, partition map, `/proc/partitions`, saved to `private/` (`wait_for_watch.py` does this).
3. Download the Kali zip into its own empty folder, run `unzip -t`, and record the SHA-256.
4. ⚠️ `adb reboot bootloader`, then read-only `fastboot getvar all` and `oem device-info`.
5. ⚠️ `fastboot -s <serial> oem unlock` (wipes the watch).
6. ⚠️ Run our own vetted flash script: `-s` on every line, stop on any error, large partitions first (`system`, `vendor`, `modem`...) as a final stability test, then the boot chain (`sbl1`, `rpm`, `tz`, `devcfg`, `cmnlib`, `keymaster`, `aboot`), with `devinfo` skipped.
7. Boot Wear OS 2 once, then a TWRP full dump (§6).
8. Temporary AsteroidOS install (recovery partition) before any permanent one.

## Sources

- GitHub `AsteroidOS/meta-smartwatch` issue #175, all 22 comments (read via the API): https://github.com/AsteroidOS/meta-smartwatch/issues/175
- `AsteroidOS/meta-smartwatch` source, `meta-rubyfish/` (git clone, last layer commit `c7ad343`, 2026-12-07)
- `AsteroidOS/asteroidos.org` `pages/watches/rubyfish.md` (HEAD `ee6d363`, 2026-12-08)
- Kali NetHunter TicWatch Pro 3 guide (updated 2026-10-31): https://www.kali.org/docs/nethunter/installing-nethunter-on-the-ticwatch-pro-3/
- Kali image directory: https://kali.download/nethunter-images/devices/rubyfish/
- XDA stock TWRP backup: https://xdaforums.com/t/ticwatch-pro-3-ultra-gps-rubyfish-complete-stock-twrp-backup.4468129/
- AsteroidOS wiki Rubyfish: https://wiki.asteroidos.org/index.php/Rubyfish
- Mobvoi kernel: https://github.com/mobvoi/mobvoi-ticwatch-kernel (branch list via `git ls-remote`)
