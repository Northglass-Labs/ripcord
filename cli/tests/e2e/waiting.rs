//! Waiting for answers over the hub's WebSocket and by long poll.

use crate::harness::{Posted, finish, post_request, report_of, shared, spawn_cli, unique_title};
use ripcord::decision::KeyKind;
use ripcord::sender::ask::{LinkEvent, judge};
use ripcord::sender::hub::{HubClient, Settlement};
use ripcord::sender::wait::{PING_INTERVAL, WaitEnd, wait_long_poll, wait_websocket};
use std::process::Output;
use std::thread;
use std::time::{Duration, Instant};

const FIND: Duration = Duration::from_secs(30);

struct Target {
    hub: HubClient,
    inbox: String,
    token: String,
}

fn target() -> Target {
    let link = shared()
        .home
        .home()
        .load_links()
        .expect("the links load")
        .remove(0);
    Target {
        hub: HubClient::new(&link.hub).expect("the hub URL"),
        inbox: link.inbox_id,
        token: link.sender_token,
    }
}

fn approve_later(posted: &Posted, title: &str, after: Duration) -> thread::JoinHandle<()> {
    let title = title.to_owned();
    let rid = posted.request_id.clone();
    thread::spawn(move || {
        let phone = shared();
        let req = phone.device.find_request(&phone.link, &title, FIND);
        assert_eq!(req.request_id, rid);
        thread::sleep(after);
        phone
            .device
            .decide(&phone.link, &req, "approve", KeyKind::Std);
    })
}

fn assert_valid_approval(settled: &Settlement, posted: &Posted) {
    let phone = shared();
    let event = judge(
        settled,
        &phone.device.public_keys(),
        &phone.link.inbox_id,
        &phone.link.sender_id,
        &posted.card,
        &posted.card_hash,
    );
    match event {
        LinkEvent::Valid(v) => assert!(v.approved, "not approved"),
        other => panic!("not a valid answer: {other:?}"),
    }
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn websocket_receives_the_decision() {
    let t = target();
    let title = unique_title("WS decision");
    let posted = post_request(shared(), &title, 60);
    let answer = approve_later(&posted, &title, Duration::ZERO);
    let end = wait_websocket(
        &t.hub,
        &t.inbox,
        &t.token,
        &posted.request_id,
        Instant::now() + Duration::from_secs(60),
        PING_INTERVAL,
    );
    answer.join().expect("the device thread");
    match end {
        Ok(WaitEnd::Settled(s @ Settlement::Decided(_))) => assert_valid_approval(&s, &posted),
        other => panic!("{other:?}"),
    }
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn websocket_stays_open_across_pings() {
    let t = target();
    let title = unique_title("WS pings");
    let posted = post_request(shared(), &title, 60);
    let answer = approve_later(&posted, &title, Duration::from_secs(3));
    let started = Instant::now();
    let end = wait_websocket(
        &t.hub,
        &t.inbox,
        &t.token,
        &posted.request_id,
        Instant::now() + Duration::from_secs(60),
        Duration::from_secs(1),
    );
    answer.join().expect("the device thread");
    assert!(
        matches!(end, Ok(WaitEnd::Settled(Settlement::Decided(_)))),
        "{end:?}"
    );
    assert!(started.elapsed() >= Duration::from_secs(3));
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn websocket_on_a_settled_request() {
    let t = target();
    let phone = shared();
    let title = unique_title("WS settled");
    let posted = post_request(phone, &title, 60);
    let req = phone.device.find_request(&phone.link, &title, FIND);
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    let started = Instant::now();
    let end = wait_websocket(
        &t.hub,
        &t.inbox,
        &t.token,
        &posted.request_id,
        Instant::now() + Duration::from_secs(30),
        PING_INTERVAL,
    );
    assert!(
        matches!(end, Ok(WaitEnd::Settled(Settlement::Decided(_)))),
        "{end:?}"
    );
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "{:?}",
        started.elapsed()
    );
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn websocket_reports_expiry() {
    let t = target();
    let title = unique_title("WS expiry");
    let posted = post_request(shared(), &title, 2);
    let started = Instant::now();
    let end = wait_websocket(
        &t.hub,
        &t.inbox,
        &t.token,
        &posted.request_id,
        Instant::now() + Duration::from_secs(30),
        PING_INTERVAL,
    );
    assert!(
        matches!(end, Ok(WaitEnd::Settled(Settlement::Expired))),
        "{end:?}"
    );
    assert!(
        started.elapsed() < Duration::from_secs(10),
        "{:?}",
        started.elapsed()
    );
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn long_poll_receives_the_decision() {
    let t = target();
    let title = unique_title("Poll decision");
    let posted = post_request(shared(), &title, 60);
    let answer = approve_later(&posted, &title, Duration::ZERO);
    let end = wait_long_poll(
        &t.hub,
        &t.inbox,
        &t.token,
        &posted.request_id,
        Instant::now() + Duration::from_secs(60),
    );
    answer.join().expect("the device thread");
    assert!(
        matches!(end, WaitEnd::Settled(Settlement::Decided(_))),
        "{end:?}"
    );
}

/// `ripcord ask TITLE --json --key KEY --wait WAIT --timeout 600`, and how long it took.
fn keyed_ask(title: &str, key: &str, wait: &str) -> (Output, Duration) {
    let started = Instant::now();
    let args = [
        "ask",
        title,
        "--json",
        "--key",
        key,
        "--wait",
        wait,
        "--timeout",
        "600",
    ];
    let out = finish(
        spawn_cli(shared().home.path(), &args),
        Duration::from_secs(90),
    );
    (out, started.elapsed())
}

fn code_of(out: &Output) -> Option<i32> {
    let code = out.status.code();
    if code.is_none() {
        eprintln!("{}", String::from_utf8_lossy(&out.stderr));
    }
    code
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn a_wait_hears_a_late_approval_and_leaves_it_for_the_next_ask() {
    let phone = shared();
    let title = unique_title("Heard request");
    let (first, _) = keyed_ask(&title, &title, "2");
    assert_eq!(
        code_of(&first),
        Some(5),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    let key = format!("--key={title}");
    let mut waiting = spawn_cli(phone.home.path(), &["wait", &key]);
    let req = phone.device.find_request(&phone.link, &title, FIND);
    // Long enough for the wait to be connected, so that it hears the answer live.
    thread::sleep(Duration::from_secs(2));
    assert!(
        waiting.try_wait().expect("the wait's state").is_none(),
        "nobody has answered yet"
    );
    let answered = Instant::now();
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    let heard = finish(waiting, Duration::from_secs(30));
    assert_eq!(
        code_of(&heard),
        Some(0),
        "{}",
        String::from_utf8_lossy(&heard.stderr)
    );
    assert!(
        answered.elapsed() < Duration::from_secs(4),
        "{:?}",
        answered.elapsed()
    );
    let news = String::from_utf8_lossy(&heard.stdout);
    assert!(news.starts_with("Approved on Test iPhone."), "{news}");

    // The yes is still there, and the ask is what uses it.
    let (late, _) = keyed_ask(&title, &title, "60");
    assert_eq!(
        code_of(&late),
        Some(0),
        "{}",
        String::from_utf8_lossy(&late.stderr)
    );
    assert_eq!(report_of(&late)["request_id"], req.request_id.as_str());
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn a_keyed_retry_picks_up_a_late_approval_once() {
    let phone = shared();
    let title = unique_title("Keyed request");
    let (first, _) = keyed_ask(&title, &title, "2");
    assert_eq!(
        code_of(&first),
        Some(5),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    let request_id = report_of(&first)["request_id"]
        .as_str()
        .expect("a request ID")
        .to_owned();

    // A retry while the card is open sends nothing and answers at once.
    let (retry, took) = keyed_ask(&title, &title, "60");
    assert_eq!(
        code_of(&retry),
        Some(5),
        "{}",
        String::from_utf8_lossy(&retry.stderr)
    );
    assert!(took < Duration::from_secs(4), "{took:?}");
    assert_eq!(report_of(&retry)["request_id"], request_id.as_str());

    let req = phone.device.find_request(&phone.link, &title, FIND);
    assert_eq!(req.request_id, request_id);
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);

    // The next retry reports the late approval, verified against the stored card.
    let (late, took) = keyed_ask(&title, &title, "60");
    assert_eq!(
        code_of(&late),
        Some(0),
        "{}",
        String::from_utf8_lossy(&late.stderr)
    );
    assert!(took < Duration::from_secs(4), "{took:?}");
    let report = report_of(&late);
    assert_eq!(report["decision"], "approved");
    assert_eq!(report["request_id"], request_id.as_str());
    assert_eq!(report["device"], "Test iPhone");

    // It counted once: the key's next ask is a new card.
    let (again, _) = keyed_ask(&title, &title, "2");
    assert_eq!(
        code_of(&again),
        Some(5),
        "{}",
        String::from_utf8_lossy(&again.stderr)
    );
    assert_ne!(report_of(&again)["request_id"], request_id.as_str());
}
