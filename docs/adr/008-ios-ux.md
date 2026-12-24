# ADR-008: The iOS app's interface

## Status

Accepted.

The mark's geometry is the SVG path data in `ios/Tools/logo/`, which `make-icon.swift` renders.

App 1.1.0 changed decision 2 and added decisions 6 to 14.

## Context

The app's first screens were built to prove the protocol, not to be pleasant or
clear to use. A person should be able to read a request at a glance, decide
without being steered, and trust what the app says about what it checked.
The app has no third-party packages, and that has to stay true, tests
included.

## Decision

1. **Native-first SwiftUI with a small product design system.** System
   controls, text styles and Dynamic Type everywhere. A few shared types in
   `ios/App/Design` carry the product's own look: `Palette` (colours),
   `Meaning` and `MeaningBadge` (what a state or severity means), `Countdown`
   and `CountdownPill` (time left) and `RipcordMark` (the logo).
2. **Decisions are neutral.** Approve and Deny are the same button: the same
   fill (the label colour), size, weight and motion, told apart by a word, a
   symbol and a fixed place. Neither the brand orange nor red nor green ever
   styles a decision. A filled Approve beside a pale Deny pushed toward yes by
   weight, whatever its colour.
3. **Meanings have a colour, a symbol and a word.** Every severity and outcome
   shows all three; the badge word is the primary label colour on a 15 % tint
   so it meets WCAG AA, and the symbol carries the colour. Colour is never the
   only signal.
4. **A vector mark.** `RipcordMark` is drawn from the geometry in
   `ios/Tools/make-icon.swift` (the cord and the stadium-shaped handle), so
   the logo in the app is the app icon, at any size, without an image asset.
5. **Fixtures and audits, not a snapshot package.** Debug-only fixtures
   (compiled under `#if DEBUG`, absent from Release) put the app in known
   states for UI tests, which run Apple's accessibility audit (contrast,
   clipped text, hit regions, Dynamic Type) instead of comparing pictures.
6. **Light, dark or the iPhone's own setting, chosen in Settings.** The choice
   is set on the window's scene, so every sheet and alert has it too. The
   iPhone's own setting is the default.
7. **Installing comes before pairing.** Wherever the app says to run
   `ripcord setup`, how to install the tool comes first: a person may well have
   the app before the tool.
8. **Feedback never runs ahead of the truth.** A tap shows at once that the
   answer is on its way. The receipt, its burst and the phone's success tap
   come only when the hub has the signed answer, and are the same for Approve
   and Deny. An answer that takes long says so, and that it is kept. Without
   the hub's word an answer is "not confirmed", never "not sent": the hub may
   have taken it, with only its reply lost, and the computer then goes ahead.
   Once an answer is signed and stored it is the only one: a try that failed
   offers the next try, never the buttons again. Where no screen shows how an
   answer ended, a notification does: quiet when the hub has it, with a sound
   when it is not confirmed or did not count.
9. **One tap copies what is shown.** A field, a command or a detail is on the
   clipboard after one tap, exactly as the screen shows it, hidden characters
   included as their visible forms. Only the prompt sign before a command is
   left out. A blocked request offers nothing to copy.
10. **What runs out first is on top.** The next request is one tap away once
    the one on screen is decided, and never before: nobody is hurried past an
    open request.
11. **A request is drawn with its own characters.** At the accessibility text
    sizes iOS hyphenates long words; in a command, a path or an address that
    is a character nobody sent, so text from a request is not hyphenated.
12. **Notification Center holds only what is open.** The notification of a
    request that is decided, withdrawn or expired goes away. The app's own word
    that an answer did not count stays until somebody has seen it.
13. **A command is shown whole.** A line that starts with `$ ` begins a command,
    which runs to the next such line or to the end of the text, empty lines
    included. Ended at an empty line, its second half would read as an
    explanation of the first, and a copy would hold only the first.
14. **Every line of a request is a paragraph.** The lines can come from
    different speakers: an agent gives its reason and, under it, its script
    adds what it checked. Set like one wrapped line, the words of one would pass
    for the other's. The gap says that a new line starts and nothing more; who
    speaks only the card can say.

## Trade-offs

- A hand-built badge and countdown are more code than a plain `Label` and
  `Text`, but one place now decides how a meaning looks and reads.
- Neutral decision buttons give up the visual shortcut of a green Approve. That
  is intended: the person should read the request, not follow a colour.
- Audits catch contrast, clipping and small targets but not a layout that is
  merely ugly. A snapshot package would, at the cost of a third-party
  dependency and a set of reference images to keep current. We take the
  audits and review screenshots by eye.
- The audit also measures the contrast of text that a bar covers, and then it
  measures the bar. The tests leave out exactly those findings: contrast, part
  of the page, and not wholly in view, because it runs on under the bar at the
  top or past the end of the page.
- Words after a command belong to its block. A sender that wants to explain
  puts the explanation first.
- Long expiries read in days and hours and anything past 99 days reads "More
  than 99 days", because a hub-supplied expiry can be absurdly far away.

## Consequences

- Screens use `Meaning`, `MeaningBadge`, `CountdownPill` and `Palette`; the
  earlier `Brand` and `SeverityLabel` types are gone.
- A new state or severity must be added to `Meaning` with its symbol and word;
  a test requires final states to have distinct symbols and words.
- Release builds contain no fixture code (the marker string
  `ripcord-fixture-build` must not appear in a Release binary).
