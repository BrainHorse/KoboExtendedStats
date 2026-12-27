use std::{
    fs,
    path::Path,
    process::{Command, Output},
};
use tempfile::tempdir;

fn run(cmd: &str, path: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_readstats"))
        .arg(cmd)
        .arg(path)
        .output()
        .unwrap()
}

#[test]
fn replay_is_deterministic_and_never_overwrites() {
    let tmp = tempdir().unwrap();
    let p = tmp.path().join("demo.jsonl");
    let demo = run("demo", &p);
    assert!(demo.status.success());
    let orig = fs::read(&p).unwrap();
    let replay = run("check", &p);
    assert!(replay.status.success());
    assert_eq!(demo.stdout, replay.stdout);
    let report = String::from_utf8(replay.stdout).unwrap();
    assert!(report.contains("Page signals: 4\nConsecutive repeats: 1"));
    assert!(!run("demo", &p).status.success());
    assert_eq!(orig, fs::read(&p).unwrap());
}

#[test]
fn damaged_or_unfinished_runs_fail_loudly() {
    let tmp = tempdir().unwrap();
    let p = tmp.path().join("test.jsonl");
    assert!(run("demo", &p).status.success());
    let data = fs::read_to_string(&p).unwrap();
    let lines: Vec<_> = data.split_inclusive('\n').collect();
    for (bad, reason) in [
        (String::new(), "empty journal"),
        (data.trim_end().into(), "incomplete final record"),
        (lines[..6].concat(), "no USB stop"),
        (format!("{data}{}", lines[6]), "data after USB stop"),
        (data.replace(lines[2], ""), "expected sequence 2"),
        (
            data.replace(lines[2], &lines[2].repeat(2)),
            "expected sequence 3",
        ),
        (
            data.replace("\"elapsed_ms\":1000,", "\"elapsed_ms\":1,"),
            "elapsed time decreased",
        ),
        (
            data.replace("\"schema\":1", "\"schema\":2"),
            "unknown schema",
        ),
        (data.replace(lines[2], "invalid\n"), "line 3"),
    ] {
        fs::write(&p, &bad).unwrap();
        let result = run("check", &p);
        assert!(!result.status.success(), "{reason}");
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(reason),
            "{reason}"
        );
        assert_eq!(fs::read_to_string(&p).unwrap(), bad);
    }
}

#[test]
fn wall_clock_correction_keeps_monotonic_order() {
    let tmp = tempdir().unwrap();
    let p = tmp.path().join("clock.jsonl");
    assert!(run("demo", &p).status.success());
    let data = fs::read_to_string(&p)
        .unwrap()
        .replace("1800000031000", "123");
    fs::write(&p, data).unwrap();
    let result = run("check", &p);
    assert!(result.status.success());
    assert!(String::from_utf8_lossy(&result.stdout).contains("Clock reversals: 1"));
}
