//! Validate individual automatic qndb segments, including open USB snapshots.
use anyhow::{Context, Result, ensure};
use std::io::{BufRead, BufReader};
use std::{fs::File, path::Path};

#[derive(Default, Debug)]
struct Segment {
    rows: u64,
    pages: u64,
    previous: Option<i32>,
    initial: u64,
    increases: u64,
    decreases: u64,
    repeats: u64,
    jumps: u64,
    gaps: u64,
    reversals: u64,
    last_time: u64,
    ready: bool,
    ended: bool,
}

impl Segment {
    fn push(&mut self, line: &str) -> Result<()> {
        ensure!(!self.ended, "data after end");
        let mut fields = line.strip_suffix('\n').context("partial row")?.split('\t');
        let seq: u64 = fields.next().context("missing sequence")?.parse()?;
        let time: u64 = fields.next().context("missing time")?.parse()?;
        let kind = fields.next().context("missing kind")?;
        let value: i32 = fields.next().context("missing value")?.parse()?;
        ensure!(fields.next().is_none(), "extra fields");
        ensure!(
            seq == self.rows,
            "expected sequence {}, got {seq}",
            self.rows
        );
        ensure!(kind == "page" || value == 0, "unexpected payload");
        match kind {
            "begin" if seq == 0 => (),
            "ready" if seq > 0 && !self.ready => self.ready = true,
            "page" if self.ready => {
                self.pages += 1;
                // Numeric changes only. A view change can reset the page number.
                match self
                    .previous
                    .replace(value)
                    .map(|p| i64::from(value) - i64::from(p))
                {
                    None => self.initial += 1,
                    Some(1) => self.increases += 1,
                    Some(-1) => self.decreases += 1,
                    Some(0) => self.repeats += 1,
                    _ => self.jumps += 1,
                }
            }
            "gap" if self.ready => {
                self.previous = None;
                self.gaps += 1;
                self.ready = false;
            }
            "end" if seq > 0 => self.ended = true,
            _ => anyhow::bail!("unexpected event {kind}"),
        }
        self.reversals += u64::from(time < self.last_time);
        self.last_time = time;
        self.rows += 1;
        Ok(())
    }
}

pub fn check(path: &Path) -> Result<()> {
    let mut input = BufReader::new(File::open(path)?);
    let mut line = String::new();
    let mut segment = Segment::default();
    while input.read_line(&mut line)? > 0 {
        segment
            .push(&line)
            .with_context(|| format!("line {}", segment.rows + 1))?;
        line.clear();
    }
    ensure!(segment.rows > 0, "empty segment");
    println!(
        "Page signals: {}\nKnown gaps: {}\nClock reversals: {}\nExplicit stop: {}",
        segment.pages, segment.gaps, segment.reversals, segment.ended
    );
    println!(
        "Initial observations: {}\nUnit increases: {}\nUnit decreases: {}\nRepeats: {}\nJumps: {}",
        segment.initial, segment.increases, segment.decreases, segment.repeats, segment.jumps
    );
    ensure!(segment.ready, "listener was never ready or went offline");
    ensure!(segment.gaps == 0, "listener interruptions detected");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn separates_observations_from_transitions() -> Result<()> {
        let mut s = Segment::default();
        for (i, event) in [
            "begin 0", "ready 0", "page 4", "page 3", "page 4", "page 4", "page 12", "gap 0",
            "ready 0", "page 13",
        ]
        .iter()
        .enumerate()
        {
            s.push(&format!("{i}\t{i}\t{}\n", event.replace(' ', "\t")))?;
        }
        assert_eq!(
            (
                s.pages,
                s.initial,
                s.increases,
                s.decreases,
                s.repeats,
                s.jumps
            ),
            (6, 2, 1, 1, 1, 1)
        );
        Ok(())
    }

    #[test]
    fn rejects_discontinuities_and_keeps_repeated_pages() -> Result<()> {
        let mut s = Segment::default();
        s.push("0\t30\tbegin\t0\n")?;
        assert!(s.push("1\t31\tpage\t1\n").is_err());
        s.push("1\t31\tready\t0\n")?;
        s.push("2\t32\tpage\t1\n")?;
        s.push("3\t33\tpage\t1\n")?;
        assert!(s.push("5\t34\tpage\t2\n").is_err());
        assert!(s.push("4\t34\tpage\t2").is_err());
        s.push("4\t34\tgap\t0\n")?;
        assert!(s.push("5\t35\tpage\t1\n").is_err());
        s.push("5\t28\tready\t0\n")?;
        s.push("6\t29\tend\t0\n")?;
        assert!(s.push("7\t35\tpage\t1\n").is_err());
        assert_eq!((s.pages, s.gaps, s.reversals), (2, 1, 1));
        Ok(())
    }
}
