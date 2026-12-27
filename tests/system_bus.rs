//! Run only under a disposable dbus-run-session.
use std::{
    process::Command,
    sync::mpsc,
    time::{Duration, Instant},
};
use zbus::blocking::connection::Builder;
const NAME: &str = "com.github.shermp.nickeldbus";
const PATH: &str = "/nickeldbus";

struct FakeNickel(mpsc::Sender<()>);

#[zbus::interface(name = "com.github.shermp.nickeldbus")]
impl FakeNickel {
    #[zbus(name = "ndbVersion")]
    fn version(&self) -> String {
        "fixture".into()
    }
    #[zbus(name = "ndbCurrentView")]
    fn view(&self) -> String {
        self.0.send(()).unwrap();
        "HomePageView".into()
    }
}

#[test]
#[ignore = "requires dbus-run-session"]
fn records_until_usb() -> anyhow::Result<()> {
    let (tx, rx) = mpsc::channel();
    let bus = Builder::session()?
        .name(NAME)?
        .serve_at(PATH, FakeNickel(tx))?
        .build()?;
    let dir = tempfile::tempdir()?;
    let log = dir.path().join("capture.jsonl");
    let bin = env!("CARGO_BIN_EXE_readstats");
    let mut child = Command::new(bin)
        .env(
            "DBUS_SYSTEM_BUS_ADDRESS",
            std::env::var("DBUS_SESSION_BUS_ADDRESS")?,
        )
        .arg("capture")
        .arg(&log)
        .spawn()?;
    let timeout = Duration::from_secs(10);
    if rx.recv_timeout(timeout).is_err() {
        let _ = child.kill();
        let _ = child.wait();
        anyhow::bail!("collector did not request the current view");
    }
    bus.emit_signal(None::<&str>, PATH, NAME, "ndbViewChanged", &"ReadingView")?;
    bus.emit_signal(None::<&str>, PATH, NAME, "rvPageChanged", &9i32)?;
    bus.emit_signal(None::<&str>, PATH, NAME, "pfmAboutToConnect", &())?;
    let start = Instant::now();
    loop {
        if let Some(status) = child.try_wait()? {
            assert!(status.success());
            break;
        }
        if start.elapsed() > timeout {
            let _ = child.kill();
            let _ = child.wait();
            anyhow::bail!("collector did not stop");
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    let report = Command::new(bin).arg("check").arg(log).output()?;
    assert!(report.status.success());
    let text = String::from_utf8(report.stdout)?;
    for line in [
        "Source: fixture",
        "Page signals: 1",
        "View signals: 1",
        "Records: 4",
    ] {
        assert!(text.lines().any(|s| s == line), "{text}");
    }
    Ok(())
}
