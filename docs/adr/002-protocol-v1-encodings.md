# ADR-002: The encodings of protocol v1

## Status

Accepted.

## Context

The Rust, Swift and TypeScript implementations must share one encoding for
keys, signatures, IDs and framing. `protocol/SPEC.md` makes them normative and
the test vectors pin them; this record says why they are what they are.

## Decision

- **Public keys are 65-byte SEC1 uncompressed points** (`04 || X || Y`), and
  anything else is rejected. This is what CryptoKit `x963Representation`,
  WebCrypto `raw` and HPKE `SerializePublicKey` all use, so no implementation
  converts.
- **Signatures are 64-byte `r || s`.** CryptoKit `rawRepresentation` and
  WebCrypto produce this form; DER needs a converter on every side.
- **ECDSA P-256 runs over SHA-256 of the message bytes.** The signer hashes and
  no caller passes a pre-hash, so a pre-hashed value can never be signed by
  mistake.
- **Rust signs deterministically (RFC 6979)** so vectors are reproducible.
  Verifiers accept high and low S, because CryptoKit and the Secure Enclave
  emit both (14 and 11 of 32 signatures in ADR-001 had a high S).
- **IDs** are 1 to 64 characters from `[A-Za-z0-9_-]`, entering `msg()` as ASCII
  bytes. This is the base64url alphabet, so a 16-byte `request_id` is valid
  as is, and it needs no escaping in URLs.
- **Base64url has no padding and decoding is strict**, so one value has one
  encoding and a card or URI cannot be re-spelled without notice.
- **Timestamps are Unix seconds (u64)**, matching APNs expiration.
- **The pairing code** is
  `u32::from_be_bytes(SHA-256(msg("ripcord-pair-code-v1", transcript))[0..4]) % 1_000_000`
  as six digits, shown as `536 990`. A dedicated tag keeps it separate from
  every other hash of the transcript.
- **Plaintext framing is `msg(card_bytes, sig_s)`.** It reuses `msg()`, so one
  parser covers the format, and the signature length is checked on parse.
- **Integer fields are length-prefixed** (length 8), because `msg()` treats every
  field the same way. This keeps the parser free of a type switch.
- **`getrandom` replaces `rand`.** It is the OS source `rand` wraps and is
  already in hpke's dependency tree, which keeps the audit surface smaller.
- **Vectors use hex** for every byte string, so no vector depends on a base64
  implementation.

## Consequences

- SPEC.md sections 2 to 7 state these rules as normative, and the vectors pin
  them.
- Any other key or signature encoding is an error, not a fallback.
- Swift and TypeScript implementations convert nothing for keys and
  signatures.
- Changing any of these later needs a new version tag (`-v2`).

## Alternatives

- Compressed points: 33 bytes, but CryptoKit's HPKE and `x963Representation`
  use uncompressed, so a conversion would be needed in every client.
- DER signatures: universal in libraries, but variable length and malleable in
  encoding, and every client would convert.
- JSON canonicalization instead of signing exact bytes: rejected, because receivers
  hash the bytes they received.
- The `rand` crate: more dependencies for the same OS source.
