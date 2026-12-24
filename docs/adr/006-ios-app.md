# ADR-006: The iOS app

## Status

Accepted. The app's screens, design system and testing approach are decided in ADR-008.

## Context

The iPhone app pairs with a sender, lists requests, shows a card after checking
it, and signs the answer with a key in the Secure Enclave. The protocol (`protocol/SPEC.md`), the hub and relay Workers (ADR-003)
and the CLI (ADR-004) already exist, so the app has to match their bytes
exactly.
The decisions below fill what the protocol leaves open.

## Decision

1. **Where the code lives.** One local Swift package, `ios/RipcordPackage`,
   with `RipcordCore` (the protocol) and `RipcordKit` (the phone's logic). The
   app and the notification extension share it, and it is tested on macOS. The
   Xcode targets stay thin.
2. **The project file is generated** by XcodeGen from `ios/project.yml` and is
   not committed.
3. **Simulator and macOS keys are software keys**, chosen at compile time.
   Device builds use the Secure Enclave or fail; they never fall back to
   software keys. The simulator cannot show the strict key's Face ID prompt, so
   that is checked on an iPhone.
4. **The simulator never runs the extension** (`simctl push` does not invoke
   it). The extension's logic lives in `NotificationOpener`, tested on macOS,
   and the extension itself is checked on an iPhone.
5. **Deny needs authentication too.** On the unlock category, Deny is
   `.authenticationRequired` as well as destructive, because `dk_sig` signs only
   while the phone is unlocked. On the biometric category, Deny opens the app
   like Review, because `dk_sig_strict` needs Face ID, which a background action
   cannot show (SPEC section 7.4 accepts only the strict key for biometric
   cards, for any action).
6. **The relay URL is a build setting**, not something a hub or an invite can
   change. Debug points at the local relay, Release at the deployed one.
7. **Debug simulator builds may use a placeholder APNs token** when push
   registration fails (no App ID yet), so pairing works locally. Pushes to it
   fail, as they do on the local relay. Release and device builds never use it.
8. **The inbox polls** every 10 seconds while it is on screen, besides on
   foreground and pull to refresh, because pushes can fail (the hub's
   `push: "failed"`).
9. **A signed answer is stored before it is posted** and retried until the card
   expires, including after a relaunch.
10. **Requests from senders the phone never paired are blocked**, not shown,
    even when the hub lists them.
11. **Names from the hub are cleaned** with the CLI's `display_name` rule:
    control and bidirectional-format characters become U+FFFD, the result is
    trimmed and cut to 64 code points, and an empty name reads `(no name)`.
12. **Duplicate JSON keys in a card are not detected** (SPEC section 5.1
    SHOULD; Foundation's decoder cannot see them). The signature covers the
    exact bytes either way.
13. **The end-to-end harness answers the CLI's pairing prompt through
    `script(1)`**, because `ripcord pair` requires a terminal by design.
14. **The relay's APNs client came with the app**, because only an iPhone shows
    that a push arrives.
15. **The archive never replaces a record.** Each card is one JSON file named by
    a hash of hub, inbox and request. A new record is written to a temporary
    file and hard-linked into place with `link(2)`, which fails with `EEXIST`
    when the record exists, so the app and the extension cannot overwrite each
    other. Only a change to a record the caller read goes through a guarded
    update. A record file that cannot be read or decoded is skipped and left on
    disk, never deleted by the listing, the purge or Clear History. Clear
    History removes settled history only and keeps pending cards and signed
    answers not yet acknowledged.
16. **The extension fails closed in classes.** A failed
    verification (an unknown sender, a mismatched envelope, a signature or
    decryption failure, an expired card) writes a blocked record and shows only
    the generic blocked text. A transient or local failure (`fetch_failed`,
    `no_token`, `keys_unavailable`), a push that cannot be read, and a push
    naming a hub or inbox this phone does not have write no record, so the next
    inbox refresh can still ingest a legitimate request. Nothing from the push
    or the card appears in a blocked text.
17. **One relay re-registration on a stale secret.** A relay that answers 401 or
    404 to the stored device secret (a redeployed or reset relay; iOS keeps
    keychain items across app deletion) gets one new registration with the
    current token and environment, then the call is repeated once. A second
    refusal is `relayRefused`. Existing inboxes still hold a capability of the
    forgotten device then, so the phone takes a new one for each hub and sends it
    there (R5, H13).
18. **`Retry-After` is honoured up to 60 seconds**, for answers and for the
    pairing confirmation, whatever larger value a server sends.
19. **The pairing confirmation retries transient failures until the slot
    expires**: unreachable, timeouts, 5xx, 408 and 429 back off (1, 2, 4, 8,
    then 15 seconds) and ask again; the slot's expiry then ends it as expired.
    Any other error is final. After a final failure, Try again, Cancel and
    leaving the screen cancel the session once, so no half-made pairing is
    left, and a hub 404 on a new-inbox claim reads as an expired slot, not a
    relay refusal.
20. **The extension restores only the decryption key** (`dk_kem`, usable after
    first unlock). The two signing keys are usable only while the phone is
    unlocked, one of them only with Face ID, so the extension and the inbox's
    ingest path never load them; the app's signing path is unchanged.
21. **Sound only for verified content.** A verified card (approval or notice)
    plays the default sound, and the foreground presentation for a verified,
    non-blocked record adds the sound. Blocked, unverified and generic content
    stays silent. The relay's payload carries no sound by design, so the
    extension sets it after verification.

Also fixed here: the package uses Apple frameworks only (no package
dependencies), Swift 6 language mode with complete concurrency checking, and
Swift Testing for unit tests.

## Consequences

- The protocol code is testable on a Mac against the same six vector files the
  Rust core passes, without a simulator.
- Two behaviours cannot be proven off the device: the strict key's Face ID
  prompt and the extension running while the phone is locked. Both are checked
  on an iPhone.
- Biometric cards always open the app to answer, including Deny. A deny from
  the lock screen is available only for unlock cards, after authentication.
- An iPhone on which neither Face ID nor Touch ID is set up can't pair, because
  the Secure Enclave binds the strict key to an enrolled face or finger. The app
  says so before it contacts the hub, so the pairing code still works afterwards.
- Setting up Face ID again, or adding or removing a finger, makes the strict key
  useless. Pairing again reuses the keys of a hub the phone still knows, so the
  person has to leave the hub first; the app says so when it can't sign.
- Pairing asks for the permission for notifications and does not need it: iOS
  gives out the push token without it. Requests then show in the opened app.
- A card with duplicate JSON keys is not flagged by the phone.
- A hub cannot redirect the phone to another relay.

## Alternatives considered

- Everything in the app target: the protocol would be testable only on a
  simulator.
- A committed `.xcodeproj`: noisy merges.
- Software keys on devices as a fallback: it would let a failing Secure Enclave
  silently weaken the signing guarantee.
- Letting Deny on a biometric card run in the background with the unlock key:
  SPEC section 7.4 rejects it.
- Relying on pushes alone: a failed push would leave a request unseen.
