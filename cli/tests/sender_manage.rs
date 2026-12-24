#![cfg(feature = "cli")]
mod fakehub;
mod support;

use fakehub::{FakeHub, closed_port_url, json};
use ripcord::sender::manage::{Target, doctor, parse_target, select, unpair};
use ripcord::sender::store::Home;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use support::{T0, sample_link};

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-manage-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    dir
}

#[test]
fn targets_are_numbers_names_or_all() {
    assert_eq!(parse_target(Some("2"), false), Ok(Target::Number(2)));
    assert_eq!(
        parse_target(Some("Test iPhone"), false),
        Ok(Target::Name("Test iPhone".to_owned()))
    );
    assert_eq!(parse_target(None, true), Ok(Target::All));
    assert!(parse_target(Some("2"), true).is_err());
    assert_eq!(
        parse_target(None, false),
        Err("name a device (see ripcord devices) or pass --all".to_owned())
    );
}

#[test]
fn selection_rejects_unknown_and_ambiguous() {
    let links: Vec<_> = ["A", "B", "B"]
        .iter()
        .map(|n| sample_link(n, "https://hub.example.com"))
        .collect();
    assert_eq!(select(&links, &Target::Number(1)), Ok(vec![0]));
    assert_eq!(
        select(&links, &Target::Number(4)),
        Err("no device number 4".to_owned())
    );
    assert_eq!(
        select(&links, &Target::Number(0)),
        Err("no device number 0".to_owned())
    );
    assert_eq!(select(&links, &Target::Name("A".into())), Ok(vec![0]));
    assert_eq!(
        select(&links, &Target::Name("B".into())),
        Err("several devices are named B; use its number".to_owned())
    );
    assert_eq!(
        select(&links, &Target::Name("C".into())),
        Err("no device named C".to_owned())
    );
    assert_eq!(select(&links, &Target::All), Ok(vec![0, 1, 2]));
}

#[test]
fn doctor_reports_a_new_home() {
    let dir = temp_home("new");
    let checks = doctor(&Home::at(&dir), None, T0);
    let find = |label: &str| checks.iter().find(|c| c.label == label).unwrap();
    assert!(find("state directory").ok);
    assert!(!find("sender key").ok);
    let links = find("links");
    assert!(!links.ok);
    assert_eq!(links.detail, "not paired");
}

#[test]
fn doctor_reports_exposed_files() {
    let dir = temp_home("exposed");
    fs::create_dir_all(&dir).unwrap();
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key = dir.join("sender-key");
    fs::write(&key, "x\n").unwrap();
    fs::set_permissions(&key, fs::Permissions::from_mode(0o644)).unwrap();
    let checks = doctor(&Home::at(&dir), None, T0);
    let check = checks.iter().find(|c| c.label == "sender key").unwrap();
    assert!(!check.ok);
    assert!(check.detail.contains("chmod 600"), "{}", check.detail);
}

fn home_with(name: &str, hubs: &[&str]) -> Home {
    let home = Home::at(temp_home(name));
    let links: Vec<_> = hubs.iter().map(|h| sample_link("Test iPhone", h)).collect();
    home.save_links(&links).unwrap();
    home
}

#[test]
fn unpair_without_the_hub_still_removes_the_link() {
    let home = home_with("dead", &[&closed_port_url()]);
    let mut said = Vec::new();
    let removed = unpair(&home, &Target::Number(1), &mut |l| said.push(l)).unwrap();
    assert_eq!(removed.len(), 1);
    assert_eq!(removed[0].device, "Test iPhone");
    assert!(!removed[0].hub_told);
    assert_eq!(said.len(), 1);
    assert!(
        said[0].starts_with("Test iPhone: the hub could not be told ("),
        "{}",
        said[0]
    );
    assert!(
        said[0].ends_with("); the phone may list this computer until it is removed there."),
        "{}",
        said[0]
    );
    assert!(home.load_links().unwrap().is_empty());
}

#[test]
fn unpair_counts_a_gone_sender_as_told() {
    let hub = FakeHub::start(|_| json(404, r#"{"error":"not_found"}"#));
    let home = home_with("gone", &[&hub.url]);
    let mut said = Vec::new();
    let removed = unpair(&home, &Target::All, &mut |l| said.push(l)).unwrap();
    assert_eq!(removed.len(), 1);
    assert!(removed[0].hub_told);
    assert!(said.is_empty(), "{said:?}");
    assert!(home.load_links().unwrap().is_empty());
    let seen = hub.requests.lock().unwrap();
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].method, "DELETE");
}

fn health_hub(service: &'static str, time: u64) -> FakeHub {
    FakeHub::start(move |_| {
        json(
            200,
            &format!(r#"{{"ok":true,"service":"{service}","protocol":1,"time":{time}}}"#),
        )
    })
}

#[test]
fn doctor_checks_the_clock_and_the_hub() {
    let hub = health_hub("hub", T0);
    let home = home_with("clock", &[&hub.url]);
    let find = |checks: &[ripcord::sender::manage::Check], label: String| {
        checks.iter().find(|c| c.label == label).unwrap().clone()
    };
    let clock = format!("clock vs {}", hub.url);

    let checks = doctor(&home, None, T0 - 30);
    assert!(find(&checks, format!("hub {}", hub.url)).ok);
    assert!(find(&checks, clock.clone()).ok);
    let checks = doctor(&home, None, T0 - 31);
    assert!(!find(&checks, clock.clone()).ok);
    let checks = doctor(&home, None, T0 + 31);
    assert!(!find(&checks, clock.clone()).ok);
    let checks = doctor(&home, None, T0 + 30);
    assert!(find(&checks, clock).ok);

    // Two links on one hub, plus the same hub as --hub: one hub check.
    let home = home_with("dedupe", &[&hub.url, &hub.url]);
    let checks = doctor(&home, Some(&hub.url), T0);
    let hub_checks = checks
        .iter()
        .filter(|c| c.label.starts_with("hub "))
        .count();
    assert_eq!(hub_checks, 1);

    // A service that is not a hub is a problem.
    let relay = health_hub("relay", T0);
    let home = home_with("relay", &[&relay.url]);
    let checks = doctor(&home, None, T0);
    assert!(!find(&checks, format!("hub {}", relay.url)).ok);
}
