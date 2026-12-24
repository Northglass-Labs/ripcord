# ADR-003: The hub and relay Workers

## Status

Accepted.

## Context

Ripcord has two servers: a hub that stores encrypted requests and decisions,
and a relay that holds the APNs credentials and sends the push. Both run on
Cloudflare Workers, where every row written counts and an object has one alarm.
The hub never decrypts or verifies a card; it checks structure and forwards
bytes.

## Decision

- **One Durable Object per entity** (inbox, pairing slot, IP key, relay device,
  relay capability), never one global object. A global registry is a
  throughput bottleneck by Cloudflare's own guidance.
- **Tables are created only by the method that creates the entity.** Every
  other method on an object without tables answers "not found" and writes
  nothing, so random IDs cannot fill storage or cause writes.
- **Relay objects are named by token hashes** (`hashToken(device_secret)`,
  `cap_id`). A wrong secret or capability reaches an empty object, and the
  relay never stores a secret or a capability.
- **Tokens and IDs.** Bearer tokens are 32 random bytes in base64url (43
  characters); IDs are 16 random bytes (22 characters). Storage holds the
  SHA-256 hash in lowercase hex, compared in constant time. Tokens travel only
  in the `Authorization` header. `DELETE /v1/caps/:cap_id` takes the hash of the
  capability so no capability sits in a URL. The one exception: the hub sends
  `push_cap` in the relay request body and stores it as given.
- **Pairing.** A slot has a slot token (sender side) and the hub issues the
  device token at claim time. Two views (`SenderView`, `DeviceView`) are told
  apart by which token matches. States: open, claimed, confirming (shown as
  claimed), confirmed, declined; expiry after 600 seconds. A repeated claim or
  confirm answers 409, and a failed inbox step rolls the slot back to claimed.
- **The Worker, not the inbox object, calls the relay**, and a failed push
  still stores the request (201 with `push: "failed"`), because the phone can
  still list it.
- **Waits** use hibernating WebSockets with a `ping`/`pong` auto-response and a
  25-second long poll as the fallback. Expiry alarms are set only for requests
  somebody is watching.
- **Limits** are in `protocol/SPEC.md` 8.8. Per-inbox counts live in the inbox
  object and per-IP counts in `Limiter` objects named `pair:<ip>` or
  `register:<ip>`, in fixed UTC windows.
- **Logging.** One line per request with `service`, `route` (the pattern),
  `status`, `bytes_in` and optionally `request_id` and `error_name`. Invocation
  logs are turned off because they record headers, which carry bearer tokens.
- **Runtime seams.** Two small modules (`hubRuntime`, `relayRuntime`) hold the
  clock, the long-poll length, the relay client and the APNs client, so tests
  replace them without mocking `fetch`. Alarms are scheduled relative to the
  seam's clock.
- **The relay fails closed without credentials:** an `UnconfiguredApnsClient`
  stands in until there is a usable key.
- **The relay's APNs client** (`src/relay/apns-fetch.ts`). `FetchApnsClient`
  builds the ES256 provider token with WebCrypto only (no dependency), caches it
  per isolate for 50 minutes, drops it on a 403 `InvalidProviderToken` or
  `ExpiredProviderToken`, and races each call against a 10-second timer because a
  fetcher can ignore the abort signal. `loadApnsCredentials` accepts the key with
  or without line breaks and returns null for anything but a P-256 PKCS#8 key, so
  the relay stays on the unconfigured client (503) until credentials are set.
  `APNS_KEY_ID` and `APNS_TEAM_ID` are plain vars in `wrangler.relay.jsonc`;
  `APNS_PRIVATE_KEY` is a Worker secret the owner sets, never in the repository.
  A failed push answers only `apns_rejected` (502) or `apns_unavailable` (503);
  the relay's log line also carries the client's reason code in
  `reason` (an APNs reason such as `BadDeviceToken` or `InvalidProviderToken`, or
  `apns_unconfigured`, `apns_key_invalid`, `apns_unreachable`, `apns_timeout`),
  read with `wrangler tail`. The response never carries it.
  The unit tests use a fake fetcher, and only a live push shows whether a Worker
  reaches APNs over HTTP/2. The first one failed as
  `apns_unreachable`: the client called the global `fetch` as a method
  (`this.fetcher(...)`), which workerd refuses with "Illegal invocation" before
  connecting, and the fake fetcher had hidden it. The default fetcher is now a
  plain wrapper, with a regression test that enforces workerd's rule. Since then
  a Worker's `fetch` reaches APNs, and Apple accepts the provider token.
- **Zero runtime dependencies.** Dev dependencies are exact pins.

## Consequences

- One approval writes about nine rows.
- Pairing retries are not idempotent: a lost response means starting again.
  Nothing half-paired can receive cards.
- Relay and hub tests run in `workerd` through three Vitest projects, so
  they exercise real Durable Object storage, alarms and hibernation.
- The code never imports `node:*`; lint enforces it, because the test plugin
  injects `nodejs_compat` and tests alone would not notice.

## Alternatives considered

- One global relay registry object: a bottleneck.
- D1 for the relay: more moving parts than one object per device.
- Hono and zod: runtime dependencies for a small route table and a dozen
  validators.
- The inbox object calling the relay itself: outbound calls inside an object
  hold it open and block its other requests.
- Client-chosen tokens to make pairing retries idempotent: lets a client pick
  weak or colliding tokens.
- WebCrypto `importKey` for public-key checks: its handling of off-curve
  points is a platform detail; the curve equation is exact.
