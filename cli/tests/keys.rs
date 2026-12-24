mod support;
use ripcord::Error;
use ripcord::keys::*;
use support::*;

const X: &str = "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721";
const U: &str = "0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299";
const U_COMPRESSED: &str = "0360fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6";
const SAMPLE_R: &str = "efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716";
const SAMPLE_S: &str = "f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8";
const N: &str = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551";
const N_MINUS_1: &str = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550";

#[test]
fn signing_matches_rfc6979() {
    let k = SigningKey::from_scalar(&h32(X)).unwrap();
    assert_eq!(hex::encode(k.verifying_key().to_sec1()), U);
    assert_eq!(
        hex::encode(k.sign(b"sample").to_bytes()),
        format!("{SAMPLE_R}{SAMPLE_S}")
    );
    assert_eq!(
        hex::encode(k.sign(b"test").to_bytes()),
        "f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"
    );
}

#[test]
fn verify_accepts_high_s_and_its_low_s_twin() {
    let pk = VerifyingKey::from_sec1(&h(U)).unwrap();
    let high = Signature::from_bytes(&h(&format!("{SAMPLE_R}{SAMPLE_S}"))).unwrap();
    let low = Signature::from_bytes(&h(&format!(
        "{SAMPLE_R}0834e36ad29a83bf2bc9385e491d6099c8fdf9d1ed67aa7ea5f51f93782857a9"
    )))
    .unwrap();
    assert_eq!(pk.verify(b"sample", &high), Ok(()));
    assert_eq!(pk.verify(b"sample", &low), Ok(()));
    assert_eq!(pk.verify(b"samplE", &high), Err(Error::BadSignature));
}

#[test]
fn verifying_key_rejects_other_encodings() {
    let u = h(U);
    let without_prefix = u[1..].to_vec();
    let mut plus_one = u.clone();
    plus_one.push(0);
    let mut zeros = vec![0x04];
    zeros.extend_from_slice(&[0u8; 64]);
    let mut off_curve = u.clone();
    *off_curve.last_mut().unwrap() ^= 1;
    let cases: Vec<Vec<u8>> = vec![h(U_COMPRESSED), without_prefix, plus_one, zeros, off_curve];
    for (i, bad) in cases.iter().enumerate() {
        assert_eq!(
            VerifyingKey::from_sec1(bad),
            Err(Error::InvalidKey),
            "verifying case {i}"
        );
        assert_eq!(
            KemPublicKey::from_sec1(bad),
            Err(Error::InvalidKey),
            "kem case {i}"
        );
    }
}

#[test]
fn signature_from_bytes_rejects_bad_input() {
    let bad_r = h(&format!("{N}{SAMPLE_S}"));
    let cases: Vec<Vec<u8>> = vec![vec![1u8; 63], vec![1u8; 65], vec![0u8; 64], bad_r];
    for (i, bad) in cases.iter().enumerate() {
        assert_eq!(
            Signature::from_bytes(bad),
            Err(Error::Malformed("signature")),
            "case {i}"
        );
    }
}

#[test]
fn scalar_must_be_in_range() {
    for bad in [[0u8; 32], h32(N)] {
        assert!(matches!(
            SigningKey::from_scalar(&bad),
            Err(Error::InvalidKey)
        ));
        assert!(matches!(
            KemSecretKey::from_scalar(&bad),
            Err(Error::InvalidKey)
        ));
    }
    assert!(SigningKey::from_scalar(&h32(N_MINUS_1)).is_ok());
    assert!(KemSecretKey::from_scalar(&h32(N_MINUS_1)).is_ok());
}

#[test]
fn test_identities_match_fixed_public_keys() {
    assert_eq!(
        hex::encode(sender_key().verifying_key().to_sec1()),
        SENDER_SIG_PUB
    );
    assert_eq!(
        hex::encode(device_sig_key().verifying_key().to_sec1()),
        DEVICE_SIG_PUB
    );
    assert_eq!(
        hex::encode(device_strict_key().verifying_key().to_sec1()),
        DEVICE_SIG_STRICT_PUB
    );
    assert_eq!(
        hex::encode(device_kem_key().public_key().to_sec1()),
        DEVICE_KEM_PUB
    );
    assert_eq!(hex::encode(*sender_key().to_scalar()), SENDER_SIG_SK);
    assert_eq!(hex::encode(*device_sig_key().to_scalar()), DEVICE_SIG_SK);
    assert_eq!(
        hex::encode(*device_strict_key().to_scalar()),
        DEVICE_SIG_STRICT_SK
    );
    assert_eq!(hex::encode(*device_kem_key().to_scalar()), DEVICE_KEM_SK);
    assert_eq!(
        KemPublicKey::from_sec1(&h(DEVICE_KEM_PUB))
            .unwrap()
            .to_sec1()
            .to_vec(),
        h(DEVICE_KEM_PUB)
    );
    assert_eq!(
        device_public_keys().kem.to_sec1().to_vec(),
        h(DEVICE_KEM_PUB)
    );
}

#[test]
fn generated_keys_differ() {
    assert_ne!(
        SigningKey::generate().verifying_key(),
        SigningKey::generate().verifying_key()
    );
    assert_ne!(
        KemSecretKey::generate().public_key(),
        KemSecretKey::generate().public_key()
    );
}

#[test]
fn sign_then_verify_round_trips_for_generated_keys() {
    let k = SigningKey::generate();
    let sig = k.sign(b"hello");
    assert_eq!(k.verifying_key().verify(b"hello", &sig), Ok(()));
    assert_eq!(Signature::from_bytes(&sig.to_bytes()).unwrap(), sig);
}

#[test]
fn debug_output_hides_secrets() {
    for (dbg, sk) in [
        (format!("{:?}", sender_key()), SENDER_SIG_SK),
        (format!("{:?}", device_kem_key()), DEVICE_KEM_SK),
    ] {
        assert!(!dbg.contains(sk), "{dbg}");
        assert!(!dbg.contains(&sk.to_uppercase()), "{dbg}");
    }
}
