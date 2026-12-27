"""Receive a short session of ReadStats status reports on a trusted LAN."""
import argparse
import ipaddress
import json
from pathlib import Path
import re
import secrets
import socketserver
import time
import subprocess
import sys

# Only accept the exact fields sent by trial.sh. No file or command endpoints.
STATUS = re.compile(
    rb"(check|trial)/(registered|offline|unknown)/(found|missing)/"
    rb"(loaded|failsafe|unseen|unknown)/(yes|no|unknown)/(-|[0-9]{1,3})"
    rb"(?:/(normal|failsafe|both|none)/"
    rb"(unavailable|empty|present)/(failsafe|denied|registration|symbol|load|other|none))?"
)
FIELDS = ("kind", "service", "qndb", "library", "plugin_file", "signals",
          "module", "system_log", "error_hint")


def decode_status(payload):
    payload, has_auto, auto = payload.partition(b"/auto/")
    if has_auto and (not payload.startswith(b"check/") or
                     not re.fullmatch(rb"(listening|paused|off)/(-|[0-9]{1,10})", auto)):
        return None
    payload, separator, trace = payload.partition(b"/steps/")
    if separator and (not payload.startswith(b"trial/") or
                      not re.fullmatch(rb"empty|overflow|[sfbFrBu]{1,24}", trace)):
        return None
    match = STATUS.fullmatch(payload)
    if not match:
        return None
    result = {key: value.decode("ascii") for key, value in zip(FIELDS, match.groups())
            if value is not None}
    if has_auto:
        result["auto"], result["auto_signals"] = auto.decode("ascii").split("/")
    if separator:
        result["trace"] = trace.decode("ascii")
        result["matches_trial"] = trace == b"sfffffffffbb" and result["signals"] == "12"
    return result


def warning(event):
    if event.get("module") == "failsafe" and event["service"] != "registered":
        return "NickelDBus is in failsafe. Keep the Kobo logs."
    if event["service"] != "registered":
        return "Cannot confirm NickelDBus registration. Check the reader."
    if event["qndb"] == "missing":
        return "qndb is missing. ReadStats cannot start."
    if event.get("auto") in ("off", "paused"):
        return "Automatic capture is off or paused. Check Auto Status."
    if event["kind"] == "trial":
        trace = event.get("trace", "")
        if "u" in trace or trace == "overflow":
            return "Unrecognized page data. Check the trial log."
        if event["signals"] in ("0", "-"):
            return "No page signals confirmed. Check the trial log."
    return None


def notify_mac(message):
    # Pass a fixed local message as an argument, never as AppleScript source.
    try:
        subprocess.run(["/usr/bin/osascript", "-e", "on run argv", "-e",
                        'display notification (item 1 of argv) with title "ReadStats"',
                        "-e", "end run", message], check=True, timeout=3)
    except (OSError, subprocess.SubprocessError) as error:
        print(f"Notification unavailable: {error}", file=sys.stderr)


class Receiver(socketserver.TCPServer):
    allow_reuse_address = True

    def get_request(self):
        sock, addr = super().get_request()
        sock.settimeout(2)
        return sock, addr


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            line = self.rfile.readline(512).split()
            if len(line) != 3 or line[0] != b"GET":
                return
            for _ in range(32):
                header = self.rfile.readline(1024)
                if header == b"\r\n":
                    break
                if not header:
                    return
            else:
                return
            parts = line[1].split(b"/", 2)
            if len(parts) != 3 or parts[0] or not secrets.compare_digest(parts[1], self.server.key):
                return
            event = decode_status(parts[2])
            if not event:
                return
            event["received"] = int(time.time())
            alert = warning(event)
            if alert:
                event["warning"] = alert
            data = json.dumps(event)
            with self.server.output.open("a", encoding="ascii") as f:
                f.write(data + "\n")
            print(data, flush=True)
            self.wfile.write(b"HTTP/1.0 200 OK\r\nContent-Length: 2\r\nCache-Control: no-store\r\n\r\nOK")
            if alert and getattr(self.server, "notify", False):
                notify_mac(alert)
        except (ConnectionError, TimeoutError):
            return


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("address", type=ipaddress.IPv4Address)
    parser.add_argument("--pair", type=Path, help="write the reader endpoint file")
    parser.add_argument("--notify", action="store_true", help="show macOS notifications for unhealthy reports")
    args = parser.parse_args()
    if not any(args.address in ipaddress.ip_network(block) for block in
               ("10.0.0.0/8", "192.168.0.0/16", "172.16.0.0/12")):
        parser.error("Use a private LAN address")
    root = Path(__file__).resolve().parents[1] / "recordings"
    root.mkdir(mode=0o700, exist_ok=True)
    keyfile = root / "wifi.key"
    if not keyfile.exists():
        if not args.pair:
            parser.error("Use --pair on the first run")
        keyfile.touch(mode=0o600, exist_ok=False)
        keyfile.write_text(secrets.token_hex(24))
    key = keyfile.read_text().strip()
    if not re.fullmatch("[0-9a-f]{48}", key):
        parser.error("Invalid pairing key")
    with Receiver((str(args.address), 43827), Handler) as server:
        server.notify = args.notify
        server.key = key.encode()
        server.output = root / "wifi.jsonl"
        server.timeout = 1
        if args.pair:
            args.pair.write_text(f"http://{args.address}:43827/{key}\n")
        print(f"Listening on {args.address}:43827 for 10 minutes", flush=True)
        end = time.monotonic() + 600
        while time.monotonic() < end:
            server.handle_request()


if __name__ == "__main__":
    main()
