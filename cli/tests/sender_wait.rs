#![cfg(feature = "cli")]
//! The long-poll waiter against a scripted fake hub.

mod fakehub;

use fakehub::{FakeHub, json};
use ripcord::sender::hub::{HubClient, Settlement};
use ripcord::sender::wait::{WaitEnd, wait_for_settlement, wait_long_poll};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

const TOKEN: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const WAIT_PATH: &str = "/v1/inboxes/inbox-1/requests/req-1/wait";

#[test]
fn long_poll_retries_after_errors() {
    let count = AtomicUsize::new(0);
    let hub = FakeHub::start(move |_| {
        if count.fetch_add(1, Ordering::SeqCst) == 0 {
            json(503, r#"{"error":"unavailable","message":"later"}"#)
        } else {
            json(
                200,
                r#"{"state":"decided","decision":{"action_id":"approve"}}"#,
            )
        }
    });
    let client = HubClient::new(&hub.url).unwrap();
    let end = wait_long_poll(
        &client,
        "inbox-1",
        TOKEN,
        "req-1",
        Instant::now() + Duration::from_secs(20),
    );
    assert!(
        matches!(end, WaitEnd::Settled(Settlement::Decided(_))),
        "{end:?}"
    );
    let seen = hub.requests.lock().unwrap();
    assert_eq!(seen.len(), 2);
    for req in seen.iter() {
        assert_eq!(req.method, "GET");
        assert_eq!(req.path, WAIT_PATH);
        assert_eq!(
            req.header("authorization"),
            Some(format!("Bearer {TOKEN}").as_str())
        );
        assert!(req.header("upgrade").is_none());
    }
}

#[test]
fn long_polls_end_at_the_deadline() {
    let hub = FakeHub::start(|_| json(200, r#"{"state":"pending"}"#));
    let client = HubClient::new(&hub.url).unwrap();
    let start = Instant::now();
    let end = wait_long_poll(
        &client,
        "inbox-1",
        TOKEN,
        "req-1",
        start + Duration::from_secs(2),
    );
    assert!(matches!(end, WaitEnd::Deadline), "{end:?}");
    assert!(
        start.elapsed() < Duration::from_secs(3),
        "{:?}",
        start.elapsed()
    );
    assert!(hub.requests.lock().unwrap().len() <= 3);
}

#[test]
fn long_poll_returns_at_the_deadline_when_the_hub_holds_the_poll() {
    // A real hub holds H12 for about 25 seconds before it answers pending (SPEC §8.5).
    let hub = FakeHub::start(|_| {
        std::thread::sleep(Duration::from_secs(25));
        json(200, r#"{"state":"pending"}"#)
    });
    let client = HubClient::new(&hub.url).unwrap();
    let start = Instant::now();
    let end = wait_long_poll(
        &client,
        "inbox-1",
        TOKEN,
        "req-1",
        start + Duration::from_secs(2),
    );
    assert_eq!(end, WaitEnd::Deadline);
    assert!(
        start.elapsed() < Duration::from_millis(3500),
        "{:?}",
        start.elapsed()
    );
    assert_eq!(
        hub.requests.lock().unwrap().len(),
        0,
        "the held poll never finished"
    );
}

#[test]
fn gone_ends_the_long_poll() {
    let hub = FakeHub::start(|_| json(404, r#"{"error":"not_found","message":"no"}"#));
    let client = HubClient::new(&hub.url).unwrap();
    let end = wait_long_poll(
        &client,
        "inbox-1",
        TOKEN,
        "req-1",
        Instant::now() + Duration::from_secs(20),
    );
    assert!(matches!(end, WaitEnd::Settled(Settlement::Gone)), "{end:?}");
    assert_eq!(hub.requests.lock().unwrap().len(), 1);
}

#[test]
fn websocket_failure_falls_back_to_long_poll() {
    let hub = FakeHub::start(|req| {
        if req.header("upgrade").is_some() {
            json(200, "{}")
        } else {
            json(
                200,
                r#"{"state":"decided","decision":{"action_id":"approve"}}"#,
            )
        }
    });
    let client = HubClient::new(&hub.url).unwrap();
    let end = wait_for_settlement(
        &client,
        "inbox-1",
        TOKEN,
        "req-1",
        Instant::now() + Duration::from_secs(20),
    );
    assert!(
        matches!(end, WaitEnd::Settled(Settlement::Decided(_))),
        "{end:?}"
    );
    let seen = hub.requests.lock().unwrap();
    assert_eq!(seen.len(), 2);
    assert_eq!(seen[0].path, WAIT_PATH);
    assert!(
        seen[0]
            .header("upgrade")
            .is_some_and(|v| v.eq_ignore_ascii_case("websocket"))
    );
    assert_eq!(
        seen[0].header("authorization"),
        Some(format!("Bearer {TOKEN}").as_str())
    );
    assert_eq!(seen[1].path, WAIT_PATH);
    assert!(seen[1].header("upgrade").is_none());
}

#[test]
fn refused_websocket_means_gone() {
    let hub = FakeHub::start(|_| json(401, r#"{"error":"unauthorized","message":"no"}"#));
    let client = HubClient::new(&hub.url).unwrap();
    let end = wait_for_settlement(
        &client,
        "inbox-1",
        TOKEN,
        "req-1",
        Instant::now() + Duration::from_secs(20),
    );
    assert!(matches!(end, WaitEnd::Settled(Settlement::Gone)), "{end:?}");
    let seen = hub.requests.lock().unwrap();
    assert_eq!(seen.len(), 1);
    assert!(seen[0].header("upgrade").is_some());
}
