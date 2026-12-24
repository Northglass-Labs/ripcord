mod support;
use ripcord::Error;
use ripcord::card::{Card, card_hash};
use ripcord::encoding::{Field, msg};
use ripcord::envelope::*;
use ripcord::keys::*;
use support::*;

const INFO_RFC: &str = "4f6465206f6e2061204772656369616e2055726e";
const IKM_E_RFC: &str = "a90d3417c3da9cb6c6ae19b4b5dd6cc9529a4cc24efb7ae0ace1f31887a8cd6c";
const SK_RM: &str = "317f915db7bc629c48fe765587897e01e282d3e8445f79f27f65d031a88082b2";
const PK_RM: &str = "04abc7e49a4c6b3566d77d0304addc6ed0e98512ffccf505e6a8e3eb25c685136f853148544876de76c0f2ef99cdc3a05ccf5ded7860c7c021238f9e2073d2356c";
const ENC_RFC: &str = "04c06b4f6bebc7bb495cb797ab753f911aff80aefb86fd8b6fcc35525f3ab5f03e0b21bd31a86c6048af3cb2d98e0d3bf01da5cc4c39ff5370d331a4f1f7d5a4e0";
const AAD_RFC: &str = "436f756e742d30";
const PT_RFC: &str = "4265617574792069732074727574682c20747275746820626561757479";
const CT_RFC: &str =
    "58c61a45059d0c5704560e9d88b564a8b63f1364b8d1fcb3c4c6ddc1d291742465e902cd216f8908da49f8f96f";

const INFO: &str =
    "0000000f726970636f72642d636172642d763100000007696e626f782d310000000873656e6465722d31";
const AAD: &str = "0000001641414543417751464267634943516f4c4441304f447700000008000000006b066620";
const SIGNING_UNLOCK: &str = "0000000f726970636f72642d636172642d763100000007696e626f782d310000000873656e6465722d31000000207c5789a73e40c8af00490780da5fc6f6106cf3fdeabda3cae4030f1dcdc372fa";

const RID: &str = "AAECAwQFBgcICQoLDA0ODw";
const OTHER_RID: &str = "EBESExQVFhcYGRobHB0eHw";
const EXP: u64 = 1795581472;

fn ctx() -> CardContext<'static> {
    CardContext {
        inbox_id: INBOX_ID,
        sender_id: SENDER_ID,
        request_id: RID,
        expires_at: EXP,
    }
}

fn sealed() -> SealedCard {
    seal_card(
        &sender_key(),
        &device_kem_key().public_key(),
        INBOX_ID,
        SENDER_ID,
        &card_unlock(),
    )
    .unwrap()
}

fn open(env: &Envelope, c: &CardContext<'_>, now: u64) -> Result<OpenedCard, Error> {
    open_card(
        &device_kem_key(),
        &sender_key().verifying_key(),
        c,
        env,
        now,
    )
}

#[test]
fn hpke_matches_rfc9180_vector() {
    let pk = KemPublicKey::from_sec1(&h(PK_RM)).unwrap();
    let sk = KemSecretKey::from_scalar(&h32(SK_RM)).unwrap();
    let env = hpke_seal_with_rng(
        &pk,
        &h(INFO_RFC),
        &h(AAD_RFC),
        &h(PT_RFC),
        &mut FixedRng::new(&h(IKM_E_RFC)),
    )
    .unwrap();
    assert_eq!(hex::encode(&env.enc), ENC_RFC);
    assert_eq!(hex::encode(&env.ct), CT_RFC);
    assert_eq!(
        hpke_open(&sk, &h(INFO_RFC), &h(AAD_RFC), &env).unwrap(),
        h(PT_RFC)
    );
}

#[test]
fn card_messages_match_known_answers() {
    assert_eq!(
        hex::encode(card_signing_message(
            INBOX_ID,
            SENDER_ID,
            CARD_UNLOCK.as_bytes()
        )),
        SIGNING_UNLOCK
    );
    assert_eq!(hex::encode(card_info(INBOX_ID, SENDER_ID)), INFO);
    assert_eq!(hex::encode(card_aad(RID, EXP)), AAD);
}

#[test]
fn frame_layout_and_round_trip() {
    let sig = sign_card(&sender_key(), INBOX_ID, SENDER_ID, CARD_UNLOCK.as_bytes());
    let frame = frame_plaintext(CARD_UNLOCK.as_bytes(), &sig);
    assert_eq!(frame.len(), 518);
    assert_eq!(hex::encode(&frame[..4]), "000001be");
    assert_eq!(hex::encode(&frame[450..454]), "00000040");
    let (card, got) = unframe_plaintext(&frame).unwrap();
    assert_eq!(card, CARD_UNLOCK.as_bytes());
    assert_eq!(got, sig);
}

#[test]
fn unframe_rejects_bad_frames() {
    let card = CARD_UNLOCK.as_bytes();
    let sig = [7u8; 64];
    let good = msg(&[Field::Bytes(card), Field::Bytes(&sig)]);
    let mut trailing = good.clone();
    trailing.push(0);
    let mut overrun = h("ffffffff");
    overrun.extend_from_slice(&[0u8; 8]);
    let cases: Vec<Vec<u8>> = vec![
        vec![],
        overrun,
        trailing,
        msg(&[Field::Bytes(card), Field::Bytes(&sig[..63])]),
        msg(&[Field::Bytes(card), Field::Bytes(&[7u8; 65])]),
        msg(&[Field::Bytes(card), Field::Bytes(&sig), Field::Bytes(&[1])]),
    ];
    for (i, bad) in cases.iter().enumerate() {
        assert_eq!(
            unframe_plaintext(bad).unwrap_err(),
            Error::Malformed("frame"),
            "case {i}"
        );
    }
}

#[test]
fn seal_then_open_round_trips() {
    let s = sealed();
    assert_eq!(s.card_bytes, CARD_UNLOCK.as_bytes());
    let opened = open(&s.envelope, &ctx(), 1795581200).unwrap();
    assert_eq!(opened.card, card_unlock());
    assert_eq!(opened.card_bytes, CARD_UNLOCK.as_bytes());
    assert_eq!(
        hex::encode(opened.card_hash),
        "7c5789a73e40c8af00490780da5fc6f6106cf3fdeabda3cae4030f1dcdc372fa"
    );
    assert_eq!(opened.card_hash, card_hash(CARD_UNLOCK.as_bytes()));
    assert_eq!(s.envelope.enc.len(), 65);
    assert_eq!(s.envelope.ct.len(), 518 + 16);
}

#[test]
fn open_rejects_relabelled_routing() {
    let s = sealed();
    let cases = [
        CardContext {
            sender_id: "sender-2",
            ..ctx()
        },
        CardContext {
            inbox_id: "inbox-2",
            ..ctx()
        },
        CardContext {
            request_id: OTHER_RID,
            ..ctx()
        },
        CardContext {
            expires_at: EXP + 60,
            ..ctx()
        },
    ];
    for (i, c) in cases.iter().enumerate() {
        assert_eq!(
            open(&s.envelope, c, 1795581200).unwrap_err(),
            Error::DecryptFailed,
            "case {i}"
        );
    }
}

#[test]
fn open_rejects_tampering() {
    let s = sealed();
    let mut ct = s.envelope.clone();
    *ct.ct.last_mut().unwrap() ^= 1;
    let mut enc = s.envelope.clone();
    *enc.enc.last_mut().unwrap() ^= 1;
    let mut short = s.envelope.clone();
    short.enc.truncate(64);
    for (i, e) in [ct, enc, short].iter().enumerate() {
        assert_eq!(
            open(e, &ctx(), 1795581200).unwrap_err(),
            Error::DecryptFailed,
            "case {i}"
        );
    }
}

#[test]
fn open_rejects_card_signed_by_unpaired_key() {
    let s = seal_card(
        &device_sig_key(),
        &device_kem_key().public_key(),
        INBOX_ID,
        SENDER_ID,
        &card_unlock(),
    )
    .unwrap();
    assert_eq!(
        open(&s.envelope, &ctx(), 1795581200).unwrap_err(),
        Error::BadSignature
    );
}

fn seal_raw(card: &Card, aad: &[u8]) -> Envelope {
    let bytes = card.to_bytes().unwrap();
    let sig = sign_card(&sender_key(), INBOX_ID, SENDER_ID, &bytes);
    hpke_seal_with_rng(
        &device_kem_key().public_key(),
        &card_info(INBOX_ID, SENDER_ID),
        aad,
        &frame_plaintext(&bytes, &sig),
        &mut FixedRng::new(&(0x40u8..=0x5f).collect::<Vec<_>>()),
    )
    .unwrap()
}

#[test]
fn open_rejects_metadata_mismatch() {
    let mut card = card_unlock();
    card.request_id = OTHER_RID.into();
    let env = seal_raw(&card, &card_aad(RID, EXP));
    assert_eq!(
        open(&env, &ctx(), 1795581200).unwrap_err(),
        Error::EnvelopeMismatch("request_id")
    );

    let mut card = card_unlock();
    card.expires_at = 1795581532;
    let env = seal_raw(&card, &card_aad(RID, EXP));
    assert_eq!(
        open(&env, &ctx(), 1795581200).unwrap_err(),
        Error::EnvelopeMismatch("expires_at")
    );
}

#[test]
fn open_respects_expiry_boundary() {
    let s = sealed();
    assert!(open(&s.envelope, &ctx(), EXP).is_ok());
    assert_eq!(
        open(&s.envelope, &ctx(), EXP + 1).unwrap_err(),
        Error::Expired
    );
}

#[test]
fn re_serialized_card_fails_signature() -> Result<(), Box<dyn std::error::Error>> {
    let sig = sign_card(&sender_key(), INBOX_ID, SENDER_ID, CARD_UNLOCK.as_bytes());
    let resorted = serde_json::to_vec(&serde_json::from_str::<serde_json::Value>(CARD_UNLOCK)?)?;
    assert_ne!(resorted, CARD_UNLOCK.as_bytes());
    assert_eq!(
        verify_card_signature(
            &sender_key().verifying_key(),
            INBOX_ID,
            SENDER_ID,
            &resorted,
            &sig
        ),
        Err(Error::BadSignature)
    );
    assert_eq!(
        verify_card_signature(
            &sender_key().verifying_key(),
            INBOX_ID,
            SENDER_ID,
            CARD_UNLOCK.as_bytes(),
            &sig
        ),
        Ok(())
    );
    Ok(())
}

#[test]
fn seal_rejects_invalid_card() {
    let mut card = card_unlock();
    card.title = String::new();
    let r = seal_card(
        &sender_key(),
        &device_kem_key().public_key(),
        INBOX_ID,
        SENDER_ID,
        &card,
    );
    assert_eq!(r.unwrap_err(), Error::InvalidCard("title"));
}

#[test]
fn seals_use_fresh_ephemeral_keys() {
    let (a, b) = (sealed(), sealed());
    assert_ne!(a.envelope.enc, b.envelope.enc);
    assert_ne!(a.envelope.ct, b.envelope.ct);
    assert!(open(&a.envelope, &ctx(), 1795581200).is_ok());
    assert!(open(&b.envelope, &ctx(), 1795581200).is_ok());
}

#[test]
fn fixed_rng_seal_is_deterministic() {
    let ikm: Vec<u8> = (0x40u8..=0x5f).collect();
    let seal = || {
        seal_card_with_rng(
            &sender_key(),
            &device_kem_key().public_key(),
            INBOX_ID,
            SENDER_ID,
            &card_unlock(),
            &mut FixedRng::new(&ikm),
        )
        .unwrap()
    };
    assert_eq!(seal().envelope, seal().envelope);
}
