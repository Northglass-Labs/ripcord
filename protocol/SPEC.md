# Ripcord protocol, version 1

## 1. Conventions

The key words MUST, MUST NOT, SHOULD, SHOULD NOT and MAY are to be read as
described in RFC 2119 and RFC 8174, when and only when they appear in capitals.

- A byte string is a finite sequence of octets. `a || b` is concatenation.
- Hexadecimal in this document is lowercase.
- Sections 2 to 9 and 11 are normative. Section 10 is informative.
- Versioning: every domain tag ends in `-v1`, and a receiver MUST reject any
  version it does not know. This document defines version 1 only.

## 2. Encoding

### 2.1 `msg()`

`msg(f1, f2, ..., fn)` is the concatenation of its fields, each written as a
4-byte big-endian unsigned length followed by the field's bytes. `msg()` with
no fields is the empty byte string.

- A string field is its UTF-8 bytes. Strings are never Unicode-normalized.
- An integer field is a u64 written as 8 big-endian bytes, and it is itself a
  length-prefixed field of length 8.
- A byte field is its bytes unchanged.

Worked example: `msg("ab", 1)` is
`00000002 6162 00000008 0000000000000001`, that is
`000000026162000000080000000000000001`. The empty string as one field,
`msg("")`, is `00000000`.

### 2.2 Parsing

A receiver that splits a `msg()` MUST check bounds before it slices or
allocates. A partial length prefix (fewer than 4 bytes left) is an error. A
length that overruns the remaining bytes is an error, including a length such
as `ffffffff`. Where the number of fields is fixed, trailing bytes and a wrong
field count are errors.

### 2.3 Other encodings

- **Base64url** is RFC 4648 section 5 without padding. Decoding is strict: no
  `=` padding, no `+` or `/`, no whitespace, and the unused trailing bits MUST
  be zero. Any other input is an error.
- **IDs** (`inbox_id`, `sender_id`, `request_id`, `pairing_id`) are 1 to 64
  characters from `[A-Za-z0-9_-]` and enter `msg()` as their ASCII bytes.
  A `request_id` is the base64url form of 16 random bytes (22 characters).
- **Timestamps** are Unix seconds as a u64.
- **Hashes** are SHA-256 (FIPS 180-4), 32 bytes.

## 3. Keys and algorithms

### 3.1 Key roles

All keys are P-256. A phone keeps one key set per hub.

| Key | Where | Use |
|---|---|---|
| `dk_sig` | Phone, Secure Enclave signing key, non-exportable, usable when unlocked | Signs answers to cards whose `auth` is `unlock` |
| `dk_sig_strict` | Phone, Secure Enclave signing key that requires current Face ID enrolment for each use | Signs answers to cards whose `auth` is `biometric` |
| `dk_kem` | Phone, Secure Enclave key-agreement key (`SecureEnclave.P256.KeyAgreement.PrivateKey`), usable after first unlock, this device only (ADR-001) | HPKE recipient: decrypts cards |
| `sk_sig` | Sender machine, signing key in a file that only its user can read (mode 0600) | Signs cards (`sig_s`) |
| Bearer tokens | Hub and relay, 256-bit random, stored as SHA-256 hashes | Routing and authentication only |

Where `dk_kem` is stored does not change the wire format: an implementation
with a software key interoperates with one that uses the Secure Enclave.

### 3.2 Encodings

- A **public key** is a 65-byte SEC1 uncompressed point: `04 || X || Y`, with
  `X` and `Y` as 32-byte big-endian integers. The point MUST be on the curve.
  Any other encoding (compressed, hybrid, wrong length, missing prefix, the
  point at infinity) MUST be rejected.
- A **private scalar** is 32 bytes, big-endian, in `[1, n-1]`. It appears in
  this specification's test vectors only; it is never sent.
- A **signature** is 64 bytes, `r || s`, each a 32-byte big-endian integer in
  `[1, n-1]`. Any other length or range MUST be rejected.

### 3.3 Signatures

ECDSA over P-256 with SHA-256, applied to the message bytes: the signer
hashes, and no caller passes a pre-hash. Signers SHOULD be deterministic
(RFC 6979); the Rust implementation is, and its vectors depend on it.
Verifiers MUST accept both high and low S, because CryptoKit and the Secure
Enclave emit both.

### 3.4 HPKE

Cards are encrypted with HPKE (RFC 9180) in base mode with a single-shot
message (sequence number 0):

| Parameter | Value |
|---|---|
| Mode | `mode_base` (0x00) |
| KEM | 0x0010, DHKEM(P-256, HKDF-SHA256) |
| KDF | 0x0001, HKDF-SHA256 |
| AEAD | 0x0002, AES-256-GCM |

- The encapsulated key `enc` is a 65-byte SEC1 point (`SerializePublicKey`).
- The ciphertext `ct` is the plaintext length plus 16 bytes (the GCM tag).
- The sender's ephemeral key is `DeriveKeyPair` of 32 random bytes, so a
  fixed-output RNG reproduces the RFC 9180 vectors.
- `info` and `aad` are given in section 6.

### 3.5 Bearer tokens

Hub and relay bearer tokens are used for routing and authentication only. No
decision rests on one: a card is authentic because of `sig_s`, and an answer is
authentic because of `sig_d`.

## 4. Pairing

Pairing links one sender (a CLI installation) and one phone through a hub.

### 4.1 Flow

1. The sender asks the hub for a pairing slot and receives `pairing_id`. It
   generates a 32-byte `pairing_secret`, which is never sent to the hub, and
   shows the invite URI (section 4.2) as a QR code.
2. The phone scans it. The first time it sees this hub it creates that hub's
   key set (`dk_sig`, `dk_sig_strict`, `dk_kem`) and obtains a push capability
   for the new inbox. It posts its three public keys, either its existing
   `device_token` (to join its inbox) or the new inbox's push capability, a
   `device_name`, and `mac = HMAC-SHA256(pairing_secret, transcript)`. The keys
   always travel inside the MAC, so the sender learns them authentically.
3. The sender waits for that response, verifies the MAC (section 4.4), then
   shows the device name and the six-digit code and asks the user to confirm
   ("Pair <device> (code 536 990)? [y/N]"). The phone shows the same code. A
   QR code photographed and used by someone else's phone shows a different
   code here.
4. On yes, the sender posts `confirm = HMAC-SHA256(pairing_secret, "confirm" || transcript)`.
   The phone verifies it and stores `spk` as a trusted sender for that inbox.
   The hub returns `inbox_id`, `sender_id` and a `sender_token` to the sender,
   and a `device_token` to a new inbox. These tokens are for routing only.
5. A pairing slot is single-use and expires after 10 minutes. The hub
   enforces both.

The hub never sees `pairing_secret`, so it cannot substitute keys.

### 4.2 Invite URI

```
ripcord://pair?v=1&hub=<hub>&p=<pairing_id>&s=<secret>&spk=<sender_pubkey>
```

`hub` is a canonical hub URL, `p` is an ID, `s` is the base64url form of the 32
secret bytes, and `spk` is the base64url form of the sender's 65-byte public
key. Example (the secret is the bytes `00 01 ... 1f`):

```
ripcord://pair?v=1&hub=https://hub.example.com&p=pairing-0001&s=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&spk=BDSUeLbTqaI6EXGN03Cz_FP3o3OPkzZwPHV4SLHmLDt5YZhr1NFyUR9F7QKE5dWN3c8slhFqMM-QRPTZEqyYy3k
```

A **canonical hub URL** is `https://<host>[:<port>]`, or `http://localhost[:<port>]`
or `http://127.0.0.1[:<port>]` for local tests only. The host is dot-separated
labels of 1 to 63 characters from `[a-z0-9-]`, each starting and ending with a
letter or digit. The port is 1 to 65535 with no leading zero. Nothing else is
allowed: no uppercase, path, trailing slash, query, user information, IPv6
literal or other scheme. Such URLs never need percent-encoding inside the QR,
and the transcript uses the string exactly.

A receiver parses the URI with these checks, in order, and stops at the first
failure:

1. The URI starts with `ripcord://pair?`, else error `uri`.
2. It contains no `#`, `%`, `+` or whitespace, else `uri`.
3. It splits on `&` into `key=value` pairs (split at the first `=`). Every key
   and value is non-empty and no key repeats, else `uri`.
4. `v` is present, else `uri`; it equals `1`, else unsupported version.
5. The keys are exactly `v`, `hub`, `p`, `s` and `spk`, else `uri`.
6. `hub` is canonical, else `hub`.
7. `p` is a valid ID, else `p`.
8. `s` decodes strictly to exactly 32 bytes, else `s`.
9. `spk` decodes strictly, else `spk`, and is a valid public key, else invalid key.

### 4.3 Transcript

```
transcript = msg("ripcord-pair-v1", pairing_id, hub_url, spk,
                 device_sig_pub, device_sig_strict_pub, device_kem_pub)
```

The keys are the 65-byte SEC1 encodings. The transcript of the vector inputs
(`pairing_id` = `pairing-0001`, hub `https://hub.example.com`) is 338 bytes
with SHA-256 `ab3429abc0bb003189d07b1d11c9794a06d30cfbef9a4055669790385373ed24`.
`device_name` is not in the transcript (see section 10).

### 4.4 MACs

- `pairing_mac = HMAC-SHA256(pairing_secret, transcript)`, sent by the phone.
- `confirm_mac = HMAC-SHA256(pairing_secret, "confirm" || transcript)`, sent by
  the sender. The prefix is the 7 ASCII bytes `confirm`.

Both MACs MUST be verified in constant time. A MAC of the wrong length is a
failure. With the vector secret, `pairing_mac` is
`bfd66411d37ed929a2dc676f075cd4b9dd3d35da6596e07e016db5e110ef2027` and
`confirm_mac` is `85ebb52f9ddc0973d26d46a09f3ab9e083b95d90fe584d0fd4f08a513da1f38c`.

### 4.5 Pairing code

```
code = u32_be(SHA-256(msg("ripcord-pair-code-v1", transcript))[0..4]) mod 1000000
```

written as six decimal digits with leading zeros and displayed in two groups
of three, for example `536 990`. The vector transcript gives `536990`.

## 5. The card

### 5.1 Format

A card is a UTF-8 JSON object of at most 2048 bytes. The limit counts bytes,
not characters. Receivers hash and verify the exact bytes they received and
MUST NOT re-serialize a card before verifying it.

JSON rules:

- Unknown fields are ignored (forward compatibility).
- `v` is read first. A receiver that finds a `v` other than 1 stops with an
  unsupported-version error before it interprets any other field.
- Senders MUST NOT emit duplicate keys. Receivers SHOULD reject them (the Rust
  core does). This is SHOULD because the sender is trusted, the signature
  covers the exact bytes, and not every platform JSON parser detects
  duplicates.

| Field | JSON type | Required | Rule |
|---|---|---|---|
| `v` | number | yes | MUST be 1 |
| `kind` | string | yes | `approval` or `notice` |
| `request_id` | string | yes | base64url (strict) of exactly 16 bytes |
| `title` | string | yes | not empty after trimming whitespace |
| `body` | string | no | free text |
| `fields` | array of `{k, v}` strings | no | omitted when empty |
| `severity` | string | yes | `info`, `warning` or `critical` |
| `actions` | array of `{id, label, style}` | yes | always present; `[]` for notices; `style` is `default` or `destructive` |
| `auth` | string | yes | `none`, `unlock` or `biometric` |
| `source` | object `{sender}` | no | describes the sender |
| `created_at` | number | yes | Unix seconds, u64 |
| `expires_at` | number | yes | Unix seconds, u64 |

The Rust writer emits fields in the order of this table with no whitespace.
Other writers may use any order; the signature covers whatever bytes were sent.

### 5.2 Validation

A receiver checks, in this order, and stops at the first failure. The error is
`invalid card` with the reason code, except where noted.

1. Size is at most 2048 bytes, else `size`.
2. The bytes parse as JSON with an integer `v`, else `json`; `v` is 1, else
   unsupported version.
3. The full object parses (types, enum values, required fields, no duplicate
   keys, valid UTF-8), else `json`.
4. The rules below.

| Rule | Reason |
|---|---|
| `v` is 1 | unsupported version |
| `request_id` decodes strictly to 16 bytes | `request_id` |
| `title` is not blank | `title` |
| approval: `actions` are exactly `approve` then `deny`, with non-blank labels | `approval_actions` |
| approval: `auth` is not `none` | `approval_auth` |
| approval with `severity` `critical`: `auth` is `biometric` | `critical_auth` |
| notice: `actions` is empty | `notice_actions` |
| notice: `auth` is `none` | `notice_auth` |
| `expires_at` is greater than `created_at` | `expiry` |

**Receiver display rule.** Validation and verification use the bytes as sent;
the rule below changes only what a receiver shows. A receiver renders each
character in the set below as `⟨U+XXXX⟩` (capital hex, at least four digits)
in the title, body, field keys and field values, wherever it shows them (a
notification, a list row, the card itself). Newline and tab stay in the body;
the title, field keys and field values are single-line, so there they are
replaced too. The rule is idempotent: its output contains no character of the
set. Signatures, hashes and stored card bytes are never computed over the
rendered text.

The set: U+0000 to U+001F, U+007F to U+009F, U+00AD, U+061C, U+180E, U+200B,
U+200E, U+200F, U+2028, U+2029, U+202A to U+202E, U+2060 to U+2064, U+2066 to
U+2069, U+FEFF, U+FFF9 to U+FFFB, and the tag characters U+E0000 to U+E007F.
U+200C and U+200D are not in the set: scripts and emoji need them. A title that
passes the `title` rule yet is made only of characters in the set is shown as
their `⟨U+XXXX⟩` forms, so it is never empty on screen.

`critical` implies `biometric`. Version 1 approvals have exactly the actions
`approve` and `deny`, so they map onto fixed notification categories; custom
action sets are reserved for a later version.

### 5.3 iOS notification categories

| Card | Category |
|---|---|
| approval, `auth` `unlock` | `RIPCORD_APPROVE_UNLOCK`: Approve (authentication required) and Deny (destructive) |
| approval, `auth` `biometric` | `RIPCORD_APPROVE_BIOMETRIC`: Review (opens the app) and Deny |
| notice | `RIPCORD_NOTICE` |

### 5.4 Examples

Unlock approval (446 bytes, SHA-256 `7c5789a73e40c8af00490780da5fc6f6106cf3fdeabda3cae4030f1dcdc372fa`):

```json
{"v":1,"kind":"approval","request_id":"AAECAwQFBgcICQoLDA0ODw","title":"Deploy café-api to production","body":"All the tests have run.","fields":[{"k":"Agent","v":"Claude"},{"k":"In","v":"~/code/web/cafe-api"}],"severity":"warning","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"unlock","source":{"sender":"studio mac"},"created_at":1795581172,"expires_at":1795581472}
```

Biometric approval (321 bytes, SHA-256 `f2bf77f8f1f0c037cd41ee09db62ad15bbb87044eab2aebfd0b7b25b60f55079`):

```json
{"v":1,"kind":"approval","request_id":"EBESExQVFhcYGRobHB0eHw","title":"Delete branch release/2026 on example/repo","severity":"critical","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"biometric","created_at":1795581172,"expires_at":1795581472}
```

Notice (188 bytes, SHA-256 `603b3f862e2b7db7dfbdb1e3fed4d2252351bcb0f5de381883c55db23ade4087`):

```json
{"v":1,"kind":"notice","request_id":"ICEiIyQlJicoKSorLC0uLw","title":"Nightly backup finished","severity":"info","actions":[],"auth":"none","created_at":1795581172,"expires_at":1795667572}
```

## 6. Sending a card

### 6.1 Sender steps

1. Build the card (section 5) and serialize it to `card_bytes`. These exact
   bytes are signed, encrypted and later verified.
2. Sign: `sig_s = ECDSA-P256-SHA256(sk_sig, signing_message)` where

   ```
   signing_message = msg("ripcord-card-v1", inbox_id, sender_id, sha256(card_bytes))
   ```

   For the unlock vector card the 79-byte message is
   `0000000f726970636f72642d636172642d763100000007696e626f782d310000000873656e6465722d31000000207c5789a73e40c8af00490780da5fc6f6106cf3fdeabda3cae4030f1dcdc372fa`.
3. Frame the plaintext: `plaintext = msg(card_bytes, sig_s)`. For the unlock
   card this is 518 bytes: `000001be`, the 446 card bytes, `00000040`, the 64
   signature bytes.
4. Encrypt to the inbox's `device_kem_pub` with HPKE (section 3.4), where

   ```
   info = msg("ripcord-card-v1", inbox_id, sender_id)
   aad  = msg(request_id, expires_at)
   ```

   The vector values are
   `info = 0000000f726970636f72642d636172642d763100000007696e626f782d310000000873656e6465722d31` and
   `aad = 0000001641414543417751464267634943516f4c4441304f447700000008000000006b066620`
   (`request_id` `AAECAwQFBgcICQoLDA0ODw`, `expires_at` 1795581472).
5. The envelope is `{enc, ct}`: `enc` is 65 bytes and `ct` is the plaintext
   length plus 16. The sender posts it to the hub (section 8).

The sender MUST validate the card before signing it. Because `info` and `aad`
bind the routing metadata, a hub that relabels the sender, the inbox, the
request ID or the expiry makes decryption fail.

### 6.2 Receiver procedure

A receiver (the phone) holds the metadata it was given (`inbox_id`,
`sender_id`, `request_id`, `expires_at`), `dk_kem`, and the paired sender key
`spk` for that inbox. It checks, in this order, and stops at the first failure:

| Step | Check | Failure |
|---|---|---|
| 1 | HPKE open with `info` and `aad` rebuilt from the metadata | decrypt failed (also for a malformed `enc`) |
| 2 | The plaintext is exactly two `msg()` fields and the second is 64 bytes | malformed `frame` |
| 3 | `sig_s` verifies over the card bytes with `spk`, before any JSON is parsed | bad signature |
| 4 | The card parses and passes section 5 | invalid card, or unsupported version |
| 5 | `card.request_id` equals the metadata, then `card.expires_at` equals the metadata | envelope mismatch (`request_id` or `expires_at`) |
| 6 | `now` is at most `expires_at` | expired |

A card at exactly `expires_at` is valid; one second later it is not. A card
that fails any step is shown as "Ripcord blocked an unverified request"
with no card content, and is logged in the app.

### 6.3 Bytes, not objects

Receivers hash and verify the bytes they received and MUST NOT re-serialize
the card. A card re-written by another JSON writer (sorted keys, different
spacing) has a different hash and fails step 3.

## 7. Answering

### 7.1 The signed message

The phone signs

```
D = msg("ripcord-decision-v1", inbox_id, sender_id, request_id,
        sha256(card_bytes), action_id, decided_at, expires_at)
```

with ECDSA P-256 over SHA-256 (section 3.3). `decided_at` is the phone's
clock, in Unix seconds. `D` binds the answer to one card (by hash), one
request, one inbox and sender, and the card's expiry, so a hub cannot flip an
answer or replay it onto another request. Vector values for the unlock card
(`approve`, decided 1795581200) are in section 9.

### 7.2 Which key answers

| Card `auth` | Key |
|---|---|
| `unlock` | `dk_sig` (`std`) or `dk_sig_strict` (`strict`) |
| `biometric` | `dk_sig_strict` (`strict`) only |

### 7.3 Wire form

The phone posts this JSON object to the hub, with fields in this order and
`sig_d` the base64url form of the 64-byte signature (86 characters):

```json
{"action_id":"approve","decided_at":1795581200,"key":"std","sig_d":"..."}
```

`key` is `std` or `strict`. The hub stores the first decision and refuses any
later one, or any decision after `expires_at` (section 8).

### 7.4 Sender verification

The sender verifies, in this order, and stops at the first failure:

1. The card is an approval and has an action with `action_id`, else unknown
   action (a notice always fails here).
2. A `biometric` card answered with key `std` fails as wrong key for auth.
3. `decided_at` is at most `expires_at` (equal is valid), else decided after
   expiry.
4. `sig_d` decodes strictly to a valid 64-byte signature, else malformed
   `sig_d`.
5. The signature over `D` verifies with the phone's `dk_sig` public key for
   `std`, or `dk_sig_strict` for `strict`, else bad signature.

The sender uses the card hash and card bytes it signed itself, and the phone
keys it paired with for that inbox. `approved` is true exactly when
`action_id` is `approve`.

### 7.5 Invalid answers and several inboxes

Anything invalid counts as no answer, and the CLI warns loudly. A sender paired
with several phones asks every inbox and takes the first valid answer; it
then cancels the request in the other inboxes.

### 7.6 CLI exit codes and output

| Exit code | Meaning |
|---|---|
| 0 | approved |
| 1 | denied, or a non-approve action |
| 2 | timed out |
| 3 | hub or relay unavailable, a configuration error, or invalid input (an invalid card) |
| 4 | an invalid or unverifiable answer arrived |
| 5 | pending: no answer yet, and the card is still open (since 1.1) |

A usage error (an unknown option, a missing argument, a value out of range)
also exits 3, never the 2 that a command-line parser would choose, because 2
means "timed out". A usage error prints nothing on stdout, so the one JSON
object below is printed once the command has started. Subcommands take no
`-h` or `--help` flag, because a title that starts with `-h` would be read as a
request for help and exit 0 without asking anyone; help for a subcommand is
`ripcord help <command>`. Only `ripcord --help` and `ripcord --version` exit
0 without acting.

A caller that passes untrusted text MUST put `--` before the title and pass
options in the joined form, `--body=TEXT`, `--reason=TEXT` and
`--field=KEY=VALUE`, so that the text cannot be read as an option. An integrator SHOULD treat only exit 0
together with `"decision":"approved"` as approval.

`ripcord ask --json` prints exactly one JSON object, on one line, on stdout,
with these seven keys in this order (1.0 printed the first six):

| Key | Value |
|---|---|
| `decision` | `approved` (exit 0), `denied` (exit 1), `timeout` (exit 2), `invalid` (exit 4), `unavailable` (exit 3) or `pending` (exit 5) |
| `action_id` | the `action_id` of the verified decision, or `null` |
| `device` | the name of the phone that answered, or that sent the invalid answer, or `null` |
| `waited_ms` | milliseconds from the moment the request had been sent to every reachable phone to the outcome; 0 when nothing was sent |
| `request_id` | the request ID, once a hub has accepted the request, else `null` |
| `error` | `null`, or one of `invalid_answer`, `not_paired`, `bad_config`, `invalid_card`, `hub_unavailable` |
| `grant` | `null`, or `{"scope": SCOPE, "until": END}` when the call reports an approval under a grant (below), `END` in Unix seconds |

Progress messages and warnings go to stderr, never to stdout. Exit 0 means a
verified approval and nothing else: a missing, malformed or unverifiable answer
is never exit 0.

The options below (since 1.1) change only what the CLI does with the cards,
envelopes and answers of sections 5 to 8. The wire protocol is unchanged: a
hub, a relay or a phone sees nothing new.

**Carrying on (`--wait SECONDS`).** `--wait` bounds how long this call waits
for an answer, from 1 second up to `--timeout`; a larger value is a usage
error, and no card is sent. When the wait ends before an answer, the call
exits 5 with `"decision":"pending"`, and the card stays open and answerable
until `--timeout`: the CLI never withdraws it. Without `--wait`, the call waits
until `--timeout`, as in 1.0. A call keeps to its wait even when the hub can be
reached only by the long poll.

**The reason (`--reason TEXT`).** `--reason` is the caller's own account of why
it asks, in one line: 1 to 200 characters, not blank, with no control
characters or line separators (U+2028, U+2029); anything else is a usage
error, and no card is sent. The CLI
writes it into the body as the line `Why: TEXT`, after a grant's line (below)
and before `--body`. It is the one part of the card that a re-attach leaves
out.

**Re-attaching (`--key TEXT`).** `--key` names one exact request for the
caller; the key is any non-empty string. The CLI keeps each keyed request (its
card bytes, the inboxes it went to, its expiry and what became of it) in its
state folder, and forgets it a day after the request ends. A later `ask` with
the same key sends no new card while that request is open and the card this
call would send matches the stored one: the same title, body, fields,
severity, verification and grant, the reason aside. It looks for an answer in
each inbox, and if there is none it reports `pending` (exit 5) within
4 seconds, without waiting again. It verifies a late answer exactly as it
verifies a live one (section 7.4), against the stored card. An approval counts
once: the call that reports it marks the request used, and the next `ask` with
the key sends a new card. A deny stands for the key, whatever a later call's
card, until the request is forgotten. A request that ended unanswered, or
whose approval has been used, gets a new card, and so does a call whose card
differs from the open request's: an answer to one card is never reported for
another, and the new card becomes the key's request. A later call that words
its reason differently finds the open request, whose card keeps the first
reason. Several `ask` processes with one key send one card between
them, and at most one of them reports a given approval. A stored request never
counts as an approval by itself: only the hub's signed answer does, verified
when the call reads it.

**Hearing about a late answer (`ripcord wait --key TEXT`).** An `ask` that
exited 5 has left a request open. `wait` ends when that request is answered or
ends, so the caller hears about the answer without asking again and again. It
sends no card and changes nothing, neither on this computer nor at a hub. It
verifies the answer as a live one (section 7.4), against the stored card, and
prints one line about it. Its exit codes are those of `ask`: 0 when a verified
approval is there for the key's next `ask` to pick up, 1 for a deny (at once
when the deny is known already), 2 when the request ended without an answer, 3
when no request with the key is open or the state folder can't be read, and 4
when only an answer that failed verification arrived. It never exits 5. A
caller MUST NOT act on a `wait`: an approval counts once, and only an `ask`
counts it. That is why `wait` has no `--json`.

**Grants (`--grant SCOPE`, `--for DURATION`).** `--grant` asks for an approval
that covers SCOPE for a time. A scope matches `^[a-z0-9:._/-]{1,100}$` and is
compared exactly. `--for` is `Nm` or `Nh`, from 1 minute to 8 hours (`28800`
seconds), and 1 hour when left out; `--for` without `--grant`, a scope outside
the grammar or a longer duration is a usage error. The CLI writes the grant's
terms into the card ahead of the caller's text, so they are signed with it and
a caller can't push them off the notification: the body starts with the line
"Approving allows this for 1 hour." and the first two fields are `Allows: SCOPE`
and `For: 1 h`. A whole number of hours reads `N h` in the field and "N hours"
in the body line, and anything else `N min` and "N minutes"; one is "1 hour"
or "1 minute". While an approved grant for SCOPE is live,
`ask --grant SCOPE` answers at once without a card: exit 0, the grant's
`request_id` and `device`, `waited_ms` 0 and `grant` with the scope and its
end. A grant ends at the earlier of the phone's signed `decided_at` and the
moment this computer first saw the approval, plus the signed `For` duration, so
a phone clock running ahead can't lengthen it. The CLI verifies a stored
grant's card and answer again (section 7.4) each time it uses it.
`ripcord grant list` shows the live grants and their ends;
`ripcord grant revoke SCOPE` ends one, and `ripcord grant revoke --all` ends
them all, on this computer.

**Setting up (`ripcord setup [--hub URL] [--name TEXT]`, since 1.2).** `setup`
is for a person at a terminal; without one it exits 3 before it opens a slot.
It pairs as `ripcord pair` does (section 4), sends every paired phone one
ordinary approval that says it is a test, and offers instructions to the coding
agents it finds on the computer. It names each file first, adds them only after
a typed yes, and changes no other file. It exits 0 when it ran to its end,
whatever the person skipped, 1 when the pairing was declined, and 3 on a
failure, which includes a file that could not be written. Whatever guards
`ripcord pair` on a computer MUST guard `ripcord setup` too, because both
decide whose answers count.

## 8. Transport

This section is normative. It defines the HTTP interface of the hub and the
relay as built in `worker/` and tested there against the vectors
and an end-to-end run. The sender, the phone and any other hub or relay
implementation MUST follow it.

### 8.1 Inboxes, senders and phones

An inbox is one phone's mailbox on one hub. A phone gets an inbox the first
time it pairs with a hub and reuses it for every later sender on that hub. A
sender (one CLI installation) joins an inbox by pairing, and the hub gives it a
`sender_id` that is unique within that inbox. A sender paired with several
phones holds one link per inbox, posts one request to each, takes the first
valid answer, and cancels the others. Every request names its `sender_id`, and
`info` binds that ID and the inbox ID, so a hub cannot relabel a request.

The envelope `kind` is outside the HPKE `aad` and has no security effect,
because the phone acts on the signed card (section 10).

### 8.2 Tokens and identifiers

- A bearer token (`slot_token`, `device_token`, `sender_token`,
  `device_secret`, `push_cap`) is 32 random bytes in base64url, 43 characters.
  An ID the hub generates (`pairing_id`, `inbox_id`, `sender_id`) is 16 random
  bytes in base64url, 22 characters.
- A token travels only in `Authorization: Bearer <token>` (the scheme is
  matched without case, with one space), never in a URL. The one exception is
  the push capability: the hub sends `push_cap` in the body of the relay
  request, and keeps it as given, because it must present it.
- A server stores only `SHA-256(token)` as 64 lowercase hex characters and
  compares hashes in constant time. A path parameter that is not an ID
  (section 2.3) answers 404.
- `cap_id` is the SHA-256 of a `push_cap`, 64 hex characters. The relay names a
  capability by `cap_id`, so no capability ever sits in a URL.
- Bodies and responses are UTF-8 JSON. Unknown JSON fields are ignored; known
  fields MUST have exactly the stated type. Every response carries
  `Cache-Control: no-store` and `X-Content-Type-Options: nosniff`, and there are
  no CORS headers. A 204 has no body.
- An error is `{"error": "<code>", "message": "<one sentence>"}` with the
  status below. A 429 carries `Retry-After` in whole seconds (at least 1), a 405
  carries `Allow`.

| Status | Codes |
|---|---|
| 400 | `invalid_json`, `invalid_request`, `invalid_expiry`, `invalid_decision` |
| 401 | `unauthorized` |
| 403 | `sender_mismatch` |
| 404 | `not_found`, `unknown_cap` |
| 405 | `method_not_allowed` |
| 409 | `slot_taken`, `bad_state`, `key_mismatch`, `too_many_senders`, `pairing_failed`, `duplicate_request`, `already_decided`, `cancelled`, `expired`, `not_decidable`, `too_many_caps` |
| 410 | `device_gone` |
| 413 | `too_large` |
| 429 | `rate_limited` |
| 500 | `misconfigured`, `internal_error`, `exists` |
| 502 | `apns_rejected` |
| 503 | `apns_unavailable` |

Every hub route can also answer 400 `invalid_json` or `invalid_request`, 413
`too_large` and 500. A service that is not configured correctly answers 500
`misconfigured` to everything except its health endpoint (failure is closed).

### 8.3 Hub endpoints

Auth: S is a sender token, D is the inbox's device token, slot is the slot
token. A request body is at most 16,384 bytes. `commit`, in H1 and R1, is the
source commit the service was deployed from, 40 lowercase hexadecimal digits,
when its deployment named one. It is for whoever runs the service; clients
ignore it.

| # | Method and path | Auth | Body | Success |
|---|---|---|---|---|
| H1 | `GET /v1/health` | none | none | 200 `{ok: true, service: "hub", protocol: 1, time, commit?}` |
| H2 | `POST /v1/pairings` | none, limited per IP | `{sender_sig_pub, sender_name}` | 201 `{pairing_id, slot_token, expires_at}` |
| H3 | `POST /v1/pairings/{p}/claim` | none (new inbox) or D (join) | `{device_sig_pub, device_sig_strict_pub, device_kem_pub, device_name, mac}` plus `push_cap` (new) or `inbox_id` (join) | 200 `{inbox_id, device_token?, sender_name, expires_at}` |
| H4 | `GET /v1/pairings/{p}?wait=0..25` | slot or D | none | 200 `SenderView` or `DeviceView` |
| H5 | `POST /v1/pairings/{p}/confirm` | slot | `{confirm_mac}` | 200 `{inbox_id, sender_id, sender_token}` |
| H6 | `POST /v1/pairings/{p}/decline` | slot or D | none | 204 |
| H7 | `POST /v1/inboxes/{i}/requests` | S | `{request_id, sender_id, kind, expires_at, enc, ct, push?: {priority?, collapse_id?}}` | 201 `{request_id, push: "sent"}` or `{request_id, push: "failed", push_error}` |
| H8 | `GET /v1/inboxes/{i}/requests` | D | none | 200 `{requests: RequestMeta[]}` |
| H9 | `GET /v1/inboxes/{i}/requests/{rid}` | D | none | 200 `StoredRequest` |
| H10 | `POST /v1/inboxes/{i}/requests/{rid}/decision` | D | `DecisionWire` | 200 `{state: "decided"}` |
| H11 | `POST /v1/inboxes/{i}/requests/{rid}/cancel` | S of that request | `{reason}` | 200 `{state: "cancelled"}` |
| H12 | `GET /v1/inboxes/{i}/requests/{rid}/wait` | S of that request | none | 101 WebSocket, or 200 `Settlement` |
| H13 | `PUT /v1/inboxes/{i}/device` | D | `{push_cap}` | 204 |
| H14 | `GET /v1/inboxes/{i}/senders` | D | none | 200 `{senders: SenderInfo[]}` |
| H15 | `DELETE /v1/inboxes/{i}/senders/{s}` | D, or that sender's own S | none | 204 |
| H16 | `DELETE /v1/inboxes/{i}` | D | none | 204 |

Route errors beyond the common ones: H2 429; H3 401, 404, 409 `slot_taken`,
409 `key_mismatch`; H4, H6 401, 404 (H6 also 409 `bad_state`); H5 401, 404, 409
`bad_state`, `too_many_senders`, `pairing_failed`; H7 400 `invalid_expiry`, 401,
403 `sender_mismatch`, 404, 409 `duplicate_request`, 429; H8, H9, H13 to H16
401, 404; H10 400 `invalid_decision`, 401, 404, 409 `already_decided`,
`cancelled`, `expired`, `not_decidable`; H11 401, 404, 409 `already_decided`,
`expired`; H12 401, 404.

Field rules:

- Public keys (`sender_sig_pub`, `device_*_pub`): the strict base64url of a
  65-byte SEC1 point on P-256 (section 3.2). `mac`, `confirm_mac`: strict
  base64url of exactly 32 bytes. `push_cap`: a token.
- `sender_name`, `device_name`: 1 to 64 code points, not blank after trimming,
  no character in U+0000 to U+001F or U+007F to U+009F.
- `request_id`: base64url of 16 bytes. `sender_id`, `inbox_id`, `collapse_id`:
  IDs (section 2.3). `kind`: `approval` or `notice`.
- `expires_at`: an integer with `now < expires_at <= now + 604800`. An integer
  outside that window answers 400 `invalid_expiry`; anything else 400
  `invalid_request`.
- `enc`: strict base64url of a valid public key (section 3.4). `ct`: strict
  base64url of at least 16 bytes. `push.priority`: `high` (the default) or
  `normal`. `reason`: `answered_elsewhere` or `withdrawn`. `wait`: absent, or an
  integer from 0 to 25.
- H3 carries exactly one of `push_cap` and `inbox_id`; with `inbox_id` the
  `Authorization` header is required.
- A decision has `action_id` `approve` or `deny` (section 5.2), `decided_at` a
  non-negative safe integer, `key` `std` or `strict`, and `sig_d` the strict
  base64url of exactly 64 bytes; anything else answers 400 `invalid_decision`.
  The hub cannot verify `sig_d`, because it never has the card hash; the sender
  rejects a bad signature (section 7.4). The hub stores the four fields and
  returns them in the order of section 7.3.

JSON shapes:

```
RequestState = "pending" | "decided" | "cancelled" | "expired"
RequestMeta  = {request_id, sender_id, kind, created_at, expires_at, state, cancel_reason?}
StoredRequest = RequestMeta + {enc, ct, decision?: DecisionWire}
DecisionWire = {action_id, decided_at, key, sig_d}          (this key order)
Settlement   = {state: "pending"} | {state: "decided", decision: DecisionWire}
             | {state: "cancelled", reason} | {state: "expired"} | {state: "gone"}
SenderInfo   = {sender_id, name, sig_pub, added_at}
SenderView   = {state: "open"|"claimed"|"confirmed"|"declined", expires_at,
                device?: {sig_pub, sig_strict_pub, kem_pub, name, mac}}
DeviceView   = {state: "claimed"|"confirmed"|"declined", expires_at, inbox_id,
                sender_name, sender_id?, confirm_mac?}
```

When H7 stores the request, the Worker then calls the relay (section 8.6). A
relay failure does not undo the request: the answer is still 201, with
`push: "failed"` and the relay's error code as `push_error` (`relay_error` when
the relay's answer carries no code, `relay_unreachable` when it cannot be
reached within 5 seconds), and the phone can still find the request through H8.

### 8.4 Pairing slots

A slot is created by H2 and lives 600 seconds. The slot token belongs to the
sender. The phone authenticates with a device token: for a new inbox the hub
picks `inbox_id` and `device_token` at claim time and returns the token that one
time; the inbox itself is created at confirm. The hub never sees
`pairing_secret`; it relays `mac` and `confirm_mac` without checking them.

| From | Event | To |
|---|---|---|
| none | H2 | `open`, expiring at now + 600 |
| `open` | H3 | `claimed` |
| `claimed` | H5 begins | `confirming`, shown to both parties as `claimed` |
| `confirming` | the inbox step succeeds or fails | `confirmed` or back to `claimed` |
| `open`, `claimed` | H6 | `declined` |
| any | now > `expires_at` | gone: every call answers 404 |

A claim in any state but `open` answers 409 `slot_taken`. Confirm in any state
but `claimed`, and decline in any state but `open` or `claimed`, answer 409
`bad_state`. H4 tells the callers apart by which token matches: the slot token
sees `SenderView`, the claimer's device token sees `DeviceView`, which exists
only after a claim. `device` appears from `claimed` on; `sender_id` and
`confirm_mac` only once `confirmed`. With `wait=N` the call returns when the
caller's view changes or after at most N seconds (and at most 25); `confirmed`
and `declined` answer at once.

A pairing step repeated after a lost response answers 409; the user starts
pairing again. Nothing half-paired can receive cards.

### 8.5 Requests, decisions and waiting

- A request's `expired` state is derived: pending and now > `expires_at`. A
  decision or a wait at exactly `expires_at` is in time.
- H8 lists only pending, unexpired requests, oldest first, at most 100, without
  envelopes.
- The first decision wins. The identical decision again answers 200, any other
  409 `already_decided`. A decision answers 409 `expired` when now >
  `expires_at` or `decided_at` > `expires_at`, 409 `not_decidable` for a notice
  and 409 `cancelled` after a cancel. A repeated cancel answers 200.
- H12 over a WebSocket: the hub sends one text message, the JSON `Settlement`
  (never `pending`), then closes with code 1000. The text `ping` is answered
  `pong`. `gone` means the request no longer exists (the sender was removed, or
  the inbox was deleted or expired as idle). As a long poll H12 answers when
  the request settles, at expiry with `expired`, or after 25 seconds with
  `pending`. A sender treats `expired`, `cancelled` and `gone` as no answer.
- H15 deletes that sender's requests and tells their waiters `gone`; H16
  deletes everything and tells every waiter `gone`.

### 8.6 Push data and the relay request

After storing the envelope, the hub calls the relay with that inbox's
capability:

```
POST /v1/push {cap, expires_at, collapse_id, priority, data}
```

`data = {h: hub_url, i: inbox_id, s: sender_id, r: request_id, x: expires_at, e: enc, c: ct}`
in this key order, with `e` and `c` the base64url strings as received, when
`e.length + c.length` is at most 3200 characters. Otherwise `data` omits `e`
and `c`, and the notification extension fetches the envelope with H9. The phone
needs `s` and `x` to rebuild `info` and `aad` (section 6), so both always
travel in the push. The hub URL is at most 200 characters, so inline data never
exceeds 3584 bytes.

### 8.7 Relay endpoints and the APNs payload

| # | Method and path | Auth | Body | Success |
|---|---|---|---|---|
| R1 | `GET /v1/health` | none | none | 200 `{ok: true, service: "relay", time, commit?}` |
| R2 | `POST /v1/devices` | none, limited per IP | `{apns_token, env}` | 201 `{device_secret}` |
| R3 | `PUT /v1/devices` | `device_secret` | `{apns_token, env}` | 204 |
| R4 | `DELETE /v1/devices` | `device_secret` | none | 204 |
| R5 | `POST /v1/caps` | `device_secret` | none | 201 `{push_cap, cap_id}` |
| R6 | `DELETE /v1/caps/{cap_id}` | `device_secret` | none | 204 |
| R7 | `POST /v1/push` | the `cap` in the body | `{cap, expires_at, collapse_id?, priority, data}` | 200 `{status: "sent"}` |

A relay request body is at most 8,192 bytes. `apns_token` is 64 to 200 hex
characters of even length, stored lowercase; `env` is `sandbox` or
`production`. R4 removes the device and revokes each capability. R5 refuses a
33rd capability with 409 `too_many_caps`. R6 answers 404 for a `cap_id` the
device does not hold. R7 route errors: 400 `invalid_expiry`, 404 `unknown_cap`,
410 `device_gone`, 429, 502 `apns_rejected`, 503 `apns_unavailable`. `expires_at`
follows the H7 rule; `priority` `high` or `normal` becomes APNs priority 10 or
5; `collapse_id` is an optional ID; `data` is a JSON object whose UTF-8 JSON is
at most 3584 bytes, else 413. The relay never reads inside `data`.

The relay checks the capability and its rate limits, then builds the APNs
payload itself, exactly
`{"aps":{"alert":"Ripcord: new request","mutable-content":1},"s":<data>}` with
no other keys, so a hub cannot put arbitrary visible text on a lock screen. It
sets the APNs push type `alert`, `apns-expiration` to `expires_at`,
`apns-collapse-id` to `collapse_id` when given, and the priority. On an APNs 410
the relay forgets that APNs token, keeps the device and its capabilities until
R3 brings a new token, and answers 410 `device_gone`; later pushes answer 410
without calling APNs. When the relay has no APNs credentials it answers 503
`apns_unavailable`.

### 8.8 Limits and retention

| Rule | Value |
|---|---|
| Hub request body | 16384 bytes |
| Relay request body | 8192 bytes |
| Push `data` | 3584 bytes |
| Inline envelope | `e.length + c.length` at most 3200 characters |
| Request lifetime | `now < expires_at <= now + 604800` |
| Pairing slot | 600 seconds |
| Long poll, and the H4 `wait` cap | 25 seconds |
| Senders per inbox, capabilities per device | 32 each |
| Names | 64 code points |
| Per inbox (H7) | 60 a minute, 2000 a day |
| Per capability (R7) | 60 a minute, 2000 a day |
| Pairing slots (H2) | 5 a minute, 50 a day, per IP |
| Device registrations (R2) | 10 a minute, 100 a day, per IP |

Rate windows are fixed and aligned to UTC. A refused request counts nothing and
answers 429 with the seconds until the longer refusing window ends. A hub
deletes a request, and its decision, 86400 seconds after `expires_at`. Idle
deletion of an inbox is a deployment setting: the central hub deletes an inbox
unused for 90 days, and private and self-hosted hubs turn it off. "Unused" means
no authenticated call by the device or a sender, recorded at most once a day.

## 9. Test vectors

### 9.1 Location and rules

The vectors are in `protocol/vectors/`:

| File | Covers |
|---|---|
| `msg.json` | `msg()` encoding |
| `pairing.json` | transcript, MACs, code and invite URIs |
| `card-validation.json` | card parsing and rules |
| `card-signature.json` | card signatures |
| `hpke-envelope.json` | HPKE envelopes and the receiver procedure |
| `decision.json` | decision signatures and verification |

Every implementation (Rust, Swift and TypeScript) MUST pass the same files.

The TypeScript hub and relay (`worker/`) check what they compute (base64url,
IDs, public keys, canonical hub URLs, request IDs and the decision wire form)
against these files and forward everything else byte for byte. They never build
`msg()`, decrypt, or verify a signature.

Conventions for every vector file:

- Byte strings are lowercase hex.
- Text and IDs are JSON strings.
- Every integer is at most 2^53 - 1, so any JSON parser reads it exactly.
- A card is the exact card bytes as a JSON string.

Test identities: each private scalar is `SHA-256("ripcord-test-key-v1:" + role)`
with roles `sender_sig`, `device_sig`, `device_sig_strict` and `device_kem`;
the public key is the 65-byte SEC1 point. These keys are public test material
and MUST NOT be used for anything else. The inbox ID is `inbox-1` and the sender
ID is `sender-1` throughout. Test hosts use `example.com`.

Regenerate with `cargo run --example gen_vectors` from `cli/`. The generator is
deterministic (RFC 6979 signatures, fixed HPKE randomness), so regenerating
changes no file unless the protocol changes.

### 9.2 Reason codes

A vector that must fail carries a `reason`. An implementation maps its own
error to the reason; the table names the Rust error that corresponds.

| Reason | Meaning | Rust error |
|---|---|---|
| `version` | unsupported version | `UnsupportedVersion` |
| `json`, `size`, `request_id`, `title`, `approval_actions`, `approval_auth`, `critical_auth`, `notice_actions`, `notice_auth`, `expiry` | the card rule of the same name (section 5) | `InvalidCard(<reason>)` |
| `malformed` | malformed input (URI, base64url, signature or `sig_d`) | `Malformed(_)` |
| `key` | invalid public key | `InvalidKey` |
| `decrypt` | HPKE open failed | `DecryptFailed` |
| `frame` | the plaintext is not two fields with a 64-byte signature | `Malformed("frame")` |
| `signature` | a signature did not verify | `BadSignature` |
| `mismatch` | the card disagrees with the envelope metadata | `EnvelopeMismatch(_)` |
| `expired` | opened after `expires_at` | `Expired` |
| `wrong_key` | the decision key does not match the card's `auth` | `WrongKeyForAuth` |
| `unknown_action` | the card has no such action, or is a notice | `UnknownAction` |
| `after_expiry` | `decided_at` is after `expires_at` | `DecidedAfterExpiry` |

### 9.3 `msg.json`

`{"description", "cases": [{"name", "fields", "expected"}]}`. Each field is
`{"str": text}`, `{"hex": bytes}` or `{"u64": n}`. `expected` is the hex of
`msg(fields)`.

### 9.4 `pairing.json`

Fields: `description`, `pairing_secret`, `pairing_id`, `hub_url`,
`sender_sig_pub`, `device_sig_pub`, `device_sig_strict_pub`, `device_kem_pub`,
`transcript`, `pairing_mac`, `confirm_mac`, `code`, `invite_uri`,
`other_valid_invite_uris` (`[{name, uri}]`) and `invalid_invite_uris`
(`[{name, uri, reason}]`). An implementation reproduces `transcript`, both MACs,
`code` and `invite_uri` from the inputs, accepts every valid URI, and rejects
every invalid one for the stated reason (`version`, `malformed` or `key`).

### 9.5 `card-validation.json`

`{"description", "max_card_bytes": 2048, "cases": [{"name", "card", "valid", "reason"?}]}`.
`reason` is omitted for valid cases. Valid cases include the three example
cards, a card with an unknown field, and a card of exactly 2048 bytes with
non-ASCII text. Invalid cases cover each rule of section 5.2 and a 2049-byte
card. Duplicate keys are not in the file: rejecting them is a SHOULD.

### 9.6 `card-signature.json`

Fields: `description`, `sender_sig_sk`, `sender_sig_pub`, `inbox_id`,
`sender_id`, `card`, `card_sha256`, `signing_message`, `signature`,
`also_valid_signatures` (`[{name, signature}]`) and `invalid`
(`[{name, inbox_id, sender_id, card, sender_sig_pub, signature, reason}]`).
The card is the unlock card and `signature` is the deterministic output of
the Rust signer. `also_valid_signatures` holds the same `r` with `s` replaced
by `n - s`; verifiers MUST accept it. Invalid cases fail with `signature`
(relabelled sender or inbox, a card re-written with a space after each key
colon, a signature by another key) or `malformed` (63-byte signature).

### 9.7 `hpke-envelope.json`

Fields: `description`, `suite` (`{mode: 0, kem_id: 16, kdf_id: 1, aead_id: 2}`),
`recipient_kem_sk`, `recipient_kem_pub`, `sender_sig_pub`, `valid` and
`invalid`. `valid` has `name`, `inbox_id`, `sender_id`, `request_id`,
`expires_at`, `now`, `card`, `card_signature`, `info`, `aad`, `plaintext`,
`ikm_e`, `enc` and `ct`. `ikm_e` is the 32-byte input that
`DeriveKeyPair` turns into the ephemeral key, so a sender with a fixed RNG
reproduces `enc` and `ct` exactly. An implementation reproduces `info`, `aad`
and `plaintext`, and opens `enc` and `ct` to `plaintext` with
`recipient_kem_sk`. Each `invalid` case has `name`, `inbox_id`, `sender_id`,
`request_id`, `expires_at`, `now`, `info`, `aad`, `enc`, `ct` and `reason`; it
carries its own `info` and `aad` (equal to what section 6 derives from its
fields), so a consumer can try the HPKE open without `msg()`. The receiver
procedure of section 6.2 MUST fail with the stated reason.

### 9.8 `decision.json`

Fields: `description`, `inbox_id`, `sender_id`, `device_sig_sk`,
`device_sig_pub`, `device_sig_strict_sk`, `device_sig_strict_pub`, `cards`
(`{unlock, biometric, notice}`), `valid` and `invalid`. A `valid` case has
`name`, `card` (a key of `cards`), `action_id`, `decided_at`, `key` (`std` or
`strict`), `decision_message` (hex of `D`), `signature` (hex, 64 bytes),
`decision_json` (the wire JSON of section 7.3) and `approved`. An `invalid`
case has `name`, `card`, `decision_json` and `reason`. The sender verification
of section 7.4 MUST accept every valid case with the recorded result and fail
every invalid case with its reason.

## 10. Security considerations

This section is informative.

### 10.1 What binds what

| Value | Stops |
|---|---|
| `info = msg("ripcord-card-v1", inbox_id, sender_id)` | a hub relabelling the sender or inbox of a card |
| `aad = msg(request_id, expires_at)` | a hub changing the request ID or expiry |
| `sig_s` over the card hash, inbox and sender | a hub injecting cards the phone would accept |
| `D` (request, card hash, action, times) | a hub flipping `deny` to `approve`, or replaying an answer onto another request |

### 10.2 Failure is closed

Every verification failure is an error. A receiver never substitutes a default
and never treats a failure as approval. A phone shows a card that fails as
"Ripcord blocked an unverified request" with no content, and a sender treats
an invalid answer as no answer and warns.

### 10.3 Limits of the pairing code

The six-digit code is a short authentication string of about 20 bits. An
attacker who both runs the hub and has photographed the QR code could grind
device keys until the code matches. The security model
treats those two attackers separately: the hub alone never sees the pairing
secret, and a QR photographer alone cannot make the code match the real
phone's.

### 10.4 Unauthenticated and unbound values

- `device_name` is not in the pairing transcript, so a hub could change the
  name the sender shows. The keys remain authenticated by the MAC.
- The envelope `kind` is outside the `aad`. It has no security effect, because
  the phone acts on the signed card.

### 10.5 Signatures and clocks

- Accepting high-S signatures is safe because nothing relies on signature
  uniqueness: each signature is checked against a fixed message, and no
  identifier or deduplication is derived from signature bytes.
- `decided_at` is the phone's clock. The sender checks only that
  `decided_at` is at most `expires_at`; it does not trust the phone's clock
  for anything else.

### 10.6 Bearer tokens

Bearer tokens are for routing only. A stolen token lets an attacker reach the
hub as that party but never forge a card or an answer, because those need keys.

### 10.7 Hub and relay storage

The hub keeps each inbox's push capability as given, because it must present it
to the relay. The relay keeps only hashes of device secrets and capabilities. A
stolen hub database therefore lets someone push the fixed generic alert to that
phone within the relay's limits, and nothing that decrypts a card or approves
anything.

## 11. Domain tag registry

| Tag | Used for |
|---|---|
| `ripcord-pair-v1` | First field of the pairing transcript (section 4). |
| `ripcord-pair-code-v1` | First field of the input that derives the six-digit pairing code (section 4). |
| `ripcord-card-v1` | First field of the card signing message and of the HPKE `info` (sections 5 and 6). |
| `ripcord-decision-v1` | First field of the signed decision message (section 7). |

The confirm MAC input is the 7 ASCII bytes `confirm` followed by the
transcript, with no length prefix. Its first byte (`0x63`) differs from the
first byte of the transcript (`0x00`, the start of a length prefix), which
separates the two MAC inputs under the same key.
