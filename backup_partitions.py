#!/usr/bin/env python3
"""Read-only full partition backup of the TicWatch Pro 3 Ultra (rubyfish) over a root adb shell.

Works from TWRP (adb state "recovery") or from AsteroidOS's start-up shell (adb state "device",
e.g. after `fastboot -s <serial> boot asteroid-rubyfish-boot.img`, which writes nothing). The
shell must be root (checked with `id`).

Partition names come from /dev/block/bootdevice/by-name when it exists. Otherwise the script
uses the by-name map saved from Wear OS on 2026-12-12 (private/logs/*-adb-layout.txt) and first
checks every partition's size in /proc/partitions against the sizes the bootloader reported
(private/logs/*-fastboot-info.txt). Any mismatch aborts before anything is read.

For every partition it:
  1. streams the raw partition to this computer:  adb exec-out dd if=<node> bs=1M
  2. hashes it on the watch:                adb shell sha256sum <node>
  3. compares both hashes; a mismatch is kept as *.BAD and reported

Only the read-only commands in run() are sent. userdata is skipped unless --with-userdata.
Output: private/backup-<timestamp>/<name>.img + SHA256SUMS + MANIFEST.txt (chmod 700).

Usage:
  python3 backup_partitions.py <serial>
  python3 backup_partitions.py <serial> --only persist modemst1 modemst2 fsg
"""

import argparse
import datetime as dt
import glob
import hashlib
import os
import re
import subprocess
import sys
from pathlib import Path

def _protected_serials():
    """Serials never to touch (your own phones): $PROTECTED_SERIALS, or PROTECTED_SERIALS= in
    private/local.conf next to this script (space-separated). Never published."""
    value = os.environ.get("PROTECTED_SERIALS")
    if not value:  # empty counts as unset, as in the shell scripts: the guard can't be blanked
        conf = Path(__file__).resolve().parent / "private" / "local.conf"
        try:
            for line in conf.read_text().splitlines():
                if line.startswith("PROTECTED_SERIALS="):
                    value = line.split("=", 1)[1].strip().strip("\"'")
        except OSError:
            pass
    return set((value or "").split())


NEVER_TOUCH = _protected_serials()
HERE = Path(__file__).resolve().parent
BYNAME_DIRS = ["/dev/block/bootdevice/by-name", "/dev/block/platform/soc/7824900.sdhci/by-name"]
NODE_DIRS = ["/dev/block", "/dev"]          # where mmcblk0pN may live
NAME_RE = re.compile(r"^[A-Za-z0-9_]+$")
PATH_RE = r"(?:%s)/[A-Za-z0-9_]+|(?:%s)/mmcblk0p[0-9]+" % (
    "|".join(map(re.escape, BYNAME_DIRS)), "|".join(map(re.escape, NODE_DIRS)))


def run(serial, args, binary=False, timeout=60):
    """Run a whitelisted, read-only adb command."""
    sh = args[1] if len(args) == 2 else None
    ok = (
        args == ["get-state"]
        or (args[0] == "shell" and sh in ("id", "cat /proc/partitions", "which sha256sum"))
        or (args[0] == "shell" and sh is not None and re.fullmatch(
            r"ls -l (%s)" % "|".join(map(re.escape, BYNAME_DIRS + NODE_DIRS)), sh))
        or (args[0] == "shell" and sh is not None and re.fullmatch(r"sha256sum (%s)" % PATH_RE, sh))
        or (args[0] == "exec-out" and sh is not None and re.fullmatch(
            r"dd if=(%s) bs=1M 2>/dev/null" % PATH_RE, sh))
    )
    if not ok:
        raise SystemExit(f"refusing non-whitelisted command: {args}")
    r = subprocess.run(["adb", "-s", serial] + args, capture_output=True, timeout=timeout)
    return r.stdout if binary else r.stdout.decode(errors="replace") + r.stderr.decode(errors="replace")


def saved_map():
    logs = sorted(glob.glob(str(HERE / "private/logs/*-adb-layout.txt")))
    sizes = sorted(glob.glob(str(HERE / "private/logs/*-fastboot-info.txt")))
    if not logs or not sizes:
        raise SystemExit("no saved partition map / fastboot sizes in private/logs")
    names = {m.group(1): int(m.group(2)) for m in
             re.finditer(r"(\S+) -> \S*mmcblk0p(\d+)$", open(logs[-1]).read(), re.M)}
    fb = {m.group(1): int(m.group(2), 16) for m in
          re.finditer(r"partition-size:(\S+):\s*0x([0-9a-f]+)", open(sizes[-1]).read())}
    return names, fb


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("serial")
    ap.add_argument("--only", nargs="+", help="back up only these partitions")
    ap.add_argument("--with-userdata", action="store_true")
    a = ap.parse_args()
    if a.serial in NEVER_TOUCH:
        raise SystemExit("refusing: that serial is in PROTECTED_SERIALS")

    state = run(a.serial, ["get-state"]).strip()
    if state not in ("recovery", "device"):
        raise SystemExit(f"watch adb state is '{state}'")
    ident = run(a.serial, ["shell", "id"]).strip()
    if "uid=0" not in ident:
        raise SystemExit(f"shell is not root: {ident}")
    print(f"state={state}  {ident}")

    paths = {}
    for d in BYNAME_DIRS:
        found = dict(re.findall(r"(\S+) -> (\S+)$", run(a.serial, ["shell", f"ls -l {d}"]), re.M))
        if found:
            paths = {n: f"{d}/{n}" for n in found}
            print(f"partition names from {d}")
            break
    if not paths:
        names, fb = saved_map()
        node_dir = next((d for d in NODE_DIRS
                         if re.search(r"\bmmcblk0p52\b", run(a.serial, ["shell", f"ls -l {d}"]))), None)
        if node_dir is None:
            raise SystemExit("no mmcblk0pN device nodes found")
        proc = {m.group(2): int(m.group(1)) * 1024 for m in
                re.finditer(r"^\s*\d+\s+\d+\s+(\d+)\s+(mmcblk0p\d+)\s*$",
                            run(a.serial, ["shell", "cat /proc/partitions"]), re.M)}
        bad = [f"{n}: p{p} is {proc.get(f'mmcblk0p{p}')} B, bootloader says {fb.get(n)} B"
               # /proc/partitions counts whole KiB, so compare at KiB precision
               for n, p in names.items() if n in fb and proc.get(f"mmcblk0p{p}") != fb[n] // 1024 * 1024]
        if bad:
            raise SystemExit("saved map does not match this watch:\n  " + "\n  ".join(bad))
        paths = {n: f"{node_dir}/mmcblk0p{p}" for n, p in names.items()}
        print(f"partition names from the saved map; all {len(paths)} sizes match the bootloader's")

    names = sorted(paths, key=lambda n: int(re.sub(r"\D", "", paths[n]) or 0) if "mmcblk" in paths[n] else 0)
    if a.only:
        missing = [n for n in a.only if n not in paths]
        if missing:
            raise SystemExit(f"unknown partitions: {missing}")
        names = a.only
    elif not a.with_userdata:
        names = [n for n in names if n != "userdata"]
    if any(not NAME_RE.match(n) for n in names):
        raise SystemExit("unexpected partition names")

    out_dir = HERE / "private" / f"backup-{dt.datetime.now():%Y%m%d-%H%M%S}"
    out_dir.mkdir(parents=True)
    os.chmod(HERE / "private", 0o700)
    os.chmod(out_dir, 0o700)
    print(f"backing up {len(names)} partitions to {out_dir}", flush=True)

    manifest, sums, failures = [], [], []
    for n in names:
        path = paths[n]
        data = run(a.serial, ["exec-out", f"dd if={path} bs=1M 2>/dev/null"], binary=True, timeout=1800)
        host = hashlib.sha256(data).hexdigest()
        dev = (run(a.serial, ["shell", f"sha256sum {path}"], timeout=1800).split() or ["?"])[0]
        if not re.fullmatch(r"[0-9a-f]{64}", dev):
            good, status = len(data) > 0, "UNVERIFIED (no sha256sum on the watch)"
        else:
            good = host == dev and len(data) > 0
            status = "OK" if good else "MISMATCH"
        (out_dir / (f"{n}.img" if good else f"{n}.img.BAD")).write_bytes(data)
        print(f"  {n:14} {path:24} {len(data):>12} B  {status}", flush=True)
        manifest.append(f"{n}\t{path}\t{len(data)}\t{host}\t{status}")
        if good:
            sums.append(f"{host}  {n}.img")
        else:
            failures.append(n)

    (out_dir / "MANIFEST.txt").write_text("name\tnode\tbytes\tsha256\tstatus\n" + "\n".join(manifest) + "\n")
    (out_dir / "SHA256SUMS").write_text("\n".join(sums) + "\n")
    print(f"\n{len(names) - len(failures)}/{len(names)} saved. Folder: {out_dir}")
    if failures:
        print("re-run with --only " + " ".join(failures))
        sys.exit(1)


if __name__ == "__main__":
    main()
