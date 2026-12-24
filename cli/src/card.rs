//! The card: model, JSON form, validation and request IDs.
//!
//! The exact received bytes are hashed and signed; a card is never re-serialized
//! for verification.

use crate::Error;
use crate::encoding::{b64url_decode, b64url_encode, sha256};
use serde::{Deserialize, Serialize};

/// Maximum card size in UTF-8 bytes.
pub const MAX_CARD_BYTES: usize = 2048;
/// The action ID that approves.
pub const ACTION_APPROVE: &str = "approve";
/// The action ID that denies.
pub const ACTION_DENY: &str = "deny";

/// A card. Declaration order is the JSON field order.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Card {
    /// Protocol version; must be 1.
    pub v: u64,
    /// Approval or notice.
    pub kind: Kind,
    /// Base64url of 16 random bytes.
    pub request_id: String,
    /// Title; not blank.
    pub title: String,
    /// Optional body text.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
    /// Optional key-value details.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub fields: Vec<CardField>,
    /// Severity.
    pub severity: Severity,
    /// Actions; always written, empty for notices.
    pub actions: Vec<Action>,
    /// What the phone must check before signing an answer.
    pub auth: Auth,
    /// Optional description of the sender.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<Source>,
    /// Creation time, Unix seconds.
    pub created_at: u64,
    /// Expiry time, Unix seconds.
    pub expires_at: u64,
}

/// What kind of card this is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    /// Needs an answer.
    Approval,
    /// Informational only.
    Notice,
}

/// How urgent the card is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Severity {
    /// Informational.
    Info,
    /// Needs attention.
    Warning,
    /// Needs attention now; implies `biometric` for approvals.
    Critical,
}

/// The user verification an answer needs.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Auth {
    /// No answer is needed (notices).
    None,
    /// The phone is unlocked; signed with `dk_sig`.
    Unlock,
    /// Face ID for each use; signed with `dk_sig_strict`.
    Biometric,
}

/// How an action button looks.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ActionStyle {
    /// Normal.
    Default,
    /// Destructive.
    Destructive,
}

/// A key-value detail.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CardField {
    /// Label.
    pub k: String,
    /// Value.
    pub v: String,
}

/// An action the user can pick.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Action {
    /// Action ID.
    pub id: String,
    /// Button label.
    pub label: String,
    /// Button style.
    pub style: ActionStyle,
}

/// Who sent the card.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Source {
    /// Sender description.
    pub sender: String,
}

#[derive(Deserialize)]
struct VersionOnly {
    v: u64,
}

impl Card {
    /// Checks the card rules in the order the specification lists them.
    pub fn validate(&self) -> Result<(), Error> {
        if self.v != 1 {
            return Err(Error::UnsupportedVersion);
        }
        let id_ok = b64url_decode(&self.request_id).is_ok_and(|b| b.len() == 16);
        if !id_ok {
            return Err(Error::InvalidCard("request_id"));
        }
        if self.title.trim().is_empty() {
            return Err(Error::InvalidCard("title"));
        }
        match self.kind {
            Kind::Approval => {
                let ids: Vec<&str> = self.actions.iter().map(|a| a.id.as_str()).collect();
                if ids != [ACTION_APPROVE, ACTION_DENY]
                    || self.actions.iter().any(|a| a.label.trim().is_empty())
                {
                    return Err(Error::InvalidCard("approval_actions"));
                }
                if self.auth == Auth::None {
                    return Err(Error::InvalidCard("approval_auth"));
                }
                if self.severity == Severity::Critical && self.auth != Auth::Biometric {
                    return Err(Error::InvalidCard("critical_auth"));
                }
            }
            Kind::Notice => {
                if !self.actions.is_empty() {
                    return Err(Error::InvalidCard("notice_actions"));
                }
                if self.auth != Auth::None {
                    return Err(Error::InvalidCard("notice_auth"));
                }
            }
        }
        if self.expires_at <= self.created_at {
            return Err(Error::InvalidCard("expiry"));
        }
        Ok(())
    }

    /// Validates, serializes and checks the size limit.
    pub fn to_bytes(&self) -> Result<Vec<u8>, Error> {
        self.validate()?;
        let bytes = serde_json::to_vec(self).map_err(|_| Error::InvalidCard("json"))?;
        if bytes.len() > MAX_CARD_BYTES {
            return Err(Error::InvalidCard("size"));
        }
        Ok(bytes)
    }

    /// Parses received bytes: size, then version, then the full parse, then the rules.
    pub fn from_bytes(bytes: &[u8]) -> Result<Card, Error> {
        if bytes.len() > MAX_CARD_BYTES {
            return Err(Error::InvalidCard("size"));
        }
        let version: VersionOnly =
            serde_json::from_slice(bytes).map_err(|_| Error::InvalidCard("json"))?;
        if version.v != 1 {
            return Err(Error::UnsupportedVersion);
        }
        let card: Card = serde_json::from_slice(bytes).map_err(|_| Error::InvalidCard("json"))?;
        card.validate()?;
        Ok(card)
    }

    /// Whether the card offers an action with this ID.
    pub fn has_action(&self, id: &str) -> bool {
        self.actions.iter().any(|a| a.id == id)
    }
}

/// 16 OS-random bytes, base64url: a new request ID.
pub fn new_request_id() -> String {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes).expect("operating system RNG failed");
    b64url_encode(&bytes)
}

/// SHA-256 of the exact card bytes.
pub fn card_hash(card_bytes: &[u8]) -> [u8; 32] {
    sha256(card_bytes)
}
