#![allow(dead_code)]
//! Shared fixed test data. These keys are public test material; never use them elsewhere.

pub mod vectors;

use core::convert::Infallible;
use rand_core::{TryCryptoRng, TryRng};
use ripcord::card::Card;
use ripcord::keys::{DevicePublicKeys, KemSecretKey, SigningKey};

pub const SENDER_SIG_SK: &str = "1af21f9f5697b6c8e9fa954b2c6fe7106b3944689bd2331b4c73ebecf7bf1136";
pub const SENDER_SIG_PUB: &str = "04349478b6d3a9a23a11718dd370b3fc53f7a3738f9336703c757848b1e62c3b7961986bd4d172511f45ed0284e5d58dddcf2c96116a30cf9044f4d912ac98cb79";
pub const DEVICE_SIG_SK: &str = "e605eb4008e4062207b83010e27e1e1198bbef6c5000cb1c825081dc056ad160";
pub const DEVICE_SIG_PUB: &str = "04c0024fb913092ad84c96512e8da20e3d7e62a7c3eebd546e42f06a08f576d6c1f152af6486ce9578f326b29328253ac8f0d6cddfb0a1278a3855d53ca9d36eee";
pub const DEVICE_SIG_STRICT_SK: &str =
    "faf5ab76cc18272dcbd2a30eba55e0a9b69078359d28d643985537b4c551503c";
pub const DEVICE_SIG_STRICT_PUB: &str = "0436978ebcdda76eb1714a457dc90cef53323b9184472996e25e1041c4765472ed2c09fe99edd91e9696b43eaef80589b1e6091be26f3de248d9c5474d2f744c83";
pub const DEVICE_KEM_SK: &str = "d2d0b672c4e4f4280769f018cfa342cc255c91a04617829340e418357ab42ca1";
pub const DEVICE_KEM_PUB: &str = "04224c2566e96ed7efb9175206deba9a10bd4100dfbe918ddcca75a08c858ed47e38280c931fd5078f0f79c33fc58e17bd3b3a1130081c971c64afd451240fb46a";
pub const INBOX_ID: &str = "inbox-1";
pub const SENDER_ID: &str = "sender-1";

pub fn h(hex: &str) -> Vec<u8> {
    hex::decode(hex).unwrap()
}

pub fn h32(hex: &str) -> [u8; 32] {
    h(hex).try_into().unwrap()
}

pub fn sender_key() -> SigningKey {
    SigningKey::from_scalar(&h32(SENDER_SIG_SK)).unwrap()
}

pub fn device_sig_key() -> SigningKey {
    SigningKey::from_scalar(&h32(DEVICE_SIG_SK)).unwrap()
}

pub fn device_strict_key() -> SigningKey {
    SigningKey::from_scalar(&h32(DEVICE_SIG_STRICT_SK)).unwrap()
}

pub fn device_kem_key() -> KemSecretKey {
    KemSecretKey::from_scalar(&h32(DEVICE_KEM_SK)).unwrap()
}

pub fn device_public_keys() -> DevicePublicKeys {
    DevicePublicKeys {
        sig: device_sig_key().verifying_key(),
        sig_strict: device_strict_key().verifying_key(),
        kem: device_kem_key().public_key(),
    }
}

pub const CARD_UNLOCK: &str = r#"{"v":1,"kind":"approval","request_id":"AAECAwQFBgcICQoLDA0ODw","title":"Deploy café-api to production","body":"All the tests have run.","fields":[{"k":"Agent","v":"Claude"},{"k":"In","v":"~/code/web/cafe-api"}],"severity":"warning","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"unlock","source":{"sender":"studio mac"},"created_at":1795581172,"expires_at":1795581472}"#;
pub const CARD_BIOMETRIC: &str = r#"{"v":1,"kind":"approval","request_id":"EBESExQVFhcYGRobHB0eHw","title":"Delete branch release/2026 on example/repo","severity":"critical","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"biometric","created_at":1795581172,"expires_at":1795581472}"#;
pub const CARD_NOTICE: &str = r#"{"v":1,"kind":"notice","request_id":"ICEiIyQlJicoKSorLC0uLw","title":"Nightly backup finished","severity":"info","actions":[],"auth":"none","created_at":1795581172,"expires_at":1795667572}"#;

pub fn card_unlock() -> Card {
    Card::from_bytes(CARD_UNLOCK.as_bytes()).unwrap()
}

pub fn card_biometric() -> Card {
    Card::from_bytes(CARD_BIOMETRIC.as_bytes()).unwrap()
}

pub fn card_notice() -> Card {
    Card::from_bytes(CARD_NOTICE.as_bytes()).unwrap()
}

/// An RNG that returns the given bytes in order and panics when they run out.
pub struct FixedRng {
    bytes: Vec<u8>,
    at: usize,
}

impl FixedRng {
    pub fn new(bytes: &[u8]) -> FixedRng {
        FixedRng {
            bytes: bytes.to_vec(),
            at: 0,
        }
    }
}

impl TryRng for FixedRng {
    type Error = Infallible;

    fn try_next_u32(&mut self) -> Result<u32, Infallible> {
        let mut b = [0u8; 4];
        self.try_fill_bytes(&mut b)?;
        Ok(u32::from_le_bytes(b))
    }

    fn try_next_u64(&mut self) -> Result<u64, Infallible> {
        let mut b = [0u8; 8];
        self.try_fill_bytes(&mut b)?;
        Ok(u64::from_le_bytes(b))
    }

    fn try_fill_bytes(&mut self, dest: &mut [u8]) -> Result<(), Infallible> {
        let end = self.at + dest.len();
        assert!(end <= self.bytes.len(), "FixedRng exhausted");
        dest.copy_from_slice(&self.bytes[self.at..end]);
        self.at = end;
        Ok(())
    }
}

impl TryCryptoRng for FixedRng {}

/// The test time: the vector cards' `created_at`.
pub const T0: u64 = 1795581172;

/// A link to a test phone on `hub`, with the vector device keys.
#[cfg(feature = "cli")]
pub fn sample_link(name: &str, hub: &str) -> ripcord::sender::store::Link {
    use ripcord::encoding::b64url_encode;
    let sec1 = |hex: &str| b64url_encode(&h(hex));
    ripcord::sender::store::Link {
        hub: hub.to_owned(),
        inbox_id: INBOX_ID.to_owned(),
        sender_id: SENDER_ID.to_owned(),
        sender_token: b64url_encode(&[7u8; 32]),
        device_name: name.to_owned(),
        device_sig_pub: sec1(DEVICE_SIG_PUB),
        device_sig_strict_pub: sec1(DEVICE_SIG_STRICT_PUB),
        device_kem_pub: sec1(DEVICE_KEM_PUB),
        paired_at: T0,
    }
}
