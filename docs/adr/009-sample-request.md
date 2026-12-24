# ADR-009: A labelled sample request

## Status

Accepted.

This is the one labelled exception to the rule that a Release build shows no made-up data.
ADR-008 decision 5 (fixtures compiled only into Debug builds, the marker
`ripcord-fixture-build` absent from Release) is unchanged.

## Context

- App Review has to see the app work (guideline 2.1). Without a paired computer
  running the `ripcord` command-line tool, Ripcord shows an empty inbox and nothing
  else, and a reviewer may not install a command-line tool.
- Guideline 2.5.19 rejects hidden, dormant or undocumented features. Guideline 2.1
  allows a built-in demo mode in place of a demo account only with Apple's prior
  approval. Ripcord has no accounts, so that clause does not squarely apply, but a
  review-only mode would be exactly the hidden feature 2.5.19 rejects.
- Fixtures are confined to Debug builds, and `scripts/ios-release.sh` fails an archive
  whose binary contains `ripcord-fixture-build`.
- The security model allows no shortcuts. A request is shown only after its signature
  verifies, banners appear only for verified content, and nothing is signed without the
  card's authentication policy being met.

## Decision

1. **A labelled sample request, visible to everyone.** "Try a sample request" appears
   on the empty inbox (paired and unpaired) and on the first run's pairing page. It
   opens a sheet with a request built into the app.
2. **It says what it is.** The banner "Sample. Not signed, not sent." stays pinned at
   the top; the header's badge reads "Sample"; in place of the verification line it says
   "Not signed. A real request shows here which of your computers signed it." It never
   shows the verified line.
3. **It ends locally.** Approve and Deny replace the decision bar with "You approved the
   sample. Nothing was sent." or "You denied the sample. Nothing was sent." The first
   answer stands. There is no Face ID prompt.
4. **It cannot reach anything that matters.** It makes no network call, touches no key,
   signs nothing, writes nothing (not the card archive, not the state file, not
   UserDefaults) and never changes the app badge.
5. **A boundary the compiler enforces.** The sample's data and state live in a package
   module, `RipcordSample`, with no dependencies (Foundation only). The app's
   `SampleRequestView` takes only a `SampleRequest` and a close action; it holds no
   `AppModel` or `PhoneContext`. Tests check both the manifest entry and the sources.
6. **It is not a fixture.** It ships in Release builds. The fixture code, its marker and
   the archive check are unchanged.
7. **It is documented** in the App Store review notes and on the site's support page.

## Trade-offs

- A reviewer sees how a request reads and how answering feels, not the encryption or
  the signature. The demo video and the full path in the review notes cover those.
- One more screen to keep accessible; it joins the gallery and the audit in light,
  dark and the largest text.
- The sample reuses the request screen's header and fields, so it reads like a real
  request. Its decision bar copies the real bar's look rather than sharing its code,
  because the real bar is built on the view model that signs. The gallery shows both,
  so drift is caught by eye.
- Without a Face ID prompt the sample does not show the real approval gesture. A real
  prompt would make the sample look like signing, which it is not.

## Consequences

- `ios/RipcordPackage` gains the library product `RipcordSample` and the test target
  `RipcordSampleTests`; the app target depends on the product, and the extension does
  not.
- `Meaning` gains `sample` (the word "Sample", symbol `rectangle.dashed`, the quiet
  colour). It is not a severity or an outcome, so no meaning colour is spent on it.
- New UI tests (`SampleRequestUITests`) and two gallery entries, each in three variants.
- The review notes and the site's support page describe the sample.

## Alternatives considered

- **A hidden review mode** (a launch argument, a tap sequence or a review account):
  guideline 2.5.19 rejects it, and it would be a second, secret code path.
- **Shipping the Debug fixtures:** fake inboxes, paired computers and stand-in services
  in the product, which is exactly what ADR-008 keeps out.
- **A Northglass-run sender that sends reviewers a real request:** real end to end, but
  it pairs Northglass's machine with a stranger's phone, contradicts "the sender is a
  machine you control", and needs a service running through review.
- **No sample, only the video and the notes:** leaves the reviewer with an empty inbox,
  the situation guideline 2.1 rejections most often cite.
