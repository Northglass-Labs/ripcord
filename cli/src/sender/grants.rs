//! Grants (SPEC §7.6): an approval that covers a scope for a time. A grant is
//! the phone's signed approval of a card whose signed terms say so. The CLI
//! keeps the card and the answer, verifies both again each time it uses them,
//! and works the end out from the signed decision and its own clock.

use crate::card::{Card, CardField, Kind, card_hash};
use crate::encoding::{b64url_decode, b64url_encode, is_valid_id};
use crate::sender::ask::{LinkEvent, judge};
use crate::sender::hub::Settlement;
use crate::sender::keylock::{self, KeyLock};
use crate::sender::store::{Home, Link, StoreError, io_err};
use serde::{Deserialize, Serialize};
use std::fmt;
use std::fs;
use std::io;
use std::path::PathBuf;

/// How long a grant lasts when `--for` is left out: 1 hour.
pub const DEFAULT_GRANT_SECS: u64 = 3600;
/// The shortest grant: 1 minute.
pub const MIN_GRANT_SECS: u64 = 60;
/// The longest grant: 8 hours.
pub const MAX_GRANT_SECS: u64 = 28_800;
/// The longest scope.
const MAX_SCOPE_LEN: usize = 100;
/// The grants' directory, inside the state directory.
const DIR: &str = "grants";
/// The grant file's version.
const GRANT_VERSION: u32 = 1;
/// A grant file larger than this is damaged.
const MAX_GRANT_BYTES: u64 = 16 * 1024;
/// The label of the field that names the scope.
const ALLOWS: &str = "Allows";
/// The label of the field that names the duration.
const FOR: &str = "For";

/// Why a grant option was refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GrantError {
    /// The scope is outside the grammar.
    Scope,
    /// The duration is malformed or out of range.
    Duration,
}

impl fmt::Display for GrantError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GrantError::Scope => {
                f.write_str("a scope is 1 to 100 of the characters a-z 0-9 : . _ / -")
            }
            GrantError::Duration => {
                f.write_str("a duration is Nm or Nh, from 1 minute (1m) to 8 hours (8h)")
            }
        }
    }
}

impl std::error::Error for GrantError {}

/// Whether a scope matches `^[a-z0-9:._/-]{1,100}$`.
pub fn valid_scope(scope: &str) -> bool {
    (1..=MAX_SCOPE_LEN).contains(&scope.len())
        && scope
            .bytes()
            .all(|b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b':' | b'.' | b'_' | b'/' | b'-'))
}

/// Parses `Nm` or `Nh` into seconds, from 1 minute to 8 hours.
pub fn parse_duration(text: &str) -> Result<u64, GrantError> {
    let (digits, unit) = if let Some(d) = text.strip_suffix('m') {
        (d, 60)
    } else if let Some(d) = text.strip_suffix('h') {
        (d, 3600)
    } else {
        return Err(GrantError::Duration);
    };
    if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return Err(GrantError::Duration);
    }
    let secs = digits
        .parse::<u64>()
        .ok()
        .and_then(|n| n.checked_mul(unit))
        .ok_or(GrantError::Duration)?;
    if (MIN_GRANT_SECS..=MAX_GRANT_SECS).contains(&secs) {
        Ok(secs)
    } else {
        Err(GrantError::Duration)
    }
}

/// What `ask --grant SCOPE --for DURATION` asks for.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GrantSpec {
    /// The scope the approval would cover.
    pub scope: String,
    /// For how long, in seconds: a whole number of minutes, 1 minute to 8 hours.
    pub for_secs: u64,
}

impl GrantSpec {
    /// Whether the terms are ones a card can carry.
    pub fn is_valid(&self) -> bool {
        valid_scope(&self.scope)
            && (MIN_GRANT_SECS..=MAX_GRANT_SECS).contains(&self.for_secs)
            && self.for_secs.is_multiple_of(60)
    }

    /// The body line that leads the card: "Approving allows this for 1 hour."
    pub fn body_line(&self) -> String {
        let (n, unit) = if self.for_secs.is_multiple_of(3600) {
            (self.for_secs / 3600, "hour")
        } else {
            (self.for_secs / 60, "minute")
        };
        let plural = if n == 1 { "" } else { "s" };
        format!("Approving allows this for {n} {unit}{plural}.")
    }

    /// The two fields that lead the card: `Allows: SCOPE` and `For: 1 h`.
    pub fn fields(&self) -> [CardField; 2] {
        [
            CardField {
                k: ALLOWS.to_owned(),
                v: self.scope.clone(),
            },
            CardField {
                k: FOR.to_owned(),
                v: duration_text(self.for_secs),
            },
        ]
    }

    /// The grant a card's signed terms describe: its leading body line and
    /// fields, exactly as `body_line` and `fields` write them.
    pub fn of_card(card: &Card) -> Option<GrantSpec> {
        let [allows, duration, ..] = card.fields.as_slice() else {
            return None;
        };
        if allows.k != ALLOWS || duration.k != FOR {
            return None;
        }
        let for_secs = duration_of(&duration.v)?;
        let spec = GrantSpec {
            scope: allows.v.clone(),
            for_secs,
        };
        let line = spec.body_line();
        let body = card.body.as_deref()?;
        let leads = body == line
            || body
                .strip_prefix(line.as_str())
                .is_some_and(|rest| rest.starts_with('\n'));
        (leads && spec.is_valid()).then_some(spec)
    }
}

/// `N h` for a whole number of hours, else `N min`.
fn duration_text(secs: u64) -> String {
    if secs.is_multiple_of(3600) {
        format!("{} h", secs / 3600)
    } else {
        format!("{} min", secs / 60)
    }
}

/// The seconds a `For` field names, when `duration_text` would write it so.
fn duration_of(text: &str) -> Option<u64> {
    let secs = if let Some(n) = text.strip_suffix(" h") {
        n.parse::<u64>().ok()?.checked_mul(3600)?
    } else {
        text.strip_suffix(" min")?
            .parse::<u64>()
            .ok()?
            .checked_mul(60)?
    };
    (duration_text(secs) == text).then_some(secs)
}

/// A grant as it is kept: the card and the hub's answer exactly as received.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GrantRecord {
    /// The scope.
    pub scope: String,
    /// The request the grant was approved on.
    pub request_id: String,
    /// The inbox of the phone that approved it.
    pub inbox_id: String,
    /// The card's exact bytes.
    pub card: Vec<u8>,
    /// The phone's decision, as the hub delivered it.
    pub settlement: Vec<u8>,
    /// This computer's clock when the CLI first saw the approval, Unix seconds.
    pub picked_up_at: u64,
}

/// The grant file.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct GrantFile {
    v: u32,
    scope: String,
    request_id: String,
    inbox_id: String,
    card: String,
    settlement: String,
    picked_up_at: u64,
}

/// A grant that verified, and when it ends.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LiveGrant {
    /// The scope.
    pub scope: String,
    /// The request the grant was approved on.
    pub request_id: String,
    /// The phone that approved it.
    pub device: String,
    /// When it ends, Unix seconds.
    pub until: u64,
}

/// The grants in a state directory, one file per scope.
#[derive(Clone, Debug)]
pub struct GrantStore {
    home: Home,
    dir: PathBuf,
}

impl GrantStore {
    /// The store in this state directory. Creates nothing.
    pub fn at(home: &Home) -> GrantStore {
        GrantStore {
            home: home.clone(),
            dir: home.dir().join(DIR),
        }
    }

    fn path(&self, stem: &str, ext: &str) -> PathBuf {
        self.dir.join(format!("{stem}.{ext}"))
    }

    fn lock(&self, scope: &str) -> Result<(String, KeyLock), StoreError> {
        keylock::ensure_private_dir(&self.home, &self.dir)?;
        let stem = keylock::stem_of(scope);
        let lock = keylock::lock(&self.dir, &stem)?;
        Ok((stem, lock))
    }

    /// Keeps a grant, replacing any earlier one for its scope.
    pub fn record(&self, record: &GrantRecord) -> Result<(), StoreError> {
        let (stem, _lock) = self.lock(&record.scope)?;
        let path = self.path(&stem, "json");
        let mut text = serde_json::to_string(&GrantFile {
            v: GRANT_VERSION,
            scope: record.scope.clone(),
            request_id: record.request_id.clone(),
            inbox_id: record.inbox_id.clone(),
            card: b64url_encode(&record.card),
            settlement: b64url_encode(&record.settlement),
            picked_up_at: record.picked_up_at,
        })
        .map_err(|e| io_err(&path, io::Error::other(e)))?;
        text.push('\n');
        keylock::write_replacing(&path, &self.path(&stem, "tmp"), &text)
    }

    /// The grant kept under a stem; `None` when missing or damaged.
    fn read(&self, stem: &str) -> Option<GrantRecord> {
        let text = keylock::read_small(&self.path(stem, "json"), MAX_GRANT_BYTES)?;
        let file: GrantFile = serde_json::from_str(&text).ok()?;
        if file.v != GRANT_VERSION
            || keylock::stem_of(&file.scope) != stem
            || !is_valid_id(&file.request_id)
            || !is_valid_id(&file.inbox_id)
        {
            return None;
        }
        Some(GrantRecord {
            card: b64url_decode(&file.card).ok()?,
            settlement: b64url_decode(&file.settlement).ok()?,
            scope: file.scope,
            request_id: file.request_id,
            inbox_id: file.inbox_id,
            picked_up_at: file.picked_up_at,
        })
    }

    /// The live grant for a scope, verified again against the paired phones.
    pub fn live(&self, scope: &str, links: &[Link], now: u64) -> Option<LiveGrant> {
        if !valid_scope(scope) {
            return None;
        }
        let record = self.read(&keylock::stem_of(scope))?;
        if record.scope != scope {
            return None;
        }
        verify(&record, links).filter(|grant| now < grant.until)
    }

    /// The live grants, by scope.
    pub fn list(&self, now: u64) -> Vec<LiveGrant> {
        let links = self.home.load_links().unwrap_or_default();
        let mut live: Vec<LiveGrant> = keylock::stems(&self.dir, &["json"])
            .iter()
            .filter_map(|stem| self.read(stem))
            .filter_map(|record| verify(&record, &links))
            .filter(|grant| now < grant.until)
            .collect();
        live.sort_by(|a, b| a.scope.cmp(&b.scope));
        live
    }

    /// Ends the grant for a scope; whether there was one.
    pub fn revoke(&self, scope: &str) -> Result<bool, StoreError> {
        if !self.dir.exists() {
            return Ok(false);
        }
        let (stem, _lock) = self.lock(scope)?;
        let _ = fs::remove_file(self.path(&stem, "tmp"));
        match fs::remove_file(self.path(&stem, "json")) {
            Ok(()) => Ok(true),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
            Err(e) => Err(io_err(&self.path(&stem, "json"), e)),
        }
    }

    /// Ends every grant; how many there were.
    pub fn revoke_all(&self) -> Result<usize, StoreError> {
        let mut ended = 0;
        for stem in keylock::stems(&self.dir, &["json"]) {
            let _lock = keylock::lock(&self.dir, &stem)?;
            let _ = fs::remove_file(self.path(&stem, "tmp"));
            match fs::remove_file(self.path(&stem, "json")) {
                Ok(()) => ended += 1,
                Err(e) if e.kind() == io::ErrorKind::NotFound => {}
                Err(e) => return Err(io_err(&self.path(&stem, "json"), e)),
            }
        }
        Ok(ended)
    }
}

/// Verifies a kept grant again, exactly as a live answer (SPEC §7.4), and
/// works out its end: the earlier of the signed `decided_at` and the pickup,
/// plus the signed `For` duration.
fn verify(record: &GrantRecord, links: &[Link]) -> Option<LiveGrant> {
    let link = links.iter().find(|l| l.inbox_id == record.inbox_id)?;
    let keys = link.device_keys().ok()?;
    let card = Card::from_bytes(&record.card).ok()?;
    if card.kind != Kind::Approval || card.request_id != record.request_id {
        return None;
    }
    let terms = GrantSpec::of_card(&card)?;
    if terms.scope != record.scope {
        return None;
    }
    let decision = serde_json::from_slice(&record.settlement).ok()?;
    let event = judge(
        &Settlement::Decided(decision),
        &keys,
        &link.inbox_id,
        &link.sender_id,
        &card,
        &card_hash(&record.card),
    );
    match event {
        LinkEvent::Valid(v) if v.approved => Some(LiveGrant {
            scope: record.scope.clone(),
            request_id: record.request_id.clone(),
            device: link.device_name.clone(),
            until: v
                .decided_at
                .min(record.picked_up_at)
                .saturating_add(terms.for_secs),
        }),
        _ => None,
    }
}
