//! Deterministic generator for `protocol/vectors/*.json`.
//!
//! Usage: `cargo run --example gen_vectors [-- <out_dir>]`. The default output
//! directory is `protocol/vectors` in the repository.

#[path = "../tests/support/mod.rs"]
mod support;

use ripcord::card::{Card, MAX_CARD_BYTES, card_hash};
use ripcord::decision::*;
use ripcord::encoding::{Field, b64url_encode, msg, sha256};
use ripcord::envelope::*;
use ripcord::pairing::*;
use serde::Serialize;
use std::path::{Path, PathBuf};
use support::vectors::*;
use support::*;

const ACTIONS: &str = r#""actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}]"#;

fn write<T: Serialize>(dir: &Path, name: &str, value: &T) {
    let mut text = serde_json::to_string_pretty(value).expect("serialize vectors");
    text.push('\n');
    std::fs::write(dir.join(name), text).unwrap_or_else(|e| panic!("write {name}: {e}"));
}

fn msg_vectors() -> MsgVectors {
    let case = |name: &str, fields: Vec<MsgField>, expected: &str| MsgCase {
        name: name.into(),
        fields,
        expected: expected.into(),
    };
    let info = hex::encode(card_info(INBOX_ID, SENDER_ID));
    MsgVectors {
        description: "msg(): each field is a 4-byte big-endian length followed by its bytes. {\"str\"} is UTF-8 text, {\"hex\"} is raw bytes, {\"u64\"} is an 8-byte big-endian integer (itself length-prefixed).".into(),
        cases: vec![
            case("no fields", vec![], ""),
            case("one empty string", vec![MsgField::Str(String::new())], "00000000"),
            case("string then integer", vec![MsgField::Str("ab".into()), MsgField::U64(1)], "000000026162000000080000000000000001"),
            case("bytes", vec![MsgField::Hex("00ff".into())], "0000000200ff"),
            case("largest exact JSON integer", vec![MsgField::U64(9007199254740991)], "00000008001fffffffffffff"),
            case("non-ASCII text is not normalized", vec![MsgField::Str("café".into())], "00000005636166c3a9"),
            case(
                "card info for inbox-1 and sender-1",
                vec![MsgField::Str("ripcord-card-v1".into()), MsgField::Str(INBOX_ID.into()), MsgField::Str(SENDER_ID.into())],
                &info,
            ),
        ],
    }
}

fn pairing_vectors() -> PairingVectors {
    let secret = PairingSecret::from_bytes(core::array::from_fn(|i| i as u8));
    let sender = sender_key().verifying_key();
    let device = device_public_keys();
    let t = transcript("pairing-0001", "https://hub.example.com", &sender, &device);
    let invite = PairingInvite::new(
        "https://hub.example.com",
        "pairing-0001",
        secret.clone(),
        sender,
    )
    .unwrap();
    let uri = invite.to_uri();
    let query = uri.strip_prefix("ripcord://pair?").unwrap();
    let reversed: Vec<&str> = query.split('&').rev().collect();
    let mut other_valid = vec![NamedUri {
        name: "parameters in reverse order".into(),
        uri: format!("ripcord://pair?{}", reversed.join("&")),
    }];
    for (name, hub) in [
        ("local http 127.0.0.1 with port", "http://127.0.0.1:8787"),
        ("local http localhost with port", "http://localhost:8787"),
        ("https with port", "https://hub.example.com:8443"),
    ] {
        other_valid.push(NamedUri {
            name: name.into(),
            uri: uri.replace("https://hub.example.com", hub),
        });
    }
    let spk = b64url_encode(&h(SENDER_SIG_PUB));
    let mut flipped = h(SENDER_SIG_PUB);
    *flipped.last_mut().unwrap() ^= 1;
    let s_good = b64url_encode(secret.as_bytes());
    let bad = |name: &str, uri: String, reason: &str| InvalidUri {
        name: name.into(),
        uri,
        reason: reason.into(),
    };
    let invalid = vec![
        bad("version 2", uri.replace("v=1", "v=2"), "version"),
        bad(
            "spk missing",
            uri.split("&spk=").next().unwrap().to_string(),
            "malformed",
        ),
        bad("p repeated", format!("{uri}&p=pairing-0002"), "malformed"),
        bad("extra parameter", format!("{uri}&x=1"), "malformed"),
        bad(
            "wrong scheme",
            uri.replace("ripcord://pair?", "https://pair?"),
            "malformed",
        ),
        bad(
            "wrong host",
            uri.replace("ripcord://pair?", "ripcord://join?"),
            "malformed",
        ),
        bad("fragment", format!("{uri}#x"), "malformed"),
        bad(
            "percent-encoding",
            uri.replace("pairing-0001", "pairing%2D0001"),
            "malformed",
        ),
        bad("empty string", String::new(), "malformed"),
        bad(
            "hub over plain http",
            uri.replace("https://hub.example.com", "http://hub.example.com"),
            "malformed",
        ),
        bad(
            "hub with path",
            uri.replace("https://hub.example.com", "https://hub.example.com/x"),
            "malformed",
        ),
        bad(
            "hub with trailing slash",
            uri.replace("https://hub.example.com", "https://hub.example.com/"),
            "malformed",
        ),
        bad(
            "hub with uppercase",
            uri.replace("https://hub.example.com", "https://Hub.example.com"),
            "malformed",
        ),
        bad(
            "hub with port 0",
            uri.replace("https://hub.example.com", "https://hub.example.com:0"),
            "malformed",
        ),
        bad(
            "p with a dot",
            uri.replace("pairing-0001", "a.b"),
            "malformed",
        ),
        bad(
            "s with padding",
            uri.replace(&s_good, &format!("{s_good}=")),
            "malformed",
        ),
        bad(
            "s of 31 bytes",
            uri.replace(&s_good, &b64url_encode(&[7u8; 31])),
            "malformed",
        ),
        bad("spk not base64url", format!("{uri}!"), "malformed"),
        bad(
            "spk compressed",
            uri.replace(
                &spk,
                &b64url_encode(&h(
                    "0360fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6",
                )),
            ),
            "key",
        ),
        bad(
            "spk off the curve",
            uri.replace(&spk, &b64url_encode(&flipped)),
            "key",
        ),
    ];
    PairingVectors {
        description: "Pairing: transcript, both MACs, six-digit code and invite URI for fixed inputs. pairing_secret is the bytes 00 01 ... 1f. Keys are SEC1 uncompressed hex.".into(),
        pairing_secret: hex::encode(secret.as_bytes()),
        pairing_id: "pairing-0001".into(),
        hub_url: "https://hub.example.com".into(),
        sender_sig_pub: SENDER_SIG_PUB.into(),
        device_sig_pub: DEVICE_SIG_PUB.into(),
        device_sig_strict_pub: DEVICE_SIG_STRICT_PUB.into(),
        device_kem_pub: DEVICE_KEM_PUB.into(),
        transcript: hex::encode(&t),
        pairing_mac: hex::encode(pairing_mac(&secret, &t)),
        confirm_mac: hex::encode(confirm_mac(&secret, &t)),
        code: pairing_code(&t),
        invite_uri: uri,
        other_valid_invite_uris: other_valid,
        invalid_invite_uris: invalid,
    }
}

fn card_2048() -> String {
    let mut card: Card = card_unlock();
    let without_body = card.to_bytes().unwrap().len() - "All the tests have run.".len();
    let n = MAX_CARD_BYTES - without_body;
    let mut body = "é".repeat(n / 2);
    if n % 2 == 1 {
        body.push('a');
    }
    card.body = Some(body);
    String::from_utf8(card.to_bytes().unwrap()).unwrap()
}

fn card_validation_vectors() -> CardValidationVectors {
    let ok = |name: &str, card: String| CardCase {
        name: name.into(),
        card,
        valid: true,
        reason: None,
    };
    let bad = |name: &str, card: String, reason: &str| CardCase {
        name: name.into(),
        card,
        valid: false,
        reason: Some(reason.into()),
    };
    let unlock_one_action =
        CARD_UNLOCK.replace(r#",{"id":"deny","label":"Deny","style":"destructive"}"#, "");
    let swapped = CARD_UNLOCK.replace(
        ACTIONS,
        r#""actions":[{"id":"deny","label":"Deny","style":"destructive"},{"id":"approve","label":"Approve","style":"default"}]"#,
    );
    let too_big = card_2048().replace("\"v\":1,", "\"v\":1, ");
    CardValidationVectors {
        description: "Card validation. card is the exact card bytes as a JSON string. Valid cases must parse and pass every rule; invalid cases must fail with the given reason (see SPEC section 9).".into(),
        max_card_bytes: MAX_CARD_BYTES,
        cases: vec![
            ok("unlock approval", CARD_UNLOCK.into()),
            ok("biometric approval", CARD_BIOMETRIC.into()),
            ok("notice", CARD_NOTICE.into()),
            ok("unknown field is ignored", CARD_NOTICE.strip_suffix('}').unwrap().to_string() + r#","x_future":true}"#),
            ok("exactly 2048 bytes with non-ASCII text", card_2048()),
            bad("version 2", CARD_NOTICE.replace(r#""v":1"#, r#""v":2"#), "version"),
            bad("v is a string", CARD_NOTICE.replace(r#""v":1"#, r#""v":"1""#), "json"),
            bad("title missing", CARD_NOTICE.replace(r#""title":"Nightly backup finished","#, ""), "json"),
            bad("unknown kind", CARD_NOTICE.replace("notice", "poll"), "json"),
            bad("unknown severity", CARD_NOTICE.replace("info", "urgent"), "json"),
            bad("not JSON", "{".into(), "json"),
            bad("request_id of 15 bytes", CARD_NOTICE.replace("ICEiIyQlJicoKSorLC0uLw", "AAECAwQFBgcICQoLDA0O"), "request_id"),
            bad("request_id with padding", CARD_NOTICE.replace("ICEiIyQlJicoKSorLC0uLw", "AAECAwQFBgcICQoLDA0ODw=="), "request_id"),
            bad("empty title", CARD_NOTICE.replace("Nightly backup finished", ""), "title"),
            bad("blank title", CARD_NOTICE.replace("Nightly backup finished", "   "), "title"),
            bad("approval with only approve", unlock_one_action, "approval_actions"),
            bad("approval with deny first", swapped, "approval_actions"),
            bad("approval with blank label", CARD_UNLOCK.replace(r#""label":"Approve""#, r#""label":"""#), "approval_actions"),
            bad("approval with auth none", CARD_UNLOCK.replace(r#""auth":"unlock""#, r#""auth":"none""#), "approval_auth"),
            bad("critical approval without biometric", CARD_BIOMETRIC.replace(r#""auth":"biometric""#, r#""auth":"unlock""#), "critical_auth"),
            bad("notice with actions", CARD_NOTICE.replace(r#""actions":[]"#, ACTIONS), "notice_actions"),
            bad("notice with auth", CARD_NOTICE.replace(r#""auth":"none""#, r#""auth":"unlock""#), "notice_auth"),
            bad("expires_at equals created_at", CARD_NOTICE.replace(r#""expires_at":1795667572"#, r#""expires_at":1795581172"#), "expiry"),
            bad("2049 bytes", too_big, "size"),
        ],
    }
}

const N: &str = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551";
const RID: &str = "AAECAwQFBgcICQoLDA0ODw";
const OTHER_RID: &str = "EBESExQVFhcYGRobHB0eHw";
const EXP: u64 = 1795581472;

/// n - s, both 32-byte big-endian.
fn n_minus(s: &[u8]) -> Vec<u8> {
    let n = h(N);
    let mut out = vec![0u8; 32];
    let mut borrow = 0i16;
    for i in (0..32).rev() {
        let mut d = n[i] as i16 - s[i] as i16 - borrow;
        borrow = 0;
        if d < 0 {
            d += 256;
            borrow = 1;
        }
        out[i] = d as u8;
    }
    out
}

fn card_signature_vectors() -> CardSignatureVectors {
    let key = sender_key();
    let sig = sign_card(&key, INBOX_ID, SENDER_ID, CARD_UNLOCK.as_bytes());
    let sig_bytes = sig.to_bytes();
    let mut twin = sig_bytes[..32].to_vec();
    twin.extend(n_minus(&sig_bytes[32..]));
    let by_device = sign_card(
        &device_sig_key(),
        INBOX_ID,
        SENDER_ID,
        CARD_UNLOCK.as_bytes(),
    );
    let bad = |name: &str, inbox: &str, sender: &str, card: String, sig: &[u8], reason: &str| {
        InvalidSignature {
            name: name.into(),
            inbox_id: inbox.into(),
            sender_id: sender.into(),
            card,
            sender_sig_pub: SENDER_SIG_PUB.into(),
            signature: hex::encode(sig),
            reason: reason.into(),
        }
    };
    CardSignatureVectors {
        description: "Card signature: ECDSA P-256 over SHA-256 of signing_message = msg(\"ripcord-card-v1\", inbox_id, sender_id, sha256(card)). signature is deterministic (RFC 6979). The same signature with s replaced by n - s is also valid.".into(),
        sender_sig_sk: SENDER_SIG_SK.into(),
        sender_sig_pub: SENDER_SIG_PUB.into(),
        inbox_id: INBOX_ID.into(),
        sender_id: SENDER_ID.into(),
        card: CARD_UNLOCK.into(),
        card_sha256: hex::encode(sha256(CARD_UNLOCK.as_bytes())),
        signing_message: hex::encode(card_signing_message(INBOX_ID, SENDER_ID, CARD_UNLOCK.as_bytes())),
        signature: hex::encode(sig_bytes),
        also_valid_signatures: vec![NamedSignature { name: "same r, s replaced by n - s".into(), signature: hex::encode(twin) }],
        invalid: vec![
            bad("sender ID relabelled", INBOX_ID, "sender-2", CARD_UNLOCK.into(), &sig_bytes, "signature"),
            bad("inbox ID relabelled", "inbox-2", SENDER_ID, CARD_UNLOCK.into(), &sig_bytes, "signature"),
            bad("card re-written with a space after each key colon", INBOX_ID, SENDER_ID, CARD_UNLOCK.replace("\":", "\": "), &sig_bytes, "signature"),
            bad("signed by another key", INBOX_ID, SENDER_ID, CARD_UNLOCK.into(), &by_device.to_bytes(), "signature"),
            bad("signature cut to 63 bytes", INBOX_ID, SENDER_ID, CARD_UNLOCK.into(), &sig_bytes[..63], "malformed"),
        ],
    }
}

fn range_bytes(from: u8) -> Vec<u8> {
    (from..from + 32).collect()
}

fn hpke_vectors() -> HpkeVectors {
    let kem = device_kem_key();
    let pk = kem.public_key();
    let ikm_valid = range_bytes(0x40);
    let valid_seal = seal_card_with_rng(
        &sender_key(),
        &pk,
        INBOX_ID,
        SENDER_ID,
        &card_unlock(),
        &mut FixedRng::new(&ikm_valid),
    )
    .unwrap();
    let sig = sign_card(&sender_key(), INBOX_ID, SENDER_ID, CARD_UNLOCK.as_bytes());
    let env = valid_seal.envelope.clone();

    // Seals the invalid cases need.
    let frame_plaintext_bad = msg(&[Field::Bytes(CARD_UNLOCK.as_bytes())]);
    let frame_env = hpke_seal_with_rng(
        &pk,
        &card_info(INBOX_ID, SENDER_ID),
        &card_aad(RID, EXP),
        &frame_plaintext_bad,
        &mut FixedRng::new(&range_bytes(0x60)),
    )
    .unwrap();
    let unpaired = seal_card_with_rng(
        &device_sig_key(),
        &pk,
        INBOX_ID,
        SENDER_ID,
        &card_unlock(),
        &mut FixedRng::new(&range_bytes(0x80)),
    )
    .unwrap();
    let mut wrong_rid = card_unlock();
    wrong_rid.request_id = OTHER_RID.into();
    let wrong_bytes = wrong_rid.to_bytes().unwrap();
    let wrong_sig = sign_card(&sender_key(), INBOX_ID, SENDER_ID, &wrong_bytes);
    let mismatch_env = hpke_seal_with_rng(
        &pk,
        &card_info(INBOX_ID, SENDER_ID),
        &card_aad(RID, EXP),
        &frame_plaintext(&wrong_bytes, &wrong_sig),
        &mut FixedRng::new(&range_bytes(0xa0)),
    )
    .unwrap();
    let mut flipped_ct = env.ct.clone();
    *flipped_ct.last_mut().unwrap() ^= 1;

    let case = |name: &str,
                inbox: &str,
                sender: &str,
                rid: &str,
                exp: u64,
                now: u64,
                e: &Envelope,
                reason: &str| HpkeInvalid {
        name: name.into(),
        inbox_id: inbox.into(),
        sender_id: sender.into(),
        request_id: rid.into(),
        expires_at: exp,
        now,
        info: hex::encode(card_info(inbox, sender)),
        aad: hex::encode(card_aad(rid, exp)),
        enc: hex::encode(&e.enc),
        ct: hex::encode(&e.ct),
        reason: reason.into(),
    };
    let now = 1795581200;
    HpkeVectors {
        description: "HPKE (RFC 9180 base mode, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM, single shot). plaintext = msg(card, card_signature). info = msg(\"ripcord-card-v1\", inbox_id, sender_id). aad = msg(request_id, expires_at). ikm_e is the 32-byte ephemeral key material (DeriveKeyPair input) that makes enc and ct reproducible. Every case carries its own info and aad.".into(),
        suite: Suite { mode: 0, kem_id: 16, kdf_id: 1, aead_id: 2 },
        recipient_kem_sk: DEVICE_KEM_SK.into(),
        recipient_kem_pub: DEVICE_KEM_PUB.into(),
        sender_sig_pub: SENDER_SIG_PUB.into(),
        valid: HpkeValid {
            name: "unlock card".into(),
            inbox_id: INBOX_ID.into(),
            sender_id: SENDER_ID.into(),
            request_id: RID.into(),
            expires_at: EXP,
            now,
            card: CARD_UNLOCK.into(),
            card_signature: hex::encode(sig.to_bytes()),
            info: hex::encode(card_info(INBOX_ID, SENDER_ID)),
            aad: hex::encode(card_aad(RID, EXP)),
            plaintext: hex::encode(frame_plaintext(CARD_UNLOCK.as_bytes(), &sig)),
            ikm_e: hex::encode(&ikm_valid),
            enc: hex::encode(&env.enc),
            ct: hex::encode(&env.ct),
        },
        invalid: vec![
            case("sender ID relabelled", INBOX_ID, "sender-2", RID, EXP, now, &env, "decrypt"),
            case("inbox ID relabelled", "inbox-2", SENDER_ID, RID, EXP, now, &env, "decrypt"),
            case("expires_at changed by 60 in the metadata", INBOX_ID, SENDER_ID, RID, EXP + 60, now, &env, "decrypt"),
            case("request ID changed in the metadata", INBOX_ID, SENDER_ID, OTHER_RID, EXP, now, &env, "decrypt"),
            case("last ct byte flipped", INBOX_ID, SENDER_ID, RID, EXP, now, &Envelope { enc: env.enc.clone(), ct: flipped_ct }, "decrypt"),
            case("enc taken from another seal", INBOX_ID, SENDER_ID, RID, EXP, now, &Envelope { enc: frame_env.enc.clone(), ct: env.ct.clone() }, "decrypt"),
            case("plaintext has one field", INBOX_ID, SENDER_ID, RID, EXP, now, &frame_env, "frame"),
            case("card signed by an unpaired key", INBOX_ID, SENDER_ID, RID, EXP, now, &unpaired.envelope, "signature"),
            case("card request ID differs from the metadata", INBOX_ID, SENDER_ID, RID, EXP, now, &mismatch_env, "mismatch"),
            case("opened one second after expiry", INBOX_ID, SENDER_ID, RID, EXP, EXP + 1, &env, "expired"),
        ],
    }
}

fn decision_vectors() -> DecisionVectors {
    let cards = [
        ("unlock", CARD_UNLOCK),
        ("biometric", CARD_BIOMETRIC),
        ("notice", CARD_NOTICE),
    ];
    let text = |name: &str| cards.iter().find(|(n, _)| *n == name).unwrap().1;
    let ctx_for = |name: &str| {
        let card: Card = Card::from_bytes(text(name).as_bytes()).unwrap();
        (card, card_hash(text(name).as_bytes()))
    };
    let signer = |kind: KeyKind| {
        if kind == KeyKind::Std {
            device_sig_key()
        } else {
            device_strict_key()
        }
    };
    let sign = |card: &str, kind: KeyKind, action: &str, at: u64| {
        let (c, hash) = ctx_for(card);
        sign_decision(
            &signer(kind),
            kind,
            &DecisionContext::for_card(INBOX_ID, SENDER_ID, &c, hash),
            action,
            at,
        )
    };
    let json = |d: &Decision| serde_json::to_string(d).unwrap();
    let valid = |name: &str, card: &str, kind: KeyKind, action: &str, at: u64| {
        let (c, hash) = ctx_for(card);
        let d = sign(card, kind, action, at);
        DecisionValid {
            name: name.into(),
            card: card.into(),
            action_id: action.into(),
            decided_at: at,
            key: kind,
            decision_message: hex::encode(decision_message(
                &DecisionContext::for_card(INBOX_ID, SENDER_ID, &c, hash),
                action,
                at,
            )),
            signature: hex::encode(b64url_decode_for_vectors(&d.sig_d)),
            decision_json: json(&d),
            approved: action == "approve",
        }
    };
    let bad = |name: &str, card: &str, d: &Decision, reason: &str| DecisionInvalid {
        name: name.into(),
        card: card.into(),
        decision_json: json(d),
        reason: reason.into(),
    };

    let unlock_std = sign("unlock", KeyKind::Std, "approve", 1795581200);
    let deny = sign("unlock", KeyKind::Std, "deny", 1795581200);
    let (bio_card, bio_hash) = ctx_for("biometric");
    let over_bio = sign_decision(
        &device_sig_key(),
        KeyKind::Std,
        &DecisionContext::for_card(INBOX_ID, SENDER_ID, &bio_card, bio_hash),
        "approve",
        1795581200,
    );
    let (unlock_card, unlock_hash) = ctx_for("unlock");
    let by_sender = sign_decision(
        &sender_key(),
        KeyKind::Std,
        &DecisionContext::for_card(INBOX_ID, SENDER_ID, &unlock_card, unlock_hash),
        "approve",
        1795581200,
    );
    DecisionVectors {
        description: "Decisions: D = msg(\"ripcord-decision-v1\", inbox_id, sender_id, request_id, sha256(card), action_id, decided_at, expires_at), signed with ECDSA P-256 over SHA-256. decision_json is the wire JSON; its sig_d is base64url of the 64-byte signature. card names one of cards.".into(),
        inbox_id: INBOX_ID.into(),
        sender_id: SENDER_ID.into(),
        device_sig_sk: DEVICE_SIG_SK.into(),
        device_sig_pub: DEVICE_SIG_PUB.into(),
        device_sig_strict_sk: DEVICE_SIG_STRICT_SK.into(),
        device_sig_strict_pub: DEVICE_SIG_STRICT_PUB.into(),
        cards: DecisionCards { unlock: CARD_UNLOCK.into(), biometric: CARD_BIOMETRIC.into(), notice: CARD_NOTICE.into() },
        valid: vec![
            valid("unlock card approved with the standard key", "unlock", KeyKind::Std, "approve", 1795581200),
            valid("biometric card denied with the strict key", "biometric", KeyKind::Strict, "deny", 1795581300),
            valid("unlock card approved with the strict key", "unlock", KeyKind::Strict, "approve", 1795581250),
            valid("unlock card denied exactly at expiry", "unlock", KeyKind::Std, "deny", 1795581472),
        ],
        invalid: vec![
            bad("standard key on a biometric card", "biometric", &sign("biometric", KeyKind::Std, "approve", 1795581300), "wrong_key"),
            bad("action the card does not have", "unlock", &sign("unlock", KeyKind::Std, "maybe", 1795581200), "unknown_action"),
            bad("approve on a notice", "notice", &sign("notice", KeyKind::Std, "approve", 1795581200), "unknown_action"),
            bad("decided one second after expiry", "unlock", &sign("unlock", KeyKind::Std, "approve", 1795581473), "after_expiry"),
            bad("deny re-labelled approve after signing", "unlock", &Decision { action_id: "approve".into(), ..deny }, "signature"),
            bad("decided_at changed by one second", "unlock", &Decision { decided_at: unlock_std.decided_at + 1, ..unlock_std.clone() }, "signature"),
            bad("signed over the biometric card, sent for the unlock card", "unlock", &over_bio, "signature"),
            bad("signed by the sender key", "unlock", &by_sender, "signature"),
            bad("key changed from std to strict after signing", "unlock", &Decision { key: KeyKind::Strict, ..unlock_std.clone() }, "signature"),
            bad("sig_d is not base64url", "unlock", &Decision { sig_d: "!!!".into(), ..unlock_std.clone() }, "malformed"),
            bad("sig_d is 63 bytes", "unlock", &Decision { sig_d: b64url_encode(&[5u8; 63]), ..unlock_std }, "malformed"),
        ],
    }
}

fn b64url_decode_for_vectors(text: &str) -> Vec<u8> {
    ripcord::encoding::b64url_decode(text).unwrap()
}

fn main() {
    let dir = std::env::args()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../protocol/vectors"));
    std::fs::create_dir_all(&dir).expect("create output directory");
    write(&dir, "msg.json", &msg_vectors());
    write(&dir, "pairing.json", &pairing_vectors());
    write(&dir, "card-validation.json", &card_validation_vectors());
    write(&dir, "card-signature.json", &card_signature_vectors());
    write(&dir, "hpke-envelope.json", &hpke_vectors());
    write(&dir, "decision.json", &decision_vectors());
}
