//! The blocking HTTP client for the hub, and the wire types it returns.
//!
//! The hub is untrusted: every ID and token it sends back is checked before
//! the caller can put it in a URL or store it, and every response body is read
//! with a size limit. Tokens travel only in the `Authorization` header.

use crate::card::Kind;
use crate::encoding::is_valid_id;
use crate::pairing::is_canonical_hub_url;
use crate::sender::store::is_token;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fmt;
use std::time::Duration;

/// The largest response body the client reads, in bytes.
pub const BODY_LIMIT: u64 = 65_536;

const ORDINARY_TIMEOUT: Duration = Duration::from_secs(15);
pub(crate) const LONG_POLL_TIMEOUT: Duration = Duration::from_secs(40);
const CANCEL_TIMEOUT: Duration = Duration::from_secs(5);

/// What can go wrong talking to the hub.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HubError {
    /// The hub address is not in canonical form.
    BadUrl,
    /// The hub could not be reached (DNS, connect, TLS, timeout).
    Unreachable(String),
    /// The hub answered an unexpected status.
    Status {
        /// The HTTP status.
        status: u16,
        /// The hub's error code, or `http_<status>`.
        code: String,
        /// The `Retry-After` header, when it is a whole number of seconds.
        retry_after: Option<u64>,
    },
    /// The hub sent something that does not fit the protocol; names the part.
    BadResponse(&'static str),
}

impl fmt::Display for HubError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            HubError::BadUrl => {
                f.write_str("the hub address must look like https://hub.example.com")
            }
            HubError::Unreachable(e) => write!(f, "the hub could not be reached ({e})"),
            HubError::Status { status, code, .. } => write!(f, "the hub answered {status} {code}"),
            HubError::BadResponse(w) => write!(f, "the hub sent an invalid {w}"),
        }
    }
}

impl std::error::Error for HubError {}

impl HubError {
    /// True when the hub says the credential or the object is gone (401 or 404).
    pub fn is_gone(&self) -> bool {
        matches!(
            self,
            HubError::Status {
                status: 401 | 404,
                ..
            }
        )
    }
}

/// H1: the hub's health report.
#[derive(Debug, Clone, Deserialize)]
pub struct Health {
    /// Always true when the hub is up.
    pub ok: bool,
    /// The service name (`hub`).
    pub service: String,
    /// The protocol version.
    pub protocol: u64,
    /// The hub's clock, in Unix seconds.
    pub time: u64,
}

/// H2: a pairing slot the sender opened.
#[derive(Clone)]
pub struct Slot {
    /// The pairing ID.
    pub pairing_id: String,
    /// The slot token (secret).
    pub slot_token: String,
    /// When the slot expires, in Unix seconds.
    pub expires_at: u64,
}

impl fmt::Debug for Slot {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Slot")
            .field("pairing_id", &self.pairing_id)
            .field("slot_token", &"<redacted>")
            .field("expires_at", &self.expires_at)
            .finish()
    }
}

/// Where a pairing slot stands.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SlotState {
    /// Waiting for a phone.
    Open,
    /// A phone claimed it.
    Claimed,
    /// The sender confirmed.
    Confirmed,
    /// Declined by either side.
    Declined,
}

/// The phone that claimed a slot, as the hub reports it (untrusted).
#[derive(Debug, Clone, Deserialize)]
pub struct ClaimedDevice {
    /// The phone's signing key.
    pub sig_pub: String,
    /// The phone's strict signing key.
    pub sig_strict_pub: String,
    /// The phone's encryption key.
    pub kem_pub: String,
    /// The phone's name (untrusted display text).
    pub name: String,
    /// The pairing MAC.
    pub mac: String,
}

/// H4: the sender's view of its slot.
#[derive(Debug, Clone, Deserialize)]
pub struct SenderView {
    /// The slot state.
    pub state: SlotState,
    /// When the slot expires, in Unix seconds.
    pub expires_at: u64,
    /// The claiming phone, once there is one.
    pub device: Option<ClaimedDevice>,
}

/// H5: the sender's credentials for a confirmed pairing.
#[derive(Clone)]
pub struct Confirmed {
    /// The phone's inbox.
    pub inbox_id: String,
    /// The sender's ID in that inbox.
    pub sender_id: String,
    /// The sender token (secret).
    pub sender_token: String,
}

impl fmt::Debug for Confirmed {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Confirmed")
            .field("inbox_id", &self.inbox_id)
            .field("sender_id", &self.sender_id)
            .field("sender_token", &"<redacted>")
            .finish()
    }
}

/// H7: an encrypted card for the hub to hold.
#[derive(Debug, Clone, Serialize)]
pub struct Submission {
    /// The request ID.
    pub request_id: String,
    /// The sender's ID in the inbox.
    pub sender_id: String,
    /// Approval or notice.
    pub kind: Kind,
    /// When the request expires, in Unix seconds.
    pub expires_at: u64,
    /// The HPKE encapsulated key.
    pub enc: String,
    /// The ciphertext.
    pub ct: String,
}

/// Whether the hub managed to ring the phone.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PushStatus {
    /// The push went out.
    Sent,
    /// The push failed; the text is the hub's reason.
    Failed(String),
}

/// H7: the hub's receipt.
#[derive(Debug, Clone)]
pub struct Submitted {
    /// The request ID, as sent.
    pub request_id: String,
    /// The push result.
    pub push: PushStatus,
}

/// Why a sender withdraws a request.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CancelReason {
    /// Another phone answered first.
    AnsweredElsewhere,
    /// The sender gave up.
    Withdrawn,
}

/// H12: how a request ended, or that it has not yet.
#[derive(Debug, Clone, PartialEq)]
pub enum Settlement {
    /// Still waiting.
    Pending,
    /// A decision arrived (unverified JSON).
    Decided(Value),
    /// Cancelled, with the hub's reason.
    Cancelled(String),
    /// Expired.
    Expired,
    /// The request or inbox no longer exists.
    Gone,
}

/// Parse a settlement message from the hub.
pub fn parse_settlement(text: &str) -> Result<Settlement, HubError> {
    const BAD: HubError = HubError::BadResponse("settlement");
    let value: Value = serde_json::from_str(text).map_err(|_| BAD)?;
    let state = value.get("state").and_then(Value::as_str).ok_or(BAD)?;
    match state {
        "pending" => Ok(Settlement::Pending),
        "decided" => match value.get("decision") {
            Some(d) if d.is_object() => Ok(Settlement::Decided(d.clone())),
            _ => Err(BAD),
        },
        "cancelled" => Ok(Settlement::Cancelled(
            value
                .get("reason")
                .and_then(Value::as_str)
                .unwrap_or("unknown")
                .to_owned(),
        )),
        "expired" => Ok(Settlement::Expired),
        "gone" => Ok(Settlement::Gone),
        _ => Err(BAD),
    }
}

/// A client for one hub.
#[derive(Clone)]
pub struct HubClient {
    url: String,
    agent: ureq::Agent,
}

enum Verb {
    Get,
    Post(Option<String>),
    Delete,
}

impl HubClient {
    /// Make a client; the URL must be canonical (SPEC §4).
    pub fn new(url: &str) -> Result<HubClient, HubError> {
        if !is_canonical_hub_url(url) {
            return Err(HubError::BadUrl);
        }
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .timeout_global(Some(ORDINARY_TIMEOUT))
            .http_status_as_error(false)
            .user_agent(concat!("ripcord/", env!("CARGO_PKG_VERSION")))
            .max_redirects(0)
            .build()
            .into();
        Ok(HubClient {
            url: url.to_owned(),
            agent,
        })
    }

    /// The hub URL this client talks to.
    pub fn url(&self) -> &str {
        &self.url
    }

    /// H1: is the hub up, and what time does it think it is.
    pub fn health(&self) -> Result<Health, HubError> {
        let text = self.call(Verb::Get, "/v1/health", None, 200, ORDINARY_TIMEOUT)?;
        serde_json::from_str(&text).map_err(|_| HubError::BadResponse("health"))
    }

    /// H2: open a pairing slot.
    pub fn create_slot(&self, sender_sig_pub: &str, sender_name: &str) -> Result<Slot, HubError> {
        let body = serde_json::json!({
            "sender_sig_pub": sender_sig_pub,
            "sender_name": sender_name,
        })
        .to_string();
        let text = self.call(
            Verb::Post(Some(body)),
            "/v1/pairings",
            None,
            201,
            ORDINARY_TIMEOUT,
        )?;
        let v = parse_object(&text, "slot")?;
        Ok(Slot {
            pairing_id: id_field(&v, "pairing_id")?,
            slot_token: token_field(&v, "slot_token")?,
            expires_at: number_field(&v, "expires_at")?,
        })
    }

    /// H4: the sender's view of its slot, waiting up to `wait_secs` for a change.
    pub fn slot_view(
        &self,
        pairing_id: &str,
        slot_token: &str,
        wait_secs: u64,
    ) -> Result<SenderView, HubError> {
        check_id(pairing_id)?;
        let path = format!("/v1/pairings/{pairing_id}?wait={wait_secs}");
        let text = self.call(Verb::Get, &path, Some(slot_token), 200, LONG_POLL_TIMEOUT)?;
        serde_json::from_str(&text).map_err(|_| HubError::BadResponse("slot view"))
    }

    /// H5: confirm the pairing with the code MAC.
    pub fn confirm(
        &self,
        pairing_id: &str,
        slot_token: &str,
        confirm_mac: &str,
    ) -> Result<Confirmed, HubError> {
        check_id(pairing_id)?;
        let body = serde_json::json!({ "confirm_mac": confirm_mac }).to_string();
        let path = format!("/v1/pairings/{pairing_id}/confirm");
        let text = self.call(
            Verb::Post(Some(body)),
            &path,
            Some(slot_token),
            200,
            ORDINARY_TIMEOUT,
        )?;
        let v = parse_object(&text, "confirmation")?;
        Ok(Confirmed {
            inbox_id: id_field(&v, "inbox_id")?,
            sender_id: id_field(&v, "sender_id")?,
            sender_token: token_field(&v, "sender_token")?,
        })
    }

    /// H6: decline the pairing.
    pub fn decline(&self, pairing_id: &str, slot_token: &str) -> Result<(), HubError> {
        check_id(pairing_id)?;
        let path = format!("/v1/pairings/{pairing_id}/decline");
        self.call(
            Verb::Post(None),
            &path,
            Some(slot_token),
            204,
            ORDINARY_TIMEOUT,
        )
        .map(|_| ())
    }

    /// H7: hand the hub an encrypted card.
    pub fn submit(
        &self,
        inbox_id: &str,
        sender_token: &str,
        submission: &Submission,
    ) -> Result<Submitted, HubError> {
        check_id(inbox_id)?;
        check_id(&submission.request_id)?;
        let body = serde_json::to_string(submission).map_err(|_| HubError::BadResponse("body"))?;
        let path = format!("/v1/inboxes/{inbox_id}/requests");
        let text = self.call(
            Verb::Post(Some(body)),
            &path,
            Some(sender_token),
            201,
            ORDINARY_TIMEOUT,
        )?;
        let v = parse_object(&text, "receipt")?;
        let request_id = str_field(&v, "request_id")?;
        if request_id != submission.request_id {
            return Err(HubError::BadResponse("request_id"));
        }
        let push = match v.get("push").and_then(Value::as_str) {
            Some("sent") => PushStatus::Sent,
            Some("failed") => PushStatus::Failed(
                v.get("push_error")
                    .and_then(Value::as_str)
                    .filter(|code| is_code(code))
                    .unwrap_or("relay_error")
                    .to_owned(),
            ),
            _ => return Err(HubError::BadResponse("push")),
        };
        Ok(Submitted { request_id, push })
    }

    /// H11: withdraw a request.
    pub fn cancel(
        &self,
        inbox_id: &str,
        sender_token: &str,
        request_id: &str,
        reason: CancelReason,
    ) -> Result<(), HubError> {
        check_id(inbox_id)?;
        check_id(request_id)?;
        let body = serde_json::json!({ "reason": reason }).to_string();
        let path = format!("/v1/inboxes/{inbox_id}/requests/{request_id}/cancel");
        self.call(
            Verb::Post(Some(body)),
            &path,
            Some(sender_token),
            200,
            CANCEL_TIMEOUT,
        )
        .map(|_| ())
    }

    /// H12 as a long poll: the hub answers within about 25 seconds. `timeout`
    /// bounds the whole call, so a caller with less time left gives it less.
    pub fn wait_poll(
        &self,
        inbox_id: &str,
        sender_token: &str,
        request_id: &str,
        timeout: Duration,
    ) -> Result<Settlement, HubError> {
        check_id(inbox_id)?;
        check_id(request_id)?;
        let path = format!("/v1/inboxes/{inbox_id}/requests/{request_id}/wait");
        let text = self.call(Verb::Get, &path, Some(sender_token), 200, timeout)?;
        parse_settlement(&text)
    }

    /// H15: remove this sender from the inbox.
    pub fn remove_sender(
        &self,
        inbox_id: &str,
        sender_id: &str,
        sender_token: &str,
    ) -> Result<(), HubError> {
        check_id(inbox_id)?;
        check_id(sender_id)?;
        let path = format!("/v1/inboxes/{inbox_id}/senders/{sender_id}");
        self.call(
            Verb::Delete,
            &path,
            Some(sender_token),
            204,
            ORDINARY_TIMEOUT,
        )
        .map(|_| ())
    }

    fn call(
        &self,
        verb: Verb,
        path: &str,
        token: Option<&str>,
        success: u16,
        timeout: Duration,
    ) -> Result<String, HubError> {
        let url = format!("{}{}", self.url, path);
        let auth = token.map(|t| format!("Bearer {t}"));
        let result = match verb {
            Verb::Get => {
                let mut req = self
                    .agent
                    .get(&url)
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                if let Some(a) = &auth {
                    req = req.header("Authorization", a);
                }
                req.call()
            }
            Verb::Delete => {
                let mut req = self
                    .agent
                    .delete(&url)
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                if let Some(a) = &auth {
                    req = req.header("Authorization", a);
                }
                req.call()
            }
            Verb::Post(body) => {
                let mut req = self
                    .agent
                    .post(&url)
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                if let Some(a) = &auth {
                    req = req.header("Authorization", a);
                }
                match body {
                    Some(text) => req.header("Content-Type", "application/json").send(text),
                    None => req.send_empty(),
                }
            }
        };
        let mut response = result.map_err(|e| HubError::Unreachable(e.to_string()))?;
        let status = response.status().as_u16();
        let retry_after = response
            .headers()
            .get("retry-after")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.trim().parse::<u64>().ok());
        let body = response
            .body_mut()
            .with_config()
            .limit(BODY_LIMIT)
            .read_to_string();
        if status == success {
            return match body {
                Ok(text) => Ok(text),
                Err(ureq::Error::BodyExceedsLimit(_)) => Err(HubError::BadResponse("body")),
                Err(e) => Err(HubError::Unreachable(e.to_string())),
            };
        }
        let code = body
            .ok()
            .and_then(|text| serde_json::from_str::<Value>(&text).ok())
            .and_then(|v| v.get("error").and_then(Value::as_str).map(str::to_owned))
            .filter(|c| is_code(c))
            .unwrap_or_else(|| format!("http_{status}"));
        Err(HubError::Status {
            status,
            code,
            retry_after,
        })
    }
}

/// A hub error code is short lowercase text; anything else is not shown.
fn is_code(code: &str) -> bool {
    (1..=64).contains(&code.len())
        && code
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
}

fn check_id(id: &str) -> Result<(), HubError> {
    if is_valid_id(id) {
        Ok(())
    } else {
        Err(HubError::BadResponse("id"))
    }
}

fn parse_object(text: &str, what: &'static str) -> Result<Value, HubError> {
    match serde_json::from_str::<Value>(text) {
        Ok(v) if v.is_object() => Ok(v),
        _ => Err(HubError::BadResponse(what)),
    }
}

fn str_field(v: &Value, name: &'static str) -> Result<String, HubError> {
    v.get(name)
        .and_then(Value::as_str)
        .map(str::to_owned)
        .ok_or(HubError::BadResponse(name))
}

fn id_field(v: &Value, name: &'static str) -> Result<String, HubError> {
    let s = str_field(v, name)?;
    if is_valid_id(&s) {
        Ok(s)
    } else {
        Err(HubError::BadResponse(name))
    }
}

fn token_field(v: &Value, name: &'static str) -> Result<String, HubError> {
    let s = str_field(v, name)?;
    if is_token(&s) {
        Ok(s)
    } else {
        Err(HubError::BadResponse(name))
    }
}

fn number_field(v: &Value, name: &'static str) -> Result<u64, HubError> {
    v.get(name)
        .and_then(Value::as_u64)
        .ok_or(HubError::BadResponse(name))
}
