# Supervised page trial

This small Linux ARM EABI probe works separately from the main collector.
NickelMenu starts a shell listener that calls NickelDBus through qndb.
The Rust executable parses the recorded page numbers on Save. It reports
repeats and signed deltas and retains unrecognized lines for diagnosis.
The parser accepts both bare integers and the `rvPageChanged 42` format
observed with qndb 0.2.0. Page numbers may reset at chapter boundaries.
A jump records a numeric delta only. It cannot establish reading direction
or the number of pages read across chapters.

This test cannot validate the zbus client, USB stop, battery use or reliable
continuous capture. Each qndb invocation creates a short subscription gap.

## Automatic mode

Install the regular trial files below, plus `auto.sh` in `.adds/readstats`
and `nm-auto` in `.adds/nm/readstats-auto`. Use **Enable Auto** on the
home screen once after power-on. Leave it enabled across books and sleep.
**Auto Status** shows the worker state and the page signal count since enable.
**Check** also includes that status in the paired Wi-Fi report. The worker
itself makes no network requests. **Disable Auto** requests a stop at the
next signal or timeout. Wait for **Auto Status** to report off before
re-enabling. A full reboot clears the worker. No boot files are changed.

The worker launches from temporary storage and appends each event separately
to `.adds/readstats/auto-*.tsv`. Keep those private. Columns are zero-based
sequence, Unix seconds at receipt, event and signed page number (zero for
control events). Each segment starts with begin. Ready follows NickelDBus
initialization. Gap marks a detected interruption. End marks explicit stop.
Run `cargo run --locked -- check-auto PATH` on a copy. The checker accepts
open segments because USB export or shutdown can interrupt them. It reports
known gaps, malformed rows and unready listeners as failures. A clean check
cannot exclude missed signals or a lost tail after unexpected power loss.

The worker checks the USB volume mount before writing and keeps no journal
descriptor open between events. It opens a new segment on an observed
remount. A 60-second idle timeout rechecks the service. The helper uses
one-shot qndb subscriptions with small gaps between calls. It does not infer
books, direction, unique pages, sessions or reading time. Validate normal
reading, sleep, rapid turns and USB cycles separately on each firmware.

Run `python3 -B probe/test_auto.py` for a disposable worker simulation.

## Build and test

On a Rust host with the ARM core libraries available:

```sh
rustup target add armv7a-none-eabi
RUSTFLAGS='-C relocation-model=static -C link-arg=-static' cargo build --manifest-path probe/Cargo.toml --release --locked --target armv7a-none-eabi
cargo test --manifest-path probe/Cargo.toml --locked
sh probe/test.sh
```

Alternatively use nightly with rust-src and add
`-Zbuild-std=core -Zbuild-std-features=compiler-builtins-mem` to the cross build.
The bare-metal target supplies code generation and core only. The executable
calls Linux read, write and exit directly. Verify a static ARM ELF with
`file` before deployment. The host test uses a mock qndb.

## Trial

1. On a Kobo with NickelMenu and NickelDBus, place the release binary
   `readstats-probe` and `trial.sh` in `.adds/readstats/`. Copy `nm-readstats`
   to `.adds/nm/readstats` without replacing any existing config.
2. Safely eject. Select **ReadStats - Check** in the home menu. This asks
   the bus daemon whether the service name is registered. An offline result
   means the trial cannot start. An unknown result means the check itself
   was unavailable. The library check is a filename heuristic.
   Open a KEPUB away from the first and last pages of a chapter.
   In the reader overflow menu select **ReadStats - Start**. Wait for the
   ready toast to disappear. If the menu is missing, restart the reader once.
3. Turn ten pages forward, then two back, spacing the actions three seconds
   apart. Avoid changes in layout. Listening ends after 24 signals or a
   45-second gap. A page value can repeat or jump.
4. Choose **ReadStats - Save** before reconnecting. The log in
   `.adds/readstats/trial-*.log` contains device architecture, version,
   initial view, timestamps, raw page responses and the Rust summary.
   If Start showed no toast, skip the turns and use Save to retrieve diagnostics.
5. Check the first ten signals and the two reversals against your actions.
   A count of twelve alone cannot rule out missed signals and duplicates.

No boot hooks are installed. To uninstall, remove only the menu file and
the two files added to the readstats directory. Preserve logs if needed.
Temporary copies in /tmp disappear on reboot.

## USB diagnostics

Select **ReadStats - Check** once, wait for the save confirmation and reconnect
over USB. No page turns or separate Save step are needed. Check reports under
`.adds/readstats/check-*.log` contain the bus registration, client and library
checks, plugin filenames and up to 15 matching system log lines. Keep them
private. Detection by filename cannot prove that a plugin is missing.

Run `python3 probe/watch.py` on macOS to show the latest check or trial.
Run `python3 probe/watch.py --wait` before ejecting to wait for new logs
on the next USB connection. Pass `--directory PATH` for another mount location.

## Optional Wi-Fi status reports

Use a trusted private network. The Mac accepts a small fixed set of fields
over **unencrypted HTTP** for ten minutes. The random pairing token travels
in the request path, so other network participants could capture and replay
it. This is a debugging aid. It exposes no remote shell or file browser.

With the reader connected by USB and the scripts installed, replace LAN_IP
with the Mac's private IPv4 address and run:

```sh
python3 probe/wifi.py LAN_IP --pair /Volumes/KOBOeReader/.adds/readstats/wifi.url
```

Safely eject. Connect the reader to the same Wi-Fi and choose **ReadStats -
Check**. The Mac listens on the specified address, TCP port 43827. Check
and Save first write the USB report, then use curl or wget to send status
codes for the service, client, library, plugin file and signal count.
The receiver prints accepted reports and appends them to the ignored file
`recordings/wifi.jsonl`. A successful transfer shows **Wi-Fi: received by Mac**.
If delivery fails, the original report remains on the reader. There is no
automatic retry. Guest Wi-Fi isolation and firewalls can block delivery.

Restart with `python3 probe/wifi.py LAN_IP` when needed. Pair again over USB
after an IP change. The endpoint stays on the reader until you remove
`.adds/readstats/wifi.url`. Remove that file to disable sending. Keep both
the endpoint and `recordings/wifi.key` private. Run the sender and receiver
tests with `python3 -B probe/test_wifi.py`.

### Interpreting startup diagnostics

Check reports distinguish a normal plugin, a failsafe copy, both files and
neither. The library field describes the mapping seen in the running process.
The module field describes files on disk. Neither alone proves that D-Bus
registration succeeded. A failsafe mapping together with an offline service
and the log message "lib was loaded from the failsafe" indicates that
NickelHook stopped initialization. It does not explain the original failure.

The receiver accepts both the original six fields and extended checks.
Only the module state, log availability and a fixed error category are added.
The category is a heuristic from recent matching messages and may be stale.
The full matching log lines stay on the reader for USB inspection.

## Export NickelDBus before troubleshooting

Place `backup.sh` next to `trial.sh` and install the matching menu file. Select
**ReadStats - Backup** from the home screen. It copies libndb.so and/or
libndb.so.failsafe from known plugin directories, plus qndb and the version
marker if available. The script compares the files on the reader and writes
a COMPLETE marker only on success. It never renames or loads a plugin.

Copy the new `.adds/readstats/backup-*` directory to private storage over USB.
Keep paths.tsv and verify SHA256SUMS if available. This is a plugin export,
not a system image. Never commit a device export or the pairing key.

### Trial trace

Save sends up to 24 transition codes with the signal count. No page numbers
or timestamps from the book are sent. The first observed page is `s`, unit
steps are `f` and `b`, larger jumps are `F` and `B`, repeats are `r`, and an
unparsed response is `u`. Invalid input breaks the chain. For ten forward
and two backward turns, the expected trace is `sfffffffffbb` (nine measured
increases and two decreases). There is no starting page sample to check the
first direction. A match describes the observed pattern only.

## Optional supervised recovery

Use only for a diagnosed NickelDBus 0.2.0 failsafe in the main imageformats
directory. A retry can trigger the original failure again. Keep a verified
off-device backup first. The default menu excludes recovery.

Install `restore.sh` beside `trial.sh`. In a separate temporary NickelMenu
file, replace BACKUP_ID with the numeric suffix after `backup-` (including
the hyphen), and SHA256 with the lowercase digest of the independently
verified `main-libndb.so.failsafe.bin`.

```text
menu_item :main :ReadStats - Restore NickelDBus :cmd_output :9000:/bin/sh /mnt/onboard/.adds/readstats/restore.sh BACKUP_ID SHA256
```

Only a manual tap attempts recovery. The script checks both files against
the digest, records a persistent restore-attempted directory, then renames
the existing system library in place. It never loads a library from USB.
After "Library renamed", power off and on and run Check. If recovery stops
or failsafe returns, inspect the logs before any further changes. Remove
the temporary menu file and script at the next USB connection.

## Capture warnings

Install the matching `nm-readstats` and `trial.sh` together. Start first checks
the system bus for the NickelDBus name, qndb availability, the probe file and
any pending trial. NickelMenu runs this step synchronously without calling
Nickel methods. On failure it runs the blocked action, which saves a check
report and shows the warning through NickelMenu even when NickelDBus is down.
A registered name alone does not establish that methods or signals work.
Wait for the ready toast. If it never appears, run Save to inspect startup.

Save checks service availability again. A failure at that point leaves the
recorded signals intact and flags possible gaps. Neither check monitors the
interval between them. A silent reader, a stopped collector or a missing
report cannot trigger a remote warning on its own.

On a Mac, add `--notify` to the Wi-Fi receiver command to request notifications
for unhealthy reports during its ten-minute window. macOS may suppress them.
The JSON log also contains a warning for such reports. A different sequence
of turns alone does not trigger an alert.

If the service is offline and only a failsafe library remains, preserve the
check log before rebooting. The filename alone does not identify which
startup step failed. Never schedule automatic retries of plugin recovery.
