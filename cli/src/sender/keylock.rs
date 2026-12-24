//! One lock per key in a private directory of the state folder, and the small
//! files kept under it. The lock is the operating system's file lock, so it is
//! released when the process holding it ends, however it ends: a lock file
//! left behind blocks nobody.

use crate::encoding::sha256;
use crate::sender::store::{Home, StoreError, io_err};
use std::collections::BTreeSet;
use std::fs::{self, DirBuilder, File, OpenOptions, TryLockError};
use std::io::{self, Read, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant};

/// How often a call waiting for a lock tries again.
const LOCK_POLL: Duration = Duration::from_millis(50);
/// How long a call waits for another call to release a key.
const LOCK_WAIT: Duration = Duration::from_secs(60);

/// A held lock. Dropping it removes the lock file, while it is still held.
#[derive(Debug)]
pub(crate) struct KeyLock {
    path: PathBuf,
    // Closed after `drop` removes the file: a call waiting on this file then
    // finds it gone and starts over on a new one.
    _file: File,
}

impl Drop for KeyLock {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

/// The file name stem for a key: its SHA-256 in lowercase hex.
pub(crate) fn stem_of(key: &str) -> String {
    sha256(key.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Whether a file name stem is one `stem_of` makes.
fn is_stem(stem: &str) -> bool {
    stem.len() == 64 && stem.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Creates the directory inside the state folder, private to its owner, when
/// it is missing; refuses one that others can change.
pub(crate) fn ensure_private_dir(home: &Home, dir: &Path) -> Result<(), StoreError> {
    home.ensure_dir()?;
    match DirBuilder::new().mode(0o700).create(dir) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
        Err(e) => return Err(io_err(dir, e)),
    }
    let meta = fs::metadata(dir).map_err(|e| io_err(dir, e))?;
    if !meta.is_dir() || meta.permissions().mode() & 0o022 != 0 {
        return Err(StoreError::Exposed {
            path: dir.to_owned(),
            dir: true,
        });
    }
    Ok(())
}

/// The stems of the files with these extensions in the directory.
pub(crate) fn stems(dir: &Path, extensions: &[&str]) -> BTreeSet<String> {
    let Ok(entries) = fs::read_dir(dir) else {
        return BTreeSet::new();
    };
    entries
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name();
            let (stem, ext) = name.to_str()?.split_once('.')?;
            (extensions.contains(&ext) && is_stem(stem)).then(|| stem.to_owned())
        })
        .collect()
}

/// Takes the lock for a stem, waiting up to a minute while another call holds it.
pub(crate) fn lock(dir: &Path, stem: &str) -> Result<KeyLock, StoreError> {
    try_lock(dir, stem, Some(Instant::now() + LOCK_WAIT))?.ok_or_else(|| StoreError::Busy {
        path: dir.join(format!("{stem}.lock")),
    })
}

/// Takes the lock for a stem. With no deadline it tries once and gives `None`
/// when another call holds it; with one, it waits until then.
pub(crate) fn try_lock(
    dir: &Path,
    stem: &str,
    deadline: Option<Instant>,
) -> Result<Option<KeyLock>, StoreError> {
    let path = dir.join(format!("{stem}.lock"));
    loop {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(&path)
            .map_err(|e| io_err(&path, e))?;
        loop {
            match file.try_lock() {
                Ok(()) => break,
                Err(TryLockError::WouldBlock) => match deadline {
                    Some(d) if Instant::now() < d => thread::sleep(LOCK_POLL),
                    _ => return Ok(None),
                },
                Err(TryLockError::Error(e)) => return Err(io_err(&path, e)),
            }
        }
        // The call that held it before may have removed the file it locked:
        // a lock on a file no longer at the path guards nothing, so start over.
        let held = file.metadata().map_err(|e| io_err(&path, e))?;
        let current = match fs::metadata(&path) {
            Ok(meta) => Some(meta),
            Err(e) if e.kind() == io::ErrorKind::NotFound => None,
            Err(e) => return Err(io_err(&path, e)),
        };
        if current.is_some_and(|m| m.dev() == held.dev() && m.ino() == held.ino()) {
            return Ok(Some(KeyLock { path, _file: file }));
        }
        drop(file);
        if deadline.is_none_or(|d| Instant::now() >= d) {
            return Ok(None);
        }
    }
}

/// Reads a small file; `None` when it is missing, not a file or too large.
pub(crate) fn read_small(path: &Path, max: u64) -> Option<String> {
    let file = File::open(path).ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file() || meta.len() > max {
        return None;
    }
    let mut text = String::new();
    file.take(max).read_to_string(&mut text).ok()?;
    Some(text)
}

/// Writes a file through a temporary one beside it, so a crash never leaves
/// half a file. The caller holds the key's lock.
pub(crate) fn write_replacing(path: &Path, tmp: &Path, text: &str) -> Result<(), StoreError> {
    match fs::remove_file(tmp) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(io_err(tmp, e)),
    }
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(tmp)
        .map_err(|e| io_err(tmp, e))?;
    file.write_all(text.as_bytes())
        .and_then(|()| file.sync_all())
        .map_err(|e| io_err(tmp, e))?;
    fs::rename(tmp, path).map_err(|e| io_err(path, e))
}
