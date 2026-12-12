#!/usr/bin/env python3
"""Wait for the TicWatch Pro 3 Ultra (rubyfish) to show up over USB, adb or fastboot.

Read-only. It watches three layers at once, so you can tell *where* detection fails:

  1. USB     - new entries under /sys/bus/usb/devices (no tools needed, no sudo).
               A device that appears and vanishes again means a flaky data contact.
  2. adb     - `adb devices -l` (states: unauthorized, no permissions, device, recovery...).
  3. fastboot- `fastboot devices -l`.
  0. kernel  - `journalctl -k -f`: USB attempts that never finish connecting
               (error -71, over-current, low/full/high-speed), with a hint per pattern.
               Repeats are summarised, not printed one by one. --no-kernel turns it off.

When the watch is reachable it runs a fixed whitelist of read-only queries
(getprop, uname, partition map over adb; getvar and `oem device-info` over
fastboot) and saves them to private/logs/. The partition map is checked against
the partition numbers AsteroidOS rubyfish hard-codes (p1, p29, p30, p38, p52).
It never sends anything else: no reboot, unlock, flash, erase or push.

Devices already present at start, and PROTECTED_SERIALS (never a target), are ignored.

Usage:
  python3 wait_for_watch.py              # wait until the watch is in adb or fastboot, then exit
  python3 wait_for_watch.py --keep       # keep watching (shows plug/unplug bounce)
  python3 wait_for_watch.py --timeout 300
"""

import argparse
import datetime as dt
import os
import queue
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

SYSFS = Path("/sys/bus/usb/devices")
HERE = Path(__file__).resolve().parent
LOGDIR = HERE / "private" / "logs"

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

# Known vendor IDs, for labelling only (detection uses the before/after diff).
VENDORS = {
    "05c6": "Qualcomm",
    "18d1": "Google",
    "2a4b": "Mobvoi?",
}
SPECIAL = {
    ("05c6", "9008"): "Qualcomm EDL (emergency download) mode - do NOT write anything",
}

# USB interface class/subclass/protocol that identify Android functions.
IFACE_KIND = {
    ("ff", "42", "01"): "adb",
    ("ff", "42", "03"): "fastboot",
}

# --- whitelisted read-only queries ---------------------------------------
ADB_PROPS = [
    "ro.product.model", "ro.product.device", "ro.product.name",
    "ro.build.id", "ro.build.version.release", "ro.build.version.security_patch",
    "ro.bootloader", "ro.boot.verifiedbootstate", "ro.boot.flash.locked",
    "ro.boot.vbmeta.device_state", "ro.boot.slot_suffix",
    "ro.build.fingerprint", "ro.hardware",
]
# Exact shell command strings allowed over adb (read-only).
ADB_SHELL_CMDS = [
    "uname -a",
    "ls -l /dev/block/bootdevice/by-name/",
    "ls -l /dev/block/platform/soc/7824900.sdhci/by-name/",
    "cat /proc/partitions",
]
# Partition numbers AsteroidOS rubyfish hard-codes (meta-rubyfish machine.conf,
# fstab, init.machine.sh; checked 2026-12-12).
ASTEROID_EXPECTS = {"modem": 1, "system": 29, "vendor": 30, "persist": 38, "userdata": 52}
# Exact fastboot oem commands allowed (read-only).
FASTBOOT_OEM = ["device-info"]

FASTBOOT_VARS = [
    "product", "version-bootloader", "version-baseband", "unlocked",
    "secure", "current-slot", "slot-count", "is-userspace",
]


def run_whitelisted(argv, timeout=10):
    """Run only commands from the read-only whitelist."""
    ok = (
        argv[:2] == ["adb", "devices"]
        or argv[:2] == ["fastboot", "devices"]
        or (argv[0] == "adb" and argv[1] == "-s" and argv[3:5] == ["shell", "getprop"]
            and len(argv) == 6 and argv[5] in ADB_PROPS)
        or (argv[0] == "adb" and argv[1] == "-s" and argv[3] == "shell"
            and len(argv) == 5 and argv[4] in ADB_SHELL_CMDS)
        or (argv[0] == "fastboot" and argv[1] == "-s" and argv[3] == "getvar"
            and len(argv) == 5 and argv[4] in FASTBOOT_VARS)
        or (argv[0] == "fastboot" and argv[1] == "-s" and argv[3] == "oem"
            and len(argv) == 5 and argv[4] in FASTBOOT_OEM)
    )
    if not ok:
        raise SystemExit(f"refusing non-whitelisted command: {argv}")
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        return "(timeout)"
    except FileNotFoundError:
        return f"({argv[0]} not found)"


def now():
    return dt.datetime.now().strftime("%H:%M:%S")


def say(msg, bell=False):
    print(f"[{now()}] {msg}" + ("\a" if bell else ""), flush=True)


def rd(p):
    try:
        return p.read_text().strip()
    except OSError:
        return ""


# --- layer 1: USB via sysfs -------------------------------------------------
def usb_snapshot():
    devs = {}
    for d in SYSFS.iterdir():
        vid = rd(d / "idVendor")
        if not vid or ":" in d.name:
            continue
        info = {
            "path": d.name,
            "vid": vid,
            "pid": rd(d / "idProduct"),
            "mfr": rd(d / "manufacturer"),
            "product": rd(d / "product"),
            "serial": rd(d / "serial"),
            "speed": rd(d / "speed"),
            "busnum": rd(d / "busnum"),
            "devnum": rd(d / "devnum"),
        }
        kinds = []
        for i in d.glob(d.name + ":*"):
            key = (rd(i / "bInterfaceClass"), rd(i / "bInterfaceSubClass"),
                   rd(i / "bInterfaceProtocol"))
            if key in IFACE_KIND:
                kinds.append(IFACE_KIND[key])
        info["kinds"] = kinds
        devs[(d.name, vid, info["pid"], info["serial"])] = info
    return devs


def describe_usb(i):
    label = SPECIAL.get((i["vid"], i["pid"])) or VENDORS.get(i["vid"], "")
    node = f"/dev/bus/usb/{int(i['busnum']):03d}/{int(i['devnum']):03d}" if i["busnum"] else "?"
    perm = "rw OK" if os.access(node, os.R_OK | os.W_OK) else "NO rw access (udev rule needed)"
    s = (f"{i['vid']}:{i['pid']} {label} | {i['mfr']} {i['product']} | "
         f"serial={i['serial'] or '-'} | {i['speed']} Mb/s | port {i['path']} | {node} {perm}")
    if i["kinds"]:
        s += f" | interfaces: {', '.join(i['kinds'])}"
    return s


# --- layer 0: kernel log ----------------------------------------------------
KERNEL_CMD = ["journalctl", "-k", "-f", "-n", "0", "-o", "cat"]  # read-only follow

# (regex, short name, hint). First match wins.
KERNEL_PATTERNS = [
    (r"over-current", "over-current",
     "Vbus is shorted or overloaded: unplug the dock and re-check Vbus-GND"),
    (r"new low-speed", "low-speed attach",
     "pull-up seen on D-: D+ and D- are probably swapped"),
    (r"new full-speed", "full-speed attach",
     "D+ pull-up seen (GND and D+ reach the watch)"),
    (r"new high-speed", "high-speed attach", "good: the watch negotiated USB 2.0"),
    (r"error -71|not responding to setup address|not accepting address",
     "error -71", "host can't talk to it: D- contact, a loaded data line, or long wires"),
    (r"error -110|timeout", "timeout", "no answer at all: weak contact on the data pins"),
    (r"unable to enumerate", "gave up", "the kernel gave up on this attempt"),
    (r"connect-debounce failed", "debounce failed", "contact bouncing while pressed on"),
    (r"New USB device found", "enumerated", "the device connected; see the USB line"),
    (r"USB disconnect", "disconnect", "device dropped off"),
]
PORT_RE = re.compile(r"usb (\d+-[\d.]+)[: ]|usb(\d+)-port(\d+)")


def kernel_port(line):
    m = PORT_RE.search(line)
    if not m:
        return None
    return m.group(1) or f"{m.group(2)}-{m.group(3)}"


def start_kernel_reader():
    q = queue.Queue()
    try:
        proc = subprocess.Popen(KERNEL_CMD, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)
    except FileNotFoundError:
        return None, None

    def pump():
        for line in proc.stdout:
            q.put(line.rstrip())
    threading.Thread(target=pump, daemon=True).start()
    return proc, q


class KernelSummary:
    """Print each (port, pattern) the first time, then a count every few seconds."""

    def __init__(self, ignore_ports, every=5.0):
        self.ignore = ignore_ports
        self.every = every
        self.counts = {}   # (port, name) -> count since last print
        self.seen = set()
        self.last = time.time()

    def feed(self, line):
        if "usb" not in line.lower():
            return
        if "Permission denied" in line or "No journal files" in line:
            say("KERN can't read the kernel log: " + line)
            return
        port = kernel_port(line)
        if port in self.ignore:
            return
        for rx, name, hint in KERNEL_PATTERNS:
            if re.search(rx, line, re.I):
                key = (port, name)
                if key not in self.seen:
                    self.seen.add(key)
                    say(f"KERN port {port}: {name} - {hint}", bell=name != "gave up")
                    say(f"     {line}")
                else:
                    self.counts[key] = self.counts.get(key, 0) + 1
                return

    def flush(self, force=False):
        if not self.counts or (not force and time.time() - self.last < self.every):
            return
        parts = [f"{n} x{c}" + (f" (port {p})" if p else "")
                 for (p, n), c in sorted(self.counts.items(), key=lambda kv: str(kv[0]))]
        say("KERN repeats: " + ", ".join(parts))
        self.counts.clear()
        self.last = time.time()


# --- layers 2/3: adb and fastboot ---------------------------------------
def adb_list():
    out = run_whitelisted(["adb", "devices", "-l"])
    res = {}
    for line in out.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and not line.startswith("*"):
            state = parts[1] if parts[1] != "no" else "no permissions"
            res[parts[0]] = (state, " ".join(parts[2:]))
    return res


def fastboot_list():
    out = run_whitelisted(["fastboot", "devices", "-l"])
    res = {}
    for line in out.splitlines():
        parts = line.split()
        if line.startswith("no permissions"):
            res["(unknown)"] = ("no permissions", line)
        elif len(parts) >= 2:
            res[parts[0]] = (parts[1], " ".join(parts[2:]))
    return res


def log(name, text):
    LOGDIR.mkdir(parents=True, exist_ok=True)
    os.chmod(HERE / "private", 0o700)
    f = LOGDIR / f"{dt.datetime.now():%Y%m%d-%H%M%S}-{name}.txt"
    f.write_text(text)
    return f


def query_adb(serial):
    lines = []
    for p in ADB_PROPS:
        v = run_whitelisted(["adb", "-s", serial, "shell", "getprop", p]).strip()
        lines.append(f"{p} = {v}")
    text = "\n".join(lines) + "\n"
    print(text, flush=True)
    say(f"saved {log('adb-getprop', text)}")
    query_adb_layout(serial)


def parse_by_name(listing):
    """'lrwxrwxrwx ... system -> /dev/block/mmcblk0p29' -> {'system': 29}"""
    out = {}
    for line in listing.splitlines():
        m = re.search(r"(\S+) -> \S*mmcblk0p(\d+)$", line.strip())
        if m:
            out[m.group(1)] = int(m.group(2))
    return out


def check_layout(parts):
    lines = []
    for name, want in ASTEROID_EXPECTS.items():
        got = parts.get(name)
        if got is None:
            lines.append(f"  {name:9} AsteroidOS expects p{want}: not found in the listing")
        else:
            lines.append(f"  {name:9} AsteroidOS expects p{want}, watch has p{got}: "
                         + ("OK" if got == want else "MISMATCH"))
    return lines


def query_adb_layout(serial):
    """Kernel version and partition map (read-only), checked against AsteroidOS."""
    sections, parts = [], {}
    for cmd in ADB_SHELL_CMDS:
        out = run_whitelisted(["adb", "-s", serial, "shell", cmd], timeout=15)
        sections.append(f"$ {cmd}\n{out.rstrip()}\n")
        if "by-name" in cmd and not parts:
            parts = parse_by_name(out)
    kernel = next((s.split("\n", 1)[1] for s in sections if s.startswith("$ uname")), "").strip()
    check = check_layout(parts) if parts else ["  partition map unreadable (no by-name listing)"]
    summary = [f"kernel: {kernel}", f"named partitions: {len(parts)}",
               "AsteroidOS partition check:"] + check
    text = "\n".join(summary) + "\n\n" + "\n".join(sections)
    print("\n".join(summary), flush=True)
    say(f"saved {log('adb-layout', text)}")


def query_fastboot(serial):
    lines = []
    for v in FASTBOOT_VARS:
        out = run_whitelisted(["fastboot", "-s", serial, "getvar", v])
        # fastboot prints "var: value" on stderr, plus "Finished. ..." lines
        val = next((l for l in out.splitlines() if l.startswith(v + ":")), out.strip())
        lines.append(val)
    for cmd in FASTBOOT_OEM:
        out = run_whitelisted(["fastboot", "-s", serial, "oem", cmd])
        lines.append(f"\n$ fastboot oem {cmd}\n{out.rstrip()}")
    text = "\n".join(lines) + "\n"
    print(text, flush=True)
    say(f"saved {log('fastboot-getvar', text)}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--keep", action="store_true", help="keep watching after the watch is found")
    ap.add_argument("--timeout", type=int, default=0, help="give up after N seconds (0 = never)")
    ap.add_argument("--interval", type=float, default=0.5, help="poll interval in seconds")
    ap.add_argument("--no-kernel", action="store_true", help="don't follow the kernel log")
    a = ap.parse_args()

    base_usb = usb_snapshot()
    kproc, kq, ksum = None, None, None
    if not a.no_kernel:
        kproc, kq = start_kernel_reader()
        if kproc is None:
            say("KERN journalctl not found - kernel layer off")
        else:
            # ports of devices already plugged in, so their noise is ignored
            ksum = KernelSummary({i["path"] for i in base_usb.values() if "-" in i["path"]})
    ignore = set(NEVER_TOUCH)
    ignore |= set(adb_list())
    ignore |= set(fastboot_list())
    say(f"baseline: {len(base_usb)} USB devices, ignoring adb/fastboot serials: "
        f"{', '.join(sorted(ignore)) or '-'}")
    say("now press the dock onto the watch (Ctrl+C to stop)")

    seen_usb = dict(base_usb)
    adb_state, fb_state, queried = {}, {}, set()
    bounces = 0
    t0 = time.time()

    try:
        while True:
            if kq is not None:
                while True:
                    try:
                        ksum.feed(kq.get_nowait())
                    except queue.Empty:
                        break
                ksum.flush()
            cur = usb_snapshot()
            for k in cur.keys() - seen_usb.keys():
                say("USB  + " + describe_usb(cur[k]), bell=True)
            for k in seen_usb.keys() - cur.keys():
                if k not in base_usb:
                    bounces += 1
                    say(f"USB  - gone: {seen_usb[k]['vid']}:{seen_usb[k]['pid']} "
                        f"(disconnects so far: {bounces} - flaky contact if this repeats)")
                else:
                    say(f"USB  - baseline device gone: {describe_usb(seen_usb[k])}")
            seen_usb = cur

            for serial, (state, extra) in adb_list().items():
                if serial in ignore:
                    continue
                if adb_state.get(serial) != state:
                    adb_state[serial] = state
                    say(f"ADB  {serial}: {state}  {extra}", bell=True)
                    if state == "unauthorized":
                        say("     -> accept the 'Allow USB debugging' prompt on the watch")
                    elif state == "no permissions":
                        say("     -> udev rule missing for this vendor ID (see CHECKLIST.md)")
                if state in ("device", "recovery") and serial not in queried:
                    queried.add(serial)
                    query_adb(serial)
                    if not a.keep:
                        return 0

            for serial, (state, extra) in fastboot_list().items():
                if serial in ignore:
                    continue
                if fb_state.get(serial) != state:
                    fb_state[serial] = state
                    say(f"FASTBOOT {serial}: {state} {extra}", bell=True)
                    if "no permissions" in (state + extra):
                        say("     -> udev rule missing for this vendor ID (see CHECKLIST.md)")
                if state == "fastboot" and serial not in queried:
                    queried.add(serial)
                    query_fastboot(serial)
                    if not a.keep:
                        return 0

            if a.timeout and time.time() - t0 > a.timeout:
                say("timeout - nothing reached adb/fastboot")
                return 1
            time.sleep(a.interval)
    except KeyboardInterrupt:
        print()
        if ksum:
            ksum.flush(force=True)
        say(f"stopped. USB disconnects seen: {bounces}")
        return 130
    finally:
        if kproc:
            kproc.terminate()


if __name__ == "__main__":
    sys.exit(main())
