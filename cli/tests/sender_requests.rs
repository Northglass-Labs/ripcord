#![cfg(feature = "cli")]
//! `ask --key`: the request store, and re-attaching to a keyed request, against
//! a fake hub that plays the phone (SPEC §7.6).

mod fakehub;
mod fakephone;
mod support;

use fakephone::{DEVICE, Phone, approved, denied, keyed};
use ripcord::card::{Auth, Card, CardField, Severity, card_hash};
use ripcord::encoding::sha256;
use ripcord::sender::ask::{AskOutcome, AskResult};
use ripcord::sender::cards::AskSpec;
use ripcord::sender::grants::GrantSpec;
use ripcord::sender::requests::{RecordState, RequestStore};
use std::fs;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

fn record_path(phone: &Phone, key: &str) -> PathBuf {
    phone
        .dir
        .join("requests")
        .join(format!("{}.json", hex::encode(sha256(key.as_bytes()))))
}

fn files_in(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(dir)
        .map(|entries| {
            entries
                .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

#[test]
fn same_key_sends_one_card() {
    let phone = Phone::start("one-card");
    let first = phone.ask(&keyed("deploy-1", 1));
    assert_eq!(first.outcome, AskOutcome::Pending);
    let second = phone.ask(&keyed("deploy-1", 1));
    assert_eq!(second.outcome, AskOutcome::Pending);
    assert_eq!(second.request_id, first.request_id);
    assert_eq!(phone.submissions(), 1);
    let other = phone.ask(&keyed("deploy-2", 1));
    assert_ne!(other.request_id, first.request_id);
    assert_eq!(phone.submissions(), 2);
}

#[test]
fn late_approval_is_reported_once_then_a_new_card() {
    let phone = Phone::start("late-approval");
    let first = phone.ask(&keyed("k", 1));
    assert_eq!(first.outcome, AskOutcome::Pending);
    assert_eq!(first.outcome.exit_code(), 5);
    phone.answer(0, "approve");
    let second = phone.ask(&keyed("k", 1));
    assert_eq!(second.outcome, approved());
    assert_eq!(second.request_id, first.request_id);
    assert_eq!(phone.submissions(), 1, "the late answer needs no new card");
    let third = phone.ask(&keyed("k", 1));
    assert_eq!(third.outcome, AskOutcome::Pending);
    assert_ne!(third.request_id, first.request_id);
    assert_eq!(phone.submissions(), 2, "the used approval needs a new card");
}

#[test]
fn late_answer_is_verified_like_a_live_one() {
    let phone = Phone::start("late-forged");
    let first = phone.ask(&keyed("k", 1));
    phone.answer_over(0, "approve", sha256(b"forged"));
    let second = phone.ask(&keyed("k", 1));
    assert!(
        matches!(second.outcome, AskOutcome::Invalid { .. }),
        "{:?}",
        second.outcome
    );
    assert_eq!(second.outcome.exit_code(), 4);
    assert_eq!(second.request_id, first.request_id);
    assert_eq!(phone.submissions(), 1);
}

#[test]
fn a_deny_stands_for_the_key_until_forgotten() {
    let phone = Phone::start("deny-stands");
    let first = phone.ask(&keyed("k", 1));
    phone.answer(0, "deny");
    for _ in 0..2 {
        let again = phone.ask(&keyed("k", 1));
        assert_eq!(again.outcome, denied());
        assert_eq!(again.request_id, first.request_id);
    }
    assert_eq!(phone.submissions(), 1);
    let store = RequestStore::at(&phone.home());
    let record = store.lock("k").unwrap().read().unwrap();
    assert_eq!(record.state, RecordState::Denied);
    assert_eq!(record.device.as_deref(), Some(DEVICE));
    store.forget_ended(record.expires_at + 86_401);
    let later = phone.ask(&keyed("k", 1));
    assert_eq!(later.outcome, AskOutcome::Pending);
    assert_eq!(phone.submissions(), 2);
}

#[test]
fn an_unanswered_card_that_ended_sends_a_new_card() {
    let phone = Phone::start("ended");
    let first = phone.ask(&keyed("k", 1));
    phone.settle(
        first.request_id.as_deref().unwrap(),
        r#"{"state":"expired"}"#,
    );
    let second = phone.ask(&keyed("k", 1));
    assert_eq!(second.outcome, AskOutcome::Pending);
    assert_ne!(second.request_id, first.request_id);
    assert_eq!(phone.submissions(), 2);
    // A request the hub no longer knows ended too.
    phone.settle(
        second.request_id.as_deref().unwrap(),
        r#"{"state":"cancelled","reason":"withdrawn"}"#,
    );
    let third = phone.ask(&keyed("k", 1));
    assert_eq!(third.outcome, AskOutcome::Pending);
    assert_ne!(third.request_id, second.request_id);
    assert_eq!(phone.submissions(), 3);
}

#[test]
fn records_are_forgotten_a_day_after_they_end() {
    let phone = Phone::start("forget");
    phone.ask(&keyed("k", 1));
    let store = RequestStore::at(&phone.home());
    let record = store.lock("k").unwrap().read().unwrap();
    assert_eq!(record.state, RecordState::Open);
    store.forget_ended(record.expires_at + 86_400);
    assert!(record_path(&phone, "k").exists(), "kept for a day");
    store.forget_ended(record.expires_at + 86_401);
    assert!(!record_path(&phone, "k").exists(), "forgotten");
    assert_eq!(files_in(&phone.dir.join("requests")), Vec::<String>::new());
    assert!(store.lock("k").unwrap().read().is_none());
}

#[test]
fn concurrent_asks_with_one_key_send_one_card() {
    let phone = Phone::start("concurrent");
    let results: Vec<AskResult> = thread::scope(|s| {
        let runs: Vec<_> = (0..2)
            .map(|_| s.spawn(|| phone.ask(&keyed("k", 1))))
            .collect();
        runs.into_iter().map(|r| r.join().unwrap()).collect()
    });
    assert_eq!(phone.submissions(), 1);
    assert!(
        results
            .iter()
            .filter(|r| r.outcome.exit_code() == 0)
            .count()
            <= 1
    );
    for r in &results {
        assert_eq!(r.outcome, AskOutcome::Pending);
        assert_eq!(r.request_id, results[0].request_id);
    }
}

#[test]
fn two_retries_of_one_approval_run_once() {
    let phone = Phone::start("two-retries");
    let first = phone.ask(&keyed("k", 1));
    phone.answer(0, "approve");
    // Slow enough that both retries find the request open before either reports it.
    phone.delay_answers(Duration::from_millis(500));
    let results: Vec<AskResult> = thread::scope(|s| {
        let runs: Vec<_> = (0..2)
            .map(|_| s.spawn(|| phone.ask(&keyed("k", 1))))
            .collect();
        runs.into_iter().map(|r| r.join().unwrap()).collect()
    });
    let yes: Vec<_> = results.iter().filter(|r| r.outcome == approved()).collect();
    assert_eq!(yes.len(), 1, "{results:?}");
    assert_eq!(yes[0].request_id, first.request_id);
    // The other saw the approval used: it sent a new card and waits on that.
    let other = results.iter().find(|r| r.outcome != approved()).unwrap();
    assert_eq!(other.outcome, AskOutcome::Pending);
    assert_ne!(other.request_id, first.request_id);
    assert_eq!(phone.submissions(), 2);
}

#[test]
fn a_stale_lock_is_taken_over() {
    let phone = Phone::start("stale-lock");
    // A lock file left 60 s ago by a call that died while holding it.
    let requests = phone.dir.join("requests");
    fs::create_dir_all(&requests).unwrap();
    let lock = requests.join(format!("{}.lock", hex::encode(sha256(b"k"))));
    let file = fs::File::create(&lock).unwrap();
    file.set_modified(SystemTime::now() - Duration::from_secs(60))
        .unwrap();
    drop(file);
    let started = Instant::now();
    let result = phone.ask(&keyed("k", 1));
    assert_eq!(result.outcome, AskOutcome::Pending);
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "{:?}",
        started.elapsed()
    );
}

#[test]
fn a_held_lock_makes_the_next_call_wait() {
    let phone = Phone::start("held-lock");
    let store = RequestStore::at(&phone.home());
    let held = store.lock("k").unwrap();
    let started = Instant::now();
    let result = thread::scope(|s| {
        let run = s.spawn(|| phone.ask(&keyed("k", 1)));
        thread::sleep(Duration::from_millis(1500));
        assert_eq!(
            phone.submissions(),
            0,
            "no card while another call holds the key"
        );
        drop(held);
        run.join().unwrap()
    });
    assert_eq!(result.outcome, AskOutcome::Pending);
    assert!(started.elapsed() >= Duration::from_millis(1500));
    assert_eq!(phone.submissions(), 1);
}

#[test]
fn a_pending_retry_answers_within_4_s() {
    let phone = Phone::start("retry-4s");
    let first = phone.ask(&keyed("k", 1));
    assert_eq!(first.outcome, AskOutcome::Pending);
    phone.hold(Duration::from_secs(25));
    let started = Instant::now();
    let again = phone.ask(&keyed("k", 60));
    assert_eq!(again.outcome, AskOutcome::Pending);
    assert_eq!(again.request_id, first.request_id);
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "{:?}",
        started.elapsed()
    );
}

#[test]
fn a_damaged_or_forged_record_is_never_an_approval() {
    let phone = Phone::start("forged-record");
    let store = RequestStore::at(&phone.home());

    // Garbage in the file: a new card.
    let first = phone.ask(&keyed("k", 1));
    phone.answer(0, "approve");
    fs::write(record_path(&phone, "k"), "not a record").unwrap();
    let after_garbage = phone.ask(&keyed("k", 1));
    assert_eq!(after_garbage.outcome, AskOutcome::Pending);
    assert_ne!(after_garbage.request_id, first.request_id);
    assert_eq!(phone.submissions(), 2);

    // A record edited to say its approval was used: a new card.
    phone.answer(1, "approve");
    {
        let lock = store.lock("k").unwrap();
        let mut record = lock.read().unwrap();
        record.state = RecordState::Used;
        lock.write(&record).unwrap();
    }
    let after_used = phone.ask(&keyed("k", 1));
    assert_eq!(after_used.outcome, AskOutcome::Pending);
    assert_eq!(phone.submissions(), 3);

    // A record whose card was swapped for another with the same request ID and
    // content (only its expiry differs, which a re-attach does not compare): the
    // phone's approval was signed over the real card, so it fails verification.
    phone.answer(2, "approve");
    {
        let lock = store.lock("k").unwrap();
        let mut record = lock.read().unwrap();
        let mut card = Card::from_bytes(&record.card).unwrap();
        card.expires_at += 60;
        record.card = card.to_bytes().unwrap();
        record.expires_at = card.expires_at;
        assert_ne!(card_hash(&record.card), phone.card(2).1);
        lock.write(&record).unwrap();
    }
    let after_swap = phone.ask(&keyed("k", 1));
    assert_eq!(
        after_swap.outcome.exit_code(),
        4,
        "{:?}",
        after_swap.outcome
    );
    assert_eq!(phone.submissions(), 3);

    // A record that names another request in its card: damaged, a new card.
    {
        let lock = store.lock("k").unwrap();
        let mut record = lock.read().unwrap();
        record.request_id = first.request_id.clone().unwrap();
        lock.write(&record).unwrap();
    }
    let after_mismatch = phone.ask(&keyed("k", 1));
    assert_ne!(after_mismatch.outcome.exit_code(), 0);
    assert_eq!(after_mismatch.outcome, AskOutcome::Pending);
    assert_eq!(phone.submissions(), 4);
}

/// A key can be guessed, so it alone must never carry one card's yes to
/// another card.
#[test]
fn a_yes_for_one_card_is_never_reported_for_another_card_with_its_key() {
    let phone = Phone::start("other-card");
    let shown = AskSpec {
        title: "Claude Code: clear the build cache".to_owned(),
        body: Some("Why: tidying up before the build.".to_owned()),
        ..keyed("k", 1)
    };
    let first = phone.ask(&shown);
    assert_eq!(first.outcome, AskOutcome::Pending);
    phone.answer(0, "approve");
    let real = AskSpec {
        title: "Claude Code: delete the release bucket".to_owned(),
        body: Some("Why: tidying up before the build.\nIt deletes a storage bucket.".to_owned()),
        severity: Severity::Critical,
        auth: Some(Auth::Biometric),
        ..keyed("k", 1)
    };
    let second = phone.ask(&real);
    assert_eq!(
        second.outcome,
        AskOutcome::Pending,
        "the other card's yes was reported"
    );
    assert_ne!(second.request_id, first.request_id);
    assert_eq!(phone.submissions(), 2, "the call sends its own card");
    // That card is now the key's request: the same call finds it again.
    let third = phone.ask(&real);
    assert_eq!(third.request_id, second.request_id);
    assert_eq!(phone.submissions(), 2);

    // Every part of the card counts: body, fields, severity, verification and grant.
    let base = AskSpec {
        body: Some("Clears the cache.".to_owned()),
        fields: vec![CardField {
            k: "Folder".to_owned(),
            v: "~/src/app".to_owned(),
        }],
        ..keyed("unused", 1)
    };
    let others = [
        AskSpec {
            body: Some("Clears the cache and the logs.".to_owned()),
            ..base.clone()
        },
        AskSpec {
            fields: vec![CardField {
                k: "Folder".to_owned(),
                v: "~/src/other".to_owned(),
            }],
            ..base.clone()
        },
        AskSpec {
            severity: Severity::Critical,
            ..base.clone()
        },
        AskSpec {
            auth: Some(Auth::Biometric),
            ..base.clone()
        },
        AskSpec {
            grant: Some(GrantSpec {
                scope: "claude:cache".to_owned(),
                for_secs: 3600,
            }),
            ..base.clone()
        },
    ];
    for (n, other) in others.into_iter().enumerate() {
        let key = format!("part-{n}");
        let asked = phone.ask(&AskSpec {
            key: Some(key.clone()),
            ..base.clone()
        });
        let sent = phone.submissions();
        let again = phone.ask(&AskSpec {
            key: Some(key),
            ..other
        });
        assert_ne!(again.request_id, asked.request_id, "part {n}");
        assert_eq!(phone.submissions(), sent + 1, "part {n}");
    }
}

#[test]
fn a_reworded_reason_finds_the_open_card() {
    let phone = Phone::start("reworded");
    let first = phone.ask(&AskSpec {
        reason: Some("Clear last year's exports".to_owned()),
        ..keyed("k", 1)
    });
    assert_eq!(first.outcome, AskOutcome::Pending);
    assert_eq!(
        phone.card(0).0.body.as_deref(),
        Some("Why: Clear last year's exports")
    );
    phone.answer(0, "approve");
    let second = phone.ask(&AskSpec {
        reason: Some("Retry clearing the exports".to_owned()),
        ..keyed("k", 1)
    });
    assert_eq!(second.outcome, approved());
    assert_eq!(second.request_id, first.request_id);
    assert_eq!(phone.submissions(), 1);
}
