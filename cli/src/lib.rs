#![forbid(unsafe_code)]
#![warn(missing_docs)]
//! Ripcord protocol core: encoding, keys, pairing, cards, encryption and
//! signatures for protocol version 1. See `protocol/SPEC.md`.

pub mod card;
pub mod decision;
pub mod encoding;
pub mod envelope;
mod error;
pub mod keys;
pub mod pairing;
#[cfg(feature = "cli")]
pub mod sender;

pub use error::Error;

/// Domain tag of the pairing transcript.
pub const TAG_PAIR: &str = "ripcord-pair-v1";
/// Domain tag of the six-digit pairing code.
pub const TAG_PAIR_CODE: &str = "ripcord-pair-code-v1";
/// Domain tag of card signatures and of the HPKE `info`.
pub const TAG_CARD: &str = "ripcord-card-v1";
/// Domain tag of decision signatures.
pub const TAG_DECISION: &str = "ripcord-decision-v1";
/// Every domain tag of protocol version 1.
pub const DOMAIN_TAGS: [&str; 4] = [TAG_PAIR, TAG_PAIR_CODE, TAG_CARD, TAG_DECISION];
/// ASCII prefix of the confirm MAC input (`"confirm" || transcript`).
pub const CONFIRM_PREFIX: &[u8] = b"confirm";
