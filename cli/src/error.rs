use core::fmt;

/// Every way a protocol operation can fail. Failures are always errors, never defaults.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum Error {
    /// Input is malformed; names the field: "msg", "base64url", "signature",
    /// "frame", "uri", "hub", "p", "s", "spk" or "sig_d".
    Malformed(&'static str),
    /// A public or private key is not a valid P-256 key in the required encoding.
    InvalidKey,
    /// The version field is not 1.
    UnsupportedVersion,
    /// The card breaks a rule; the reason code names it.
    InvalidCard(&'static str),
    /// The envelope context disagrees with the card: "request_id" or "expires_at".
    EnvelopeMismatch(&'static str),
    /// The card is past its expiry.
    Expired,
    /// HPKE sealing failed.
    EncryptFailed,
    /// HPKE opening failed.
    DecryptFailed,
    /// A signature did not verify.
    BadSignature,
    /// A MAC did not verify.
    BadMac,
    /// The decision key does not match the card's auth policy.
    WrongKeyForAuth,
    /// The decision names an action the card does not have.
    UnknownAction,
    /// The decision was made after the card expired.
    DecidedAfterExpiry,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Malformed(what) => write!(f, "malformed {what}"),
            Error::InvalidKey => f.write_str("invalid key"),
            Error::UnsupportedVersion => f.write_str("unsupported version"),
            Error::InvalidCard(why) => write!(f, "invalid card: {why}"),
            Error::EnvelopeMismatch(what) => write!(f, "envelope mismatch: {what}"),
            Error::Expired => f.write_str("expired"),
            Error::EncryptFailed => f.write_str("encryption failed"),
            Error::DecryptFailed => f.write_str("decryption failed"),
            Error::BadSignature => f.write_str("bad signature"),
            Error::BadMac => f.write_str("bad mac"),
            Error::WrongKeyForAuth => f.write_str("wrong key for auth policy"),
            Error::UnknownAction => f.write_str("unknown action"),
            Error::DecidedAfterExpiry => f.write_str("decided after expiry"),
        }
    }
}

impl std::error::Error for Error {}
