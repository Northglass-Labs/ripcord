//! `msg()` length-prefixed encoding, strict base64url, IDs and SHA-256.

use crate::Error;
use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use sha2::{Digest, Sha256};

/// One field of a `msg()`.
#[derive(Clone, Copy, Debug)]
pub enum Field<'a> {
    /// Raw bytes.
    Bytes(&'a [u8]),
    /// A string, as its UTF-8 bytes, never normalized.
    Str(&'a str),
    /// An integer, as 8 big-endian bytes (itself a length-prefixed field).
    U64(u64),
}

/// Encodes fields as a 4-byte big-endian length followed by the bytes, in order.
///
/// Panics only if a field is longer than `u32::MAX` bytes.
pub fn msg(fields: &[Field<'_>]) -> Vec<u8> {
    let mut out = Vec::new();
    for field in fields {
        match field {
            Field::Bytes(b) => push(&mut out, b),
            Field::Str(s) => push(&mut out, s.as_bytes()),
            Field::U64(n) => push(&mut out, &n.to_be_bytes()),
        }
    }
    out
}

fn push(out: &mut Vec<u8>, bytes: &[u8]) {
    let len = u32::try_from(bytes.len()).expect("msg field longer than u32::MAX bytes");
    out.extend_from_slice(&len.to_be_bytes());
    out.extend_from_slice(bytes);
}

/// Inverse of [`msg`]. Fails on a partial length prefix or a field that overruns the input.
pub fn split_msg(bytes: &[u8]) -> Result<Vec<&[u8]>, Error> {
    let mut rest = bytes;
    let mut out = Vec::new();
    while !rest.is_empty() {
        let (prefix, tail) = rest.split_at_checked(4).ok_or(Error::Malformed("msg"))?;
        let len = u32::from_be_bytes([prefix[0], prefix[1], prefix[2], prefix[3]]) as usize;
        let (field, tail) = tail.split_at_checked(len).ok_or(Error::Malformed("msg"))?;
        out.push(field);
        rest = tail;
    }
    Ok(out)
}

/// Base64url without padding (RFC 4648 section 5).
pub fn b64url_encode(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

/// Strict base64url decoding: no padding, no `+` or `/`, no whitespace, zero trailing bits.
pub fn b64url_decode(text: &str) -> Result<Vec<u8>, Error> {
    URL_SAFE_NO_PAD
        .decode(text)
        .map_err(|_| Error::Malformed("base64url"))
}

/// An ID is 1 to 64 characters from `[A-Za-z0-9_-]`.
pub fn is_valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// SHA-256.
pub fn sha256(bytes: &[u8]) -> [u8; 32] {
    Sha256::digest(bytes).into()
}
