mod support;
use ripcord::Error;
use ripcord::encoding::{b64url_encode, sha256};
use ripcord::keys::VerifyingKey;
use ripcord::pairing::*;
use support::*;

const URI: &str = "ripcord://pair?v=1&hub=https://hub.example.com&p=pairing-0001&s=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&spk=BDSUeLbTqaI6EXGN03Cz_FP3o3OPkzZwPHV4SLHmLDt5YZhr1NFyUR9F7QKE5dWN3c8slhFqMM-QRPTZEqyYy3k";
const U_COMPRESSED: &str = "0360fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6";

fn secret() -> PairingSecret {
    PairingSecret::from_bytes(core::array::from_fn(|i| i as u8))
}

fn fixed_transcript() -> Vec<u8> {
    transcript(
        "pairing-0001",
        "https://hub.example.com",
        &sender_key().verifying_key(),
        &device_public_keys(),
    )
}

#[test]
fn pairing_matches_known_answers() {
    let secret = secret();
    let t = fixed_transcript();
    assert_eq!(t.len(), 338);
    assert_eq!(
        hex::encode(sha256(&t)),
        "ab3429abc0bb003189d07b1d11c9794a06d30cfbef9a4055669790385373ed24"
    );
    assert_eq!(
        hex::encode(&t[..66]),
        "0000000f726970636f72642d706169722d76310000000c70616972696e672d303030310000001768747470733a2f2f6875622e6578616d706c652e636f6d00000041"
    );
    assert_eq!(
        hex::encode(pairing_mac(&secret, &t)),
        "bfd66411d37ed929a2dc676f075cd4b9dd3d35da6596e07e016db5e110ef2027"
    );
    assert_eq!(
        hex::encode(confirm_mac(&secret, &t)),
        "85ebb52f9ddc0973d26d46a09f3ab9e083b95d90fe584d0fd4f08a513da1f38c"
    );
    assert_eq!(pairing_code(&t), "536990");
    let invite = PairingInvite::new(
        "https://hub.example.com",
        "pairing-0001",
        secret,
        sender_key().verifying_key(),
    )
    .unwrap();
    assert_eq!(invite.to_uri(), URI);
}

#[test]
fn macs_verify_and_reject() {
    let (s, t) = (secret(), fixed_transcript());
    let pm = pairing_mac(&s, &t);
    let cm = confirm_mac(&s, &t);
    assert_eq!(verify_pairing_mac(&s, &t, &pm), Ok(()));
    assert_eq!(verify_confirm_mac(&s, &t, &cm), Ok(()));
    let mut flipped = pm;
    flipped[31] ^= 1;
    assert_eq!(verify_pairing_mac(&s, &t, &flipped), Err(Error::BadMac));
    assert_eq!(
        verify_confirm_mac(&s, &t, &{
            let mut c = cm;
            c[31] ^= 1;
            c
        }),
        Err(Error::BadMac)
    );
    assert_eq!(verify_pairing_mac(&s, &t, &pm[..31]), Err(Error::BadMac));
    assert_eq!(verify_confirm_mac(&s, &t, &cm[..31]), Err(Error::BadMac));
    assert_eq!(verify_pairing_mac(&s, &t, &cm), Err(Error::BadMac));
    assert_eq!(verify_confirm_mac(&s, &t, &pm), Err(Error::BadMac));
    let other = PairingSecret::from_bytes([9u8; 32]);
    assert_eq!(verify_pairing_mac(&other, &t, &pm), Err(Error::BadMac));
    assert_eq!(verify_confirm_mac(&other, &t, &cm), Err(Error::BadMac));
}

#[test]
fn pairing_code_is_always_six_digits() {
    let mut leading_zero = false;
    for i in 0..1000 {
        let t = transcript(
            &format!("p-{i}"),
            "https://hub.example.com",
            &sender_key().verifying_key(),
            &device_public_keys(),
        );
        let code = pairing_code(&t);
        assert_eq!(code.len(), 6, "{code}");
        assert!(code.bytes().all(|b| b.is_ascii_digit()), "{code}");
        leading_zero |= code.starts_with('0');
    }
    assert!(leading_zero);
}

#[test]
fn invite_parse_round_trips() {
    let invite = PairingInvite::parse(URI).unwrap();
    assert_eq!(invite.hub_url(), "https://hub.example.com");
    assert_eq!(invite.pairing_id(), "pairing-0001");
    assert_eq!(invite.secret().as_bytes(), secret().as_bytes());
    assert_eq!(invite.sender(), &sender_key().verifying_key());
    assert_eq!(invite.to_uri(), URI);
}

#[test]
fn invite_parse_accepts_other_valid_forms() {
    let query = URI.strip_prefix("ripcord://pair?").unwrap();
    let reversed: Vec<&str> = query.split('&').rev().collect();
    let uri = format!("ripcord://pair?{}", reversed.join("&"));
    assert_eq!(
        PairingInvite::parse(&uri).unwrap().pairing_id(),
        "pairing-0001"
    );
    for hub in [
        "http://127.0.0.1:8787",
        "http://localhost:8787",
        "https://hub.example.com:8443",
    ] {
        let uri = URI.replace("https://hub.example.com", hub);
        assert_eq!(PairingInvite::parse(&uri).unwrap().hub_url(), hub);
    }
}

#[test]
fn invite_parse_rejects_bad_uris() {
    let spk = b64url_encode(&h(SENDER_SIG_PUB));
    let mut flipped = h(SENDER_SIG_PUB);
    *flipped.last_mut().unwrap() ^= 1;
    let s31 = b64url_encode(&[7u8; 31]);
    let s_good = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
    let cases: Vec<(String, Error)> = vec![
        (URI.replace("v=1", "v=2"), Error::UnsupportedVersion),
        (format!("{URI}&p=pairing-0002"), Error::Malformed("uri")),
        (format!("{URI}&x=1"), Error::Malformed("uri")),
        (
            URI.replace("ripcord://pair?", "https://pair?"),
            Error::Malformed("uri"),
        ),
        (
            URI.replace("ripcord://pair?", "ripcord://join?"),
            Error::Malformed("uri"),
        ),
        (format!("{URI}#x"), Error::Malformed("uri")),
        (
            URI.replace("pairing-0001", "pairing%2D0001"),
            Error::Malformed("uri"),
        ),
        (String::new(), Error::Malformed("uri")),
        (
            URI.replace("https://hub.example.com", "http://hub.example.com"),
            Error::Malformed("hub"),
        ),
        (
            URI.replace("https://hub.example.com", "https://hub.example.com/x"),
            Error::Malformed("hub"),
        ),
        (
            URI.replace("https://hub.example.com", "https://hub.example.com/"),
            Error::Malformed("hub"),
        ),
        (
            URI.replace("https://hub.example.com", "https://Hub.example.com"),
            Error::Malformed("hub"),
        ),
        (
            URI.replace("https://hub.example.com", "https://hub.example.com:0"),
            Error::Malformed("hub"),
        ),
        (URI.replace("pairing-0001", "a.b"), Error::Malformed("p")),
        (
            URI.replace(s_good, &format!("{s_good}=")),
            Error::Malformed("s"),
        ),
        (URI.replace(s_good, &s31), Error::Malformed("s")),
        (format!("{URI}!"), Error::Malformed("spk")),
        (
            URI.replace(&spk, &b64url_encode(&h(U_COMPRESSED))),
            Error::InvalidKey,
        ),
        (
            URI.replace(&spk, &b64url_encode(&flipped)),
            Error::InvalidKey,
        ),
    ];
    for (uri, want) in cases {
        assert_eq!(PairingInvite::parse(&uri).unwrap_err(), want, "{uri}");
    }
    // `drop spk` as a separate case: removing the key leaves four keys.
    let no_spk = URI.split("&spk=").next().unwrap();
    assert_eq!(
        PairingInvite::parse(no_spk).unwrap_err(),
        Error::Malformed("uri")
    );
}

#[test]
fn hub_url_canonical_form() {
    for ok in [
        "https://hub.example.com",
        "https://a.b-c.example.com:443",
        "http://localhost",
        "http://127.0.0.1:8787",
    ] {
        assert!(is_canonical_hub_url(ok), "{ok}");
    }
    let bad = [
        "https://hub.example.com/",
        "https://-hub.example.com",
        "https://hub..example.com",
        "https://hub.example.com:65536",
        "https://hub.example.com:08443",
        "https://user@hub.example.com",
        "https://[::1]",
        "ftp://hub.example.com",
    ];
    let key: VerifyingKey = sender_key().verifying_key();
    for b in bad {
        assert!(!is_canonical_hub_url(b), "{b}");
        assert_eq!(
            PairingInvite::new(b, "pairing-0001", secret(), key.clone()).unwrap_err(),
            Error::Malformed("hub"),
            "{b}"
        );
    }
    assert_eq!(
        PairingInvite::new("https://hub.example.com", "a b", secret(), key).unwrap_err(),
        Error::Malformed("p")
    );
}

#[test]
fn pairing_secret_debug_is_redacted() {
    let invite = PairingInvite::parse(URI).unwrap();
    for dbg in [format!("{:?}", secret()), format!("{:?}", invite)] {
        assert!(!dbg.contains("000102030405"), "{dbg}");
        assert!(!dbg.contains("AAECAwQF"), "{dbg}");
    }
}

#[test]
fn generated_secrets_differ() {
    assert_ne!(
        PairingSecret::generate().as_bytes(),
        PairingSecret::generate().as_bytes()
    );
}
