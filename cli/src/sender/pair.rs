//! The pairing flow: open a slot, show the invite, wait for a phone, check its
//! MAC, let a person compare the code, confirm, and store the link.

use crate::encoding::{b64url_decode, b64url_encode};
use crate::keys::{DevicePublicKeys, KemPublicKey, VerifyingKey};
use crate::pairing::{
    PairingInvite, PairingSecret, confirm_mac, pairing_code, transcript, verify_pairing_mac,
};
use crate::sender::hub::{HubClient, HubError, SlotState};
use crate::sender::store::{Home, Link, StoreError};
use crate::sender::text::{display_name, format_code, valid_sender_name};
use std::fmt;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// The production hub, used when neither `--hub` nor `$RIPCORD_HUB` is given.
pub const DEFAULT_HUB: &str = "https://hub.getripcord.app";

/// Picks the hub to pair through: the flag, else the environment, else
/// [`DEFAULT_HUB`]. An empty value counts as unset.
pub fn choose_hub(flag: Option<String>, env: Option<String>) -> String {
    flag.filter(|h| !h.is_empty())
        .or_else(|| env.filter(|h| !h.is_empty()))
        .unwrap_or_else(|| DEFAULT_HUB.to_owned())
}

/// What `pair` needs from the person at the terminal.
pub trait PairUi {
    /// Show the invite (QR code and URI); the phone should scan it.
    fn show_invite(&mut self, invite: &PairingInvite);
    /// Ask whether to pair with this phone. `device_name` is already safe to
    /// print and `code` looks like `536 990`. `Err` carries why no answer came.
    fn confirm(&mut self, device_name: &str, code: &str) -> Result<bool, String>;
}

/// How a pairing that ran to the end turned out.
#[derive(Debug)]
pub enum PairOutcome {
    /// Paired; the link is saved.
    Paired(Link),
    /// The person said no at the prompt; the slot is declined.
    Declined,
    /// The phone declined.
    PhoneDeclined,
}

/// Why a pairing did not finish.
#[derive(Debug)]
pub enum PairError {
    /// The sender name breaks the hub's rule.
    InvalidName,
    /// Local state could not be used.
    Store(StoreError),
    /// The hub failed.
    Hub(HubError),
    /// The slot ran out of time.
    Expired,
    /// The phone's MAC does not verify: it did not use this invite's secret.
    BadMac,
    /// The hub passed on phone data that is malformed; names the part.
    BadDevice(&'static str),
    /// The prompt could not be answered.
    Prompt(String),
}

impl fmt::Display for PairError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            PairError::InvalidName => f.write_str(
                "the name must be 1 to 64 characters, not blank, with no control characters",
            ),
            PairError::Store(e) => e.fmt(f),
            PairError::Hub(e) => e.fmt(f),
            PairError::Expired => f.write_str("the pairing expired; start again"),
            PairError::BadMac => f.write_str(
                "the phone's proof does not match this invite; it was declined, start again",
            ),
            PairError::BadDevice(what) => {
                write!(f, "the phone's {what} are not valid; it was declined")
            }
            PairError::Prompt(e) => write!(f, "could not ask for confirmation: {e}"),
        }
    }
}

impl std::error::Error for PairError {}

impl From<StoreError> for PairError {
    fn from(e: StoreError) -> PairError {
        PairError::Store(e)
    }
}

impl From<HubError> for PairError {
    fn from(e: HubError) -> PairError {
        PairError::Hub(e)
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

fn not_found(e: &HubError) -> bool {
    matches!(e, HubError::Status { status: 404, .. })
}

fn sec1(text: &str) -> Option<Vec<u8>> {
    b64url_decode(text).ok().filter(|b| b.len() == 65)
}

/// Pairs this sender with one phone through `hub`.
pub fn pair(
    home: &Home,
    hub: &HubClient,
    sender_name: &str,
    ui: &mut dyn PairUi,
) -> Result<PairOutcome, PairError> {
    if !valid_sender_name(sender_name) {
        return Err(PairError::InvalidName);
    }
    home.load_links()?;
    let key = home.load_or_create_key()?;
    let sender = key.verifying_key();
    let slot = hub.create_slot(&b64url_encode(&sender.to_sec1()), sender_name)?;
    let invite = PairingInvite::new(
        hub.url(),
        &slot.pairing_id,
        PairingSecret::generate(),
        sender.clone(),
    )
    .map_err(|_| HubError::BadResponse("slot"))?;
    ui.show_invite(&invite);

    let decline = || {
        let _ = hub.decline(&slot.pairing_id, &slot.slot_token);
    };

    let device = loop {
        let started = Instant::now();
        let view = hub
            .slot_view(&slot.pairing_id, &slot.slot_token, 25)
            .map_err(|e| {
                if not_found(&e) {
                    PairError::Expired
                } else {
                    PairError::Hub(e)
                }
            })?;
        match view.state {
            SlotState::Open => {
                if now() > view.expires_at {
                    return Err(PairError::Expired);
                }
                // A hub that answers at once would otherwise be hammered.
                if started.elapsed() < Duration::from_secs(1) {
                    std::thread::sleep(Duration::from_secs(1));
                }
            }
            SlotState::Declined => return Ok(PairOutcome::PhoneDeclined),
            SlotState::Claimed => match view.device {
                Some(device) => break device,
                None => return Err(HubError::BadResponse("slot").into()),
            },
            SlotState::Confirmed => return Err(HubError::BadResponse("slot").into()),
        }
    };

    let keys = (|| {
        Some(DevicePublicKeys {
            sig: VerifyingKey::from_sec1(&sec1(&device.sig_pub)?).ok()?,
            sig_strict: VerifyingKey::from_sec1(&sec1(&device.sig_strict_pub)?).ok()?,
            kem: KemPublicKey::from_sec1(&sec1(&device.kem_pub)?).ok()?,
        })
    })();
    let Some(keys) = keys else {
        decline();
        return Err(PairError::BadDevice("keys"));
    };
    let Some(mac) = b64url_decode(&device.mac).ok().filter(|m| m.len() == 32) else {
        decline();
        return Err(PairError::BadDevice("mac"));
    };

    let transcript = transcript(&slot.pairing_id, hub.url(), &sender, &keys);
    if verify_pairing_mac(invite.secret(), &transcript, &mac).is_err() {
        decline();
        return Err(PairError::BadMac);
    }

    let name = display_name(&device.name);
    match ui.confirm(&name, &format_code(&pairing_code(&transcript))) {
        Err(e) => {
            decline();
            return Err(PairError::Prompt(e));
        }
        Ok(false) => {
            decline();
            return Ok(PairOutcome::Declined);
        }
        Ok(true) => {}
    }

    let confirm = b64url_encode(&confirm_mac(invite.secret(), &transcript));
    let confirmed = match hub.confirm(&slot.pairing_id, &slot.slot_token, &confirm) {
        Ok(c) => c,
        Err(HubError::Status {
            status: 409, code, ..
        }) if code == "bad_state" => {
            return Ok(PairOutcome::PhoneDeclined);
        }
        Err(e) if not_found(&e) => return Err(PairError::Expired),
        Err(e) => return Err(e.into()),
    };

    let link = Link {
        hub: hub.url().to_owned(),
        inbox_id: confirmed.inbox_id,
        sender_id: confirmed.sender_id,
        sender_token: confirmed.sender_token,
        device_name: name,
        device_sig_pub: device.sig_pub,
        device_sig_strict_pub: device.sig_strict_pub,
        device_kem_pub: device.kem_pub,
        paired_at: now(),
    };
    let (mut kept, replaced): (Vec<Link>, Vec<Link>) = home
        .load_links()?
        .into_iter()
        .partition(|l| !(l.hub == link.hub && l.inbox_id == link.inbox_id));
    kept.push(link.clone());
    home.save_links(&kept)?;
    for old in replaced {
        let _ = hub.remove_sender(&old.inbox_id, &old.sender_id, &old.sender_token);
    }
    Ok(PairOutcome::Paired(link))
}
