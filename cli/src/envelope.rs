//! Card signature, plaintext framing and HPKE sealing and opening.
//!
//! No `hpke` type appears in the public API.

use crate::card::{Card, card_hash};
use crate::encoding::{Field, msg, sha256, split_msg};
use crate::keys::{KemPublicKey, KemSecretKey, SIGNATURE_LEN, Signature, SigningKey, VerifyingKey};
use crate::{Error, TAG_CARD};
use hpke::aead::AesGcm256;
use hpke::kdf::HkdfSha256;
use hpke::kem::DhP256HkdfSha256;
use hpke::{Deserializable, Kem as KemTrait, OpModeR, OpModeS, Serializable};

type Kem = DhP256HkdfSha256;

/// An HPKE envelope: the encapsulated key (65 bytes) and the ciphertext (plaintext + 16).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Envelope {
    /// Encapsulated key.
    pub enc: Vec<u8>,
    /// Ciphertext with the GCM tag.
    pub ct: Vec<u8>,
}

/// The routing metadata a receiver expects for an envelope.
#[derive(Clone, Copy, Debug)]
pub struct CardContext<'a> {
    /// Inbox ID.
    pub inbox_id: &'a str,
    /// Sender ID.
    pub sender_id: &'a str,
    /// Request ID.
    pub request_id: &'a str,
    /// Expiry, Unix seconds.
    pub expires_at: u64,
}

/// A sealed card, with the exact bytes that were signed.
#[derive(Clone, Debug)]
pub struct SealedCard {
    /// The exact card bytes.
    pub card_bytes: Vec<u8>,
    /// SHA-256 of the card bytes.
    pub card_hash: [u8; 32],
    /// The envelope to send.
    pub envelope: Envelope,
}

/// A card that passed every check.
#[derive(Clone, Debug)]
pub struct OpenedCard {
    /// The parsed card.
    pub card: Card,
    /// The exact bytes received.
    pub card_bytes: Vec<u8>,
    /// SHA-256 of the card bytes.
    pub card_hash: [u8; 32],
}

/// `msg("ripcord-card-v1", inbox_id, sender_id, sha256(card_bytes))`.
pub fn card_signing_message(inbox_id: &str, sender_id: &str, card_bytes: &[u8]) -> Vec<u8> {
    msg(&[
        Field::Str(TAG_CARD),
        Field::Str(inbox_id),
        Field::Str(sender_id),
        Field::Bytes(&sha256(card_bytes)),
    ])
}

/// Signs a card: `sig_s`.
pub fn sign_card(
    key: &SigningKey,
    inbox_id: &str,
    sender_id: &str,
    card_bytes: &[u8],
) -> Signature {
    key.sign(&card_signing_message(inbox_id, sender_id, card_bytes))
}

/// Verifies `sig_s` over the exact card bytes.
pub fn verify_card_signature(
    key: &VerifyingKey,
    inbox_id: &str,
    sender_id: &str,
    card_bytes: &[u8],
    signature: &Signature,
) -> Result<(), Error> {
    key.verify(
        &card_signing_message(inbox_id, sender_id, card_bytes),
        signature,
    )
}

/// HPKE `info`: `msg("ripcord-card-v1", inbox_id, sender_id)`.
pub fn card_info(inbox_id: &str, sender_id: &str) -> Vec<u8> {
    msg(&[
        Field::Str(TAG_CARD),
        Field::Str(inbox_id),
        Field::Str(sender_id),
    ])
}

/// HPKE `aad`: `msg(request_id, expires_at)`.
pub fn card_aad(request_id: &str, expires_at: u64) -> Vec<u8> {
    msg(&[Field::Str(request_id), Field::U64(expires_at)])
}

/// The HPKE plaintext: `msg(card_bytes, sig_s)`.
pub fn frame_plaintext(card_bytes: &[u8], signature: &Signature) -> Vec<u8> {
    msg(&[
        Field::Bytes(card_bytes),
        Field::Bytes(&signature.to_bytes()),
    ])
}

/// Splits the HPKE plaintext: exactly two fields, the second a 64-byte signature.
pub fn unframe_plaintext(plaintext: &[u8]) -> Result<(Vec<u8>, Signature), Error> {
    const BAD: Error = Error::Malformed("frame");
    let fields = split_msg(plaintext).map_err(|_| BAD)?;
    let [card, sig] = fields.as_slice() else {
        return Err(BAD);
    };
    if sig.len() != SIGNATURE_LEN {
        return Err(BAD);
    }
    let signature = Signature::from_bytes(sig).map_err(|_| BAD)?;
    Ok((card.to_vec(), signature))
}

/// Seals `plaintext` to `recipient` (RFC 9180 base mode, single shot) with the given RNG.
pub fn hpke_seal_with_rng(
    recipient: &KemPublicKey,
    info: &[u8],
    aad: &[u8],
    plaintext: &[u8],
    rng: &mut impl rand_core::CryptoRng,
) -> Result<Envelope, Error> {
    let pk = <Kem as KemTrait>::PublicKey::from_bytes(&recipient.to_sec1())
        .map_err(|_| Error::EncryptFailed)?;
    let (enc, ct) = hpke::single_shot_seal_with_rng::<AesGcm256, HkdfSha256, Kem>(
        &OpModeS::Base,
        &pk,
        info,
        plaintext,
        aad,
        rng,
    )
    .map_err(|_| Error::EncryptFailed)?;
    Ok(Envelope {
        enc: enc.to_bytes().to_vec(),
        ct,
    })
}

/// Opens an envelope; `DecryptFailed` for any failure, including a malformed `enc`.
pub fn hpke_open(
    recipient: &KemSecretKey,
    info: &[u8],
    aad: &[u8],
    envelope: &Envelope,
) -> Result<Vec<u8>, Error> {
    let scalar = recipient.to_scalar();
    let sk =
        <Kem as KemTrait>::PrivateKey::from_bytes(&*scalar).map_err(|_| Error::DecryptFailed)?;
    let enc = <Kem as KemTrait>::EncappedKey::from_bytes(&envelope.enc)
        .map_err(|_| Error::DecryptFailed)?;
    hpke::single_shot_open::<AesGcm256, HkdfSha256, Kem>(
        &OpModeR::Base,
        &sk,
        &enc,
        info,
        &envelope.ct,
        aad,
    )
    .map_err(|_| Error::DecryptFailed)
}

/// Signs, frames and seals a card with the OS RNG.
pub fn seal_card(
    sender: &SigningKey,
    recipient: &KemPublicKey,
    inbox_id: &str,
    sender_id: &str,
    card: &Card,
) -> Result<SealedCard, Error> {
    seal_card_with_rng(
        sender,
        recipient,
        inbox_id,
        sender_id,
        card,
        &mut rand_core::UnwrapErr(getrandom::SysRng),
    )
}

/// Like [`seal_card`] with a caller-supplied RNG.
pub fn seal_card_with_rng(
    sender: &SigningKey,
    recipient: &KemPublicKey,
    inbox_id: &str,
    sender_id: &str,
    card: &Card,
    rng: &mut impl rand_core::CryptoRng,
) -> Result<SealedCard, Error> {
    let card_bytes = card.to_bytes()?;
    let signature = sign_card(sender, inbox_id, sender_id, &card_bytes);
    let plaintext = frame_plaintext(&card_bytes, &signature);
    let envelope = hpke_seal_with_rng(
        recipient,
        &card_info(inbox_id, sender_id),
        &card_aad(&card.request_id, card.expires_at),
        &plaintext,
        rng,
    )?;
    Ok(SealedCard {
        card_hash: card_hash(&card_bytes),
        card_bytes,
        envelope,
    })
}

/// Opens and verifies a card, in this order: HPKE open, unframe, signature (before any
/// JSON parsing), card parse, envelope match, expiry. A card at exactly `expires_at` is valid.
pub fn open_card(
    recipient: &KemSecretKey,
    sender: &VerifyingKey,
    ctx: &CardContext<'_>,
    envelope: &Envelope,
    now: u64,
) -> Result<OpenedCard, Error> {
    let plaintext = hpke_open(
        recipient,
        &card_info(ctx.inbox_id, ctx.sender_id),
        &card_aad(ctx.request_id, ctx.expires_at),
        envelope,
    )?;
    let (card_bytes, signature) = unframe_plaintext(&plaintext)?;
    verify_card_signature(sender, ctx.inbox_id, ctx.sender_id, &card_bytes, &signature)?;
    let card = Card::from_bytes(&card_bytes)?;
    if card.request_id != ctx.request_id {
        return Err(Error::EnvelopeMismatch("request_id"));
    }
    if card.expires_at != ctx.expires_at {
        return Err(Error::EnvelopeMismatch("expires_at"));
    }
    if now > card.expires_at {
        return Err(Error::Expired);
    }
    Ok(OpenedCard {
        card_hash: card_hash(&card_bytes),
        card,
        card_bytes,
    })
}
