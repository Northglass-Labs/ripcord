//! The outcome of a request: judging a phone's answer, collecting answers from
//! several phones, exit codes and the `--json` report (SPEC §7.4–7.6).

use crate::card::{ACTION_DENY, Card, card_hash, new_request_id};
use crate::decision::{Decision, VerifiedDecision, verify_decision};
use crate::encoding::b64url_encode;
use crate::envelope::seal_card;
use crate::keys::{DevicePublicKeys, SigningKey};
use crate::sender::cards::{AskSpec, NoticeSpec, approval_card, notice_card};
use crate::sender::grants::{GrantRecord, GrantSpec, GrantStore};
use crate::sender::hub::{CancelReason, HubClient, HubError, PushStatus, Settlement, Submission};
use crate::sender::requests::{RecordLock, RecordState, RequestRecord, RequestStore};
use crate::sender::store::{Home, Link, StoreError};
use crate::sender::wait::{WaitEnd, wait_for_settlement};
use serde::Serialize;
use serde_json::Value;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// How long past a request's expiry the CLI keeps waiting for the hub's word.
pub const EXPIRY_GRACE_SECS: u64 = 5;

/// Why a question could not be asked at all.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum UnavailableReason {
    /// No phone is paired.
    NotPaired,
    /// Local state or configuration is unusable.
    BadConfig,
    /// The card input is invalid.
    InvalidCard,
    /// No hub could take the request.
    HubUnavailable,
}

impl UnavailableReason {
    /// The `--json` error value.
    pub fn as_str(&self) -> &'static str {
        match self {
            UnavailableReason::NotPaired => "not_paired",
            UnavailableReason::BadConfig => "bad_config",
            UnavailableReason::InvalidCard => "invalid_card",
            UnavailableReason::HubUnavailable => "hub_unavailable",
        }
    }
}

/// How an `ask` ended.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum AskOutcome {
    /// A verified `approve`.
    Approved {
        /// The phone that approved.
        device: String,
    },
    /// A verified answer other than `approve`.
    Denied {
        /// The action chosen.
        action_id: String,
        /// The phone that answered.
        device: String,
    },
    /// No answer in time.
    TimedOut,
    /// No answer when `--wait` ended; the card is still open (SPEC §7.6).
    Pending,
    /// Only invalid answers arrived.
    Invalid {
        /// The phone whose answer came first.
        device: String,
        /// Why it was refused.
        reason: String,
    },
    /// The question could not be asked.
    Unavailable {
        /// The category.
        reason: UnavailableReason,
        /// A human-readable message (stderr, not `--json`).
        message: String,
    },
}

/// The `--json` `grant` value: the scope an approval covers and when it ends.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct GrantReport {
    /// The scope, exactly as asked for.
    pub scope: String,
    /// When the grant ends, in Unix seconds.
    pub until: u64,
}

/// The `--json` report; fields serialize in this order.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct AskReport {
    /// `approved`, `denied`, `timeout`, `unavailable`, `invalid` or `pending`.
    pub decision: &'static str,
    /// The action chosen, when there is one.
    pub action_id: Option<String>,
    /// The answering phone, when there is one.
    pub device: Option<String>,
    /// Milliseconds spent waiting.
    pub waited_ms: u64,
    /// The request ID, once one exists.
    pub request_id: Option<String>,
    /// `invalid_answer` or an unavailable reason; else null.
    pub error: Option<&'static str>,
    /// The grant an approval came under; else null.
    pub grant: Option<GrantReport>,
}

impl AskOutcome {
    /// The process exit code (SPEC §7.6).
    pub fn exit_code(&self) -> u8 {
        match self {
            AskOutcome::Approved { .. } => 0,
            AskOutcome::Denied { .. } => 1,
            AskOutcome::TimedOut => 2,
            AskOutcome::Unavailable { .. } => 3,
            AskOutcome::Invalid { .. } => 4,
            AskOutcome::Pending => 5,
        }
    }

    /// The `--json` report for this outcome.
    pub fn report(&self, waited_ms: u64, request_id: Option<&str>) -> AskReport {
        let (decision, action_id, device, error) = match self {
            AskOutcome::Approved { device } => (
                "approved",
                Some("approve".to_string()),
                Some(device.clone()),
                None,
            ),
            AskOutcome::Denied { action_id, device } => (
                "denied",
                Some(action_id.clone()),
                Some(device.clone()),
                None,
            ),
            AskOutcome::TimedOut => ("timeout", None, None, None),
            AskOutcome::Pending => ("pending", None, None, None),
            AskOutcome::Invalid { device, .. } => (
                "invalid",
                None,
                Some(device.clone()),
                Some("invalid_answer"),
            ),
            AskOutcome::Unavailable { reason, .. } => {
                ("unavailable", None, None, Some(reason.as_str()))
            }
        };
        AskReport {
            decision,
            action_id,
            device,
            waited_ms,
            request_id: request_id.map(str::to_string),
            error,
            grant: None,
        }
    }
}

/// What one phone's link produced.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LinkEvent {
    /// A decision that verified.
    Valid(VerifiedDecision),
    /// A decision that did not verify, with the reason.
    Invalid(String),
    /// The link ended without a decision.
    NoAnswer,
}

/// Judges a settlement. Only a decision that verifies is `Valid`.
pub fn judge(
    settlement: &Settlement,
    device: &DevicePublicKeys,
    inbox_id: &str,
    sender_id: &str,
    card: &Card,
    card_hash: &[u8; 32],
) -> LinkEvent {
    let Settlement::Decided(value) = settlement else {
        return LinkEvent::NoAnswer;
    };
    let Ok(decision) = serde_json::from_value::<Decision>(value.clone()) else {
        return LinkEvent::Invalid("malformed decision".to_string());
    };
    match verify_decision(device, inbox_id, sender_id, card, card_hash, &decision) {
        Ok(v) => LinkEvent::Valid(v),
        Err(e) => LinkEvent::Invalid(e.to_string()),
    }
}

/// Collects answers from several phones and decides the outcome.
#[derive(Debug)]
pub struct Collector {
    devices: Vec<String>,
    done: Vec<bool>,
    first_invalid: Option<(usize, String)>,
}

impl Collector {
    /// A collector for phones in link order.
    pub fn new(devices: Vec<String>) -> Collector {
        let done = vec![false; devices.len()];
        Collector {
            devices,
            done,
            first_invalid: None,
        }
    }

    /// Feeds one link's event; returns the outcome once it is settled.
    pub fn on_event(&mut self, link: usize, event: LinkEvent) -> Option<AskOutcome> {
        if self.done.get(link).copied().unwrap_or(true) {
            return None;
        }
        match event {
            LinkEvent::Valid(v) => {
                self.done[link] = true;
                let device = self.devices[link].clone();
                Some(if v.approved {
                    AskOutcome::Approved { device }
                } else {
                    AskOutcome::Denied {
                        action_id: v.action_id,
                        device,
                    }
                })
            }
            LinkEvent::Invalid(reason) => {
                self.done[link] = true;
                if self.first_invalid.is_none() {
                    self.first_invalid = Some((link, reason));
                }
                self.all_done()
            }
            LinkEvent::NoAnswer => {
                self.done[link] = true;
                self.all_done()
            }
        }
    }

    fn all_done(&self) -> Option<AskOutcome> {
        self.done.iter().all(|d| *d).then(|| self.on_deadline())
    }

    /// The outcome when time runs out: the first invalid answer, else a timeout.
    pub fn on_deadline(&self) -> AskOutcome {
        match &self.first_invalid {
            Some((link, reason)) => AskOutcome::Invalid {
                device: self.devices[*link].clone(),
                reason: reason.clone(),
            },
            None => AskOutcome::TimedOut,
        }
    }

    /// The links not yet done, in order.
    pub fn open_links(&self) -> Vec<usize> {
        (0..self.done.len()).filter(|i| !self.done[*i]).collect()
    }
}

/// What `ask` returns.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AskResult {
    /// How the request ended.
    pub outcome: AskOutcome,
    /// The request ID, once a phone's hub accepted the request.
    pub request_id: Option<String>,
    /// Milliseconds spent waiting for an answer.
    pub waited_ms: u64,
    /// The grant an approval came under, when it did.
    pub grant: Option<GrantReport>,
}

impl AskResult {
    /// The `--json` report (SPEC §7.6).
    pub fn report(&self) -> AskReport {
        AskReport {
            grant: self.grant.clone(),
            ..self
                .outcome
                .report(self.waited_ms, self.request_id.as_deref())
        }
    }
}

/// What `notify` returns on success.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NotifyResult {
    /// The request ID.
    pub request_id: String,
    /// The phones whose hubs accepted the card, in link order.
    pub delivered: Vec<String>,
}

fn unavailable(reason: UnavailableReason, message: impl Into<String>) -> AskOutcome {
    AskOutcome::Unavailable {
        reason,
        message: message.into(),
    }
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// A link whose hub accepted the card.
struct Accepted {
    link: Link,
    client: HubClient,
    keys: DevicePublicKeys,
    card_hash: [u8; 32],
}

/// Steps 2 to 4: seals the card for every link and hands it to its hub.
fn deliver(
    home: &Home,
    card: &Card,
    say: &mut dyn FnMut(String),
) -> Result<Vec<Accepted>, AskOutcome> {
    let links = home
        .load_links()
        .map_err(|e| unavailable(UnavailableReason::BadConfig, e.to_string()))?;
    if links.is_empty() {
        return Err(unavailable(
            UnavailableReason::NotPaired,
            "no paired phones: run ripcord setup",
        ));
    }
    let key: SigningKey = home
        .load_key()
        .map_err(|e| unavailable(UnavailableReason::BadConfig, e.to_string()))?
        .ok_or_else(|| {
            unavailable(
                UnavailableReason::BadConfig,
                "the sender key is missing: run ripcord setup",
            )
        })?;
    let mut accepted = Vec::new();
    for link in links {
        let device = link.device_name.clone();
        let attempt = (|| -> Result<(HubClient, DevicePublicKeys, [u8; 32], PushStatus), Skip> {
            let other = |e: &dyn std::fmt::Display| Skip::Other(e.to_string());
            let client = HubClient::new(&link.hub).map_err(|e| other(&e))?;
            let keys = link.device_keys().map_err(|e| other(&e))?;
            let sealed = seal_card(&key, &keys.kem, &link.inbox_id, &link.sender_id, card)
                .map_err(|e| other(&e))?;
            let submission = Submission {
                request_id: card.request_id.clone(),
                sender_id: link.sender_id.clone(),
                kind: card.kind,
                expires_at: card.expires_at,
                enc: b64url_encode(&sealed.envelope.enc),
                ct: b64url_encode(&sealed.envelope.ct),
            };
            match client.submit(&link.inbox_id, &link.sender_token, &submission) {
                Ok(receipt) => Ok((client, keys, sealed.card_hash, receipt.push)),
                Err(e) if e.is_gone() => Err(Skip::Gone),
                Err(e) => Err(Skip::Hub(e)),
            }
        })();
        match attempt {
            Ok((client, keys, card_hash, push)) => {
                if let PushStatus::Failed(code) = push {
                    say(format!(
                        "{device}: the push failed ({code}); the request will show when the app is opened."
                    ));
                }
                accepted.push(Accepted {
                    link,
                    client,
                    keys,
                    card_hash,
                });
            }
            Err(Skip::Gone) => say(format!(
                "{device}: this phone no longer accepts requests from this computer; pair again."
            )),
            Err(Skip::Hub(e)) => {
                let hint = match &e {
                    HubError::Status { code, .. } if code == "invalid_expiry" => {
                        " Check the clock with ripcord doctor."
                    }
                    _ => "",
                };
                say(format!("{device}: could not ask ({e}).{hint}"));
            }
            Err(Skip::Other(e)) => say(format!("{device}: could not ask ({e}).")),
        }
    }
    if accepted.is_empty() {
        return Err(unavailable(
            UnavailableReason::HubUnavailable,
            "no phone could be asked",
        ));
    }
    Ok(accepted)
}

/// Why a link was skipped.
enum Skip {
    /// The hub no longer knows this sender.
    Gone,
    /// The hub refused or could not be reached.
    Hub(HubError),
    /// Something local, such as a damaged key.
    Other(String),
}

/// A card handed to the hubs that took it.
struct Sent {
    card: Card,
    /// The card's exact bytes, as sealed.
    bytes: Vec<u8>,
    accepted: Vec<Accepted>,
}

/// Steps 1 to 4 for an approval: builds the card and hands it to every hub.
fn send(home: &Home, spec: &AskSpec, say: &mut dyn FnMut(String)) -> Result<Sent, AskOutcome> {
    let request_id = new_request_id();
    let card = approval_card(spec, &request_id, now_unix())
        .map_err(|e| unavailable(UnavailableReason::InvalidCard, e.to_string()))?;
    let bytes = card
        .to_bytes()
        .map_err(|e| unavailable(UnavailableReason::InvalidCard, e.to_string()))?;
    let accepted = deliver(home, &card, say)?;
    Ok(Sent {
        card,
        bytes,
        accepted,
    })
}

/// The verified answer that settled a request.
struct Answer {
    /// The link it came on.
    link: usize,
    /// The decision as the hub delivered it.
    decision: Value,
    /// This computer's clock when the answer arrived, Unix seconds.
    seen_at: u64,
}

/// How waiting on a card's links ended.
struct Collected {
    outcome: AskOutcome,
    /// Whether a link was still waiting when the deadline came.
    still_open: bool,
    /// The links that had not ended, in order.
    open_links: Vec<usize>,
    /// The answer behind an approval or a deny.
    answer: Option<Answer>,
}

/// Waits on every link for the first valid answer, until every link ended or
/// until the deadline. A link still waiting at the deadline is left to end on
/// its own: its wait ends at the same deadline.
fn collect(
    links: &[Accepted],
    card: &Card,
    deadline: Instant,
    say: &mut dyn FnMut(String),
) -> Collected {
    let (tx, rx) = mpsc::channel::<(usize, WaitEnd)>();
    for (i, a) in links.iter().enumerate() {
        let tx = tx.clone();
        let client = a.client.clone();
        let inbox = a.link.inbox_id.clone();
        let token = a.link.sender_token.clone();
        let rid = card.request_id.clone();
        thread::spawn(move || {
            let end = wait_for_settlement(&client, &inbox, &token, &rid, deadline);
            let _ = tx.send((i, end));
        });
    }
    drop(tx);
    let mut collector = Collector::new(links.iter().map(|a| a.link.device_name.clone()).collect());
    let mut still_open = false;
    let mut answer = None;
    let outcome = loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match rx.recv_timeout(remaining) {
            Ok((i, end)) => {
                let a = &links[i];
                let event = match end {
                    WaitEnd::Deadline => {
                        still_open = true;
                        LinkEvent::NoAnswer
                    }
                    WaitEnd::Settled(s) => {
                        let event = judge(
                            &s,
                            &a.keys,
                            &a.link.inbox_id,
                            &a.link.sender_id,
                            card,
                            &a.card_hash,
                        );
                        // The first valid answer settles the request.
                        if let (LinkEvent::Valid(_), Settlement::Decided(decision)) = (&event, s) {
                            answer = Some(Answer {
                                link: i,
                                decision,
                                seen_at: now_unix(),
                            });
                        }
                        event
                    }
                };
                if let LinkEvent::Invalid(reason) = &event {
                    say(format!(
                        "WARNING: {} sent an answer that failed verification ({reason}). It was ignored.",
                        a.link.device_name
                    ));
                }
                if let Some(outcome) = collector.on_event(i, event) {
                    break outcome;
                }
            }
            Err(_) => {
                still_open = true;
                break collector.on_deadline();
            }
        }
    };
    Collected {
        outcome,
        still_open,
        open_links: collector.open_links(),
        answer,
    }
}

/// Whether the outcome is a phone's verified answer.
fn answered(outcome: &AskOutcome) -> bool {
    matches!(
        outcome,
        AskOutcome::Approved { .. } | AskOutcome::Denied { .. }
    )
}

/// Withdraws the card from these links.
fn cancel(links: &[Accepted], which: &[usize], request_id: &str, reason: CancelReason) {
    thread::scope(|scope| {
        for &i in which {
            let a = &links[i];
            scope.spawn(move || {
                let _ = a
                    .client
                    .cancel(&a.link.inbox_id, &a.link.sender_token, request_id, reason);
            });
        }
    });
}

fn elapsed_ms(start: Instant) -> u64 {
    u64::try_from(start.elapsed().as_millis()).unwrap_or(u64::MAX)
}

/// How waiting on a card just sent ended.
struct Waited {
    result: AskResult,
    /// The links still open.
    open_links: Vec<usize>,
    answer: Option<Answer>,
}

/// Waits for an answer to a card just sent: until the wait ends, or until the
/// card expires.
fn wait_on(sent: &Sent, spec: &AskSpec, say: &mut dyn FnMut(String)) -> Waited {
    let names: Vec<String> = sent
        .accepted
        .iter()
        .map(|a| a.link.device_name.clone())
        .collect();
    // A wait shorter than the timeout ends this call early; nothing withdraws the card.
    let cut_short = spec.wait_secs.filter(|w| *w < spec.timeout_secs);
    say(match cut_short {
        Some(wait) => format!(
            "Waiting for {} (up to {wait} s; the request stays open for {} s).",
            names.join(", "),
            spec.timeout_secs
        ),
        None => format!(
            "Waiting for {} (up to {} s).",
            names.join(", "),
            spec.timeout_secs
        ),
    });
    let start = Instant::now();
    let deadline = match cut_short {
        Some(wait) => start + Duration::from_secs(wait),
        None => start + Duration::from_secs(spec.timeout_secs.saturating_add(EXPIRY_GRACE_SECS)),
    };
    let collected = collect(&sent.accepted, &sent.card, deadline, say);
    let outcome = match collected.outcome {
        AskOutcome::TimedOut if cut_short.is_some() && collected.still_open => AskOutcome::Pending,
        other => other,
    };
    Waited {
        result: AskResult {
            outcome,
            request_id: Some(sent.card.request_id.clone()),
            waited_ms: elapsed_ms(start),
            grant: None,
        },
        open_links: collected.open_links,
        answer: collected.answer,
    }
}

/// A live grant for the scope answers at once, without a card (SPEC §7.6).
fn granted(home: &Home, grant: &GrantSpec, say: &mut dyn FnMut(String)) -> Option<AskResult> {
    let links = home.load_links().ok()?;
    let live = GrantStore::at(home).live(&grant.scope, &links, now_unix())?;
    say(format!(
        "A live grant for {} covers this ask, so no card was sent.",
        live.scope
    ));
    Some(AskResult {
        outcome: AskOutcome::Approved {
            device: live.device,
        },
        request_id: Some(live.request_id),
        waited_ms: 0,
        grant: Some(GrantReport {
            scope: live.scope,
            until: live.until,
        }),
    })
}

/// Keeps the grant an approval was given under, when this call asked for one
/// and the approved card carries exactly its terms (SPEC §7.6).
fn keep_grant(
    home: &Home,
    spec: &AskSpec,
    link: &Link,
    card_bytes: &[u8],
    answer: &Answer,
    say: &mut dyn FnMut(String),
) -> Option<GrantReport> {
    let grant = spec.grant.as_ref()?;
    let card = Card::from_bytes(card_bytes).ok()?;
    if GrantSpec::of_card(&card).as_ref() != Some(grant) {
        return None;
    }
    let store = GrantStore::at(home);
    let kept = serde_json::to_vec(&answer.decision)
        .map_err(|e| e.to_string())
        .and_then(|settlement| {
            store
                .record(&GrantRecord {
                    scope: grant.scope.clone(),
                    request_id: card.request_id.clone(),
                    inbox_id: link.inbox_id.clone(),
                    card: card_bytes.to_vec(),
                    settlement,
                    picked_up_at: answer.seen_at,
                })
                .map_err(|e| e.to_string())
        });
    if let Err(e) = kept {
        say(format!(
            "The approval stands, but the grant could not be kept: {e}"
        ));
        return None;
    }
    let paired = home.load_links().unwrap_or_default();
    let live = store.live(&grant.scope, &paired, now_unix())?;
    Some(GrantReport {
        scope: live.scope,
        until: live.until,
    })
}

/// Asks every paired phone and waits for the first valid answer (SPEC §6.1),
/// or, with a `wait_secs` shorter than the timeout, until the wait ends: then
/// the outcome is `Pending` and the card stays open (SPEC §7.6). With a `key`,
/// a request still open for the key is re-attached to instead of sent again.
pub fn ask(home: &Home, spec: &AskSpec, say: &mut dyn FnMut(String)) -> AskResult {
    if let Some(result) = spec.grant.as_ref().and_then(|g| granted(home, g, say)) {
        return result;
    }
    if let Some(key) = spec.key.as_deref() {
        return ask_keyed(home, spec, key, say);
    }
    let sent = match send(home, spec, say) {
        Ok(sent) => sent,
        Err(outcome) => return failed(outcome),
    };
    let mut waited = wait_on(&sent, spec, say);
    if answered(&waited.result.outcome) {
        cancel(
            &sent.accepted,
            &waited.open_links,
            &sent.card.request_id,
            CancelReason::AnsweredElsewhere,
        );
    }
    if let (AskOutcome::Approved { .. }, Some(answer)) = (&waited.result.outcome, &waited.answer) {
        let link = &sent.accepted[answer.link].link;
        waited.result.grant = keep_grant(home, spec, link, &sent.bytes, answer, say);
    }
    waited.result
}

fn failed(outcome: AskOutcome) -> AskResult {
    AskResult {
        outcome,
        request_id: None,
        waited_ms: 0,
        grant: None,
    }
}

/// How many times a keyed ask may find its record changed under it.
const KEYED_ROUNDS: usize = 3;
/// How long a call re-attaching to an open request looks for an answer.
const REATTACH_WAIT: Duration = Duration::from_secs(3);

/// How one round of a keyed ask ended.
enum Round {
    /// The call is over.
    Done(AskResult),
    /// The open request ended unanswered: the next round sends a new card.
    Ended,
    /// Another call changed the record first: the next round acts on it.
    Changed,
}

/// An ask with a key (SPEC §7.6). The key's record says what to do: a deny
/// stands; an open request is re-attached to; anything else gets a new card,
/// sent while holding the key's lock so that concurrent calls send one.
fn ask_keyed(home: &Home, spec: &AskSpec, key: &str, say: &mut dyn FnMut(String)) -> AskResult {
    let store = RequestStore::at(home);
    store.forget_ended(now_unix());
    let mut ended: Option<String> = None;
    for _ in 0..KEYED_ROUNDS {
        let lock = match store.lock(key) {
            Ok(lock) => lock,
            Err(e) => return failed(unavailable(UnavailableReason::BadConfig, e.to_string())),
        };
        let round = match lock.read() {
            Some(record) if record.state == RecordState::Denied => {
                say("A phone denied the request with this key; the deny stands.".to_string());
                Round::Done(AskResult {
                    outcome: AskOutcome::Denied {
                        action_id: ACTION_DENY.to_string(),
                        device: record.device.unwrap_or_default(),
                    },
                    request_id: Some(record.request_id),
                    waited_ms: 0,
                    grant: None,
                })
            }
            Some(record)
                if record.state == RecordState::Open
                    && now_unix() <= record.expires_at
                    && ended.as_deref() != Some(record.request_id.as_str())
                    && same_card(&record, spec) =>
            {
                drop(lock);
                let round = reattach(home, &store, key, &record, spec, say);
                if matches!(round, Round::Ended) {
                    ended = Some(record.request_id);
                }
                round
            }
            _ => send_keyed(home, spec, &store, key, lock, say),
        };
        match round {
            Round::Done(result) => return result,
            Round::Ended | Round::Changed => {}
        }
    }
    failed(unavailable(
        UnavailableReason::BadConfig,
        "the request with this key kept changing; try again",
    ))
}

/// Whether this call would send the key's stored card, the reason aside (SPEC
/// §7.6): its card rebuilt with the stored reason, ID and time must be the
/// stored card. The stored card is the one the phone's answer is verified
/// against, so a changed record can't make another card match.
fn same_card(record: &RequestRecord, spec: &AskSpec) -> bool {
    let Ok(stored) = Card::from_bytes(&record.card) else {
        return false;
    };
    let spec = AskSpec {
        reason: record.reason.clone(),
        ..spec.clone()
    };
    approval_card(&spec, &stored.request_id, stored.created_at).is_ok_and(|card| {
        Card {
            expires_at: stored.expires_at,
            ..card
        } == stored
    })
}

/// Records a verified answer to the key's request, unless another call changed
/// the record first: only the call that moves it from open reports the answer.
fn record_answer(
    store: &RequestStore,
    key: &str,
    request_id: &str,
    outcome: &AskOutcome,
) -> Result<bool, StoreError> {
    let (state, device) = match outcome {
        AskOutcome::Approved { device } => (RecordState::Used, device),
        AskOutcome::Denied { device, .. } => (RecordState::Denied, device),
        _ => return Ok(false),
    };
    let lock = store.lock(key)?;
    match lock.read() {
        Some(record) if record.state == RecordState::Open && record.request_id == request_id => {
            lock.write(&RequestRecord {
                state,
                device: Some(device.clone()),
                ..record
            })?;
            Ok(true)
        }
        _ => Ok(false),
    }
}

/// Sends a new card for the key, holding its lock until the card is recorded,
/// then waits as an ask without a key does.
fn send_keyed(
    home: &Home,
    spec: &AskSpec,
    store: &RequestStore,
    key: &str,
    lock: RecordLock,
    say: &mut dyn FnMut(String),
) -> Round {
    let sent = match send(home, spec, say) {
        Ok(sent) => sent,
        Err(outcome) => return Round::Done(failed(outcome)),
    };
    let request_id = sent.card.request_id.clone();
    let written = lock.write(&RequestRecord {
        request_id: request_id.clone(),
        card: sent.bytes.clone(),
        inbox_ids: sent
            .accepted
            .iter()
            .map(|a| a.link.inbox_id.clone())
            .collect(),
        expires_at: sent.card.expires_at,
        state: RecordState::Open,
        device: None,
        reason: spec.reason.clone(),
    });
    drop(lock);
    if let Err(e) = written {
        // Unrecorded, a later call could not find it: take the card back.
        let all: Vec<usize> = (0..sent.accepted.len()).collect();
        cancel(&sent.accepted, &all, &request_id, CancelReason::Withdrawn);
        return Round::Done(failed(unavailable(
            UnavailableReason::BadConfig,
            e.to_string(),
        )));
    }
    let Waited {
        mut result,
        open_links,
        answer,
    } = wait_on(&sent, spec, say);
    if !answered(&result.outcome) {
        return Round::Done(result);
    }
    match record_answer(store, key, &request_id, &result.outcome) {
        Ok(true) => {
            cancel(
                &sent.accepted,
                &open_links,
                &request_id,
                CancelReason::AnsweredElsewhere,
            );
            if let (AskOutcome::Approved { .. }, Some(answer)) = (&result.outcome, &answer) {
                let link = &sent.accepted[answer.link].link;
                result.grant = keep_grant(home, spec, link, &sent.bytes, answer, say);
            }
            Round::Done(result)
        }
        Ok(false) => Round::Changed,
        Err(e) => Round::Done(AskResult {
            outcome: unavailable(UnavailableReason::BadConfig, e.to_string()),
            ..result
        }),
    }
}

/// The phones a stored request went to that are still paired.
fn watched_phones(home: &Home, record: &RequestRecord) -> Result<Vec<Accepted>, StoreError> {
    let links = home.load_links()?;
    let hash = card_hash(&record.card);
    Ok(record
        .inbox_ids
        .iter()
        .filter_map(|inbox| links.iter().find(|l| l.inbox_id == *inbox))
        .filter_map(|link| {
            Some(Accepted {
                client: HubClient::new(&link.hub).ok()?,
                keys: link.device_keys().ok()?,
                link: link.clone(),
                card_hash: hash,
            })
        })
        .collect())
}

/// The phones' names, for a line to the person.
fn names_of(phones: &[Accepted]) -> String {
    let names: Vec<&str> = phones.iter().map(|a| a.link.device_name.as_str()).collect();
    names.join(", ")
}

/// Looks for an answer to the key's open request, for at most 3 seconds, and
/// verifies it against the stored card exactly as a live answer (SPEC §7.6).
fn reattach(
    home: &Home,
    store: &RequestStore,
    key: &str,
    record: &RequestRecord,
    spec: &AskSpec,
    say: &mut dyn FnMut(String),
) -> Round {
    let Ok(card) = Card::from_bytes(&record.card) else {
        return Round::Ended;
    };
    let watched = match watched_phones(home, record) {
        Ok(watched) => watched,
        Err(e) => {
            return Round::Done(failed(unavailable(
                UnavailableReason::BadConfig,
                e.to_string(),
            )));
        }
    };
    if watched.is_empty() {
        return Round::Ended;
    }
    say(format!(
        "Looking for an answer from {} to the open request (it stays open for {} s more).",
        names_of(&watched),
        record.expires_at.saturating_sub(now_unix())
    ));
    let start = Instant::now();
    let wait = Duration::from_secs(spec.wait_secs.unwrap_or(spec.timeout_secs));
    let collected = collect(&watched, &card, start + REATTACH_WAIT.min(wait), say);
    let result = |outcome| AskResult {
        outcome,
        request_id: Some(record.request_id.clone()),
        waited_ms: elapsed_ms(start),
        grant: None,
    };
    match collected.outcome {
        AskOutcome::TimedOut if collected.still_open => Round::Done(result(AskOutcome::Pending)),
        AskOutcome::TimedOut => Round::Ended,
        outcome if answered(&outcome) => {
            match record_answer(store, key, &record.request_id, &outcome) {
                Ok(true) => {
                    cancel(
                        &watched,
                        &collected.open_links,
                        &record.request_id,
                        CancelReason::AnsweredElsewhere,
                    );
                    let mut done = result(outcome);
                    if let (AskOutcome::Approved { .. }, Some(answer)) =
                        (&done.outcome, &collected.answer)
                    {
                        let link = &watched[answer.link].link;
                        done.grant = keep_grant(home, spec, link, &record.card, answer, say);
                    }
                    Round::Done(done)
                }
                Ok(false) => Round::Changed,
                Err(e) => Round::Done(result(unavailable(
                    UnavailableReason::BadConfig,
                    e.to_string(),
                ))),
            }
        }
        other => Round::Done(result(other)),
    }
}

/// Waits until the request that an `ask` with this key left open is answered or
/// ends (SPEC §7.6). It only tells: it sends nothing and changes nothing, so an
/// approval is still there for the key's next ask, the one call that counts it.
pub fn wait_for_answer(home: &Home, key: &str, say: &mut dyn FnMut(String)) -> AskOutcome {
    let nothing_open = || {
        unavailable(
            UnavailableReason::BadConfig,
            "No request with this key is open.",
        )
    };
    let Some(record) = RequestStore::at(home).peek(key) else {
        return nothing_open();
    };
    match record.state {
        RecordState::Open => {}
        RecordState::Denied => {
            return AskOutcome::Denied {
                action_id: ACTION_DENY.to_string(),
                device: record.device.unwrap_or_default(),
            };
        }
        RecordState::Used => return nothing_open(),
    }
    // After the expiry no ask picks up an answer any more, so none is news.
    let Some(left) = record.expires_at.checked_sub(now_unix()) else {
        return AskOutcome::TimedOut;
    };
    let watched = match watched_phones(home, &record) {
        Ok(watched) => watched,
        Err(e) => return unavailable(UnavailableReason::BadConfig, e.to_string()),
    };
    let Ok(card) = Card::from_bytes(&record.card) else {
        return nothing_open();
    };
    if watched.is_empty() {
        return nothing_open();
    }
    say(format!(
        "Waiting for {} to answer the open request (it stays open for {left} s more).",
        names_of(&watched)
    ));
    let deadline = Instant::now() + Duration::from_secs(left.saturating_add(EXPIRY_GRACE_SECS));
    collect(&watched, &card, deadline, say).outcome
}

/// Sends a notice to every paired phone and waits for nothing. Succeeds when
/// at least one hub accepted it; the error is always `Unavailable`.
pub fn notify(
    home: &Home,
    spec: &NoticeSpec,
    say: &mut dyn FnMut(String),
) -> Result<NotifyResult, AskOutcome> {
    let request_id = new_request_id();
    let card = notice_card(spec, &request_id, now_unix())
        .map_err(|e| unavailable(UnavailableReason::InvalidCard, e.to_string()))?;
    let accepted = deliver(home, &card, say)?;
    Ok(NotifyResult {
        request_id,
        delivered: accepted.into_iter().map(|a| a.link.device_name).collect(),
    })
}
