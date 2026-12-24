//! What `ask --key` keeps about each keyed request (SPEC §7.6): one record per
//! key, holding the card exactly as it was sent, so a later call can re-attach
//! to the request and verify a late answer against it. A record is never an
//! approval by itself: an approval comes only from the hub's signed answer.
//! Each key has a lock beside its record (see `keylock`).

use crate::card::Card;
use crate::encoding::{b64url_decode, b64url_encode, is_valid_id};
use crate::sender::keylock::{self, KeyLock};
use crate::sender::store::{Home, StoreError, io_err};
use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

/// The records' directory, inside the state directory.
const DIR: &str = "requests";
/// A record is forgotten this long after its card expired.
pub const FORGET_AFTER_SECS: u64 = 86_400;
/// A damaged record is removed once its file is this old: no card lives longer
/// than 7 days, so its request ended more than a day before.
const DAMAGED_AFTER_SECS: u64 = 8 * 86_400;
/// A record file larger than this is damaged.
const MAX_RECORD_BYTES: u64 = 16 * 1024;
/// The record file's version.
const RECORD_VERSION: u32 = 1;

/// What became of a keyed request.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RecordState {
    /// Sent and not yet answered, as far as any call has seen.
    Open,
    /// A phone denied it: the deny stands until the record is forgotten.
    Denied,
    /// A call reported its approval: the next ask with the key sends a new card.
    Used,
}

/// One keyed request.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RequestRecord {
    /// The request ID.
    pub request_id: String,
    /// The card's exact bytes, as sealed for every phone.
    pub card: Vec<u8>,
    /// The inboxes whose hubs took the card.
    pub inbox_ids: Vec<String>,
    /// The card's expiry, Unix seconds.
    pub expires_at: u64,
    /// What became of it.
    pub state: RecordState,
    /// The phone that answered, once one did.
    pub device: Option<String>,
    /// The reason (`--reason`) the card carries, so a later call can rebuild
    /// the card and see whether it would send the same one.
    pub reason: Option<String>,
}

/// The record as it is written: the card in base64url.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct RecordFile {
    v: u32,
    request_id: String,
    card: String,
    inbox_ids: Vec<String>,
    expires_at: u64,
    state: RecordState,
    #[serde(default)]
    device: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    reason: Option<String>,
}

impl RecordFile {
    /// The record, when it is sound: its card parses and is the card its fields name.
    fn into_record(self) -> Option<RequestRecord> {
        if self.v != RECORD_VERSION
            || !is_valid_id(&self.request_id)
            || self.inbox_ids.is_empty()
            || !self.inbox_ids.iter().all(|id| is_valid_id(id))
            || (self.state == RecordState::Denied && self.device.is_none())
        {
            return None;
        }
        let card = b64url_decode(&self.card).ok()?;
        let parsed = Card::from_bytes(&card).ok()?;
        if parsed.request_id != self.request_id || parsed.expires_at != self.expires_at {
            return None;
        }
        Some(RequestRecord {
            request_id: self.request_id,
            card,
            inbox_ids: self.inbox_ids,
            expires_at: self.expires_at,
            state: self.state,
            device: self.device,
            reason: self.reason,
        })
    }
}

/// The keyed requests in a state directory.
#[derive(Clone, Debug)]
pub struct RequestStore {
    home: Home,
    dir: PathBuf,
}

/// A key's lock, held until dropped. Every read-modify-write of the key's
/// record holds it, and so does sending the key's first card.
#[derive(Debug)]
pub struct RecordLock {
    record_path: PathBuf,
    tmp_path: PathBuf,
    _lock: KeyLock,
}

impl RequestStore {
    /// The store in this state directory. Creates nothing.
    pub fn at(home: &Home) -> RequestStore {
        RequestStore {
            home: home.clone(),
            dir: home.dir().join(DIR),
        }
    }

    /// Takes the key's lock, waiting while another call holds it.
    pub fn lock(&self, key: &str) -> Result<RecordLock, StoreError> {
        keylock::ensure_private_dir(&self.home, &self.dir)?;
        let stem = keylock::stem_of(key);
        let lock = keylock::lock(&self.dir, &stem)?;
        Ok(self.record_lock(&stem, lock))
    }

    /// The key's record as it is now, for a reader that changes nothing. It
    /// needs no lock, because a record is only ever replaced whole, and it
    /// creates nothing.
    pub fn peek(&self, key: &str) -> Option<RequestRecord> {
        read_record(&self.dir.join(format!("{}.json", keylock::stem_of(key))))
    }

    fn record_lock(&self, stem: &str, lock: KeyLock) -> RecordLock {
        RecordLock {
            record_path: self.dir.join(format!("{stem}.json")),
            tmp_path: self.dir.join(format!("{stem}.tmp")),
            _lock: lock,
        }
    }

    /// Removes the records whose card expired more than a day before `now`,
    /// damaged records too old to belong to an open request, and lock and
    /// temporary files left behind. Keys another call holds are left alone.
    pub fn forget_ended(&self, now: u64) {
        for stem in keylock::stems(&self.dir, &["json", "lock", "tmp"]) {
            let Ok(Some(lock)) = keylock::try_lock(&self.dir, &stem, None) else {
                continue;
            };
            let lock = self.record_lock(&stem, lock);
            // While this call holds the lock nobody is writing, so a temporary
            // file without a record is left over from a crash.
            let ended = match lock.read() {
                Some(record) => record.expires_at.saturating_add(FORGET_AFTER_SECS) < now,
                None => lock
                    .written_at()
                    .is_none_or(|at| at.saturating_add(DAMAGED_AFTER_SECS) < now),
            };
            if ended {
                lock.forget();
            }
            // Dropping the lock removes its file.
        }
    }
}

/// The record in this file; `None` when there is none or it is damaged.
fn read_record(path: &Path) -> Option<RequestRecord> {
    let text = keylock::read_small(path, MAX_RECORD_BYTES)?;
    serde_json::from_str::<RecordFile>(&text)
        .ok()?
        .into_record()
}

impl RecordLock {
    /// The key's record; `None` when there is none or it is damaged.
    pub fn read(&self) -> Option<RequestRecord> {
        read_record(&self.record_path)
    }

    /// Writes the key's record through a temporary file, so a crash never
    /// leaves half a record.
    pub fn write(&self, record: &RequestRecord) -> Result<(), StoreError> {
        let mut text = serde_json::to_string(&RecordFile {
            v: RECORD_VERSION,
            request_id: record.request_id.clone(),
            card: b64url_encode(&record.card),
            inbox_ids: record.inbox_ids.clone(),
            expires_at: record.expires_at,
            state: record.state,
            device: record.device.clone(),
            reason: record.reason.clone(),
        })
        .map_err(|e| io_err(&self.record_path, io::Error::other(e)))?;
        text.push('\n');
        keylock::write_replacing(&self.record_path, &self.tmp_path, &text)
    }

    /// When the record file was last written, Unix seconds.
    fn written_at(&self) -> Option<u64> {
        let modified = fs::metadata(&self.record_path).ok()?.modified().ok()?;
        Some(modified.duration_since(UNIX_EPOCH).ok()?.as_secs())
    }

    /// Removes the record and any temporary file.
    fn forget(&self) {
        let _ = fs::remove_file(&self.record_path);
        let _ = fs::remove_file(&self.tmp_path);
    }
}
