//! P-256 key types: signing, verifying and key agreement (the HPKE recipient).
//!
//! This module does not use the `hpke` crate. Public keys are 65-byte SEC1
//! uncompressed points, signatures are 64-byte `r || s`.

use crate::Error;
use core::fmt;
use p256::ecdsa::signature::{Signer, Verifier};
use p256::ecdsa::{self, Signature as P256Signature};
use p256::elliptic_curve::sec1::ToSec1Point;
use zeroize::Zeroizing;

/// Length of a SEC1 uncompressed public key.
pub const PUBLIC_KEY_LEN: usize = 65;
/// Length of a signature, `r || s`.
pub const SIGNATURE_LEN: usize = 64;
/// Length of a private scalar.
pub const SCALAR_LEN: usize = 32;

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Draws a fresh scalar from the OS RNG, retrying in the (negligible) case it is out of range.
fn random_scalar() -> Zeroizing<[u8; 32]> {
    loop {
        let mut bytes = Zeroizing::new([0u8; 32]);
        getrandom::fill(&mut *bytes).expect("operating system RNG failed");
        if p256::SecretKey::from_bytes(&(*bytes).into()).is_ok() {
            return bytes;
        }
    }
}

fn check_sec1(bytes: &[u8]) -> Result<(), Error> {
    if bytes.len() == PUBLIC_KEY_LEN && bytes[0] == 0x04 {
        Ok(())
    } else {
        Err(Error::InvalidKey)
    }
}

fn sec1_array(point: &p256::Sec1Point) -> [u8; 65] {
    point
        .as_bytes()
        .try_into()
        .expect("uncompressed P-256 point is 65 bytes")
}

/// An ECDSA P-256 signing key.
#[derive(Clone)]
pub struct SigningKey(ecdsa::SigningKey);

impl SigningKey {
    /// Generates a key from the OS RNG.
    pub fn generate() -> SigningKey {
        SigningKey::from_scalar(&random_scalar()).expect("scalar was checked")
    }

    /// Builds a key from a big-endian scalar; it must satisfy `1 <= scalar < n`.
    pub fn from_scalar(scalar: &[u8; 32]) -> Result<SigningKey, Error> {
        ecdsa::SigningKey::from_bytes(&(*scalar).into())
            .map(SigningKey)
            .map_err(|_| Error::InvalidKey)
    }

    /// The private scalar, big-endian.
    pub fn to_scalar(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.0.to_bytes().into())
    }

    /// The matching public key.
    pub fn verifying_key(&self) -> VerifyingKey {
        VerifyingKey(*self.0.verifying_key())
    }

    /// ECDSA P-256 over SHA-256 of `message` (deterministic, RFC 6979).
    pub fn sign(&self, message: &[u8]) -> Signature {
        let sig: P256Signature = self.0.sign(message);
        Signature(sig)
    }
}

impl fmt::Debug for SigningKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "SigningKey {{ public: {} }}",
            hex(&self.verifying_key().to_sec1())
        )
    }
}

/// An ECDSA P-256 public key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifyingKey(ecdsa::VerifyingKey);

impl VerifyingKey {
    /// Parses a 65-byte SEC1 uncompressed point on the curve; anything else is `InvalidKey`.
    pub fn from_sec1(bytes: &[u8]) -> Result<VerifyingKey, Error> {
        check_sec1(bytes)?;
        ecdsa::VerifyingKey::from_sec1_bytes(bytes)
            .map(VerifyingKey)
            .map_err(|_| Error::InvalidKey)
    }

    /// The 65-byte SEC1 uncompressed encoding.
    pub fn to_sec1(&self) -> [u8; 65] {
        sec1_array(&self.0.to_sec1_point(false))
    }

    /// Verifies an ECDSA P-256 signature over SHA-256 of `message`. High and low S both pass.
    pub fn verify(&self, message: &[u8], signature: &Signature) -> Result<(), Error> {
        self.0
            .verify(message, &signature.0)
            .map_err(|_| Error::BadSignature)
    }
}

/// A 64-byte ECDSA signature, `r || s`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Signature(P256Signature);

impl Signature {
    /// Parses 64 bytes `r || s` with `r` and `s` in `[1, n-1]`.
    pub fn from_bytes(bytes: &[u8]) -> Result<Signature, Error> {
        P256Signature::from_slice(bytes)
            .map(Signature)
            .map_err(|_| Error::Malformed("signature"))
    }

    /// The 64-byte `r || s` encoding.
    pub fn to_bytes(&self) -> [u8; 64] {
        self.0.to_bytes().into()
    }
}

/// A P-256 key-agreement secret key (the HPKE recipient key).
#[derive(Clone)]
pub struct KemSecretKey(p256::SecretKey);

impl KemSecretKey {
    /// Generates a key from the OS RNG.
    pub fn generate() -> KemSecretKey {
        KemSecretKey::from_scalar(&random_scalar()).expect("scalar was checked")
    }

    /// Builds a key from a big-endian scalar; it must satisfy `1 <= scalar < n`.
    pub fn from_scalar(scalar: &[u8; 32]) -> Result<KemSecretKey, Error> {
        p256::SecretKey::from_bytes(&(*scalar).into())
            .map(KemSecretKey)
            .map_err(|_| Error::InvalidKey)
    }

    /// The private scalar, big-endian.
    pub fn to_scalar(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.0.to_bytes().into())
    }

    /// The matching public key.
    pub fn public_key(&self) -> KemPublicKey {
        KemPublicKey(self.0.public_key())
    }
}

impl fmt::Debug for KemSecretKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "KemSecretKey {{ public: {} }}",
            hex(&self.public_key().to_sec1())
        )
    }
}

/// A P-256 key-agreement public key (the HPKE recipient's public key).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KemPublicKey(p256::PublicKey);

impl KemPublicKey {
    /// Parses a 65-byte SEC1 uncompressed point on the curve; anything else is `InvalidKey`.
    pub fn from_sec1(bytes: &[u8]) -> Result<KemPublicKey, Error> {
        check_sec1(bytes)?;
        p256::PublicKey::from_sec1_bytes(bytes)
            .map(KemPublicKey)
            .map_err(|_| Error::InvalidKey)
    }

    /// The 65-byte SEC1 uncompressed encoding.
    pub fn to_sec1(&self) -> [u8; 65] {
        sec1_array(&self.0.to_sec1_point(false))
    }
}

/// The three public keys a phone holds for one hub.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DevicePublicKeys {
    /// `dk_sig`: signs answers to `unlock` cards.
    pub sig: VerifyingKey,
    /// `dk_sig_strict`: signs answers to `biometric` cards.
    pub sig_strict: VerifyingKey,
    /// `dk_kem`: the HPKE recipient key.
    pub kem: KemPublicKey,
}
