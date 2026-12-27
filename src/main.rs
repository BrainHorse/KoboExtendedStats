mod auto;
mod journal;
mod nickel;

use anyhow::{Context, Result, bail};
use journal::{Event, Record};
use std::io::Write;
use std::path::Path;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

const HELP: &str = "ReadStats 0.1.0 — NickelDBus diagnostics
  readstats capture NEW_FILE     Record until USB connection (Kobo only)
  readstats demo NEW_FILE        Write a synthetic diagnostic run
  readstats check-auto FILE      Validate a background TSV segment
  readstats check FILE           Validate and summarize a run";

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.is_empty() || (args.len() == 1 && (args[0] == "--help" || args[0] == "-h")) {
        println!("{HELP}");
        return Ok(());
    }
    let [cmd, file] = args.as_slice() else {
        bail!("{HELP}")
    };
    let path = Path::new(file);
    match cmd.to_str() {
        Some("check-auto") => auto::check(path),
        Some("check") => journal::check(path),
        Some("demo") => {
            let mut writer = journal::create(path)?;
            for (i, (elapsed, event)) in [
                (
                    0,
                    Event::Start {
                        view: "HomePageView".into(),
                        version: "demo".into(),
                    },
                ),
                (
                    500,
                    Event::View {
                        view: "ReadingView".into(),
                    },
                ),
                (1000, Event::Page { page: 7 }),
                (31000, Event::Page { page: 8 }),
                (31500, Event::Page { page: 8 }),
                (35000, Event::Page { page: 7 }),
                (36000, Event::Usb),
            ]
            .into_iter()
            .enumerate()
            {
                Record::new(i as u64, 1_800_000_000_000 + elapsed, elapsed, event)
                    .write(&mut writer)?;
            }
            writer.sync_all()?;
            journal::check(path)
        }
        Some("capture") => capture(path),
        _ => bail!("{HELP}"),
    }
}

fn capture(path: &Path) -> Result<()> {
    let conn = zbus::blocking::Connection::system().context("connecting to the system bus")?;
    let proxy = nickel::proxy(&conn)?;
    // Subscribe before enabling notifications so the first signal is queued.
    let signals = proxy.receive_all_signals()?;
    let version: String = proxy.call("ndbVersion", &())?;
    let view: String = proxy.call("ndbCurrentView", &())?;
    let mut file = journal::create(path)?;
    let start = Instant::now();
    let mut seq = 0;
    let mut save = |event| {
        let elapsed = start.elapsed().as_millis() as u64;
        let utc = SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis() as u64;
        Record::new(seq, utc, elapsed, event).write(&mut file)?;
        file.sync_data()?;
        seq += 1;
        Ok::<(), anyhow::Error>(())
    };
    save(Event::Start { view, version })?;
    writeln!(std::io::stderr(), "Recording to {}", path.display())?;
    for signal in signals {
        if let Some(event) = nickel::decode(&signal)? {
            let done = matches!(event, Event::Usb);
            save(event)?;
            if done {
                return Ok(());
            }
        }
    }
    bail!("signal stream ended before USB connection")
}
