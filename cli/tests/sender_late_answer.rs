#![cfg(feature = "cli")]
//! `ripcord wait --key`: hearing about the answer to a request that an `ask
//! --key` left open, against a fake hub that plays the phone (SPEC §7.6).

mod fakehub;
mod fakephone;
mod support;

use fakephone::{Phone, approved, denied, keyed};
use ripcord::encoding::sha256;
use ripcord::sender::ask::{AskOutcome, UnavailableReason, wait_for_answer};
use ripcord::sender::cards::AskSpec;
use ripcord::sender::requests::{RecordState, RequestStore};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::thread;
use std::time::{Duration, Instant};

fn wait(phone: &Phone, key: &str) -> AskOutcome {
    wait_for_answer(&phone.home(), key, &mut |_| {})
}

/// `ripcord wait ARGS`, the real command.
fn run(home: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_ripcord"))
        .arg("wait")
        .args(args)
        .env_clear()
        .env("RIPCORD_HOME", home)
        .output()
        .unwrap()
}

fn stdout(out: &Output) -> String {
    String::from_utf8_lossy(&out.stdout).into_owned()
}

fn stderr(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).into_owned()
}

/// The key's record exactly as it is on disk.
fn record_file(phone: &Phone, key: &str) -> PathBuf {
    phone
        .dir
        .join("requests")
        .join(format!("{}.json", hex::encode(sha256(key.as_bytes()))))
}

fn nothing_open(outcome: &AskOutcome) -> bool {
    matches!(
        outcome,
        AskOutcome::Unavailable { reason: UnavailableReason::BadConfig, message }
            if message.contains("No request with this key is open")
    )
}

#[test]
fn a_wait_ends_with_the_approval_and_leaves_it_for_the_next_ask() {
    let phone = Phone::start("late-yes");
    assert_eq!(phone.ask(&keyed("k", 1)).outcome, AskOutcome::Pending);
    let before = fs::read(record_file(&phone, "k")).unwrap();
    let started = Instant::now();
    let heard = thread::scope(|s| {
        let waiting = s.spawn(|| wait(&phone, "k"));
        thread::sleep(Duration::from_millis(1500));
        assert!(!waiting.is_finished(), "nobody has answered yet");
        phone.answer(0, "approve");
        waiting.join().unwrap()
    });
    assert_eq!(heard, approved());
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "{:?}",
        started.elapsed()
    );
    assert_eq!(
        fs::read(record_file(&phone, "k")).unwrap(),
        before,
        "a wait changes nothing"
    );
    // However often it is heard, the yes still counts once, for an ask.
    assert_eq!(wait(&phone, "k"), approved());
    assert_eq!(phone.ask(&keyed("k", 1)).outcome, approved());
    assert_eq!(phone.submissions(), 1);
    assert_eq!(phone.ask(&keyed("k", 1)).outcome, AskOutcome::Pending);
    assert_eq!(phone.submissions(), 2, "the used yes needs a new card");
}

#[test]
fn a_wait_ends_with_the_deny() {
    let phone = Phone::start("late-no");
    phone.ask(&keyed("k", 1));
    phone.answer(0, "deny");
    assert_eq!(wait(&phone, "k"), denied());
    let store = RequestStore::at(&phone.home());
    let record = store.lock("k").unwrap().read().unwrap();
    assert_eq!(record.state, RecordState::Open, "a wait changes nothing");
    assert_eq!(phone.ask(&keyed("k", 1)).outcome, denied());
    assert_eq!(phone.submissions(), 1);
}

#[test]
fn a_known_deny_ends_a_wait_at_once() {
    let phone = Phone::start("known-no");
    phone.ask(&keyed("k", 1));
    phone.answer(0, "deny");
    assert_eq!(phone.ask(&keyed("k", 1)).outcome, denied());
    // From here on the hub would take its time.
    phone.delay_answers(Duration::from_secs(5));
    let started = Instant::now();
    assert_eq!(wait(&phone, "k"), denied());
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "{:?}",
        started.elapsed()
    );
}

#[test]
fn a_wait_verifies_the_answer() {
    let phone = Phone::start("late-forged-yes");
    phone.ask(&keyed("k", 1));
    phone.answer_over(0, "approve", sha256(b"forged"));
    let heard = wait(&phone, "k");
    assert!(matches!(heard, AskOutcome::Invalid { .. }), "{heard:?}");
    assert_eq!(heard.exit_code(), 4);
}

#[test]
fn a_wait_ends_when_the_request_does() {
    let phone = Phone::start("late-nothing");
    let first = phone.ask(&keyed("k", 1));
    phone.settle(
        first.request_id.as_deref().unwrap(),
        r#"{"state":"expired"}"#,
    );
    let heard = wait(&phone, "k");
    assert_eq!(heard, AskOutcome::TimedOut);
    assert_eq!(heard.exit_code(), 2);
}

#[test]
fn a_wait_ends_at_the_expiry_when_the_hub_says_nothing() {
    let phone = Phone::start("silent-hub");
    let asked = Instant::now();
    phone.ask(&AskSpec {
        timeout_secs: 2,
        ..keyed("k", 1)
    });
    assert_eq!(wait(&phone, "k"), AskOutcome::TimedOut);
    // The card's 2 s, the 5 s of grace, and the last poll's end.
    assert!(
        asked.elapsed() < Duration::from_secs(10),
        "{:?}",
        asked.elapsed()
    );
    // Now it has ended: nothing to ask the hub, which would take its time.
    phone.hold(Duration::from_secs(5));
    let started = Instant::now();
    assert_eq!(wait(&phone, "k"), AskOutcome::TimedOut);
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "{:?}",
        started.elapsed()
    );
}

#[test]
fn a_wait_needs_an_open_request() {
    let phone = Phone::start("no-request");
    let heard = wait(&phone, "never asked");
    assert!(nothing_open(&heard), "{heard:?}");
    assert_eq!(heard.exit_code(), 3);
    assert!(!phone.dir.join("requests").exists(), "it creates nothing");
    // A yes that an ask has used is gone.
    phone.ask(&keyed("k", 1));
    phone.answer(0, "approve");
    assert_eq!(phone.ask(&keyed("k", 1)).outcome, approved());
    let heard = wait(&phone, "k");
    assert!(nothing_open(&heard), "{heard:?}");
    // So is a request whose phone is no longer paired.
    phone.ask(&keyed("other", 1));
    phone.home().save_links(&[]).unwrap();
    let heard = wait(&phone, "other");
    assert!(nothing_open(&heard), "{heard:?}");
    assert_eq!(phone.submissions(), 2, "a wait sends no card");
}

#[test]
fn the_command_says_what_became_of_the_request() {
    let phone = Phone::start("command");
    phone.ask(&keyed("yes", 1));
    phone.answer(0, "approve");
    let out = run(&phone.dir, &["--key=yes"]);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    assert_eq!(
        stdout(&out),
        "Approved on Test iPhone. Run the command that asked once more to use this yes: it counts once, until the request expires.\n"
    );
    assert!(
        stderr(&out).contains("Waiting for Test iPhone"),
        "{}",
        stderr(&out)
    );

    phone.ask(&keyed("no", 1));
    phone.answer(1, "deny");
    let out = run(&phone.dir, &["--key=no"]);
    assert_eq!(out.status.code(), Some(1), "{}", stderr(&out));
    assert_eq!(stdout(&out), "Denied on Test iPhone.\n");

    let nothing = phone.ask(&keyed("nothing", 1));
    phone.settle(
        nothing.request_id.as_deref().unwrap(),
        r#"{"state":"expired"}"#,
    );
    let out = run(&phone.dir, &["--key=nothing"]);
    assert_eq!(out.status.code(), Some(2), "{}", stderr(&out));
    assert_eq!(stdout(&out), "The request ended without an answer.\n");
}

#[test]
fn the_command_fails_without_an_open_request() {
    let home = std::env::temp_dir().join(format!("ripcord-wait-{}-none", std::process::id()));
    let _ = fs::remove_dir_all(&home);
    let out = run(&home, &["--key=k"]);
    assert_eq!(out.status.code(), Some(3));
    assert_eq!(stdout(&out), "");
    assert!(
        stderr(&out).contains("No request with this key is open"),
        "{}",
        stderr(&out)
    );
    for args in [&[][..], &["--key="], &["--key=k", "--json"], &["k"]] {
        let out = run(&home, args);
        assert_eq!(out.status.code(), Some(3), "{args:?}");
        assert_eq!(stdout(&out), "", "{args:?}");
        assert!(
            stderr(&out).starts_with("error: "),
            "{args:?}: {}",
            stderr(&out)
        );
    }
    assert!(!home.exists(), "it creates nothing");
}
