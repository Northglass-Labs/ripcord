#![cfg(feature = "cli")]
//! `ripcord ask` and `ripcord notify` when nothing can be asked, and `ask`
//! against a scripted fake hub.

mod fakehub;
mod support;

use fakehub::{FakeHub, json};
use ripcord::sender::store::Home;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::time::{Duration, Instant};
use support::sample_link;

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-ask-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    dir
}

fn run(home: &PathBuf, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_ripcord"))
        .args(args)
        .env_clear()
        .env("RIPCORD_HOME", home)
        .output()
        .unwrap()
}

/// A home paired with one phone, "Test iPhone", whose hub is `hub`.
fn paired_home(name: &str, hub: &str) -> PathBuf {
    let dir = temp_home(name);
    let home = Home::at(&dir);
    home.load_or_create_key().unwrap();
    home.save_links(&[sample_link("Test iPhone", hub)]).unwrap();
    dir
}

/// A fake hub that takes every card (H7), refuses the WebSocket, and holds each
/// long poll (H12) for `hold` before it answers pending.
fn holding_hub(hold: Duration) -> FakeHub {
    FakeHub::start(move |req| {
        if req.method == "POST" && req.path == "/v1/inboxes/inbox-1/requests" {
            let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
            let id = body["request_id"].as_str().unwrap().to_owned();
            json(201, &format!(r#"{{"request_id":"{id}","push":"sent"}}"#))
        } else if req.path.ends_with("/wait") && req.header("upgrade").is_some() {
            json(200, "{}")
        } else if req.path.ends_with("/wait") {
            std::thread::sleep(hold);
            json(200, r#"{"state":"pending"}"#)
        } else {
            json(404, r#"{"error":"not_found","message":"no"}"#)
        }
    })
}

fn stdout(out: &Output) -> String {
    String::from_utf8_lossy(&out.stdout).into_owned()
}

fn stderr(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).into_owned()
}

#[test]
fn asking_without_pairing_exits_three() {
    let home = temp_home("unpaired");
    let out = run(&home, &["ask", "Deploy?", "--json"]);
    assert_eq!(out.status.code(), Some(3));
    assert_eq!(
        stdout(&out),
        "{\"decision\":\"unavailable\",\"action_id\":null,\"device\":null,\"waited_ms\":0,\"request_id\":null,\"error\":\"not_paired\",\"grant\":null}\n"
    );
    assert!(
        stderr(&out).contains("run ripcord setup"),
        "{}",
        stderr(&out)
    );
    assert!(!home.exists());
}

#[test]
fn bad_card_input_exits_three() {
    let home = temp_home("badcard");
    let out = run(&home, &["ask", "   ", "--json"]);
    assert_eq!(out.status.code(), Some(3));
    assert!(
        stdout(&out).contains("\"error\":\"invalid_card\""),
        "{}",
        stdout(&out)
    );

    let out = run(
        &home,
        &[
            "ask",
            "t",
            "--severity",
            "critical",
            "--auth",
            "unlock",
            "--json",
        ],
    );
    assert_eq!(out.status.code(), Some(3));
    assert!(
        stdout(&out).contains("\"error\":\"invalid_card\""),
        "{}",
        stdout(&out)
    );
    assert!(
        stderr(&out).contains("--auth biometric"),
        "{}",
        stderr(&out)
    );

    for args in [
        &["ask", "t", "--field", "novalue"][..],
        &["ask", "t", "--timeout", "0"][..],
        &["ask", "t", "--timeout", "604801"][..],
        &["notify", "  "][..],
    ] {
        assert_eq!(run(&home, args).status.code(), Some(3), "{args:?}");
    }
    assert!(!home.exists());
}

#[test]
fn notify_without_pairing_exits_three() {
    let home = temp_home("notify");
    let out = run(&home, &["notify", "Backup done"]);
    assert_eq!(out.status.code(), Some(3));
    assert_eq!(stdout(&out), "");
    assert!(
        stderr(&out).contains("run ripcord setup"),
        "{}",
        stderr(&out)
    );
}

#[test]
fn wait_must_not_exceed_timeout() {
    let hub = FakeHub::start(|_| json(500, r#"{"error":"internal","message":"no"}"#));
    let home = paired_home("wait-limits", &hub.url);
    for args in [
        &["ask", "t", "--json", "--timeout", "10", "--wait", "11"][..],
        &["ask", "t", "--json", "--wait", "301"][..],
        &["ask", "t", "--json", "--wait", "0"][..],
    ] {
        let out = run(&home, args);
        assert_eq!(out.status.code(), Some(3), "{args:?}");
        assert_eq!(stdout(&out), "", "{args:?}");
        assert!(
            stderr(&out).contains("--wait"),
            "{args:?}: {}",
            stderr(&out)
        );
    }
    assert!(hub.requests.lock().unwrap().is_empty(), "a card went out");
    // --wait may equal --timeout: the call goes on to ask, and here finds no phone.
    let unpaired = temp_home("wait-equal");
    let out = run(
        &unpaired,
        &["ask", "t", "--json", "--timeout", "10", "--wait", "10"],
    );
    assert_eq!(out.status.code(), Some(3));
    assert!(
        stdout(&out).contains("\"error\":\"not_paired\""),
        "{}",
        stdout(&out)
    );
}

#[test]
fn a_short_wait_keeps_time_on_the_long_poll() {
    let hub = holding_hub(Duration::from_secs(25));
    let home = paired_home("wait-long-poll", &hub.url);
    let started = Instant::now();
    let out = run(
        &home,
        &["ask", "t", "--json", "--wait", "2", "--timeout", "600"],
    );
    let took = started.elapsed();
    assert_eq!(out.status.code(), Some(5), "{}", stderr(&out));
    assert!(took < Duration::from_millis(3500), "{took:?}");
    assert!(stderr(&out).contains("stays open"), "{}", stderr(&out));
    let report: serde_json::Value = serde_json::from_str(stdout(&out).trim()).unwrap();
    assert_eq!(report["decision"], "pending");
    assert!(report["error"].is_null());
    assert!(report["grant"].is_null());
    let seen = hub.requests.lock().unwrap();
    let posted = seen
        .iter()
        .find(|r| r.method == "POST" && r.path == "/v1/inboxes/inbox-1/requests")
        .expect("the card went out");
    let posted: serde_json::Value = serde_json::from_slice(&posted.body).unwrap();
    assert_eq!(report["request_id"], posted["request_id"]);
    assert!(
        seen.iter().all(|r| !r.path.ends_with("/cancel")),
        "the card was withdrawn"
    );
}
