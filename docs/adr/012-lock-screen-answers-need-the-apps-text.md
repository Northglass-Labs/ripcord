# ADR-012: A notification's Approve answers only text the app wrote

## Status

Accepted. A review before the first release had found that a hostile relay could get an `unlock` approval
signed under text of its own.

## Context

- The relay builds every APNs payload itself, so a hub cannot put text on a lock screen (ADR-003, SPEC 8.7). The relay
  can: whoever controls the `ripcord-relay` Worker, or its deploy token, can send a payload of its own for a real
  request, with any `aps.alert`, the category `RIPCORD_APPROVE_UNLOCK`, the real `s` routing data and collapse ID, and
  no `mutable-content`. The notification service extension then never runs, and iOS shows that text with Approve and
  Deny.
- Approve and Deny on an `unlock` card answer in the background (ADR-006). The delegate found the archived record from
  `s` alone, so it signed an approval of the real request under text the person never saw. Biometric and critical
  cards were not exposed: they open the app, which shows the verified card.
- The threat model said until then that the relay cannot show text of its own on the lock screen.

## Decision

1. The delegate answers in the background only when the delivered notification's title, subtitle and body equal what
   `NotificationOpener` renders for the archived card and its paired sender. Anything else opens the request: the app's
   route is set to it, and the person answers there, from the verified card.
2. The public pages say what stays true: the relay sees each push's routing data and can put its own text on the lock
   screen, but Approve on a notification the app did not write never answers.

## Trade-offs

- Equality, not a MAC. The relay cannot read the card, so text equal to the rendering is text the person saw. A MAC
  from the extension would need a key shared with the app, for no further gain.
- A genuine notification whose rendering no longer matches (an app update that changes how hidden characters show)
  opens instead of answering.
- Approve and Deny on an `unlock` card stay background actions, so a refused answer cannot bring the app forward: the
  request waits until the person opens Ripcord.
- The relay can still show its own text, drop pushes and see routing data. Those are stated, not prevented.

## Consequences

- `NotificationOpener.title`, `subtitle(_:sender:)` and `body` are public, and `NotificationActions.plan` takes the
  paired sender and the delivered content. The extension and the app call the same three functions, so they stay in
  step; a change to the rendering changes both.
- Only a real push on a real iPhone shows that the genuine path works, so an approval from the lock screen belongs to the
  checks of a store build.

## Alternatives considered

- **A MAC in `userInfo` from the extension** (above).
- **Foreground actions for every card:** closes the gap, but ends answering from the lock screen.
- **Correcting only the documents:** leaves a signed approval under text the person never saw.
