use ripcord::Error;
use ripcord::encoding::{Field, b64url_decode, b64url_encode, is_valid_id, msg, sha256, split_msg};

#[test]
fn msg_encodes_fields_exactly() {
    assert!(msg(&[]).is_empty());
    assert_eq!(hex::encode(msg(&[Field::Str("")])), "00000000");
    assert_eq!(
        hex::encode(msg(&[Field::Str("ab"), Field::U64(1)])),
        "000000026162000000080000000000000001"
    );
    assert_eq!(
        hex::encode(msg(&[Field::Bytes(&[0x00, 0xff])])),
        "0000000200ff"
    );
    assert_eq!(
        hex::encode(msg(&[Field::U64(u64::MAX)])),
        "00000008ffffffffffffffff"
    );
    assert_eq!(
        hex::encode(msg(&[Field::Str("café")])),
        "00000005636166c3a9"
    );
    assert_eq!(
        hex::encode(msg(&[
            Field::Str("ripcord-card-v1"),
            Field::Str("inbox-1"),
            Field::Str("sender-1")
        ])),
        "0000000f726970636f72642d636172642d763100000007696e626f782d310000000873656e6465722d31"
    );
}

#[test]
fn split_msg_round_trips() {
    let m = msg(&[Field::Str("ab"), Field::U64(1), Field::Bytes(&[])]);
    assert_eq!(
        split_msg(&m).unwrap(),
        vec![&b"ab"[..], &[0, 0, 0, 0, 0, 0, 0, 1][..], &[][..]]
    );
    assert_eq!(split_msg(&[]).unwrap(), Vec::<&[u8]>::new());
}

#[test]
fn split_msg_rejects_truncated_input() {
    for bad in ["000000", "0000000261", "00000001", "ffffffff00"] {
        assert_eq!(
            split_msg(&hex::decode(bad).unwrap()),
            Err(Error::Malformed("msg")),
            "{bad}"
        );
    }
}

#[test]
fn b64url_is_unpadded_and_strict() {
    let sixteen: Vec<u8> = (0u8..16).collect();
    assert_eq!(b64url_encode(&sixteen), "AAECAwQFBgcICQoLDA0ODw");
    assert_eq!(b64url_decode("AAECAwQFBgcICQoLDA0ODw").unwrap(), sixteen);
    assert_eq!(b64url_encode(&[0xff, 0xef]), "_-8");
    assert_eq!(b64url_decode("_-8").unwrap(), vec![0xff, 0xef]);
    for bad in ["AA==", "+/8", "AB", "A", "AA AA"] {
        assert_eq!(
            b64url_decode(bad),
            Err(Error::Malformed("base64url")),
            "{bad}"
        );
    }
}

#[test]
fn ids_use_the_base64url_alphabet() {
    let (a64, a65) = ("a".repeat(64), "a".repeat(65));
    for ok in ["inbox-1", "AAECAwQFBgcICQoLDA0ODw", "a", a64.as_str()] {
        assert!(is_valid_id(ok), "{ok}");
    }
    for bad in ["", a65.as_str(), "a b", "a/b", "café", "a.b", "a+b"] {
        assert!(!is_valid_id(bad), "{bad}");
    }
}

#[test]
fn sha256_of_empty_input() {
    assert_eq!(
        hex::encode(sha256(b"")),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    );
}
