#![cfg(feature = "cli")]

mod support;

use ripcord::card::{Auth, CardField, Severity};
use ripcord::sender::cards::{
    AskSpec, CardError, NOTICE_TTL_SECS, NoticeSpec, approval_card, notice_card,
};
use support::{CARD_NOTICE, CARD_UNLOCK, T0};

const ID_UNLOCK: &str = "AAECAwQFBgcICQoLDA0ODw";
const ID_NOTICE: &str = "ICEiIyQlJicoKSorLC0uLw";

fn field(k: &str, v: &str) -> CardField {
    CardField {
        k: k.to_owned(),
        v: v.to_owned(),
    }
}

fn ask(title: &str, body: Option<&str>, severity: Severity, auth: Option<Auth>) -> AskSpec {
    AskSpec {
        title: title.to_owned(),
        body: body.map(str::to_owned),
        fields: Vec::new(),
        severity,
        auth,
        timeout_secs: 300,
        wait_secs: None,
        key: None,
        grant: None,
        reason: None,
    }
}

#[test]
fn approval_cards_match_the_spec_example() {
    let spec = AskSpec {
        title: "Deploy café-api to production".to_owned(),
        body: Some("All the tests have run.".to_owned()),
        fields: vec![field("Agent", "Claude"), field("In", "~/code/web/cafe-api")],
        severity: Severity::Warning,
        auth: None,
        timeout_secs: 300,
        wait_secs: None,
        key: None,
        grant: None,
        reason: None,
    };
    let card = approval_card(&spec, ID_UNLOCK, T0).unwrap();
    let expected = CARD_UNLOCK.replace(r#","source":{"sender":"studio mac"}"#, "");
    assert_ne!(expected, CARD_UNLOCK);
    assert_eq!(card.to_bytes().unwrap(), expected.as_bytes());
}

#[test]
fn notice_cards_match_the_spec_example() {
    let spec = NoticeSpec {
        title: "Nightly backup finished".to_owned(),
        body: None,
        fields: Vec::new(),
        severity: Severity::Info,
    };
    let card = notice_card(&spec, ID_NOTICE, T0).unwrap();
    assert_eq!(card.to_bytes().unwrap(), CARD_NOTICE.as_bytes());
    assert_eq!(card.expires_at, T0 + NOTICE_TTL_SECS);
}

#[test]
fn critical_needs_biometric() {
    let card = approval_card(&ask("Wipe", None, Severity::Critical, None), ID_UNLOCK, T0).unwrap();
    assert_eq!(card.auth, Auth::Biometric);

    let err = approval_card(
        &ask("Wipe", None, Severity::Critical, Some(Auth::Unlock)),
        ID_UNLOCK,
        T0,
    )
    .unwrap_err();
    assert_eq!(err, CardError::Rule("critical_auth"));
    assert_eq!(err.to_string(), "critical approvals need --auth biometric");

    let card = approval_card(
        &ask("Wipe", None, Severity::Warning, Some(Auth::Biometric)),
        ID_UNLOCK,
        T0,
    )
    .unwrap();
    assert_eq!(card.auth, Auth::Biometric);
}

#[test]
fn blank_titles_are_refused() {
    let err = approval_card(&ask("   ", None, Severity::Warning, None), ID_UNLOCK, T0).unwrap_err();
    assert_eq!(err, CardError::Rule("title"));
    assert_eq!(err.to_string(), "the title is blank");

    let notice = NoticeSpec {
        title: "   ".to_owned(),
        body: None,
        fields: Vec::new(),
        severity: Severity::Info,
    };
    assert_eq!(
        notice_card(&notice, ID_NOTICE, T0).unwrap_err(),
        CardError::Rule("title")
    );
}

#[test]
fn card_limits_are_errors_not_truncation() {
    let build = |n: usize| {
        let body = "a".repeat(n);
        let spec = ask("Deploy", Some(&body), Severity::Warning, None);
        (approval_card(&spec, ID_UNLOCK, T0), spec)
    };
    let base = build(1).0.unwrap().to_bytes().unwrap().len();
    let n = 1 + 2048 - base;

    let (exact, _) = build(n);
    assert_eq!(exact.unwrap().to_bytes().unwrap().len(), 2048);

    let (over, spec) = build(n + 1);
    let err = over.unwrap_err();
    assert_eq!(err, CardError::TooLarge { bytes: 2049 });
    assert!(err.to_string().contains("2048"));
    assert_eq!(
        err.to_string(),
        "the card is 2049 bytes; the limit is 2048 (shorten the body or fields)"
    );
    assert_eq!(spec.body.as_deref(), Some("a".repeat(n + 1).as_str()));
}

#[test]
fn empty_bodies_are_omitted() {
    let card = approval_card(
        &ask("Deploy", Some("  "), Severity::Warning, None),
        ID_UNLOCK,
        T0,
    )
    .unwrap();
    assert_eq!(card.body, None);

    let kept = approval_card(
        &ask("Deploy", Some(" x "), Severity::Warning, None),
        ID_UNLOCK,
        T0,
    )
    .unwrap();
    assert_eq!(kept.body.as_deref(), Some(" x "));
}

#[test]
fn timeouts_set_the_expiry() {
    let mut spec = ask("Deploy", None, Severity::Warning, None);
    spec.timeout_secs = 1;
    assert_eq!(
        approval_card(&spec, ID_UNLOCK, T0).unwrap().expires_at,
        T0 + 1
    );
    spec.timeout_secs = 604_800;
    assert_eq!(
        approval_card(&spec, ID_UNLOCK, T0).unwrap().expires_at,
        T0 + 604_800
    );
}
