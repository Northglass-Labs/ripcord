#![cfg(feature = "cli")]
mod support;

use ripcord::card::{Card, card_hash};
use ripcord::decision::{DecisionContext, KeyKind, VerifiedDecision, sign_decision};
use ripcord::sender::ask::{
    AskOutcome, Collector, GrantReport, LinkEvent, UnavailableReason, judge,
};
use ripcord::sender::hub::Settlement;
use serde_json::json;
use support::*;

fn decided(card: &Card, bytes: &[u8], key: KeyKind, action: &str, at: u64) -> Settlement {
    let hash = card_hash(bytes);
    let ctx = DecisionContext::for_card(INBOX_ID, SENDER_ID, card, hash);
    let signer = match key {
        KeyKind::Std => device_sig_key(),
        KeyKind::Strict => device_strict_key(),
    };
    let d = sign_decision(&signer, key, &ctx, action, at);
    Settlement::Decided(serde_json::to_value(d).unwrap())
}

fn judge_unlock(s: &Settlement) -> LinkEvent {
    let card = card_unlock();
    judge(
        s,
        &device_public_keys(),
        INBOX_ID,
        SENDER_ID,
        &card,
        &card_hash(CARD_UNLOCK.as_bytes()),
    )
}

fn valid(action: &str) -> LinkEvent {
    LinkEvent::Valid(VerifiedDecision {
        action_id: action.into(),
        decided_at: 1795581200,
        key: KeyKind::Std,
        approved: action == "approve",
    })
}

fn invalid(reason: &str) -> LinkEvent {
    LinkEvent::Invalid(reason.into())
}

fn names() -> Vec<String> {
    vec!["Test iPhone".into(), "Work iPad".into()]
}

#[test]
fn exit_codes_follow_spec_7_6() {
    let u = AskOutcome::Unavailable {
        reason: UnavailableReason::HubUnavailable,
        message: "x".into(),
    };
    assert_eq!(AskOutcome::Approved { device: "a".into() }.exit_code(), 0);
    assert_eq!(
        AskOutcome::Denied {
            action_id: "deny".into(),
            device: "a".into()
        }
        .exit_code(),
        1
    );
    assert_eq!(AskOutcome::TimedOut.exit_code(), 2);
    assert_eq!(u.exit_code(), 3);
    assert_eq!(
        AskOutcome::Invalid {
            device: "a".into(),
            reason: "r".into()
        }
        .exit_code(),
        4
    );
}

#[test]
fn json_has_seven_keys_in_order() {
    let j = |o: &AskOutcome, w, r| serde_json::to_string(&o.report(w, r)).unwrap();
    assert_eq!(
        j(
            &AskOutcome::Approved {
                device: "Test iPhone".into()
            },
            1500,
            Some("AAECAwQFBgcICQoLDA0ODw")
        ),
        r#"{"decision":"approved","action_id":"approve","device":"Test iPhone","waited_ms":1500,"request_id":"AAECAwQFBgcICQoLDA0ODw","error":null,"grant":null}"#
    );
    let u = AskOutcome::Unavailable {
        reason: UnavailableReason::NotPaired,
        message: "m".into(),
    };
    assert_eq!(
        j(&u, 0, None),
        r#"{"decision":"unavailable","action_id":null,"device":null,"waited_ms":0,"request_id":null,"error":"not_paired","grant":null}"#
    );
    let i = AskOutcome::Invalid {
        device: "Work iPad".into(),
        reason: "bad signature".into(),
    };
    assert_eq!(
        j(&i, 5, None),
        r#"{"decision":"invalid","action_id":null,"device":"Work iPad","waited_ms":5,"request_id":null,"error":"invalid_answer","grant":null}"#
    );
    assert_eq!(
        j(&AskOutcome::TimedOut, 7, None),
        r#"{"decision":"timeout","action_id":null,"device":null,"waited_ms":7,"request_id":null,"error":null,"grant":null}"#
    );
    let d = AskOutcome::Denied {
        action_id: "deny".into(),
        device: "Test iPhone".into(),
    };
    assert_eq!(
        j(&d, 1, None),
        r#"{"decision":"denied","action_id":"deny","device":"Test iPhone","waited_ms":1,"request_id":null,"error":null,"grant":null}"#
    );
    let mut granted = AskOutcome::Approved {
        device: "Test iPhone".into(),
    }
    .report(0, Some("AAECAwQFBgcICQoLDA0ODw"));
    granted.grant = Some(GrantReport {
        scope: "claude:release:example".into(),
        until: 1_795_584_772,
    });
    assert_eq!(
        serde_json::to_string(&granted).unwrap(),
        r#"{"decision":"approved","action_id":"approve","device":"Test iPhone","waited_ms":0,"request_id":"AAECAwQFBgcICQoLDA0ODw","error":null,"grant":{"scope":"claude:release:example","until":1795584772}}"#
    );
    for (r, s) in [
        (UnavailableReason::NotPaired, "not_paired"),
        (UnavailableReason::BadConfig, "bad_config"),
        (UnavailableReason::InvalidCard, "invalid_card"),
        (UnavailableReason::HubUnavailable, "hub_unavailable"),
    ] {
        assert_eq!(r.as_str(), s);
    }
}

#[test]
fn pending_exits_5_and_reports_pending() {
    assert_eq!(AskOutcome::Pending.exit_code(), 5);
    assert_eq!(
        serde_json::to_string(&AskOutcome::Pending.report(2000, Some("AAECAwQFBgcICQoLDA0ODw")))
            .unwrap(),
        r#"{"decision":"pending","action_id":null,"device":null,"waited_ms":2000,"request_id":"AAECAwQFBgcICQoLDA0ODw","error":null,"grant":null}"#
    );
}

#[test]
fn valid_decisions_are_accepted() {
    let card = card_unlock();
    let s = decided(
        &card,
        CARD_UNLOCK.as_bytes(),
        KeyKind::Std,
        "approve",
        1795581200,
    );
    match judge_unlock(&s) {
        LinkEvent::Valid(v) => assert!(v.approved),
        _ => panic!("expected valid"),
    }
    let s = decided(
        &card,
        CARD_UNLOCK.as_bytes(),
        KeyKind::Std,
        "deny",
        1795581200,
    );
    match judge_unlock(&s) {
        LinkEvent::Valid(v) => assert!(!v.approved),
        _ => panic!("expected valid"),
    }
}

fn reason(e: LinkEvent) -> String {
    match e {
        LinkEvent::Invalid(r) => r,
        _ => panic!("expected invalid"),
    }
}

#[test]
fn forged_decisions_are_invalid() {
    let card = card_unlock();
    let forged = CARD_UNLOCK.replace("café-api", "evil-api");
    let s = decided(
        &card,
        forged.as_bytes(),
        KeyKind::Std,
        "approve",
        1795581200,
    );
    assert_eq!(reason(judge_unlock(&s)), "bad signature");

    let bio = card_biometric();
    let s = decided(
        &bio,
        CARD_BIOMETRIC.as_bytes(),
        KeyKind::Std,
        "approve",
        1795581200,
    );
    let e = judge(
        &s,
        &device_public_keys(),
        INBOX_ID,
        SENDER_ID,
        &bio,
        &card_hash(CARD_BIOMETRIC.as_bytes()),
    );
    assert_eq!(reason(e), "wrong key for auth policy");

    let s = decided(
        &card,
        CARD_UNLOCK.as_bytes(),
        KeyKind::Std,
        "approve",
        1795581473,
    );
    assert_eq!(reason(judge_unlock(&s)), "decided after expiry");

    let s = decided(
        &card,
        CARD_UNLOCK.as_bytes(),
        KeyKind::Std,
        "maybe",
        1795581200,
    );
    assert_eq!(reason(judge_unlock(&s)), "unknown action");
}

#[test]
fn malformed_decisions_are_invalid() {
    let s = Settlement::Decided(
        json!({"action_id":"approve","decided_at":"soon","key":"std","sig_d":"x"}),
    );
    assert_eq!(reason(judge_unlock(&s)), "malformed decision");
    let s = Settlement::Decided(json!({"action_id":"approve"}));
    assert_eq!(reason(judge_unlock(&s)), "malformed decision");
    let s = Settlement::Decided(
        json!({"action_id":"approve","decided_at":1795581200,"key":"std","sig_d":"AA"}),
    );
    assert_eq!(reason(judge_unlock(&s)), "malformed sig_d");
}

#[test]
fn settlements_without_a_decision_are_no_answer() {
    for s in [
        Settlement::Cancelled("answered_elsewhere".into()),
        Settlement::Expired,
        Settlement::Gone,
        Settlement::Pending,
    ] {
        assert!(matches!(judge_unlock(&s), LinkEvent::NoAnswer));
    }
}

#[test]
fn first_valid_answer_wins() {
    let mut c = Collector::new(names());
    assert_eq!(
        c.on_event(1, valid("approve")),
        Some(AskOutcome::Approved {
            device: "Work iPad".into()
        })
    );
}

#[test]
fn an_invalid_answer_leaves_the_others_open() {
    let mut c = Collector::new(names());
    assert_eq!(c.on_event(0, invalid("bad signature")), None);
    assert_eq!(c.open_links(), vec![1]);
    assert_eq!(
        c.on_event(1, valid("deny")),
        Some(AskOutcome::Denied {
            action_id: "deny".into(),
            device: "Work iPad".into()
        })
    );
}

#[test]
fn all_invalid_is_invalid() {
    let mut c = Collector::new(names());
    assert_eq!(c.on_event(0, invalid("bad signature")), None);
    assert_eq!(
        c.on_event(1, invalid("unknown action")),
        Some(AskOutcome::Invalid {
            device: "Test iPhone".into(),
            reason: "bad signature".into()
        })
    );
}

#[test]
fn silence_times_out() {
    let mut c = Collector::new(names());
    assert_eq!(c.on_event(0, LinkEvent::NoAnswer), None);
    assert_eq!(
        c.on_event(1, LinkEvent::NoAnswer),
        Some(AskOutcome::TimedOut)
    );
    let mut c = Collector::new(names());
    assert_eq!(c.on_event(0, invalid("bad signature")), None);
    assert_eq!(
        c.on_event(1, LinkEvent::NoAnswer),
        Some(AskOutcome::Invalid {
            device: "Test iPhone".into(),
            reason: "bad signature".into()
        })
    );
}

#[test]
fn the_deadline_reports_what_arrived() {
    let mut c = Collector::new(names());
    assert_eq!(c.on_deadline(), AskOutcome::TimedOut);
    c.on_event(0, invalid("bad signature"));
    assert_eq!(
        c.on_deadline(),
        AskOutcome::Invalid {
            device: "Test iPhone".into(),
            reason: "bad signature".into()
        }
    );
}

#[test]
fn done_links_ignore_later_events() {
    let mut c = Collector::new(names());
    assert_eq!(c.on_event(0, LinkEvent::NoAnswer), None);
    assert_eq!(c.on_event(0, valid("approve")), None);
}
