#![allow(dead_code)]
//! Schema of the vector files. The generator writes with these structs and the
//! tests read with them, so there is one schema.

use ripcord::Error;
use ripcord::decision::KeyKind;
use serde::{Deserialize, Serialize};

/// Does a vector `reason` code describe this error?
pub fn reason_matches(reason: &str, err: &Error) -> bool {
    match reason {
        "version" => matches!(err, Error::UnsupportedVersion),
        "json" | "size" | "request_id" | "title" | "approval_actions" | "approval_auth"
        | "critical_auth" | "notice_actions" | "notice_auth" | "expiry" => {
            matches!(err, Error::InvalidCard(r) if *r == reason)
        }
        "malformed" => matches!(err, Error::Malformed(_)),
        "key" => matches!(err, Error::InvalidKey),
        "decrypt" => matches!(err, Error::DecryptFailed),
        "frame" => matches!(err, Error::Malformed("frame")),
        "signature" => matches!(err, Error::BadSignature),
        "mismatch" => matches!(err, Error::EnvelopeMismatch(_)),
        "expired" => matches!(err, Error::Expired),
        "wrong_key" => matches!(err, Error::WrongKeyForAuth),
        "unknown_action" => matches!(err, Error::UnknownAction),
        "after_expiry" => matches!(err, Error::DecidedAfterExpiry),
        _ => false,
    }
}

#[derive(Serialize, Deserialize)]
pub struct MsgVectors {
    pub description: String,
    pub cases: Vec<MsgCase>,
}

#[derive(Serialize, Deserialize)]
pub struct MsgCase {
    pub name: String,
    pub fields: Vec<MsgField>,
    pub expected: String,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MsgField {
    Str(String),
    Hex(String),
    U64(u64),
}

#[derive(Serialize, Deserialize)]
pub struct PairingVectors {
    pub description: String,
    pub pairing_secret: String,
    pub pairing_id: String,
    pub hub_url: String,
    pub sender_sig_pub: String,
    pub device_sig_pub: String,
    pub device_sig_strict_pub: String,
    pub device_kem_pub: String,
    pub transcript: String,
    pub pairing_mac: String,
    pub confirm_mac: String,
    pub code: String,
    pub invite_uri: String,
    pub other_valid_invite_uris: Vec<NamedUri>,
    pub invalid_invite_uris: Vec<InvalidUri>,
}

#[derive(Serialize, Deserialize)]
pub struct NamedUri {
    pub name: String,
    pub uri: String,
}

#[derive(Serialize, Deserialize)]
pub struct InvalidUri {
    pub name: String,
    pub uri: String,
    pub reason: String,
}

#[derive(Serialize, Deserialize)]
pub struct CardValidationVectors {
    pub description: String,
    pub max_card_bytes: usize,
    pub cases: Vec<CardCase>,
}

#[derive(Serialize, Deserialize)]
pub struct CardCase {
    pub name: String,
    pub card: String,
    pub valid: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct CardSignatureVectors {
    pub description: String,
    pub sender_sig_sk: String,
    pub sender_sig_pub: String,
    pub inbox_id: String,
    pub sender_id: String,
    pub card: String,
    pub card_sha256: String,
    pub signing_message: String,
    pub signature: String,
    pub also_valid_signatures: Vec<NamedSignature>,
    pub invalid: Vec<InvalidSignature>,
}

#[derive(Serialize, Deserialize)]
pub struct NamedSignature {
    pub name: String,
    pub signature: String,
}

#[derive(Serialize, Deserialize)]
pub struct InvalidSignature {
    pub name: String,
    pub inbox_id: String,
    pub sender_id: String,
    pub card: String,
    pub sender_sig_pub: String,
    pub signature: String,
    pub reason: String,
}

#[derive(Serialize, Deserialize)]
pub struct HpkeVectors {
    pub description: String,
    pub suite: Suite,
    pub recipient_kem_sk: String,
    pub recipient_kem_pub: String,
    pub sender_sig_pub: String,
    pub valid: HpkeValid,
    pub invalid: Vec<HpkeInvalid>,
}

#[derive(Serialize, Deserialize)]
pub struct Suite {
    pub mode: u8,
    pub kem_id: u16,
    pub kdf_id: u16,
    pub aead_id: u16,
}

#[derive(Serialize, Deserialize)]
pub struct HpkeValid {
    pub name: String,
    pub inbox_id: String,
    pub sender_id: String,
    pub request_id: String,
    pub expires_at: u64,
    pub now: u64,
    pub card: String,
    pub card_signature: String,
    pub info: String,
    pub aad: String,
    pub plaintext: String,
    pub ikm_e: String,
    pub enc: String,
    pub ct: String,
}

#[derive(Serialize, Deserialize)]
pub struct HpkeInvalid {
    pub name: String,
    pub inbox_id: String,
    pub sender_id: String,
    pub request_id: String,
    pub expires_at: u64,
    pub now: u64,
    pub info: String,
    pub aad: String,
    pub enc: String,
    pub ct: String,
    pub reason: String,
}

#[derive(Serialize, Deserialize)]
pub struct DecisionVectors {
    pub description: String,
    pub inbox_id: String,
    pub sender_id: String,
    pub device_sig_sk: String,
    pub device_sig_pub: String,
    pub device_sig_strict_sk: String,
    pub device_sig_strict_pub: String,
    pub cards: DecisionCards,
    pub valid: Vec<DecisionValid>,
    pub invalid: Vec<DecisionInvalid>,
}

#[derive(Serialize, Deserialize)]
pub struct DecisionCards {
    pub unlock: String,
    pub biometric: String,
    pub notice: String,
}

#[derive(Serialize, Deserialize)]
pub struct DecisionValid {
    pub name: String,
    pub card: String,
    pub action_id: String,
    pub decided_at: u64,
    pub key: KeyKind,
    pub decision_message: String,
    pub signature: String,
    pub decision_json: String,
    pub approved: bool,
}

#[derive(Serialize, Deserialize)]
pub struct DecisionInvalid {
    pub name: String,
    pub card: String,
    pub decision_json: String,
    pub reason: String,
}

impl DecisionCards {
    /// The card text for a case's `card` name: `unlock`, `biometric` or `notice`.
    pub fn get(&self, name: &str) -> &str {
        match name {
            "unlock" => &self.unlock,
            "biometric" => &self.biometric,
            "notice" => &self.notice,
            other => panic!("unknown card name {other}"),
        }
    }
}
