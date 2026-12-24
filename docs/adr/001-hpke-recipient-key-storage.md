# ADR-001: Where the HPKE recipient key `dk_kem` lives

## Status

Accepted.

## Context

`dk_kem` is the phone's P-256 key-agreement key: the HPKE recipient key that
decrypts cards. The notification extension must be able to use it while the
phone is locked (after first unlock). The Secure Enclave is the best place for
it, if CryptoKit's HPKE accepts such a key; a software key in the keychain is
the fallback. An experiment (`spikes/s2-hpke`) had to show that, and also that
CryptoKit's HPKE and the Rust `hpke` crate work together on the protocol's
suite and that signatures CryptoKit writes verify in Rust.

## Evidence

Run on a Mac. `spikes/s2-hpke/crosscheck-vectors.sh` runs the experiment's
CryptoKit half against the test vectors, which the Rust library writes.

| Item | Version |
|---|---|
| macOS | 27.0.1 (Apple Silicon, arm64) |
| Xcode | 27.2 |
| Swift | 6.4.2 |
| rustc | 1.100.0 |
| hpke crate | 0.15.1 (`alloc`, `aes`, `nistp`) |
| p256 crate | 0.14.0 |

The harness binary was not code-signed and had no entitlements, and the Secure
Enclave checks passed.

```
S2-0 rust-kat PASS ok
S2-0 swift-kat PASS ok
S2-1 rust-to-swift PASS plaintext recovered (892 hex chars)
S2-2 swift-to-rust PASS plaintext recovered (892 hex chars)
S2-3 rust-to-enclave PASS plaintext recovered via Secure Enclave key
S2-4 signatures-software PASS verified 32/32 high_s=14
S2-4 signatures-enclave PASS verified 32/32 high_s=11
S2 RESULT interop=PASS enclave_kem=PASS signatures=PASS
```

Notes on what each line proves:

- S2-0: both sides reproduce or open the RFC 9180 vector for suite
  0x0010/0x0001/0x0002 (mode 0). Rust used a fixed-output RNG to reproduce
  `enc` and `ct`; CryptoKit opened the RFC `ct` with the RFC `skRm`.
- S2-1 and S2-2: the Rust crate and CryptoKit interoperate in both
  directions, with `info` and `aad` taken from the protocol's known answers and
  the unlock card as plaintext. The ciphersuite is
  `HPKE.Ciphersuite.P256_SHA256_AES_GCM_256`.
- S2-3: Rust sealed to the public key of a
  `SecureEnclave.P256.KeyAgreement.PrivateKey` (after first unlock, this device
  only, `.privateKeyUsage`), and a new process restored the key from its
  `dataRepresentation` and opened the card.
- S2-4: ECDSA P-256 signatures from CryptoKit (`rawRepresentation`, 64 bytes
  `r || s`) verify in Rust for both software and Secure Enclave keys. Both
  sets contained high-S signatures (14 and 11 of 32), so Rust verifiers must
  accept high S.

This is a macOS result. Whether an iPhone's extension can use the key while the
phone is locked shows only on an iPhone.

## Decision

`dk_kem` is a
`SecureEnclave.P256.KeyAgreement.PrivateKey` created with
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and `.privateKeyUsage`.
The wire format is the same as for a software key, so the Rust core is
unaffected.

## Consequences

- The app stores the key's `dataRepresentation` in the shared keychain access group
  so the app and the notification extension can both restore it.
- Where the extension can't decrypt, the alert keeps its generic text and the
  app shows the card. The software-key fallback stays available because the
  wire format does not change.
- A Secure Enclave key cannot be backed up or moved; a new phone pairs again.

## Alternatives

- A software P-256 key in the keychain (the fallback): works, but the
  private key is extractable by anything that can read the keychain item.
  Rejected while the Secure Enclave key works.
- A hand-built HPKE recipient on the enclave's raw ECDH output: rejected as
  custom cryptography when CryptoKit already accepts the Secure Enclave key as
  an HPKE recipient.
