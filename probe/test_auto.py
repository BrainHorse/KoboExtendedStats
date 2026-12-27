"""Run the deployed worker with disposable storage, synthetic mounts and qndb."""
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


class Auto(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name)
        self.base = root / "volume"
        self.base.mkdir()
        self.state = root / "state"
        self.script = self.base / "auto.sh"
        source = Path(__file__).with_name("auto.sh").read_text()
        source = source.replace("base=/mnt/onboard/.adds/readstats", f"base={self.base}")
        source = source.replace("state=/tmp/readstats-auto", f"state={self.state}")
        source = source.replace("/proc/self/mountinfo", str(root / "mounts"))
        source = source.replace("/proc/$pid/cmdline", str(root / "cmdline"))
        (root / "cmdline").write_bytes(str(self.state / "worker.sh").encode() + b"\0")
        source = source.replace("sleep 5", "sleep 0.1").replace("sleep 15", "sleep 0.1")
        self.script.write_text(source)
        self.mount(1)
        self.env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", FIXTURE=str(root))
        mock = root / "qndb"
        mock.write_text('''#!/bin/sh
case "$*" in
    *ndbCurrentView*) test ! -f "$FIXTURE/down" || exit 1; echo ReadingView ;;
    *mwcToast*) exit 0 ;;
    *rvPageChanged*)
        while [ ! -s "$FIXTURE/event" ]; do
            [ ! -f stop ] || exit 1
            sleep 0.02
        done
        read -r value < "$FIXTURE/event"
        mv "$FIXTURE/event" "$FIXTURE/last"
        case "$value" in
            error) exit 1 ;;
            idle) echo "timeout expired after 60000"; exit 1 ;;
            *) echo "rvPageChanged $value" ;;
        esac ;;
    *) exit 2 ;;
esac
''')
        mock.chmod(0o700)
        self.worker = subprocess.Popen(["sh", self.script, "enable"], env=self.env)
        self.addCleanup(self.stop)
        self.wait("listening")

    def mount(self, idx):
        f = self.root / "mounts"
        f.write_text(f"{idx} 0 0:0 / /mnt/onboard rw 0\n" if idx else "")

    def call(self, operation):
        return subprocess.check_output(["sh", self.script, operation], env=self.env, text=True, timeout=3)

    def stop(self):
        if self.worker.poll() is None:
            (self.state / "stop").touch()
            self.worker.wait(timeout=4)

    def wait(self, text):
        for _ in range(120):
            status = self.call("status")
            if text in status:
                return
            time.sleep(0.02)
        self.fail(f"Expected {text}, got {status}")

    def emit(self, value):
        tmp = self.root / "next"
        tmp.write_text(f"{value}\n")
        tmp.replace(self.root / "event")
        for _ in range(200):
            if not (self.root / "event").exists():
                return
            time.sleep(0.01)
        self.fail("event was not consumed")

    def test_across_sessions(self):
        self.call("enable")
        self.emit("idle")
        for page in range(1, 28):
            self.emit(page)
        self.wait("Page signals: 27")
        (self.root / "down").touch()
        self.emit("error")
        self.wait("NickelDBus unavailable")
        (self.root / "down").unlink()
        self.wait("listening")
        self.mount(0)
        self.emit(99)
        self.wait("paused for USB")
        self.mount(2)
        self.wait("listening")
        self.emit(5)
        self.wait("Page signals: 28")
        self.call("disable")
        self.assertEqual(self.worker.wait(timeout=3), 0)
        logs = list(self.base.glob("auto-*.tsv"))
        self.assertEqual(len(logs), 2)
        data = "".join(p.read_text() for p in logs)
        self.assertEqual(data.count("\tpage\t"), 28)
        self.assertNotIn("\tpage\t99", data)
        self.assertEqual(data.count("\tgap\t"), 1)
        self.assertIn("\tend\t", data)

    def test_bad_output(self):
        self.emit("bad")
        self.assertNotEqual(self.worker.wait(timeout=3), 0)
        self.wait("Unexpected page data")


if __name__ == "__main__":
    unittest.main()
