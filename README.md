# ReadStats

An experimental, offline Rust recorder for Kobo readers running Nickel.
The first milestone is to establish which page and view changes reach a
collector during normal reading. The long-term goal is a replayable reading
history for personal year-end reports.

**Status** Experimental. The [automatic mode](probe/README.md#automatic-mode)
uses qndb on the reader and a Rust segment checker on the host. Enable it once
per boot. Battery impact, USB handling and signal coverage need hardware tests.
Book identification and reading-time estimates are still pending.

## Try it without a reader

With a recent stable Rust toolchain, run these commands from the project root.

```sh
cargo run --locked -- demo sample.jsonl
cargo run --locked -- check sample.jsonl
```

The example writes seven synthetic records, including four page signals
(7 → 8 → 8 → 7), one view change and a USB stop. The checker reports one
consecutive repeat. Both commands print the same summary. Choose a fresh
filename for every run. The recorder refuses to overwrite a file.

## What gets recorded

The collector connects to the system bus through
[NickelDBus](https://shermp.github.io/NickelDBus/). It subscribes before
calling [ndbCurrentView](https://shermp.github.io/NickelDBus/ndb-ndbdbus.html),
which enables page and view notifications.

| Journal event | Source | Payload |
| --- | --- | --- |
| start | ndbVersion and ndbCurrentView | NickelDBus version and initial view |
| view | ndbViewChanged | View class name |
| page | rvPageChanged | Signed page number |
| usb | pfmAboutToConnect | End of capture |

Each UTF-8 JSON line contains schema version 1, a zero-based sequence number,
Unix time in milliseconds, elapsed milliseconds from a monotonic clock and
one event. Timestamps reflect receipt by the recorder. The collector requests
a data sync after each record. This trades battery life for easier diagnosis
during short trials. The device may suspend between signals.

The checker returns a nonzero exit code for an empty, malformed, truncated or
unfinished journal, unexpected schema, broken sequence, decreasing elapsed
time or events after the USB stop. It reports wall-clock reversals separately.
A valid sequence proves continuity only **after receipt**. It cannot reveal
signals that Nickel never emitted or that were lost before recording.
A page number can repeat, jump or reset when the book or layout changes.

The recorder does not read the Kobo database, book files, titles or annotation
text. Timing and navigation patterns can still be sensitive. Keep real journals
private and use synthetic examples for bug reports.

## First device trial

The candidate target for the Kobo Libra 2 is ARMv7 Linux with static musl.
The CI workflow builds a diagnostic artifact. For a local Linux build with
the ARM hard-float GCC cross linker installed, run:

```sh
rustup target add armv7-unknown-linux-musleabihf
export CARGO_TARGET_ARMV7_UNKNOWN_LINUX_MUSLEABIHF_LINKER=arm-linux-gnueabihf-gcc
RUSTFLAGS='-C target-feature=+crt-static' cargo build --locked --release --target armv7-unknown-linux-musleabihf
file target/armv7-unknown-linux-musleabihf/release/readstats
```

Confirm the binary is a statically linked 32-bit ARM executable before use.
The trial requires a working NickelDBus installation and a way to run a
command on the reader. Use a short supervised run first. Keep the executable
and working directory off the USB-exported volume during capture.

1. Copy the executable to `.adds/readstats/readstats` on the mounted reader.
   Eject the reader. From a device shell, run the following commands.

   ```sh
   cd /tmp
   cp /mnt/onboard/.adds/readstats/readstats /tmp/readstats
   chmod 700 /tmp/readstats
   ./readstats capture /mnt/onboard/.adds/readstats/trial-01.jsonl
   ```

2. Wait for the recording message. Open a test book and note the initial page.
   Move forward ten times and back twice, pausing between actions. Return home.
3. Connect USB and accept the connection. The collector should stop on
   pfmAboutToConnect. Copy the journal to the host and run
   `cargo run --locked -- check trial-01.jsonl`. Keep the original file.
4. Compare the ordered page values with the twelve actions. Record additional
   signals on opening, missing signals, repeats and the final USB event.
   Inspect each discrepancy before calculating durations.
5. Repeat with a new filename for EPUB and KEPUB, sleep/wake, a font-size
   change and a book switch. Log firmware and NickelDBus versions with each
   result. If USB stop is missing, treat the run as incomplete and investigate
   before enabling unattended use.

## Development

```sh
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
# Optional integration test on Linux with a private D-Bus daemon
dbus-run-session -- cargo test --locked --test system_bus -- --ignored
```

The integration test points the child process at an isolated session bus and
uses a fake NickelDBus service. CI runs it separately. The next milestones
are device validation, reliable book attribution, recovery across sleep and
USB, and replay into derived SQLite statistics.

For a short NickelMenu trial using qndb, see the [ARM probe](probe/README.md).
