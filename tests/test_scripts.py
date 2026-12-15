#!/usr/bin/env python3
"""Safety tests for the scripts that talk to the watch, without a watch. A fake `fastboot` in a
temporary folder only records what it is asked to do. Run: python3 tests/test_scripts.py"""
import hashlib, os, re, shutil, stat, subprocess, sys, tempfile, unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent.parent
SERIAL = "TESTWATCH01"
NEVER = {"devinfo", "sec", "userdata", "persist", "modemst1", "modemst2", "fsg"}   # plus mdtp*
BOOT_CHAIN = {"tz", "rpm", "devcfg", "cmnlib", "cmnlib64", "keymaster", "sbl1", "aboot"}

FAKE_FASTBOOT = """#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
case "$*" in
    devices) printf '%s\\tfastboot\\n' "$FAKE_SERIAL" ;;
    *"getvar product") echo "product: $FAKE_PRODUCT" >&2 ;;
    *"getvar unlocked") echo "unlocked: $FAKE_UNLOCKED" >&2 ;;
    *"getvar version-bootloader") echo "version-bootloader: test" >&2 ;;
    *" flash "*) [ "$4" != "${FAKE_FAIL:-}" ] ;;
    *) exit 9 ;;
esac
"""


class Flash(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.script = self.tmp / "flash_stock_wearos2.sh"          # a copy: it writes logs next to itself
        shutil.copy(ROOT / "flash_stock_wearos2.sh", self.script)
        fake = self.tmp / "bin" / "fastboot"
        fake.parent.mkdir()
        fake.write_text(FAKE_FASTBOOT)
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
        self.images = self.tmp / "stock" / "images"
        self.images.mkdir(parents=True)
        plan = self.script.read_text().split("PLAN=(")[1].split("\n)")[0]
        self.plan = re.findall(r"(\w+):(\w+\.img)", re.sub(r"#.*", "", plan))
        sums = []
        for name in sorted({img for _, img in self.plan}):
            (self.images / name).write_text(name)
            sums.append(f"{hashlib.sha256(name.encode()).hexdigest()}  images/{name}")
        (self.tmp / "stock" / "SHA256SUMS-images.txt").write_text("\n".join(sums) + "\n")

    def run_it(self, *args, answer="", **env):
        log = self.tmp / "fastboot.log"
        log.write_text("")
        e = {"PATH": f"{self.tmp / 'bin'}:/usr/bin:/bin", "HOME": str(self.tmp), "PROTECTED_SERIALS": "MYPHONE",
             "FAKE_LOG": str(log), "FAKE_SERIAL": SERIAL, "FAKE_PRODUCT": "rubyfish", "FAKE_UNLOCKED": "yes", **env}
        r = subprocess.run(["bash", str(self.script), args[0] if args else SERIAL, str(self.tmp / "stock"), *args[1:]],
                           input=answer, capture_output=True, text=True, env=e, timeout=60)
        self.calls = log.read_text().splitlines()
        self.flashed = [c.split()[3] for c in self.calls if " flash " in c]
        return r

    def test_full_run_writes_only_the_plan(self):
        r = self.run_it(answer="FLASH rubyfish\n")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.flashed, [p for p, _ in self.plan])
        self.assertFalse([p for p in self.flashed if p in NEVER or p.startswith("mdtp")])
        for call in self.calls:
            self.assertTrue(call == "devices" or call.startswith(f"-s {SERIAL} "), call)
            self.assertNotRegex(call, r"\b(reboot|erase|format|oem|flashing|lock|unlock)\b")

    def test_boot_chain_comes_last_with_backups_first(self):
        order = [p for p, _ in self.plan]
        self.assertEqual(set(order[-8:]), BOOT_CHAIN)
        self.assertEqual(set(order[-16:-8]), {p + "bak" for p in BOOT_CHAIN})

    def test_nothing_is_written_when_a_check_fails(self):
        yes = "FLASH rubyfish\n"
        for name, args, kw in [
            ("protected device", ["MYPHONE"], dict(answer=yes, FAKE_SERIAL="MYPHONE")),
            ("not in fastboot", [SERIAL], dict(answer=yes, FAKE_SERIAL="OTHER")),
            ("another product", [SERIAL], dict(answer=yes, FAKE_PRODUCT="rover")),
            ("locked", [SERIAL], dict(answer=yes, FAKE_UNLOCKED="no")),
            ("no confirmation", [SERIAL], dict(answer="yes\n")),
            ("unknown --from", [SERIAL, "--from", "devinfo"], dict(answer=yes)),
        ]:
            with self.subTest(name):
                self.assertNotEqual(self.run_it(*args, **kw).returncode, 0)
                self.assertEqual(self.flashed, [])

    def test_damaged_or_missing_image(self):
        (self.images / "aboot.img").write_text("damaged")
        self.assertNotEqual(self.run_it(answer="FLASH rubyfish\n").returncode, 0)
        self.assertEqual(self.flashed, [])
        (self.images / "aboot.img").unlink()
        self.assertNotEqual(self.run_it(answer="FLASH rubyfish\n").returncode, 0)
        self.assertEqual(self.flashed, [])

    def test_dry_run(self):
        self.assertEqual(self.run_it(SERIAL, "--dry-run").returncode, 0)
        self.assertEqual(self.flashed, [])

    def test_stops_at_the_first_error_and_resumes(self):
        r = self.run_it(answer="FLASH rubyfish\n", FAKE_FAIL="boot")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(self.flashed[-1], "boot")
        self.assertIn("--from boot", r.stdout)
        order = [p for p, _ in self.plan]
        self.assertEqual(self.run_it(SERIAL, "--from", "boot", answer="FLASH rubyfish\n").returncode, 0)
        self.assertEqual(self.flashed, order[order.index("boot"):])


class Backup(unittest.TestCase):
    def test_refuses_anything_but_reading(self):
        sys.path.insert(0, str(ROOT))
        import backup_partitions as b
        with mock.patch.object(b.subprocess, "run") as run:
            for args in (["reboot"], ["push", "a", "/b"], ["shell", "rm -rf /"], ["shell", "id; reboot"],
                         ["shell", "dd if=/dev/zero of=/dev/block/mmcblk0p1"],
                         ["exec-out", "dd if=/dev/block/mmcblk0p1 bs=1M of=/dev/block/mmcblk0p2"],
                         ["exec-out", "dd if=/dev/block/mmcblk0p1 bs=1M 2>/dev/null; reboot"]):
                with self.subTest(args), self.assertRaises(SystemExit):
                    b.run(SERIAL, args)
            run.assert_not_called()
            run.return_value.stdout = b""
            b.run(SERIAL, ["exec-out", "dd if=/dev/block/mmcblk0p1 bs=1M 2>/dev/null"], binary=True)
            self.assertEqual(run.call_args.args[0][:3], ["adb", "-s", SERIAL])


if __name__ == "__main__":
    unittest.main()
