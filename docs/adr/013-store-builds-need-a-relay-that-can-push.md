# ADR-013: Store builds need a relay that has shown it can push

## Status

Accepted. Before it, nothing in the release path checked that the production relay can push.

## Context

- `/v1/health` answers `"ok":true` whether or not the relay holds a usable APNs key. A relay without one answers
  pushes with 503 `apns_unavailable`, and a gate that checks only health passes.
- A store build against such a relay reaches App Review, and the reviewer's full flow gets no notification.
- The relay's answer carries only its own error code. Apple's reason (for example `BadDeviceToken`) is kept in the
  relay's log line, never in a response.

## Decision

`scripts/ios-release.sh --store` runs `scripts/relay-probe.mjs https://relay.getripcord.app` after the relay config and
health checks, before any App Store Connect call. Following SPEC 8.7, the probe registers a made-up production APNs
token (R2), takes a capability (R5), pushes to it (R7) and removes the device (R4) in every case once R2 made one. It
passes only when the push answers 502 `apns_rejected`; any other outcome stops the release.

## Trade-offs

- No Worker deploy is needed. A health flag for the key would need one, and would show only that a key is present, not
  that Apple accepts it.
- 502 `apns_rejected` comes only from Apple's 400, 413 and 429, which Apple sends after it accepts the provider token; a
  refused key (Apple's 403) and a missing key both answer 503. The code therefore shows acceptance without Apple's
  reason, which the response does not carry.
- Each store release creates and removes one device registration on the production relay, and it counts toward the
  relay's per-address registration limit.

## Consequences

- `--store --archive-only` also needs a usable key, because it reads App Store Connect.
- A store release depends on Apple's push service answering at release time.
- The probe prints one line, with the step, the status and the error code, and never a token, a secret or a capability.

## Alternatives considered

- **The health flag** (above).
- **Apple's reason in R7's error body:** a protocol change and a relay deploy, for a stronger check of the same thing.
- **A probe outside the release script, run by hand:** nothing would stop a release when it was skipped.
