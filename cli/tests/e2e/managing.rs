//! `unpair` and `doctor` against the real hub, with a simulated phone.

use crate::device::SimDevice;
use crate::harness::{TempHome, copy_home, dead_link, hub_url, pair_device, run_cli, shared};
use std::time::{Duration, Instant};

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn unpair_removes_the_link_and_tells_the_hub() {
    let home = TempHome::new();
    let device = SimDevice::new(&hub_url(), "Spare iPhone");
    pair_device(&home.home(), &device);
    assert_eq!(device.senders().len(), 1);

    let out = run_cli(home.path(), &["unpair", "1"]);
    assert_eq!(out.status.code(), Some(0), "{out:?}");
    assert_eq!(
        String::from_utf8_lossy(&out.stderr),
        "Removed Spare iPhone.\n"
    );
    assert!(out.stdout.is_empty());

    let out = run_cli(home.path(), &["devices"]);
    assert_eq!(String::from_utf8_lossy(&out.stdout), "No paired devices.\n");

    let start = Instant::now();
    while !device.senders().is_empty() {
        assert!(
            start.elapsed() < Duration::from_secs(5),
            "the hub kept the sender"
        );
        std::thread::sleep(Duration::from_millis(200));
    }

    let out = run_cli(home.path(), &["unpair", "1"]);
    assert_eq!(out.status.code(), Some(3));
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn doctor_passes_with_a_healthy_hub() {
    let phone = shared();
    let out = run_cli(phone.home.path(), &["doctor"]);
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert_eq!(out.status.code(), Some(0), "{stdout}");
    assert!(
        stdout
            .lines()
            .any(|l| l.starts_with("ok       hub http://127.0.0.1:")),
        "{stdout}"
    );
    assert!(
        stdout
            .lines()
            .any(|l| l.starts_with("ok       clock vs http://127.0.0.1:")),
        "{stdout}"
    );
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn doctor_reports_an_unreachable_hub() {
    let phone = shared();
    let home = copy_home(&phone.home.home());
    let template = phone.home.home().load_links().unwrap().remove(0);
    home.home()
        .save_links(&[dead_link(&template, "Old iPhone")])
        .unwrap();
    let out = run_cli(home.path(), &["doctor"]);
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert_eq!(out.status.code(), Some(3), "{stdout}");
    assert!(
        stdout
            .lines()
            .any(|l| l.starts_with("PROBLEM  hub http://127.0.0.1:")),
        "{stdout}"
    );
}
