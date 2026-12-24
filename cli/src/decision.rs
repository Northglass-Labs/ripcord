//! Decisions: the signed answer to an approval card.

use crate::card::{ACTION_APPROVE, Auth, Card, Kind};
use crate::encoding::{Field, b64url_decode, b64url_encode, msg};
use crate::keys::{DevicePublicKeys, Signature, SigningKey};
use crate::{Error, TAG_DECISION};
use serde::{Deserialize, Serialize};

/// Which phone signing key answered.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum KeyKind {
    /// `dk_sig`.
    Std,
    /// `dk_sig_strict`.
    Strict,
}

/// The decision as posted to the hub; `sig_d` is base64url of 64 bytes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Decision {
    /// The chosen action.
    pub action_id: String,
    /// The phone's clock, Unix seconds.
    pub decided_at: u64,
    /// Which key signed.
    pub key: KeyKind,
    /// Signature over `D`, base64url.
    pub sig_d: String,
}

/// What `D` binds a decision to.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DecisionContext<'a> {
    /// Inbox ID.
    pub inbox_id: &'a str,
    /// Sender ID.
    pub sender_id: &'a str,
    /// Request ID.
    pub request_id: &'a str,
    /// SHA-256 of the card bytes.
    pub card_hash: [u8; 32],
    /// The card's expiry.
    pub expires_at: u64,
}

impl<'a> DecisionContext<'a> {
    /// The context for a card.
    pub fn for_card(
        inbox_id: &'a str,
        sender_id: &'a str,
        card: &'a Card,
        card_hash: [u8; 32],
    ) -> DecisionContext<'a> {
        DecisionContext {
            inbox_id,
            sender_id,
            request_id: &card.request_id,
            card_hash,
            expires_at: card.expires_at,
        }
    }
}

/// A decision that passed every check.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedDecision {
    /// The chosen action.
    pub action_id: String,
    /// The phone's clock when it decided.
    pub decided_at: u64,
    /// Which key signed.
    pub key: KeyKind,
    /// Whether the action is `approve`.
    pub approved: bool,
}

/// `D = msg("ripcord-decision-v1", inbox_id, sender_id, request_id, sha256(card_bytes), action_id, decided_at, expires_at)`.
pub fn decision_message(ctx: &DecisionContext<'_>, action_id: &str, decided_at: u64) -> Vec<u8> {
    msg(&[
        Field::Str(TAG_DECISION),
        Field::Str(ctx.inbox_id),
        Field::Str(ctx.sender_id),
        Field::Str(ctx.request_id),
        Field::Bytes(&ctx.card_hash),
        Field::Str(action_id),
        Field::U64(decided_at),
        Field::U64(ctx.expires_at),
    ])
}

/// Signs a decision with the key the caller chose for `kind`.
pub fn sign_decision(
    key: &SigningKey,
    kind: KeyKind,
    ctx: &DecisionContext<'_>,
    action_id: &str,
    decided_at: u64,
) -> Decision {
    let sig = key.sign(&decision_message(ctx, action_id, decided_at));
    Decision {
        action_id: action_id.to_owned(),
        decided_at,
        key: kind,
        sig_d: b64url_encode(&sig.to_bytes()),
    }
}

/// Verifies a decision in this order: action exists on an approval, key matches the
/// card's auth, not decided after expiry, `sig_d` well-formed, signature valid.
pub fn verify_decision(
    device: &DevicePublicKeys,
    inbox_id: &str,
    sender_id: &str,
    card: &Card,
    card_hash: &[u8; 32],
    decision: &Decision,
) -> Result<VerifiedDecision, Error> {
    if card.kind != Kind::Approval || !card.has_action(&decision.action_id) {
        return Err(Error::UnknownAction);
    }
    if card.auth == Auth::Biometric && decision.key != KeyKind::Strict {
        return Err(Error::WrongKeyForAuth);
    }
    if decision.decided_at > card.expires_at {
        return Err(Error::DecidedAfterExpiry);
    }
    let sig_bytes = b64url_decode(&decision.sig_d).map_err(|_| Error::Malformed("sig_d"))?;
    let signature = Signature::from_bytes(&sig_bytes).map_err(|_| Error::Malformed("sig_d"))?;
    let ctx = DecisionContext {
        inbox_id,
        sender_id,
        request_id: &card.request_id,
        card_hash: *card_hash,
        expires_at: card.expires_at,
    };
    let message = decision_message(&ctx, &decision.action_id, decision.decided_at);
    let key = match decision.key {
        KeyKind::Std => &device.sig,
        KeyKind::Strict => &device.sig_strict,
    };
    key.verify(&message, &signature)?;
    Ok(VerifiedDecision {
        approved: decision.action_id == ACTION_APPROVE,
        action_id: decision.action_id.clone(),
        decided_at: decision.decided_at,
        key: decision.key,
    })
}
