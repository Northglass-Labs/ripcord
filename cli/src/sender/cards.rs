//! Approval and notice cards built from command-line input.

use crate::Error;
use crate::card::{
    ACTION_APPROVE, ACTION_DENY, Action, ActionStyle, Auth, Card, CardField, Kind, Severity,
};
use crate::sender::grants::GrantSpec;
use std::fmt;

/// How long a notice stays on the phone, in seconds (24 hours).
pub const NOTICE_TTL_SECS: u64 = 86_400;

/// What `ripcord ask` was told to ask.
#[derive(Clone, Debug)]
pub struct AskSpec {
    /// Card title.
    pub title: String,
    /// Optional body; blank bodies are dropped.
    pub body: Option<String>,
    /// Key-value details.
    pub fields: Vec<CardField>,
    /// Severity.
    pub severity: Severity,
    /// Required verification; `None` picks the default for the severity.
    pub auth: Option<Auth>,
    /// Seconds until the request expires.
    pub timeout_secs: u64,
    /// Seconds this call waits for an answer before it reports pending with the
    /// card still open; `None`, or a value not below `timeout_secs`, waits until
    /// the request expires.
    pub wait_secs: Option<u64>,
    /// The caller's name for this exact request: a later call with the same key
    /// re-attaches to it instead of sending a new card.
    pub key: Option<String>,
    /// A grant to ask for: its terms lead the card, and an approval covers the
    /// scope for the duration.
    pub grant: Option<GrantSpec>,
    /// The caller's own account of why it asks: shown as `Why: …` after a
    /// grant's line, and the one part of the card a re-attach leaves out.
    pub reason: Option<String>,
}

/// What `ripcord notify` was told to send.
#[derive(Clone, Debug)]
pub struct NoticeSpec {
    /// Card title.
    pub title: String,
    /// Optional body; blank bodies are dropped.
    pub body: Option<String>,
    /// Key-value details.
    pub fields: Vec<CardField>,
    /// Severity.
    pub severity: Severity,
}

/// Why a card could not be built.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CardError {
    /// A card rule failed; the value names the rule.
    Rule(&'static str),
    /// The serialized card is over the size limit.
    TooLarge {
        /// The serialized length in bytes.
        bytes: usize,
    },
}

impl fmt::Display for CardError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CardError::TooLarge { bytes } => write!(
                f,
                "the card is {bytes} bytes; the limit is 2048 (shorten the body or fields)"
            ),
            CardError::Rule("title") => f.write_str("the title is blank"),
            CardError::Rule("critical_auth") => {
                f.write_str("critical approvals need --auth biometric")
            }
            CardError::Rule("grant") => {
                f.write_str("a grant needs a scope of a-z 0-9 : . _ / - and 1 minute to 8 hours")
            }
            CardError::Rule("reason") => f.write_str(
                "the reason must be one line of 1 to 200 characters, with no control characters",
            ),
            CardError::Rule(r) => write!(f, "the card breaks rule {r}"),
        }
    }
}

impl std::error::Error for CardError {}

/// The most characters a reason may have (SPEC §7.6).
pub const REASON_MAX_CHARS: usize = 200;

/// Whether `reason` is a reason SPEC §7.6 allows: one line of 1 to 200
/// characters, not blank, with no control characters or line separators.
pub fn valid_reason(reason: &str) -> bool {
    !reason.trim().is_empty()
        && reason.chars().count() <= REASON_MAX_CHARS
        && !reason
            .chars()
            .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
}

fn body_of(body: &Option<String>) -> Option<String> {
    body.as_ref().filter(|b| !b.trim().is_empty()).cloned()
}

/// Checks the card and maps the library's errors to ones a person can act on.
fn checked(card: Card) -> Result<Card, CardError> {
    match card.to_bytes() {
        Ok(_) => Ok(card),
        Err(Error::InvalidCard("size")) => {
            let bytes = serde_json::to_vec(&card).map_or(0, |b| b.len());
            Err(CardError::TooLarge { bytes })
        }
        Err(Error::InvalidCard(r)) => Err(CardError::Rule(r)),
        Err(_) => Err(CardError::Rule("card")),
    }
}

/// Builds an approval card that expires `spec.timeout_secs` after `now`.
pub fn approval_card(spec: &AskSpec, request_id: &str, now: u64) -> Result<Card, CardError> {
    let auth = spec.auth.unwrap_or(if spec.severity == Severity::Critical {
        Auth::Biometric
    } else {
        Auth::Unlock
    });
    // A grant's terms come first, so they are signed with the card and the
    // caller's text can't push them off the notification; the reason follows.
    let mut lines = Vec::new();
    let mut fields = Vec::new();
    match &spec.grant {
        None => {}
        Some(grant) if grant.is_valid() => {
            lines.push(grant.body_line());
            fields.extend(grant.fields().iter().cloned());
        }
        Some(_) => return Err(CardError::Rule("grant")),
    }
    if let Some(reason) = &spec.reason {
        if !valid_reason(reason) {
            return Err(CardError::Rule("reason"));
        }
        lines.push(format!("Why: {reason}"));
    }
    lines.extend(body_of(&spec.body));
    fields.extend(spec.fields.iter().cloned());
    let body = (!lines.is_empty()).then(|| lines.join("\n"));
    checked(Card {
        v: 1,
        kind: Kind::Approval,
        request_id: request_id.to_owned(),
        title: spec.title.clone(),
        body,
        fields,
        severity: spec.severity,
        actions: vec![
            Action {
                id: ACTION_APPROVE.to_owned(),
                label: "Approve".to_owned(),
                style: ActionStyle::Default,
            },
            Action {
                id: ACTION_DENY.to_owned(),
                label: "Deny".to_owned(),
                style: ActionStyle::Destructive,
            },
        ],
        auth,
        source: None,
        created_at: now,
        expires_at: now.saturating_add(spec.timeout_secs),
    })
}

/// Builds a notice card that lives for [`NOTICE_TTL_SECS`].
pub fn notice_card(spec: &NoticeSpec, request_id: &str, now: u64) -> Result<Card, CardError> {
    checked(Card {
        v: 1,
        kind: Kind::Notice,
        request_id: request_id.to_owned(),
        title: spec.title.clone(),
        body: body_of(&spec.body),
        fields: spec.fields.clone(),
        severity: spec.severity,
        actions: Vec::new(),
        auth: Auth::None,
        source: None,
        created_at: now,
        expires_at: now.saturating_add(NOTICE_TTL_SECS),
    })
}
