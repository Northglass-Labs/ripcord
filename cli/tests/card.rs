mod support;
use ripcord::Error;
use ripcord::card::*;
use ripcord::encoding::b64url_decode;
use support::*;

fn approve_deny() -> Vec<Action> {
    vec![
        Action {
            id: "approve".into(),
            label: "Approve".into(),
            style: ActionStyle::Default,
        },
        Action {
            id: "deny".into(),
            label: "Deny".into(),
            style: ActionStyle::Destructive,
        },
    ]
}

fn built_unlock() -> Card {
    Card {
        v: 1,
        kind: Kind::Approval,
        request_id: "AAECAwQFBgcICQoLDA0ODw".into(),
        title: "Deploy café-api to production".into(),
        body: Some("All the tests have run.".into()),
        fields: vec![
            CardField {
                k: "Agent".into(),
                v: "Claude".into(),
            },
            CardField {
                k: "In".into(),
                v: "~/code/web/cafe-api".into(),
            },
        ],
        severity: Severity::Warning,
        actions: approve_deny(),
        auth: Auth::Unlock,
        source: Some(Source {
            sender: "studio mac".into(),
        }),
        created_at: 1795581172,
        expires_at: 1795581472,
    }
}

fn built_biometric() -> Card {
    Card {
        v: 1,
        kind: Kind::Approval,
        request_id: "EBESExQVFhcYGRobHB0eHw".into(),
        title: "Delete branch release/2026 on example/repo".into(),
        body: None,
        fields: vec![],
        severity: Severity::Critical,
        actions: approve_deny(),
        auth: Auth::Biometric,
        source: None,
        created_at: 1795581172,
        expires_at: 1795581472,
    }
}

fn built_notice() -> Card {
    Card {
        v: 1,
        kind: Kind::Notice,
        request_id: "ICEiIyQlJicoKSorLC0uLw".into(),
        title: "Nightly backup finished".into(),
        body: None,
        fields: vec![],
        severity: Severity::Info,
        actions: vec![],
        auth: Auth::None,
        source: None,
        created_at: 1795581172,
        expires_at: 1795667572,
    }
}

#[test]
fn cards_serialize_to_known_bytes() {
    let table = [
        (
            built_unlock(),
            CARD_UNLOCK,
            446,
            "7c5789a73e40c8af00490780da5fc6f6106cf3fdeabda3cae4030f1dcdc372fa",
        ),
        (
            built_biometric(),
            CARD_BIOMETRIC,
            321,
            "f2bf77f8f1f0c037cd41ee09db62ad15bbb87044eab2aebfd0b7b25b60f55079",
        ),
        (
            built_notice(),
            CARD_NOTICE,
            188,
            "603b3f862e2b7db7dfbdb1e3fed4d2252351bcb0f5de381883c55db23ade4087",
        ),
    ];
    for (card, text, len, hash) in table {
        let bytes = card.to_bytes().unwrap();
        assert_eq!(bytes, text.as_bytes());
        assert_eq!(bytes.len(), len);
        assert_eq!(hex::encode(card_hash(&bytes)), hash);
    }
}

#[test]
fn from_bytes_round_trips() {
    for (text, built) in [
        (CARD_UNLOCK, built_unlock()),
        (CARD_BIOMETRIC, built_biometric()),
        (CARD_NOTICE, built_notice()),
    ] {
        let parsed = Card::from_bytes(text.as_bytes()).unwrap();
        assert_eq!(parsed, built);
        assert_eq!(parsed.to_bytes().unwrap(), text.as_bytes());
    }
}

fn parse(text: &str) -> Result<Card, Error> {
    Card::from_bytes(text.as_bytes())
}

#[test]
fn rules_reject_invalid_cards() {
    let two_actions = r#""actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}]"#;
    let json = Error::InvalidCard("json");
    let cases: Vec<(String, Error)> = vec![
        (CARD_NOTICE.replace(r#""v":1"#, r#""v":2"#), Error::UnsupportedVersion),
        (CARD_NOTICE.replace(r#""v":1"#, r#""v":"1""#), json.clone()),
        (CARD_NOTICE.replace(r#""title":"Nightly backup finished","#, ""), json.clone()),
        (CARD_NOTICE.replace(r#""title":"Nightly backup finished""#, r#""title":"Nightly backup finished","title":"x""#), json.clone()),
        (CARD_NOTICE.replace("notice", "poll"), json.clone()),
        (CARD_NOTICE.replace("info", "urgent"), json.clone()),
        ("{".to_string(), json.clone()),
        (CARD_NOTICE.replace("ICEiIyQlJicoKSorLC0uLw", "AAECAwQFBgcICQoLDA0O"), Error::InvalidCard("request_id")),
        (CARD_NOTICE.replace("ICEiIyQlJicoKSorLC0uLw", "AAECAwQFBgcICQoLDA0ODw=="), Error::InvalidCard("request_id")),
        (CARD_NOTICE.replace("Nightly backup finished", ""), Error::InvalidCard("title")),
        (CARD_NOTICE.replace("Nightly backup finished", "   "), Error::InvalidCard("title")),
        (CARD_UNLOCK.replace(r#",{"id":"deny","label":"Deny","style":"destructive"}"#, ""), Error::InvalidCard("approval_actions")),
        (
            CARD_UNLOCK.replace(
                two_actions,
                r#""actions":[{"id":"deny","label":"Deny","style":"destructive"},{"id":"approve","label":"Approve","style":"default"}]"#,
            ),
            Error::InvalidCard("approval_actions"),
        ),
        (CARD_UNLOCK.replace(r#""label":"Approve""#, r#""label":"""#), Error::InvalidCard("approval_actions")),
        (CARD_UNLOCK.replace(r#""auth":"unlock""#, r#""auth":"none""#), Error::InvalidCard("approval_auth")),
        (CARD_BIOMETRIC.replace(r#""auth":"biometric""#, r#""auth":"unlock""#), Error::InvalidCard("critical_auth")),
        (CARD_NOTICE.replace(r#""actions":[]"#, two_actions), Error::InvalidCard("notice_actions")),
        (CARD_NOTICE.replace(r#""auth":"none""#, r#""auth":"unlock""#), Error::InvalidCard("notice_auth")),
        (CARD_NOTICE.replace(r#""expires_at":1795667572"#, r#""expires_at":1795581172"#), Error::InvalidCard("expiry")),
    ];
    for (text, want) in cases {
        assert_eq!(parse(&text).unwrap_err(), want, "{text}");
    }
}

#[test]
fn unknown_fields_are_ignored() {
    let text = CARD_NOTICE.strip_suffix('}').unwrap().to_string() + r#","x_future":true}"#;
    assert_eq!(parse(&text).unwrap(), card_notice());
}

#[test]
fn version_is_checked_before_parsing() {
    assert_eq!(
        parse(r#"{"v":2,"kind":"poll"}"#).unwrap_err(),
        Error::UnsupportedVersion
    );
    assert_eq!(parse(r#"{"v":1}"#).unwrap_err(), Error::InvalidCard("json"));
}

#[test]
fn size_limit_counts_bytes_not_characters() {
    let mut card = card_unlock();
    let without_body = card.to_bytes().unwrap().len() - "All the tests have run.".len();
    let body_bytes = MAX_CARD_BYTES - without_body;
    let mut body = "é".repeat(body_bytes / 2);
    if body_bytes % 2 == 1 {
        body.push('a');
    }
    card.body = Some(body.clone());
    let bytes = card.to_bytes().unwrap();
    assert_eq!(bytes.len(), MAX_CARD_BYTES);
    assert!(Card::from_bytes(&bytes).is_ok());
    assert!(body.chars().count() < body.len());
    card.body = Some(body + "a");
    assert_eq!(card.to_bytes().unwrap_err(), Error::InvalidCard("size"));
    let mut over = bytes.clone();
    over.insert(over.len() - 1, b' ');
    assert_eq!(
        Card::from_bytes(&over).unwrap_err(),
        Error::InvalidCard("size")
    );
}

#[test]
fn invalid_utf8_is_rejected() {
    let mut bytes = CARD_NOTICE.as_bytes().to_vec();
    let at = CARD_NOTICE.find("Nightly").unwrap() + 3;
    bytes.insert(at, 0xff);
    assert_eq!(
        Card::from_bytes(&bytes).unwrap_err(),
        Error::InvalidCard("json")
    );
}

#[test]
fn has_action_finds_ids() {
    assert!(card_unlock().has_action("approve"));
    assert!(card_unlock().has_action("deny"));
    assert!(!card_unlock().has_action("maybe"));
    assert!(!card_notice().has_action("approve"));
}

#[test]
fn new_request_id_is_valid_and_random() {
    let (a, b) = (new_request_id(), new_request_id());
    assert_eq!(a.len(), 22);
    assert_eq!(b64url_decode(&a).unwrap().len(), 16);
    assert_ne!(a, b);
    let mut card = card_notice();
    card.request_id = a;
    assert_eq!(card.validate(), Ok(()));
}
