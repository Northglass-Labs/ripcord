//! The sender's local state: a private directory holding the sender key and the
//! links to paired phones. Others who can read a file or change the directory
//! make the state untrusted, so it is refused rather than repaired.

use crate::encoding::{b64url_decode, b64url_encode, is_valid_id};
use crate::keys::{DevicePublicKeys, KemPublicKey, SigningKey, VerifyingKey};
use crate::pairing::is_canonical_hub_url;
use serde::{Deserialize, Serialize};
use std::ffi::OsStr;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use zeroize::Zeroize;

/// Name of the sender key file.
pub const KEY_FILE: &str = "sender-key";
/// Name of the links file.
pub const LINKS_FILE: &str = "links.json";
const TMP_FILE: &str = "links.json.tmp";

/// The sender's state directory.
#[derive(Clone, Debug)]
pub struct Home {
    dir: PathBuf,
}

/// A paired phone on one hub, as the sender stores it.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Link {
    /// Canonical hub URL.
    pub hub: String,
    /// The phone's inbox on the hub.
    pub inbox_id: String,
    /// This sender's ID in that inbox.
    pub sender_id: String,
    /// This sender's bearer token (secret).
    pub sender_token: String,
    /// The phone's name, already passed through `display_name`.
    pub device_name: String,
    /// `dk_sig`, base64url of 65-byte SEC1.
    pub device_sig_pub: String,
    /// `dk_sig_strict`, base64url of 65-byte SEC1.
    pub device_sig_strict_pub: String,
    /// `dk_kem`, base64url of 65-byte SEC1.
    pub device_kem_pub: String,
    /// Unix seconds when the pairing was confirmed.
    pub paired_at: u64,
}

impl fmt::Debug for Link {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Link")
            .field("hub", &self.hub)
            .field("inbox_id", &self.inbox_id)
            .field("sender_id", &self.sender_id)
            .field("sender_token", &"<redacted>")
            .field("device_name", &self.device_name)
            .field("paired_at", &self.paired_at)
            .finish_non_exhaustive()
    }
}

impl Link {
    /// Decodes the phone's three public keys.
    pub fn device_keys(&self) -> Result<DevicePublicKeys, StoreError> {
        let damaged = || StoreError::Damaged {
            path: PathBuf::from(LINKS_FILE),
            what: "links",
        };
        let sec1 = |text: &str| -> Result<Vec<u8>, StoreError> {
            let bytes = b64url_decode(text).map_err(|_| damaged())?;
            if bytes.len() == 65 {
                Ok(bytes)
            } else {
                Err(damaged())
            }
        };
        Ok(DevicePublicKeys {
            sig: VerifyingKey::from_sec1(&sec1(&self.device_sig_pub)?).map_err(|_| damaged())?,
            sig_strict: VerifyingKey::from_sec1(&sec1(&self.device_sig_strict_pub)?)
                .map_err(|_| damaged())?,
            kem: KemPublicKey::from_sec1(&sec1(&self.device_kem_pub)?).map_err(|_| damaged())?,
        })
    }

    fn is_sound(&self) -> bool {
        is_canonical_hub_url(&self.hub)
            && is_valid_id(&self.inbox_id)
            && is_valid_id(&self.sender_id)
            && is_token(&self.sender_token)
            && !self.device_name.is_empty()
            && self.device_name.chars().count() <= 64
            && self.device_keys().is_ok()
    }
}

/// A token is 43 characters: the strict base64url of 32 bytes.
pub fn is_token(text: &str) -> bool {
    text.len() == 43
        && b64url_decode(text).is_ok_and(|bytes| bytes.len() == 32 && b64url_encode(&bytes) == text)
}

/// Why local state could not be used. Messages never contain file contents.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StoreError {
    /// No state directory could be worked out.
    NoHome,
    /// A file can be read, or the directory changed, by other users.
    Exposed {
        /// The file or directory.
        path: PathBuf,
        /// True for the directory, false for a file.
        dir: bool,
    },
    /// A file is not what this tool wrote.
    Damaged {
        /// The file.
        path: PathBuf,
        /// What it should hold.
        what: &'static str,
    },
    /// Another `ripcord` held a lock for too long.
    Busy {
        /// The lock file.
        path: PathBuf,
    },
    /// A file system error.
    Io {
        /// The file or directory.
        path: PathBuf,
        /// The system's message.
        error: String,
    },
}

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            StoreError::NoHome => write!(f, "no home directory: set RIPCORD_HOME"),
            StoreError::Exposed { path, dir: false } => write!(
                f,
                "{0} can be read by other users; run: chmod 600 {0}",
                path.display()
            ),
            StoreError::Exposed { path, dir: true } => write!(
                f,
                "{0} can be changed by other users; run: chmod 700 {0}",
                path.display()
            ),
            StoreError::Damaged { path, what } => write!(
                f,
                "{} is damaged ({what}); remove it and pair again",
                path.display()
            ),
            StoreError::Busy { path } => write!(
                f,
                "{} is held by another ripcord; try again",
                path.display()
            ),
            StoreError::Io { path, error } => write!(f, "{}: {error}", path.display()),
        }
    }
}

impl std::error::Error for StoreError {}

pub(crate) fn io_err(path: &Path, error: io::Error) -> StoreError {
    StoreError::Io {
        path: path.to_owned(),
        error: error.to_string(),
    }
}

#[derive(Serialize)]
struct LinksOut<'a> {
    v: u32,
    links: &'a [Link],
}

#[derive(Deserialize)]
struct LinksIn {
    v: u32,
    links: Vec<Link>,
}

impl Home {
    /// Finds the state directory from the environment.
    pub fn resolve() -> Result<Home, StoreError> {
        Home::from_values(
            std::env::var_os("RIPCORD_HOME").as_deref(),
            std::env::var_os("XDG_CONFIG_HOME").as_deref(),
            std::env::var_os("HOME").as_deref(),
        )
    }

    /// Finds the state directory from the three variables; an empty value counts as unset.
    pub fn from_values(
        ripcord_home: Option<&OsStr>,
        xdg_config_home: Option<&OsStr>,
        home: Option<&OsStr>,
    ) -> Result<Home, StoreError> {
        let set = |v: Option<&OsStr>| v.filter(|s| !s.is_empty()).map(PathBuf::from);
        if let Some(dir) = set(ripcord_home) {
            Ok(Home { dir })
        } else if let Some(xdg) = set(xdg_config_home) {
            Ok(Home {
                dir: xdg.join("ripcord"),
            })
        } else if let Some(home) = set(home) {
            Ok(Home {
                dir: home.join(".config").join("ripcord"),
            })
        } else {
            Err(StoreError::NoHome)
        }
    }

    /// A home at an explicit directory.
    pub fn at(dir: impl Into<PathBuf>) -> Home {
        Home { dir: dir.into() }
    }

    /// The state directory.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Refuses an existing directory that others can change.
    pub(crate) fn check_dir(&self) -> Result<(), StoreError> {
        match fs::metadata(&self.dir) {
            Ok(meta) if meta.permissions().mode() & 0o022 != 0 => Err(StoreError::Exposed {
                path: self.dir.clone(),
                dir: true,
            }),
            Ok(_) => Ok(()),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(io_err(&self.dir, e)),
        }
    }

    /// Opens an existing file after refusing one others can read; `None` when missing.
    fn open_private(&self, name: &str) -> Result<Option<(PathBuf, File)>, StoreError> {
        self.check_dir()?;
        let path = self.dir.join(name);
        let file = match File::open(&path) {
            Ok(file) => file,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(io_err(&path, e)),
        };
        let meta = file.metadata().map_err(|e| io_err(&path, e))?;
        if meta.permissions().mode() & 0o077 != 0 {
            return Err(StoreError::Exposed { path, dir: false });
        }
        Ok(Some((path, file)))
    }

    /// Creates the state directory, private to its owner, when it is missing.
    pub(crate) fn ensure_dir(&self) -> Result<(), StoreError> {
        self.check_dir()?;
        if !self.dir.exists() {
            fs::create_dir_all(&self.dir).map_err(|e| io_err(&self.dir, e))?;
            fs::set_permissions(&self.dir, fs::Permissions::from_mode(0o700))
                .map_err(|e| io_err(&self.dir, e))?;
        }
        Ok(())
    }

    /// Reads the sender key; `Ok(None)` when none exists. Creates nothing.
    pub fn load_key(&self) -> Result<Option<SigningKey>, StoreError> {
        let Some((path, mut file)) = self.open_private(KEY_FILE)? else {
            return Ok(None);
        };
        let mut text = String::new();
        Read::by_ref(&mut file)
            .take(256)
            .read_to_string(&mut text)
            .map_err(|_| StoreError::Damaged {
                path: path.clone(),
                what: "sender key",
            })?;
        let damaged = || StoreError::Damaged {
            path: path.clone(),
            what: "sender key",
        };
        let line = text.strip_suffix('\n').ok_or_else(damaged)?;
        let mut bytes = b64url_decode(line).map_err(|_| damaged())?;
        let scalar = <[u8; 32]>::try_from(bytes.as_slice()).map_err(|_| damaged());
        bytes.zeroize();
        let mut scalar = scalar?;
        let key = SigningKey::from_scalar(&scalar).map_err(|_| damaged());
        scalar.zeroize();
        text.zeroize();
        key.map(Some)
    }

    /// Reads the sender key, creating the directory and a new key when missing.
    pub fn load_or_create_key(&self) -> Result<SigningKey, StoreError> {
        if let Some(key) = self.load_key()? {
            return Ok(key);
        }
        self.ensure_dir()?;
        let path = self.dir.join(KEY_FILE);
        let created = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path);
        match created {
            Ok(mut file) => {
                let key = SigningKey::generate();
                let mut line = b64url_encode(key.to_scalar().as_ref());
                line.push('\n');
                let written = file
                    .write_all(line.as_bytes())
                    .and_then(|()| file.sync_all());
                line.zeroize();
                written.map_err(|e| io_err(&path, e))?;
                Ok(key)
            }
            // Another process created it first.
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                self.load_key()?.ok_or_else(|| io_err(&path, e))
            }
            Err(e) => Err(io_err(&path, e)),
        }
    }

    /// Reads the links; an empty list when there is no file. Creates nothing.
    pub fn load_links(&self) -> Result<Vec<Link>, StoreError> {
        let Some((path, mut file)) = self.open_private(LINKS_FILE)? else {
            return Ok(Vec::new());
        };
        let damaged = || StoreError::Damaged {
            path: path.clone(),
            what: "links",
        };
        let mut text = String::new();
        file.read_to_string(&mut text).map_err(|_| damaged())?;
        let parsed: LinksIn = serde_json::from_str(&text).map_err(|_| damaged())?;
        if parsed.v != 1 || !parsed.links.iter().all(Link::is_sound) {
            return Err(damaged());
        }
        Ok(parsed.links)
    }

    /// Writes the links through a temporary file, so a crash never leaves half a file.
    pub fn save_links(&self, links: &[Link]) -> Result<(), StoreError> {
        self.ensure_dir()?;
        // An existing links file must be private too: never replace one others can read.
        self.open_private(LINKS_FILE)?;
        let mut text = serde_json::to_string(&LinksOut { v: 1, links })
            .map_err(|e| io_err(&self.dir.join(LINKS_FILE), io::Error::other(e)))?;
        text.push('\n');
        let tmp = self.dir.join(TMP_FILE);
        match fs::remove_file(&tmp) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(io_err(&tmp, e)),
        }
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp)
            .map_err(|e| io_err(&tmp, e))?;
        file.write_all(text.as_bytes())
            .and_then(|()| file.sync_all())
            .map_err(|e| io_err(&tmp, e))?;
        let target = self.dir.join(LINKS_FILE);
        fs::rename(&tmp, &target).map_err(|e| io_err(&target, e))
    }
}
