mod support;
use ripcord::card::{Card, MAX_CARD_BYTES, card_hash};
use ripcord::decision::*;
use ripcord::encoding::{Field, msg, sha256};
use ripcord::envelope::*;
use ripcord::keys::*;
use ripcord::pairing::*;
use serde::de::DeserializeOwned;
use support::vectors::*;
use support::*;

fn load<T: DeserializeOwned>(file: &str) -> T {
    let path = format!("{}/../protocol/vectors/{file}", env!("CARGO_MANIFEST_DIR"));
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{path}: {e}"));
    serde_json::from_str(&text).unwrap_or_else(|e| panic!("{path}: {e}"))
}

#[test]
fn msg_vectors() {
    let v: MsgVectors = load("msg.json");
    assert_eq!(v.cases.len(), 7);
    for case in &v.cases {
        let raw: Vec<Vec<u8>> = case
            .fields
            .iter()
            .map(|f| {
                if let MsgField::Hex(x) = f {
                    h(x)
                } else {
                    vec![]
                }
            })
            .collect();
        let fields: Vec<Field<'_>> = case
            .fields
            .iter()
            .zip(&raw)
            .map(|(f, bytes)| match f {
                MsgField::Str(s) => Field::Str(s),
                MsgField::Hex(_) => Field::Bytes(bytes),
                MsgField::U64(n) => Field::U64(*n),
            })
            .collect();
        assert_eq!(hex::encode(msg(&fields)), case.expected, "{}", case.name);
    }
}

#[test]
fn pairing_vectors() {
    let v: PairingVectors = load("pairing.json");
    let secret = PairingSecret::from_bytes(h32(&v.pairing_secret));
    let sender = VerifyingKey::from_sec1(&h(&v.sender_sig_pub)).unwrap();
    let device = DevicePublicKeys {
        sig: VerifyingKey::from_sec1(&h(&v.device_sig_pub)).unwrap(),
        sig_strict: VerifyingKey::from_sec1(&h(&v.device_sig_strict_pub)).unwrap(),
        kem: KemPublicKey::from_sec1(&h(&v.device_kem_pub)).unwrap(),
    };
    let t = transcript(&v.pairing_id, &v.hub_url, &sender, &device);
    assert_eq!(hex::encode(&t), v.transcript);
    assert_eq!(hex::encode(pairing_mac(&secret, &t)), v.pairing_mac);
    assert_eq!(hex::encode(confirm_mac(&secret, &t)), v.confirm_mac);
    assert_eq!(pairing_code(&t), v.code);
    let invite = PairingInvite::new(&v.hub_url, &v.pairing_id, secret, sender).unwrap();
    assert_eq!(invite.to_uri(), v.invite_uri);
    assert!(PairingInvite::parse(&v.invite_uri).is_ok());
    for u in &v.other_valid_invite_uris {
        assert!(PairingInvite::parse(&u.uri).is_ok(), "{}", u.name);
    }
    assert!(!v.invalid_invite_uris.is_empty());
    for u in &v.invalid_invite_uris {
        let err = PairingInvite::parse(&u.uri).unwrap_err();
        assert!(
            reason_matches(&u.reason, &err),
            "{}: {} vs {err:?}",
            u.name,
            u.reason
        );
    }
}

#[test]
fn card_validation_vectors() {
    let v: CardValidationVectors = load("card-validation.json");
    assert_eq!(v.max_card_bytes, MAX_CARD_BYTES);
    assert!(v.cases.iter().any(|c| c.valid) && v.cases.iter().any(|c| !c.valid));
    for case in &v.cases {
        let result = Card::from_bytes(case.card.as_bytes());
        if case.valid {
            assert!(result.is_ok(), "{}: {result:?}", case.name);
            assert!(case.reason.is_none());
        } else {
            let err = result.unwrap_err();
            let reason = case.reason.as_deref().expect("invalid case has a reason");
            assert!(
                reason_matches(reason, &err),
                "{}: {reason} vs {err:?}",
                case.name
            );
        }
    }
}

#[test]
fn vector_files_are_known() {
    let known = [
        "msg.json",
        "pairing.json",
        "card-validation.json",
        "card-signature.json",
        "hpke-envelope.json",
        "decision.json",
    ];
    let dir = format!("{}/../protocol/vectors", env!("CARGO_MANIFEST_DIR"));
    for entry in std::fs::read_dir(&dir).unwrap_or_else(|e| panic!("{dir}: {e}")) {
        let name = entry.unwrap().file_name().into_string().unwrap();
        if name.ends_with(".json") {
            assert!(known.contains(&name.as_str()), "unknown vector file {name}");
        }
    }
}

#[test]
fn card_signature_vectors() {
    let v: CardSignatureVectors = load("card-signature.json");
    let key = SigningKey::from_scalar(&h32(&v.sender_sig_sk)).unwrap();
    let pk = key.verifying_key();
    assert_eq!(hex::encode(pk.to_sec1()), v.sender_sig_pub);
    assert_eq!(hex::encode(sha256(v.card.as_bytes())), v.card_sha256);
    assert_eq!(
        hex::encode(card_signing_message(
            &v.inbox_id,
            &v.sender_id,
            v.card.as_bytes()
        )),
        v.signing_message
    );
    let sig = sign_card(&key, &v.inbox_id, &v.sender_id, v.card.as_bytes());
    assert_eq!(hex::encode(sig.to_bytes()), v.signature);
    let verify = |sender: &VerifyingKey, inbox: &str, sender_id: &str, card: &str, sig: &str| {
        Signature::from_bytes(&h(sig))
            .and_then(|s| verify_card_signature(sender, inbox, sender_id, card.as_bytes(), &s))
    };
    assert_eq!(
        verify(&pk, &v.inbox_id, &v.sender_id, &v.card, &v.signature),
        Ok(())
    );
    assert!(!v.also_valid_signatures.is_empty());
    for s in &v.also_valid_signatures {
        assert_eq!(
            verify(&pk, &v.inbox_id, &v.sender_id, &v.card, &s.signature),
            Ok(()),
            "{}",
            s.name
        );
    }
    assert!(!v.invalid.is_empty());
    for c in &v.invalid {
        let sender = VerifyingKey::from_sec1(&h(&c.sender_sig_pub)).unwrap();
        let err = verify(&sender, &c.inbox_id, &c.sender_id, &c.card, &c.signature).unwrap_err();
        assert!(
            reason_matches(&c.reason, &err),
            "{}: {} vs {err:?}",
            c.name,
            c.reason
        );
    }
}

#[test]
fn hpke_envelope_vectors() {
    let v: HpkeVectors = load("hpke-envelope.json");
    assert_eq!(
        (
            v.suite.mode,
            v.suite.kem_id,
            v.suite.kdf_id,
            v.suite.aead_id
        ),
        (0, 16, 1, 2)
    );
    let kem_sk = KemSecretKey::from_scalar(&h32(&v.recipient_kem_sk)).unwrap();
    assert_eq!(
        hex::encode(kem_sk.public_key().to_sec1()),
        v.recipient_kem_pub
    );
    let sender = VerifyingKey::from_sec1(&h(&v.sender_sig_pub)).unwrap();
    let a = &v.valid;
    assert_eq!(hex::encode(card_info(&a.inbox_id, &a.sender_id)), a.info);
    assert_eq!(hex::encode(card_aad(&a.request_id, a.expires_at)), a.aad);
    let card = Card::from_bytes(a.card.as_bytes()).unwrap();
    let signature = sign_card(&sender_key(), &a.inbox_id, &a.sender_id, a.card.as_bytes());
    assert_eq!(hex::encode(signature.to_bytes()), a.card_signature);
    assert_eq!(
        hex::encode(frame_plaintext(a.card.as_bytes(), &signature)),
        a.plaintext
    );
    let sealed = seal_card_with_rng(
        &sender_key(),
        &kem_sk.public_key(),
        &a.inbox_id,
        &a.sender_id,
        &card,
        &mut FixedRng::new(&h(&a.ikm_e)),
    )
    .unwrap();
    assert_eq!(hex::encode(&sealed.envelope.enc), a.enc);
    assert_eq!(hex::encode(&sealed.envelope.ct), a.ct);
    let ctx = CardContext {
        inbox_id: &a.inbox_id,
        sender_id: &a.sender_id,
        request_id: &a.request_id,
        expires_at: a.expires_at,
    };
    let opened = open_card(
        &kem_sk,
        &sender,
        &ctx,
        &Envelope {
            enc: h(&a.enc),
            ct: h(&a.ct),
        },
        a.now,
    )
    .unwrap();
    assert_eq!(opened.card_bytes, a.card.as_bytes());
    assert!(!v.invalid.is_empty());
    for c in &v.invalid {
        assert_eq!(
            hex::encode(card_info(&c.inbox_id, &c.sender_id)),
            c.info,
            "{}",
            c.name
        );
        assert_eq!(
            hex::encode(card_aad(&c.request_id, c.expires_at)),
            c.aad,
            "{}",
            c.name
        );
        let ctx = CardContext {
            inbox_id: &c.inbox_id,
            sender_id: &c.sender_id,
            request_id: &c.request_id,
            expires_at: c.expires_at,
        };
        let err = open_card(
            &kem_sk,
            &sender,
            &ctx,
            &Envelope {
                enc: h(&c.enc),
                ct: h(&c.ct),
            },
            c.now,
        )
        .unwrap_err();
        assert!(
            reason_matches(&c.reason, &err),
            "{}: {} vs {err:?}",
            c.name,
            c.reason
        );
    }
}

#[test]
fn decision_vectors() {
    let v: DecisionVectors = load("decision.json");
    assert_eq!(v.device_sig_pub, DEVICE_SIG_PUB);
    assert_eq!(v.device_sig_strict_pub, DEVICE_SIG_STRICT_PUB);
    assert_eq!(v.device_sig_sk, DEVICE_SIG_SK);
    assert_eq!(v.device_sig_strict_sk, DEVICE_SIG_STRICT_SK);
    assert_eq!(v.cards.unlock, CARD_UNLOCK);
    assert_eq!(v.cards.biometric, CARD_BIOMETRIC);
    assert_eq!(v.cards.notice, CARD_NOTICE);
    let keys = device_public_keys();
    assert!(!v.valid.is_empty() && !v.invalid.is_empty());
    for c in &v.valid {
        let text = v.cards.get(&c.card);
        let card = Card::from_bytes(text.as_bytes()).unwrap();
        let hash = card_hash(text.as_bytes());
        let ctx = DecisionContext::for_card(&v.inbox_id, &v.sender_id, &card, hash);
        assert_eq!(
            hex::encode(decision_message(&ctx, &c.action_id, c.decided_at)),
            c.decision_message,
            "{}",
            c.name
        );
        let signer = if c.key == KeyKind::Std {
            device_sig_key()
        } else {
            device_strict_key()
        };
        let d = sign_decision(&signer, c.key, &ctx, &c.action_id, c.decided_at);
        assert_eq!(
            serde_json::to_string(&d).unwrap(),
            c.decision_json,
            "{}",
            c.name
        );
        assert_eq!(
            hex::encode(ripcord::encoding::b64url_decode(&d.sig_d).unwrap()),
            c.signature,
            "{}",
            c.name
        );
        let ok = verify_decision(&keys, &v.inbox_id, &v.sender_id, &card, &hash, &d).unwrap();
        assert_eq!(ok.approved, c.approved, "{}", c.name);
    }
    for c in &v.invalid {
        let text = v.cards.get(&c.card);
        let card = Card::from_bytes(text.as_bytes()).unwrap();
        let d: Decision = serde_json::from_str(&c.decision_json).unwrap();
        let err = verify_decision(
            &keys,
            &v.inbox_id,
            &v.sender_id,
            &card,
            &card_hash(text.as_bytes()),
            &d,
        )
        .unwrap_err();
        assert!(
            reason_matches(&c.reason, &err),
            "{}: {} vs {err:?}",
            c.name,
            c.reason
        );
    }
}

#[test]
fn all_vector_files_present() {
    for name in [
        "msg.json",
        "pairing.json",
        "card-validation.json",
        "card-signature.json",
        "hpke-envelope.json",
        "decision.json",
    ] {
        let path = format!("{}/../protocol/vectors/{name}", env!("CARGO_MANIFEST_DIR"));
        assert!(std::path::Path::new(&path).is_file(), "{name} is missing");
    }
}
