//! Pairing: transcript, MACs, six-digit code and the invite URI.

use crate::encoding::{Field, b64url_decode, b64url_encode, is_valid_id, msg, sha256};
use crate::keys::{DevicePublicKeys, VerifyingKey};
use crate::{CONFIRM_PREFIX, Error, TAG_PAIR, TAG_PAIR_CODE};
use core::fmt;
use hmac::{Hmac, KeyInit, Mac};
use sha2::Sha256;
use zeroize::Zeroizing;

type HmacSha256 = Hmac<Sha256>;

/// The 32-byte secret shared through the QR code. It is never sent to the hub.
#[derive(Clone)]
pub struct PairingSecret(Zeroizing<[u8; 32]>);

impl PairingSecret {
    /// A fresh secret from the OS RNG.
    pub fn generate() -> PairingSecret {
        let mut bytes = Zeroizing::new([0u8; 32]);
        getrandom::fill(&mut *bytes).expect("operating system RNG failed");
        PairingSecret(bytes)
    }

    /// Wraps existing bytes.
    pub fn from_bytes(bytes: [u8; 32]) -> PairingSecret {
        PairingSecret(Zeroizing::new(bytes))
    }

    /// The secret bytes.
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl fmt::Debug for PairingSecret {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("PairingSecret(..)")
    }
}

/// The pairing transcript:
/// `msg("ripcord-pair-v1", pairing_id, hub_url, spk, device_sig_pub, device_sig_strict_pub, device_kem_pub)`.
pub fn transcript(
    pairing_id: &str,
    hub_url: &str,
    sender: &VerifyingKey,
    device: &DevicePublicKeys,
) -> Vec<u8> {
    msg(&[
        Field::Str(TAG_PAIR),
        Field::Str(pairing_id),
        Field::Str(hub_url),
        Field::Bytes(&sender.to_sec1()),
        Field::Bytes(&device.sig.to_sec1()),
        Field::Bytes(&device.sig_strict.to_sec1()),
        Field::Bytes(&device.kem.to_sec1()),
    ])
}

fn mac_over(secret: &PairingSecret, parts: &[&[u8]]) -> HmacSha256 {
    let mut mac =
        HmacSha256::new_from_slice(secret.as_bytes()).expect("HMAC accepts any key length");
    for part in parts {
        mac.update(part);
    }
    mac
}

/// `HMAC-SHA256(pairing_secret, transcript)`.
pub fn pairing_mac(secret: &PairingSecret, transcript: &[u8]) -> [u8; 32] {
    mac_over(secret, &[transcript])
        .finalize()
        .into_bytes()
        .into()
}

/// Constant-time check of the phone's MAC; `BadMac` for any mismatch, including a wrong length.
pub fn verify_pairing_mac(
    secret: &PairingSecret,
    transcript: &[u8],
    mac: &[u8],
) -> Result<(), Error> {
    mac_over(secret, &[transcript])
        .verify_slice(mac)
        .map_err(|_| Error::BadMac)
}

/// `HMAC-SHA256(pairing_secret, "confirm" || transcript)`.
pub fn confirm_mac(secret: &PairingSecret, transcript: &[u8]) -> [u8; 32] {
    mac_over(secret, &[CONFIRM_PREFIX, transcript])
        .finalize()
        .into_bytes()
        .into()
}

/// Constant-time check of the sender's confirm MAC.
pub fn verify_confirm_mac(
    secret: &PairingSecret,
    transcript: &[u8],
    mac: &[u8],
) -> Result<(), Error> {
    mac_over(secret, &[CONFIRM_PREFIX, transcript])
        .verify_slice(mac)
        .map_err(|_| Error::BadMac)
}

/// The six-digit code both sides display, as ASCII digits with leading zeros.
pub fn pairing_code(transcript: &[u8]) -> String {
    let digest = sha256(&msg(&[Field::Str(TAG_PAIR_CODE), Field::Bytes(transcript)]));
    let n = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]) % 1_000_000;
    format!("{n:06}")
}

fn is_host(host: &str) -> bool {
    !host.is_empty()
        && host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && label
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
                && !label.starts_with('-')
                && !label.ends_with('-')
        })
}

fn is_port(port: &str) -> bool {
    !port.starts_with('0')
        && !port.is_empty()
        && port.len() <= 5
        && port.bytes().all(|b| b.is_ascii_digit())
        && port.parse::<u32>().is_ok_and(|p| (1..=65535).contains(&p))
}

/// A canonical hub URL: `https://<host>[:<port>]`, or `http://localhost` or
/// `http://127.0.0.1` (with optional port) for local tests. Nothing else.
pub fn is_canonical_hub_url(url: &str) -> bool {
    let (local_only, rest) = if let Some(rest) = url.strip_prefix("https://") {
        (false, rest)
    } else if let Some(rest) = url.strip_prefix("http://") {
        (true, rest)
    } else {
        return false;
    };
    let (host, port) = match rest.split_once(':') {
        Some((host, port)) => (host, Some(port)),
        None => (rest, None),
    };
    if !is_host(host) || port.is_some_and(|p| !is_port(p)) {
        return false;
    }
    !local_only || host == "localhost" || host == "127.0.0.1"
}

/// The data in the pairing QR code.
#[derive(Clone, Debug)]
pub struct PairingInvite {
    hub_url: String,
    pairing_id: String,
    secret: PairingSecret,
    sender: VerifyingKey,
}

impl PairingInvite {
    /// Builds an invite; `Malformed("hub")` or `Malformed("p")` for bad inputs.
    pub fn new(
        hub_url: &str,
        pairing_id: &str,
        secret: PairingSecret,
        sender: VerifyingKey,
    ) -> Result<PairingInvite, Error> {
        if !is_canonical_hub_url(hub_url) {
            return Err(Error::Malformed("hub"));
        }
        if !is_valid_id(pairing_id) {
            return Err(Error::Malformed("p"));
        }
        Ok(PairingInvite {
            hub_url: hub_url.to_owned(),
            pairing_id: pairing_id.to_owned(),
            secret,
            sender,
        })
    }

    /// The hub URL.
    pub fn hub_url(&self) -> &str {
        &self.hub_url
    }

    /// The pairing slot ID.
    pub fn pairing_id(&self) -> &str {
        &self.pairing_id
    }

    /// The pairing secret.
    pub fn secret(&self) -> &PairingSecret {
        &self.secret
    }

    /// The sender's signing public key.
    pub fn sender(&self) -> &VerifyingKey {
        &self.sender
    }

    /// `ripcord://pair?v=1&hub=<hub>&p=<id>&s=<b64url secret>&spk=<b64url sec1>`.
    pub fn to_uri(&self) -> String {
        format!(
            "ripcord://pair?v=1&hub={}&p={}&s={}&spk={}",
            self.hub_url,
            self.pairing_id,
            b64url_encode(self.secret.as_bytes()),
            b64url_encode(&self.sender.to_sec1()),
        )
    }

    /// Parses an invite URI. Checks run in the order the specification gives.
    pub fn parse(uri: &str) -> Result<PairingInvite, Error> {
        const BAD: Error = Error::Malformed("uri");
        let query = uri.strip_prefix("ripcord://pair?").ok_or(BAD)?;
        if query
            .chars()
            .any(|c| matches!(c, '#' | '%' | '+') || c.is_whitespace())
        {
            return Err(BAD);
        }
        let mut pairs: Vec<(&str, &str)> = Vec::new();
        for part in query.split('&') {
            let (key, value) = part.split_once('=').ok_or(BAD)?;
            if key.is_empty() || value.is_empty() || pairs.iter().any(|(k, _)| *k == key) {
                return Err(BAD);
            }
            pairs.push((key, value));
        }
        let get = |name: &str| pairs.iter().find(|(k, _)| *k == name).map(|(_, v)| *v);
        let version = get("v").ok_or(BAD)?;
        if version != "1" {
            return Err(Error::UnsupportedVersion);
        }
        if pairs.len() != 5 || ["hub", "p", "s", "spk"].iter().any(|k| get(k).is_none()) {
            return Err(BAD);
        }
        let hub = get("hub").ok_or(BAD)?;
        if !is_canonical_hub_url(hub) {
            return Err(Error::Malformed("hub"));
        }
        let id = get("p").ok_or(BAD)?;
        if !is_valid_id(id) {
            return Err(Error::Malformed("p"));
        }
        let secret: [u8; 32] = b64url_decode(get("s").ok_or(BAD)?)
            .map_err(|_| Error::Malformed("s"))?
            .try_into()
            .map_err(|_| Error::Malformed("s"))?;
        let spk = b64url_decode(get("spk").ok_or(BAD)?).map_err(|_| Error::Malformed("spk"))?;
        let sender = VerifyingKey::from_sec1(&spk)?;
        PairingInvite::new(hub, id, PairingSecret::from_bytes(secret), sender)
    }
}
