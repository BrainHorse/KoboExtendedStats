use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use std::{
    fs::File,
    io::{BufRead, BufReader, Write},
    path::Path,
};

#[derive(Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Event {
    Start { view: String, version: String },
    Page { page: i32 },
    View { view: String },
    Usb,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Record {
    schema: u8,
    seq: u64,
    utc_ms: u64,
    elapsed_ms: u64,
    event: Event,
}

impl Record {
    pub fn new(seq: u64, utc_ms: u64, elapsed_ms: u64, event: Event) -> Self {
        Self {
            schema: 1,
            seq,
            utc_ms,
            elapsed_ms,
            event,
        }
    }
    pub fn write(&self, file: &mut File) -> Result<()> {
        let mut bytes = serde_json::to_vec(self)?;
        bytes.push(b'\n');
        file.write_all(&bytes)?;
        Ok(())
    }
}

pub fn create(path: &Path) -> Result<File> {
    let mut opts = File::options();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    opts.write(true)
        .create_new(true)
        .open(path)
        .with_context(|| format!("creating {} (a new file is required)", path.display()))
}

pub fn check(path: &Path) -> Result<()> {
    let mut reader =
        BufReader::new(File::open(path).with_context(|| format!("opening {}", path.display()))?);
    let mut buf = String::new();
    let (mut count, mut pages, mut views, mut repeats, mut backwards) = (0u64, 0, 0, 0, 0);
    let (mut elapsed, mut utc, mut last_page, mut ended) = (0, 0, None, false);
    loop {
        buf.clear();
        if reader.read_line(&mut buf)? == 0 {
            break;
        }
        let line = count + 1;
        ensure!(!ended, "line {line}: data after USB stop");
        ensure!(buf.ends_with('\n'), "line {line}: incomplete final record");
        let r: Record = serde_json::from_str(&buf).with_context(|| format!("line {line}"))?;
        ensure!(r.schema == 1, "line {line}: unknown schema");
        ensure!(
            r.seq == count,
            "line {line}: expected sequence {count}, found {}",
            r.seq
        );
        ensure!(
            r.elapsed_ms >= elapsed,
            "line {line}: elapsed time decreased"
        );
        ensure!(
            (count == 0) == matches!(r.event, Event::Start { .. }),
            "line {line}: expected one start at line 1"
        );
        if r.utc_ms < utc {
            backwards += 1
        }
        match r.event {
            Event::Start { version, .. } => println!("Source: {version}"),
            Event::Page { page } => {
                pages += 1;
                if last_page == Some(page) {
                    repeats += 1
                }
                last_page = Some(page);
            }
            Event::View { .. } => {
                views += 1;
                last_page = None;
            }
            Event::Usb => ended = true,
        }
        elapsed = r.elapsed_ms;
        utc = r.utc_ms;
        count += 1;
    }
    ensure!(count > 0, "empty journal");
    println!(
        "Records: {count}\nPage signals: {pages}\nConsecutive repeats: {repeats}\nView signals: {views}\nClock reversals: {backwards}\nLast elapsed (ms): {elapsed}"
    );
    ensure!(ended, "incomplete capture: no USB stop");
    println!("USB stop: yes");
    Ok(())
}
