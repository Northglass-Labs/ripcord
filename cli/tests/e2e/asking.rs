//! `ripcord ask` and `ripcord notify` against the local hub and simulated phones.

use crate::device::{DeviceLink, Received, SimDevice};
use crate::harness::{
    TempHome, copy_home, dead_link, finish, hub_url, pair_device, report_of, run_cli, shared,
    spawn_cli, two_phones, unique_title,
};
use ripcord::card::{Auth, Kind, Severity};
use ripcord::decision::KeyKind;
use std::process::{Child, Output};
use std::time::{Duration, Instant};

const FIND: Duration = Duration::from_secs(30);
const FINISH: Duration = Duration::from_secs(90);

fn start_ask(home: &TempHome, title: &str, extra: &[&str]) -> Child {
    let mut args = vec!["ask", title, "--json"];
    args.extend_from_slice(extra);
    spawn_cli(home.path(), &args)
}

fn stderr(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).into_owned()
}

fn found(device: &SimDevice, link: &DeviceLink, title: &str) -> Received {
    device.find_request(link, title, FIND)
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn approve_exits_zero() {
    let phone = shared();
    let title = unique_title("Approve this");
    let child = start_ask(&phone.home, &title, &["--timeout", "60"]);
    let req = found(&phone.device, &phone.link, &title);
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    let report = report_of(&out);
    assert_eq!(report["decision"], "approved");
    assert_eq!(report["action_id"], "approve");
    assert_eq!(report["device"], "Test iPhone");
    assert_eq!(report["request_id"], req.request_id.as_str());
    assert!(report["error"].is_null());
    assert!(report["waited_ms"].as_u64().unwrap() > 0);
    assert!(stderr(&out).contains("the push failed"), "{}", stderr(&out));
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn deny_exits_one() {
    let phone = shared();
    let title = unique_title("Deny this");
    let child = start_ask(&phone.home, &title, &["--timeout", "60"]);
    let req = found(&phone.device, &phone.link, &title);
    phone.device.decide(&phone.link, &req, "deny", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(1), "{}", stderr(&out));
    let report = report_of(&out);
    assert_eq!(report["decision"], "denied");
    assert_eq!(report["action_id"], "deny");
    assert_eq!(report["device"], "Test iPhone");
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn no_answer_times_out() {
    let phone = shared();
    let title = unique_title("Nobody answers");
    let started = Instant::now();
    let child = start_ask(&phone.home, &title, &["--timeout", "2"]);
    let req = found(&phone.device, &phone.link, &title);
    let out = finish(child, FINISH);
    let took = started.elapsed();
    assert_eq!(out.status.code(), Some(2), "{}", stderr(&out));
    assert!(
        took >= Duration::from_secs(2) && took < Duration::from_secs(20),
        "{took:?}"
    );
    assert_eq!(report_of(&out)["decision"], "timeout");
    assert_eq!(
        phone.device.request_state(&phone.link, &req.request_id).0,
        "expired"
    );
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn a_short_wait_leaves_the_card_open() {
    let phone = shared();
    let title = unique_title("Wait a moment");
    let started = Instant::now();
    let child = start_ask(&phone.home, &title, &["--wait", "2", "--timeout", "600"]);
    let out = finish(child, FINISH);
    let took = started.elapsed();
    assert_eq!(out.status.code(), Some(5), "{}", stderr(&out));
    assert!(took < Duration::from_secs(3), "{took:?}");
    let report = report_of(&out);
    assert_eq!(report["decision"], "pending");
    assert!(report["action_id"].is_null());
    assert!(report["error"].is_null());
    assert!(report["grant"].is_null());
    // The card outlives the call: the phone still finds it open and can answer it.
    let req = found(&phone.device, &phone.link, &title);
    assert_eq!(report["request_id"], req.request_id.as_str());
    assert_eq!(
        phone.device.request_state(&phone.link, &req.request_id),
        ("pending".to_owned(), None)
    );
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    assert_eq!(
        phone.device.request_state(&phone.link, &req.request_id).0,
        "decided"
    );
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn a_grant_answers_the_next_ask_without_a_card() {
    let phone = shared();
    let tag = unique_title("g");
    let scope = format!("e2e:grant:{}", tag.rsplit(' ').next().expect("a suffix"));
    let title = unique_title("Grant this");
    let child = start_ask(
        &phone.home,
        &title,
        &["--grant", &scope, "--for", "30m", "--timeout", "60"],
    );
    let req = found(&phone.device, &phone.link, &title);
    // The phone shows the grant's terms first.
    assert_eq!(
        req.card.body.as_deref(),
        Some("Approving allows this for 30 minutes.")
    );
    assert_eq!(
        (req.card.fields[0].k.as_str(), req.card.fields[0].v.as_str()),
        ("Allows", scope.as_str())
    );
    assert_eq!(
        (req.card.fields[1].k.as_str(), req.card.fields[1].v.as_str()),
        ("For", "30 min")
    );
    let before = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .expect("the clock")
        .as_secs();
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    let report = report_of(&out);
    assert_eq!(report["decision"], "approved");
    assert_eq!(report["grant"]["scope"], scope.as_str());
    let until = report["grant"]["until"].as_u64().expect("an end");
    assert!(
        (before + 1800 - 5..=before + 1800 + 5).contains(&until),
        "{until}"
    );

    // Under the grant, the next ask sends no card and answers at once.
    let started = Instant::now();
    let covered = run_cli(
        phone.home.path(),
        &["ask", &unique_title("Covered"), "--json", "--grant", &scope],
    );
    assert_eq!(covered.status.code(), Some(0), "{}", stderr(&covered));
    assert!(started.elapsed() < Duration::from_secs(3));
    let covered = report_of(&covered);
    assert_eq!(covered["request_id"], report["request_id"]);
    assert_eq!(covered["waited_ms"], 0);
    assert_eq!(covered["grant"]["until"], until);

    // Revoked, it asks again.
    let revoked = run_cli(phone.home.path(), &["grant", "revoke", &scope]);
    assert_eq!(revoked.status.code(), Some(0), "{}", stderr(&revoked));
    let again = run_cli(
        phone.home.path(),
        &[
            "ask",
            &unique_title("Asked again"),
            "--json",
            "--grant",
            &scope,
            "--wait",
            "2",
            "--timeout",
            "60",
        ],
    );
    assert_eq!(again.status.code(), Some(5), "{}", stderr(&again));
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn forged_answer_exits_four() {
    let phone = shared();
    let title = unique_title("Forged answer");
    let child = start_ask(&phone.home, &title, &["--timeout", "60"]);
    let req = found(&phone.device, &phone.link, &title);
    phone.device.decide_forged(&phone.link, &req);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(4), "{}", stderr(&out));
    let report = report_of(&out);
    assert_eq!(report["decision"], "invalid");
    assert_eq!(report["error"], "invalid_answer");
    assert_eq!(report["device"], "Test iPhone");
    let err = stderr(&out);
    assert!(
        err.contains("WARNING") && err.contains("bad signature"),
        "{err}"
    );
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn critical_requests_need_the_strict_key() {
    let phone = shared();
    let title = unique_title("Critical std key");
    let child = start_ask(
        &phone.home,
        &title,
        &["--severity", "critical", "--timeout", "60"],
    );
    let req = found(&phone.device, &phone.link, &title);
    assert_eq!(req.card.auth, Auth::Biometric);
    assert_eq!(req.card.severity, Severity::Critical);
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(4), "{}", stderr(&out));
    assert!(stderr(&out).contains("wrong key"), "{}", stderr(&out));

    let title = unique_title("Critical strict key");
    let child = start_ask(
        &phone.home,
        &title,
        &["--severity", "critical", "--timeout", "60"],
    );
    let req = found(&phone.device, &phone.link, &title);
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Strict);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    assert_eq!(report_of(&out)["decision"], "approved");
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn first_valid_answer_wins_and_others_are_cancelled() {
    let set = two_phones();
    let (iphone, iphone_link) = &set.phones[0];
    let (ipad, ipad_link) = &set.phones[1];
    let title = unique_title("Two phones");
    let child = start_ask(&set.home, &title, &["--timeout", "60"]);
    let on_iphone = found(iphone, iphone_link, &title);
    let on_ipad = found(ipad, ipad_link, &title);
    ipad.decide(ipad_link, &on_ipad, "approve", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    assert_eq!(report_of(&out)["device"], "Work iPad");
    let start = Instant::now();
    loop {
        let state = iphone.request_state(iphone_link, &on_iphone.request_id);
        if state
            == (
                "cancelled".to_owned(),
                Some("answered_elsewhere".to_owned()),
            )
        {
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(5), "{state:?}");
        std::thread::sleep(Duration::from_millis(200));
    }
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn an_invalid_answer_does_not_block_another_phone() {
    let set = two_phones();
    let (iphone, iphone_link) = &set.phones[0];
    let (ipad, ipad_link) = &set.phones[1];
    let title = unique_title("One forges");
    let child = start_ask(&set.home, &title, &["--timeout", "60"]);
    let on_iphone = found(iphone, iphone_link, &title);
    let on_ipad = found(ipad, ipad_link, &title);
    iphone.decide_forged(iphone_link, &on_iphone);
    std::thread::sleep(Duration::from_secs(1));
    ipad.decide(ipad_link, &on_ipad, "approve", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    assert_eq!(report_of(&out)["device"], "Work iPad");
    assert!(stderr(&out).contains("WARNING"), "{}", stderr(&out));
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn notify_reaches_every_phone() {
    let set = two_phones();
    let title = unique_title("Disk almost full");
    let out = run_cli(
        set.home.path(),
        &[
            "notify",
            &title,
            "--body",
            "Disk 91%",
            "--field",
            "Host=nas",
            "--severity",
            "warning",
        ],
    );
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    assert!(stderr(&out).contains("Sent to"), "{}", stderr(&out));
    for (device, link) in &set.phones {
        let req = found(device, link, &title);
        assert_eq!(req.card.kind, Kind::Notice);
        assert_eq!(req.card.auth, Auth::None);
        assert_eq!(req.card.severity, Severity::Warning);
        assert_eq!(req.card.body.as_deref(), Some("Disk 91%"));
        assert_eq!(req.card.fields.len(), 1);
        assert_eq!(
            (req.card.fields[0].k.as_str(), req.card.fields[0].v.as_str()),
            ("Host", "nas")
        );
    }
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn unreachable_phone_is_skipped() {
    let phone = shared();
    let home = copy_home(&phone.home.home());
    let links = home.home().load_links().unwrap();
    let dead = dead_link(&links[0], "Dead Phone");
    home.home().save_links(&[dead, links[0].clone()]).unwrap();
    let title = unique_title("Skip the dead one");
    let child = start_ask(&home, &title, &["--timeout", "60"]);
    let req = found(&phone.device, &phone.link, &title);
    phone
        .device
        .decide(&phone.link, &req, "approve", KeyKind::Std);
    let out = finish(child, FINISH);
    assert_eq!(out.status.code(), Some(0), "{}", stderr(&out));
    assert_eq!(report_of(&out)["device"], "Test iPhone");
    assert!(stderr(&out).contains("Dead Phone"), "{}", stderr(&out));
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn hub_down_exits_three() {
    let phone = shared();
    let home = copy_home(&phone.home.home());
    let links = home.home().load_links().unwrap();
    home.home()
        .save_links(&[dead_link(&links[0], "Dead Phone")])
        .unwrap();
    let out = run_cli(home.path(), &["ask", &unique_title("Hub down"), "--json"]);
    assert_eq!(out.status.code(), Some(3), "{}", stderr(&out));
    let report = report_of(&out);
    assert_eq!(report["decision"], "unavailable");
    assert_eq!(report["error"], "hub_unavailable");
    assert!(report["request_id"].is_null());
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn revoked_link_is_reported() {
    let home = TempHome::new();
    let device = SimDevice::new(&hub_url(), "Old iPhone");
    let link = pair_device(&home.home(), &device);
    device.delete_inbox(&link);
    let out = run_cli(home.path(), &["ask", &unique_title("Revoked"), "--json"]);
    assert_eq!(out.status.code(), Some(3), "{}", stderr(&out));
    assert_eq!(report_of(&out)["error"], "hub_unavailable");
    assert!(stderr(&out).contains("pair again"), "{}", stderr(&out));
}
