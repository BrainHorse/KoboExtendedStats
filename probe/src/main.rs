//! Short, supervised NickelDBus page trial. Input: one qndb result per line.
#![cfg_attr(target_arch = "arm", no_std, no_main)]
use core::fmt::{self, Write};

#[derive(Default)]
struct Trial {
    previous: Option<i32>,
    count: u32,
    // At most 24 one-shot subscriptions per trial.
    trace: [u8; 24],
    used: usize,
    overflow: bool,
}

impl Trial {
    fn mark(&mut self, step: u8) {
        if self.used < self.trace.len() {
            self.trace[self.used] = step;
            self.used += 1;
        } else {
            self.overflow = true;
        }
    }

    fn trace(&self) -> &str {
        if self.overflow {
            return "overflow";
        }
        if self.used == 0 {
            return "empty";
        }
        core::str::from_utf8(&self.trace[..self.used]).unwrap()
    }

    fn record(&mut self, line: &str, output: &mut impl Write) -> fmt::Result {
        let line = line.trim();
        if line.is_empty() {
            return Ok(());
        }
        let value = line.strip_prefix("rvPageChanged ").unwrap_or(line).trim();
        let Ok(page) = value.parse::<i32>() else {
            self.mark(b'u');
            self.previous = None;
            return writeln!(output, "Unparsed: {line}");
        };
        self.count += 1;
        write!(output, "Signal {}: page {}", self.count, page)?;
        if let Some(prev) = self.previous {
            let delta = i64::from(page) - i64::from(prev);
            self.mark(match delta {
                1 => b'f',
                -1 => b'b',
                0 => b'r',
                2.. => b'F',
                _ => b'B',
            });
            write!(output, " (delta {delta:+})")?;
        } else {
            self.mark(b's');
        }
        self.previous = Some(page);
        writeln!(output)
    }
}

fn run(
    mut read: impl FnMut(&mut [u8]) -> Result<usize, fmt::Error>,
    out: &mut impl Write,
) -> fmt::Result {
    writeln!(out, "ReadStats probe 0.2")?;
    let mut trial = Trial::default();
    let mut line = [0; 512];
    let mut used = 0;
    loop {
        let n = read(&mut line[used..])?;
        if n == 0 {
            break;
        }
        used += n;
        while let Some(end) = line[..used].iter().position(|b| *b == b'\n') {
            trial.record(
                core::str::from_utf8(&line[..end]).map_err(|_| fmt::Error)?,
                out,
            )?;
            line.copy_within(end + 1..used, 0);
            used -= end + 1;
        }
        if used == line.len() {
            return Err(fmt::Error);
        }
    }
    if used != 0 {
        return Err(fmt::Error);
    }
    writeln!(out, "Trace: {}", trial.trace())?;
    writeln!(out, "End: {} page signals", trial.count)
}

#[cfg(not(target_arch = "arm"))]
fn main() {
    use std::io::Read;
    let mut log = String::new();
    run(
        |buf| std::io::stdin().read(buf).map_err(|_| fmt::Error),
        &mut log,
    )
    .unwrap();
    print!("{log}");
}

// Linux ARM EABI. Only stdin, stdout and process exit are needed.
// This freestanding build has no runtime dependency on Kobo's libc.
#[cfg(target_arch = "arm")]
mod linux {
    use super::*;
    use core::arch::asm;
    fn io(call: usize, fd: usize, ptr: *const u8, len: usize) -> Result<usize, fmt::Error> {
        let mut result: isize;
        loop {
            // SAFETY: the two callers pass live slices for the duration of the
            // syscall. Only read(0) writes into memory, using an exclusive slice.
            unsafe {
                asm!("svc 0",in("r7") call,inlateout("r0") fd=>result,in("r1") ptr,in("r2") len,options(nostack))
            };
            if result != -4 {
                break;
            }
        }
        usize::try_from(result).map_err(|_| fmt::Error)
    }
    struct Output;
    impl Write for Output {
        fn write_str(&mut self, s: &str) -> fmt::Result {
            let mut buf = s.as_bytes();
            while !buf.is_empty() {
                let n = io(4, 1, buf.as_ptr(), buf.len())?;
                if n == 0 {
                    return Err(fmt::Error);
                }
                buf = &buf[n..];
            }
            Ok(())
        }
    }
    fn exit(code: usize) -> ! {
        // SAFETY: Linux exit takes an integer status and never returns.
        unsafe { asm!("svc 0",in("r7") 1usize,in("r0") code,options(noreturn)) }
    }
    #[panic_handler]
    fn panic(_: &core::panic::PanicInfo) -> ! {
        exit(2)
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn _start() -> ! {
        let r = run(|buf| io(3, 0, buf.as_mut_ptr(), buf.len()), &mut Output);
        exit(usize::from(r.is_err()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn trial_trace_is_bounded_and_breaks_at_unknown_values() {
        let mut trial = Trial::default();
        let mut output = String::new();
        assert_eq!(trial.trace(), "empty");
        for page in ["1", "3", "0", "?", "4", "5"] {
            trial.record(page, &mut output).unwrap();
        }
        assert_eq!(trial.trace(), "sFBusf");
        for _ in 0..19 {
            trial.record("5", &mut output).unwrap();
        }
        assert_eq!(trial.trace(), "overflow");
    }

    #[test]
    fn qndb_page_output_and_chapter_jumps() {
        let mut trial = Trial::default();
        let mut output = String::new();
        for page in [2, 3, 4, 5, 6, 7, 8, 1, 2, 1, 8] {
            trial
                .record(&format!("rvPageChanged {page}"), &mut output)
                .unwrap();
        }
        assert_eq!(trial.count, 11);
        assert_eq!(trial.trace(), "sffffffBfbF");
        for bad in [
            "other 42",
            "rvPageChanged 1 2",
            "rvPageChanged",
            "rvPageChanged42",
        ] {
            trial.record(bad, &mut output).unwrap();
        }
        assert_eq!(trial.count, 11);
        assert_eq!(trial.previous, None);
    }

    #[test]
    fn partial_reads_repeats_and_reversals() {
        let mut data = b"10\n11\n11\n10\nunknown\n".iter();
        let mut out = String::new();
        run(
            |buf| match data.next() {
                Some(b) => {
                    buf[0] = *b;
                    Ok(1)
                }
                None => Ok(0),
            },
            &mut out,
        )
        .unwrap();
        assert_eq!(
            out,
            "ReadStats probe 0.2\nSignal 1: page 10\nSignal 2: page 11 (delta +1)\nSignal 3: page 11 (delta +0)\nSignal 4: page 10 (delta -1)\nUnparsed: unknown\nTrace: sfrbu\nEnd: 4 page signals\n"
        );
    }
}
