#![cfg(feature = "cli")]
//! Grants: `ask --grant SCOPE --for DURATION`, and `ripcord grant` (SPEC §7.6),
//! against a fake hub that plays the phone.

mod fakehub;
mod fakephone;
mod support;

use fakephone::{DEVICE, Phone, now_unix};
use ripcord::card::{CardField, Severity, new_request_id};
use ripcord::encoding::{b64url_decode, b64url_encode, sha256};
use ripcord::sender::ask::{AskOutcome, AskResult, GrantReport};
use ripcord::sender::cards::{AskSpec, approval_card};
use ripcord::sender::grants::{GrantSpec, GrantStore, parse_duration, valid_scope};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::thread;
use std::time::{Duration, Instant};

const SCOPE: &str = "claude:release:example";

fn field(k: &str, v: &str) -> CardField {
    CardField {
        k: k.to_owned(),
        v: v.to_owned(),
    }
}

/// `ask --grant SCOPE --for SECS --wait 1 --timeout 3600`, with a body and a field.
fn granted(scope: &str, for_secs: u64) -> AskSpec {
    AskSpec {
        title: "Read the example secret".to_owned(),
        body: Some("For the deploy script.".to_owned()),
        fields: vec![field("Folder", "~/src/app")],
        severity: Severity::Warning,
        auth: None,
        timeout_secs: 3600,
        wait_secs: Some(1),
        key: None,
        grant: Some(GrantSpec {
            scope: scope.to_owned(),
            for_secs,
        }),
        reason: None,
    }
}

fn keyed(mut spec: AskSpec, key: &str) -> AskSpec {
    spec.key = Some(key.to_owned());
    spec
}

fn approved() -> AskOutcome {
    AskOutcome::Approved {
        device: DEVICE.to_owned(),
    }
}

fn grant_path(phone: &Phone, scope: &str) -> PathBuf {
    phone
        .dir
        .join("grants")
        .join(format!("{}.json", hex::encode(sha256(scope.as_bytes()))))
}

fn run(home: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_ripcord"))
        .args(args)
        .env_clear()
        .env("RIPCORD_HOME", home)
        .output()
        .unwrap()
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).into_owned()
}

/// Waits until the hub took `n` cards.
fn until_submitted(phone: &Phone, n: usize) {
    let started = Instant::now();
    while phone.submissions() < n {
        assert!(started.elapsed() < Duration::from_secs(10), "no card");
        thread::sleep(Duration::from_millis(20));
    }
}

/// A grant for `scope`: the phone approves the next card while the ask waits.
fn get_grant(phone: &Phone, scope: &str) -> AskResult {
    let n = phone.submissions();
    let mut spec = granted(scope, 3600);
    spec.wait_secs = Some(30);
    thread::scope(|s| {
        let asking = s.spawn(|| phone.ask(&spec));
        until_submitted(phone, n + 1);
        phone.answer(n, "approve");
        asking.join().unwrap()
    })
}

#[test]
fn scope_grammar() {
    for good in [
        SCOPE,
        "a",
        "deploy/prod.v2_x-y:z",
        "0123456789",
        &"a".repeat(100),
    ] {
        assert!(valid_scope(good), "{good:?}");
    }
    for bad in [
        "",
        "Claude:release",
        "claude release",
        "claude:rélease",
        "claude;rm",
        "claude\n",
        &"a".repeat(101),
    ] {
        assert!(!valid_scope(bad), "{bad:?}");
    }
}

#[test]
fn for_defaults_to_1h_and_is_capped_at_8h() {
    assert_eq!(parse_duration("1h"), Ok(3600));
    assert_eq!(parse_duration("90m"), Ok(5400));
    assert_eq!(parse_duration("1m"), Ok(60));
    assert_eq!(parse_duration("8h"), Ok(28_800));
    assert_eq!(parse_duration("480m"), Ok(28_800));
    for bad in [
        "9h",
        "481m",
        "0m",
        "0h",
        "",
        "h",
        "m",
        "1",
        "1d",
        "1.5h",
        "-1h",
        "+1h",
        " 1h",
        "1h ",
        "1H",
        "1hm",
        "99999999999999999999h",
    ] {
        assert!(parse_duration(bad).is_err(), "{bad:?}");
    }
    let card = approval_card(&granted(SCOPE, 5400), &new_request_id(), now_unix()).unwrap();
    assert_eq!(card.fields[1], field("For", "90 min"));

    // On the command line: --grant alone means 1 hour; 9 hours, --for without
    // --grant and a scope outside the grammar are usage errors that send nothing.
    let phone = Phone::start("for-cli");
    let out = run(
        &phone.dir,
        &["ask", "--grant", SCOPE, "--wait", "1", "--json", "Read it"],
    );
    assert_eq!(out.status.code(), Some(5), "{}", text(&out.stderr));
    assert_eq!(phone.card(0).0.fields[1], field("For", "1 h"));
    for args in [
        &["ask", "--grant", SCOPE, "--for", "9h", "--json", "Read it"][..],
        &["ask", "--for", "1h", "--json", "Read it"],
        &["ask", "--grant", "Bad Scope", "--json", "Read it"],
        &["ask", "--grant", "", "--json", "Read it"],
    ] {
        let out = run(&phone.dir, args);
        assert_eq!(out.status.code(), Some(3), "{args:?}");
        assert!(out.stdout.is_empty(), "{args:?}");
    }
    assert_eq!(phone.submissions(), 1);
}

#[test]
fn grant_card_leads_with_allows_and_for() {
    let card = approval_card(&granted(SCOPE, 3600), &new_request_id(), now_unix()).unwrap();
    assert_eq!(
        card.body.as_deref(),
        Some("Approving allows this for 1 hour.\nFor the deploy script.")
    );
    assert_eq!(
        card.fields,
        vec![
            field("Allows", SCOPE),
            field("For", "1 h"),
            field("Folder", "~/src/app")
        ]
    );
    for (secs, value, words) in [
        (60, "1 min", "1 minute"),
        (120, "2 min", "2 minutes"),
        (5400, "90 min", "90 minutes"),
        (7200, "2 h", "2 hours"),
        (28_800, "8 h", "8 hours"),
    ] {
        let mut spec = granted(SCOPE, secs);
        spec.body = None;
        let card = approval_card(&spec, &new_request_id(), now_unix()).unwrap();
        let line = format!("Approving allows this for {words}.");
        assert_eq!(card.body.as_deref(), Some(line.as_str()));
        assert_eq!(card.fields[1], field("For", value));
    }
    // A plain ask is unchanged.
    let mut spec = granted(SCOPE, 3600);
    spec.grant = None;
    let card = approval_card(&spec, &new_request_id(), now_unix()).unwrap();
    assert_eq!(card.body.as_deref(), Some("For the deploy script."));
    assert_eq!(card.fields, vec![field("Folder", "~/src/app")]);
}

#[test]
fn a_live_grant_answers_without_a_card() {
    let phone = Phone::start("live");
    let before = now_unix();
    let first = get_grant(&phone, SCOPE);
    assert_eq!(first.outcome, approved());
    let grant = first.grant.clone().expect("the approval reports its grant");
    assert_eq!(grant.scope, SCOPE);
    assert!(
        (before + 3600..=now_unix() + 3600).contains(&grant.until),
        "{grant:?}"
    );

    let second = phone.ask(&granted(SCOPE, 3600));
    assert_eq!(second.outcome, approved());
    assert_eq!(second.request_id, first.request_id);
    assert_eq!(second.waited_ms, 0);
    assert_eq!(second.grant, Some(grant.clone()));
    assert_eq!(phone.submissions(), 1, "no card under a live grant");

    // The JSON report carries it.
    let report = second.report();
    assert_eq!(report.decision, "approved");
    assert_eq!(report.grant, Some(grant));

    // Another scope, or an ask without --grant, still asks.
    let other = phone.ask(&granted("claude:release:other", 3600));
    assert_eq!(other.outcome, AskOutcome::Pending);
    let mut plain = granted(SCOPE, 3600);
    plain.grant = None;
    assert_eq!(phone.ask(&plain).outcome, AskOutcome::Pending);
    assert_eq!(phone.submissions(), 3);
}

#[test]
fn a_grant_picked_up_through_a_key_is_kept() {
    let phone = Phone::start("keyed");
    let spec = keyed(granted(SCOPE, 3600), "k");
    assert_eq!(phone.ask(&spec).outcome, AskOutcome::Pending);
    phone.answer(0, "approve");
    let picked = phone.ask(&spec);
    assert_eq!(picked.outcome, approved());
    assert_eq!(picked.grant.as_ref().map(|g| g.scope.as_str()), Some(SCOPE));
    let covered = phone.ask(&granted(SCOPE, 3600));
    assert_eq!(covered.outcome, approved());
    assert_eq!(covered.request_id, picked.request_id);
    assert_eq!(phone.submissions(), 1);
}

#[test]
fn grant_end_uses_the_earlier_of_decided_at_and_pickup() {
    // The phone's clock runs 10 minutes ahead: the grant runs from pickup.
    let phone = Phone::start("clock-ahead");
    let spec = keyed(granted(SCOPE, 3600), "k");
    assert_eq!(phone.ask(&spec).outcome, AskOutcome::Pending);
    phone.answer_at(0, "approve", now_unix() + 600);
    let before = now_unix();
    let picked = phone.ask(&spec);
    let until = picked.grant.expect("a grant").until;
    assert!(
        (before + 3600..=now_unix() + 3600).contains(&until),
        "{until} vs {before}"
    );

    // An honest phone clock, and the pickup time moved two hours on: the grant
    // still ends an hour after the phone's signed decision.
    let phone = Phone::start("pickup-edited");
    let spec = keyed(granted(SCOPE, 3600), "k");
    assert_eq!(phone.ask(&spec).outcome, AskOutcome::Pending);
    let decided_at = now_unix();
    phone.answer_at(0, "approve", decided_at);
    assert_eq!(
        phone.ask(&spec).grant.expect("a grant").until,
        decided_at + 3600
    );
    let path = grant_path(&phone, SCOPE);
    let mut file: serde_json::Value =
        serde_json::from_str(&fs::read_to_string(&path).unwrap()).unwrap();
    file["picked_up_at"] = (decided_at + 7200).into();
    fs::write(&path, file.to_string()).unwrap();
    let links = phone.home().load_links().unwrap();
    let live = GrantStore::at(&phone.home())
        .live(SCOPE, &links, now_unix())
        .expect("still live");
    assert_eq!(live.until, decided_at + 3600);
}

#[test]
fn a_tampered_grant_file_is_ignored() {
    let phone = Phone::start("tampered");
    get_grant(&phone, SCOPE);
    let path = grant_path(&phone, SCOPE);
    let mut file: serde_json::Value =
        serde_json::from_str(&fs::read_to_string(&path).unwrap()).unwrap();
    let mut card = b64url_decode(file["card"].as_str().unwrap()).unwrap();
    let at = card.windows(7).position(|w| w == b"example").unwrap();
    card[at] = b'E';
    file["card"] = b64url_encode(&card).into();
    fs::write(&path, file.to_string()).unwrap();
    let links = phone.home().load_links().unwrap();
    assert!(
        GrantStore::at(&phone.home())
            .live(SCOPE, &links, now_unix())
            .is_none()
    );
    assert_eq!(
        phone.ask(&granted(SCOPE, 3600)).outcome,
        AskOutcome::Pending
    );
    assert_eq!(phone.submissions(), 2);

    // A grant copied to another scope's file covers nothing there.
    let phone = Phone::start("moved");
    get_grant(&phone, SCOPE);
    let other = "claude:release:other";
    fs::copy(grant_path(&phone, SCOPE), grant_path(&phone, other)).unwrap();
    let links = phone.home().load_links().unwrap();
    assert!(
        GrantStore::at(&phone.home())
            .live(other, &links, now_unix())
            .is_none()
    );
    assert_eq!(
        phone.ask(&granted(other, 3600)).outcome,
        AskOutcome::Pending
    );
}

#[test]
fn revoke_ends_a_grant() {
    let phone = Phone::start("revoke");
    get_grant(&phone, SCOPE);
    get_grant(&phone, "deploy:prod");
    let store = GrantStore::at(&phone.home());
    assert!(store.revoke(SCOPE).unwrap());
    assert!(!store.revoke(SCOPE).unwrap(), "nothing left to revoke");
    assert_eq!(
        phone.ask(&granted(SCOPE, 3600)).outcome,
        AskOutcome::Pending
    );
    assert_eq!(phone.ask(&granted("deploy:prod", 3600)).outcome, approved());
    assert_eq!(store.revoke_all().unwrap(), 1);
    assert_eq!(store.list(now_unix()), Vec::new());

    // From the command line.
    get_grant(&phone, SCOPE);
    let out = run(&phone.dir, &["grant", "revoke", SCOPE]);
    assert_eq!(out.status.code(), Some(0), "{}", text(&out.stderr));
    assert_eq!(store.list(now_unix()), Vec::new());
    for args in [
        &["grant", "revoke"][..],
        &["grant", "revoke", SCOPE, "--all"],
        &["grant", "revoke", "Bad Scope"],
    ] {
        assert_eq!(run(&phone.dir, args).status.code(), Some(3), "{args:?}");
    }
    get_grant(&phone, SCOPE);
    let out = run(&phone.dir, &["grant", "revoke", "--all"]);
    assert_eq!(out.status.code(), Some(0), "{}", text(&out.stderr));
    assert_eq!(store.list(now_unix()), Vec::new());
}

#[test]
fn grant_list_shows_scope_and_end() {
    let phone = Phone::start("list");
    let store = GrantStore::at(&phone.home());
    assert_eq!(store.list(now_unix()), Vec::new());
    let b = get_grant(&phone, "deploy:prod");
    let a = get_grant(&phone, SCOPE);
    let listed = store.list(now_unix());
    let scopes: Vec<&str> = listed.iter().map(|g| g.scope.as_str()).collect();
    assert_eq!(scopes, vec![SCOPE, "deploy:prod"]);
    assert_eq!(listed[0].request_id, a.request_id.clone().unwrap());
    assert_eq!(listed[0].device, DEVICE);
    assert_eq!(
        Some(GrantReport {
            scope: listed[1].scope.clone(),
            until: listed[1].until
        }),
        b.grant
    );
    // Ended grants are not listed.
    assert_eq!(store.list(listed[0].until.max(listed[1].until)), Vec::new());

    let out = run(&phone.dir, &["grant", "list"]);
    assert_eq!(out.status.code(), Some(0), "{}", text(&out.stderr));
    let shown = text(&out.stdout);
    assert!(shown.contains(SCOPE), "{shown}");
    assert!(shown.contains("deploy:prod"), "{shown}");
    assert!(shown.contains(DEVICE), "{shown}");

    let empty = Phone::start("list-empty");
    let out = run(&empty.dir, &["grant", "list"]);
    assert_eq!(out.status.code(), Some(0));
    assert!(text(&out.stdout).contains("No live grants"));
}

#[test]
fn the_reason_follows_the_grant_line() {
    let spec = AskSpec {
        reason: Some("Ship the hotfix".to_owned()),
        ..granted(SCOPE, 3600)
    };
    let card = approval_card(&spec, &new_request_id(), now_unix()).unwrap();
    assert_eq!(
        card.body.as_deref(),
        Some("Approving allows this for 1 hour.\nWhy: Ship the hotfix\nFor the deploy script.")
    );
}

#[test]
fn the_reason_option_reaches_the_card_and_is_one_line() {
    let phone = Phone::start("reason-cli");
    let out = run(
        &phone.dir,
        &[
            "ask",
            "--reason=Ship the hotfix",
            "--wait",
            "1",
            "--json",
            "--",
            "Deploy",
        ],
    );
    assert_eq!(out.status.code(), Some(5), "{}", text(&out.stderr));
    assert_eq!(
        phone.card(0).0.body.as_deref(),
        Some("Why: Ship the hotfix")
    );
    let long = format!("--reason={}", "é".repeat(201));
    for args in [
        &["ask", "--reason=two\nlines", "--json", "--", "Deploy"][..],
        &["ask", "--reason=tab\there", "--json", "--", "Deploy"],
        &["ask", "--reason=escape\u{1b}[31m", "--json", "--", "Deploy"],
        &["ask", "--reason=   ", "--json", "--", "Deploy"],
        &["ask", "--reason=", "--json", "--", "Deploy"],
        &["ask", long.as_str(), "--json", "--", "Deploy"],
    ] {
        let out = run(&phone.dir, args);
        assert_eq!(out.status.code(), Some(3), "{args:?}");
        assert!(out.stdout.is_empty(), "{args:?}");
        assert!(
            text(&out.stderr).contains("--reason"),
            "{args:?}: {}",
            text(&out.stderr)
        );
    }
    assert_eq!(phone.submissions(), 1);
}
