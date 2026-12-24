mod support;
use ripcord::Error;
use ripcord::card::{Card, card_hash, new_request_id};
use ripcord::decision::*;
use ripcord::encoding::b64url_encode;
use support::*;

const D_UNLOCK: &str = "00000013726970636f72642d6465636973696f6e2d763100000007696e626f782d310000000873656e6465722d310000001641414543417751464267634943516f4c4441304f4477000000207c5789a73e40c8af00490780da5fc6f6106cf3fdeabda3cae4030f1dcdc372fa00000007617070726f766500000008000000006b06651000000008000000006b066620";
const D_BIOMETRIC: &str = "00000013726970636f72642d6465636973696f6e2d763100000007696e626f782d310000000873656e6465722d310000001645424553457851564668635947526f6248423065487700000020f2bf77f8f1f0c037cd41ee09db62ad15bbb87044eab2aebfd0b7b25b60f550790000000464656e7900000008000000006b06657400000008000000006b066620";
const EXP: u64 = 1795581472;

fn unlock_hash() -> [u8; 32] {
    card_hash(CARD_UNLOCK.as_bytes())
}

fn verify(card: &Card, hash: &[u8; 32], d: &Decision) -> Result<VerifiedDecision, Error> {
    verify_decision(&device_public_keys(), INBOX_ID, SENDER_ID, card, hash, d)
}

fn sign_unlock(kind: KeyKind, action: &str, at: u64) -> Decision {
    let u = card_unlock();
    let key = if kind == KeyKind::Std {
        device_sig_key()
    } else {
        device_strict_key()
    };
    sign_decision(
        &key,
        kind,
        &DecisionContext::for_card(INBOX_ID, SENDER_ID, &u, unlock_hash()),
        action,
        at,
    )
}

#[test]
fn decision_messages_match_known_answers() {
    let (u, b) = (card_unlock(), card_biometric());
    let cu = DecisionContext::for_card(INBOX_ID, SENDER_ID, &u, card_hash(CARD_UNLOCK.as_bytes()));
    let cb = DecisionContext::for_card(
        INBOX_ID,
        SENDER_ID,
        &b,
        card_hash(CARD_BIOMETRIC.as_bytes()),
    );
    assert_eq!(
        hex::encode(decision_message(&cu, "approve", 1795581200)),
        D_UNLOCK
    );
    assert_eq!(
        hex::encode(decision_message(&cb, "deny", 1795581300)),
        D_BIOMETRIC
    );
}

#[test]
fn std_key_approves_unlock_card() {
    let u = card_unlock();
    let hash = card_hash(CARD_UNLOCK.as_bytes());
    let d = sign_decision(
        &device_sig_key(),
        KeyKind::Std,
        &DecisionContext::for_card(INBOX_ID, SENDER_ID, &u, hash),
        "approve",
        1795581200,
    );
    let json = serde_json::to_string(&d).unwrap();
    assert!(
        json.starts_with(r#"{"action_id":"approve","decided_at":1795581200,"key":"std","sig_d":""#)
    );
    assert_eq!(d.sig_d.len(), 86);
    assert_eq!(
        verify_decision(&device_public_keys(), INBOX_ID, SENDER_ID, &u, &hash, &d),
        Ok(VerifiedDecision {
            action_id: "approve".into(),
            decided_at: 1795581200,
            key: KeyKind::Std,
            approved: true
        })
    );
}

#[test]
fn strict_key_is_accepted_on_unlock_card() {
    let d = sign_unlock(KeyKind::Strict, "approve", 1795581250);
    let v = verify(&card_unlock(), &unlock_hash(), &d).unwrap();
    assert_eq!(v.key, KeyKind::Strict);
    assert!(v.approved);
}

#[test]
fn biometric_card_requires_strict_key() {
    let b = card_biometric();
    let hash = card_hash(CARD_BIOMETRIC.as_bytes());
    let ctx = DecisionContext::for_card(INBOX_ID, SENDER_ID, &b, hash);
    let std = sign_decision(&device_sig_key(), KeyKind::Std, &ctx, "approve", 1795581300);
    assert_eq!(verify(&b, &hash, &std), Err(Error::WrongKeyForAuth));
    let strict = sign_decision(
        &device_strict_key(),
        KeyKind::Strict,
        &ctx,
        "deny",
        1795581300,
    );
    let v = verify(&b, &hash, &strict).unwrap();
    assert!(!v.approved);
    assert_eq!(v.action_id, "deny");
}

#[test]
fn unknown_action_is_rejected() {
    let d = sign_unlock(KeyKind::Std, "maybe", 1795581200);
    assert_eq!(
        verify(&card_unlock(), &unlock_hash(), &d),
        Err(Error::UnknownAction)
    );
}

#[test]
fn notice_cannot_be_decided() {
    let n = card_notice();
    let hash = card_hash(CARD_NOTICE.as_bytes());
    let d = sign_decision(
        &device_sig_key(),
        KeyKind::Std,
        &DecisionContext::for_card(INBOX_ID, SENDER_ID, &n, hash),
        "approve",
        1795581200,
    );
    assert_eq!(verify(&n, &hash, &d), Err(Error::UnknownAction));
}

#[test]
fn decided_at_boundary() {
    let at = sign_unlock(KeyKind::Std, "approve", EXP);
    assert!(verify(&card_unlock(), &unlock_hash(), &at).is_ok());
    let late = sign_unlock(KeyKind::Std, "approve", EXP + 1);
    assert_eq!(
        verify(&card_unlock(), &unlock_hash(), &late),
        Err(Error::DecidedAfterExpiry)
    );
}

#[test]
fn hub_cannot_flip_or_replay_answers() {
    let (u, hash) = (card_unlock(), unlock_hash());
    let deny = sign_unlock(KeyKind::Std, "deny", 1795581200);
    let flipped = Decision {
        action_id: "approve".into(),
        ..deny.clone()
    };
    assert_eq!(verify(&u, &hash, &flipped), Err(Error::BadSignature));

    let base = sign_unlock(KeyKind::Std, "approve", 1795581200);
    let later = Decision {
        decided_at: base.decided_at + 1,
        ..base.clone()
    };
    assert_eq!(verify(&u, &hash, &later), Err(Error::BadSignature));

    let rekeyed = Decision {
        key: KeyKind::Strict,
        ..base.clone()
    };
    assert_eq!(verify(&u, &hash, &rekeyed), Err(Error::BadSignature));

    let mut other = u.clone();
    other.request_id = new_request_id();
    let other_hash = card_hash(&other.to_bytes().unwrap());
    assert_eq!(verify(&other, &other_hash, &base), Err(Error::BadSignature));

    let by_sender = sign_decision(
        &sender_key(),
        KeyKind::Std,
        &DecisionContext::for_card(INBOX_ID, SENDER_ID, &u, hash),
        "approve",
        1795581200,
    );
    assert_eq!(verify(&u, &hash, &by_sender), Err(Error::BadSignature));
}

#[test]
fn malformed_sig_d_is_rejected() {
    let base = sign_unlock(KeyKind::Std, "approve", 1795581200);
    for bad in ["!!!".to_string(), b64url_encode(&[5u8; 63])] {
        let d = Decision {
            sig_d: bad.clone(),
            ..base.clone()
        };
        assert_eq!(
            verify(&card_unlock(), &unlock_hash(), &d),
            Err(Error::Malformed("sig_d")),
            "{bad}"
        );
    }
}

#[test]
fn key_kind_wire_names() {
    assert_eq!(serde_json::to_string(&KeyKind::Std).unwrap(), "\"std\"");
    assert_eq!(
        serde_json::to_string(&KeyKind::Strict).unwrap(),
        "\"strict\""
    );
    assert_eq!(
        serde_json::from_str::<KeyKind>("\"std\"").unwrap(),
        KeyKind::Std
    );
    assert_eq!(
        serde_json::from_str::<KeyKind>("\"strict\"").unwrap(),
        KeyKind::Strict
    );
    assert!(serde_json::from_str::<KeyKind>("\"biometric\"").is_err());
}
