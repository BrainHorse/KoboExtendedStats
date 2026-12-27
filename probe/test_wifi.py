"""Loopback integration tests for the actual shell sender and Mac receiver."""
import json
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

from wifi import Handler, Receiver, decode_status, warning


class TestReports(unittest.TestCase):
    def test_health(self):
        fail = decode_status(b"check/offline/found/failsafe/no/-/failsafe/present/failsafe")
        self.assertIn("failsafe", warning(fail))
        self.assertIsNone(warning(decode_status(b"trial/registered/found/loaded/unknown/13/steps/srfffffffffbb")))
        self.assertIn("Unrecognized", warning(decode_status(b"trial/registered/found/loaded/unknown/0/steps/uu")))
        self.assertIn("registration", warning(decode_status(b"trial/unknown/found/loaded/unknown/3/steps/sff")))

    def test_wire_compatibility(self):
        old = b"check/offline/found/loaded/yes/-"
        self.assertEqual(decode_status(old)["library"], "loaded")
        msg = b"check/offline/found/failsafe/no/-/failsafe/present/failsafe"
        self.assertEqual(decode_status(msg)["error_hint"], "failsafe")
        self.assertIsNone(decode_status(msg + b"/raw-log"))
        self.assertIsNone(decode_status(old + b"/normal/present/private"))

    def test_auto(self):
        prefix = b"check/registered/found/loaded/yes/-/normal/present/none/auto/"
        live = decode_status(prefix + b"listening/1234")
        self.assertEqual(live["auto_signals"], "1234")
        self.assertIsNone(warning(live))
        self.assertIn("paused", warning(decode_status(prefix + b"off/-")))
        self.assertIsNone(decode_status(prefix + b"listening/private"))

    def test_trial_pattern(self):
        prefix = b"trial/registered/found/loaded/unknown/12/steps/"
        for trace in (b"sffffffffrbb", b"sffffffffFbb", b"empty", b"overflow"):
            self.assertFalse(decode_status(prefix + trace)["matches_trial"])
        for bad in (b"secret", b"f"*25, b"s/extra", b""):
            self.assertIsNone(decode_status(prefix + bad))

    def test_check_and_save(self):
        with tempfile.TemporaryDirectory() as tmp, Receiver(("127.0.0.1", 0), Handler) as server:
            root = Path(tmp)
            server.output = root / "reports.jsonl"
            server.key = b"fixture"
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            self.addCleanup(server.shutdown)
            fn = Path(__file__).with_name("trial.sh").read_text()
            fn = fn.replace("base=/mnt/onboard/.adds/readstats", f'base="{root}"')
            fn = fn.replace("dir=/tmp/readstats-trial", f'dir="{root}/state"')
            script = root / "trial.sh"
            script.write_text(fn)
            script.write_text(fn.replace("reply=$(dbus-send", "reply=$(false"))
            host = f"http://127.0.0.1:{server.server_address[1]}/"
            endpoint = root / "wifi.url"
            endpoint.write_text(host + "wrong")
            def run(cmd):
                return subprocess.check_output(["sh", str(script), cmd], text=True)
            self.assertIn("Wi-Fi failed",run("check"))
            self.assertTrue(list(root.glob("check-*.log")))
            self.assertFalse(server.output.exists())
            (root / "auto.sh").write_text("echo 'Auto: listening'\necho 'Page signals: 37'\n")
            endpoint.write_text(host + "fixture")
            self.assertIn("received by Mac",run("check"))
            state = root / "state"
            state.mkdir()
            (state / "status").write_text("private book\nNickelDBus: registered\n")
            (state / "pages").write_text("")
            probe = state / "probe"
            probe.write_text("#!/bin/sh\necho 'Trace: sfffffffffbb'\necho 'End: 12 page signals'\n")
            probe.chmod(0o700)
            self.assertIn("received by Mac",run("save"))
            received = server.output.read_text()
            self.assertNotIn("private book",received)
            check, trial = map(json.loads,received.splitlines())
            self.assertEqual(check["kind"],"check")
            self.assertIn("error_hint", check)
            self.assertEqual(check["auto_signals"], "37")
            self.assertEqual(trial["signals"],"12")
            self.assertTrue(trial["matches_trial"])
            self.assertEqual(trial["service"],"unknown")
            self.assertIn("registration", trial["warning"])
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    unittest.main()
