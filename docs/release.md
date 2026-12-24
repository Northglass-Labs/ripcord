# Releasing the iPhone app (internal TestFlight and store builds)

There are two kinds of build. Each upload is the owner's yes.

- **Internal build** (`scripts/ios-release.sh`, no `--store`): goes to the internal
  TestFlight group "Owner testing" only. It points at the development relay (built from
  `RIPCORD_WORKERS_SUBDOMAIN`, passed as the `RIPCORD_RELAY_URL` build setting), so it
  must never reach external testers or the App Store: the export sets
  `testFlightInternalTestingOnly`, and the script reads back that no group holding the
  build is external.
- **Store build** (`scripts/ios-release.sh --store`): points at the production relay
  `https://relay.getripcord.app`, which is the Release `RIPCORD_RELAY_URL` in
  `ios/project.yml`; the script passes no override and ignores `RIPCORD_WORKERS_SUBDOMAIN`.
  The export leaves out `testFlightInternalTestingOnly`, so the build may go to external
  testers and the App Store. Before any App Store Connect call the script stops unless
  the Release relay URL is the production one, `curl -fsS --max-time 10` on
  `https://relay.getripcord.app/v1/health` and `https://hub.getripcord.app/v1/health`
  both answer `"ok":true` (otherwise: "the production relay or hub is not healthy"), and
  the push probe passes (otherwise: "the production relay cannot push; nothing was sent
  to App Store Connect"; see "The push probe" below).
  The group step, the internal read-back and the `testflight-<n>` tag are unchanged;
  adding the build to external testers or submitting it is the owner's step. Run
  `--store --archive-only` first: it reads App Store Connect, uploads nothing, and its
  archive checks name the production relay in both Info.plists.

### The owner's signed yes

Three release steps wait for the owner's yes on the phone before their first call leaves this computer:
`scripts/ios-release.sh --store` (also with `--archive-only`, since the push probe touches the production relay),
`scripts/asc-listing.sh --apply` and `scripts/deploy-prod.sh` (a deploy or a `--rollback`). Each runs
`scripts/owner-yes.sh ACTION TARGET COMMIT` after its own local checks, which sends a critical card that needs Face
ID: "Ripcord release: ACTION", with the fields `Target` and `Commit` (the commit gets " (dirty)" when the tree has
changes). The step goes on only when `ripcord` exits 0 and reports `"decision":"approved"`; a deny, a timeout after
ten minutes, an unreachable hub, an unpaired computer or an invalid answer stops it with "no signed yes for ACTION on
TARGET". `ripcord` comes from `PATH` with its usual state folder. Internal builds and the listing's dry run ask
nothing.

The yes is for that commit. When it comes back, a deploy, a store build and a listing push check that the checkout
is still at that commit with the same uncommitted changes (as `git status --porcelain` lists them), and otherwise
stop with "the checkout changed while the owner was asked" before anything leaves this computer. A rollback deploys
nothing from the tree, so it does not check.

The production deploy asks through the hub it deploys. For when that hub is down there is
`scripts/deploy-prod.sh --override-at-terminal` (with or without `--rollback`): it asks for `getripcord.app`, typed
exactly, at a terminal, and prints "override used for ACTION on getripcord.app".

App Store Connect app `6839906129`, team `5AZAN5JTXR`. The scripts are
`scripts/ios-profiles.sh`, `scripts/ios-release.sh` and `scripts/asc.mjs` (a small App
Store Connect client; `node --test 'scripts/*.test.mjs'` tests it offline, no network).

### The push probe

A relay answers `/v1/health` with `"ok":true` whether or not it holds a usable APNs key, so
health alone cannot show that a store build's pushes will arrive. Without the key, App
Review's full flow would get no notification. So `--store` also runs
`node scripts/relay-probe.mjs https://relay.getripcord.app`, which follows the relay calls of
`protocol/SPEC.md` section 8.7:

1. R2 registers a made-up production APNs token: 64 random hex characters, new each run.
2. R5 takes a push capability for it.
3. R7 pushes. Apple refuses the made-up token with `BadDeviceToken`, which it answers only
   after accepting the relay's key, and the relay reports that as 502 `apns_rejected`. That
   is the one outcome that passes. A relay with no usable key (`APNS_PRIVATE_KEY`) answers
   503 `apns_unavailable`, and so does one whose key Apple refuses (Apple's 403).
4. R4 removes the device, which also revokes the capability: in every case once R2 has
   made one, after a failure too. A removal that fails fails the probe; the relay deletes a
   leftover device after 90 idle days.

The relay's answer carries only its error code. Apple's reason (`BadDeviceToken`) is in the
relay's log line, which `npx wrangler tail --config wrangler.relay.jsonc --env production`
shows. The probe prints one line, the outcome with the step, the status and the error code,
and never the made-up token, the device secret or the capability. It exits 0 when it passes,
1 when it fails and 2 for a usage error.

The probe runs for `--store --archive-only` too, which also reads App Store Connect, so that
check also waits for the key. Each store release adds one device registration to the
production relay and removes it again, and the registration counts toward the relay's per-address limit (10 a minute). The
probe talks to the live relay and, through it, to Apple: run it by hand only where the
release step would (`node scripts/relay-probe.mjs https://relay.getripcord.app`). Against a
local relay under `wrangler dev` (`http://127.0.0.1:8788`, which has no APNs key) it fails
with `apns_unavailable`, as it should. Its offline tests are `scripts/relay-probe.test.mjs`.

## A public TestFlight link

Anyone with the link can install the app, up to 10,000 people. Apple reviews a build before outside testers get it: in full
for the first one of an app version, usually more quickly after that. Every step writes to App Store Connect, so each needs the
owner's yes. `node scripts/asc.mjs` makes the calls, with the key that `scripts/lib/asc.sh` loads.

1. Upload a store build (`--store`, above). An internal build can never go to outside testers.
2. The texts: `betaAppLocalizations` gets `docs/app-store/en-US/testflight-description.txt`, hello@northglass.io for feedback and
   the marketing and privacy addresses; the build's `betaBuildLocalizations` gets `testflight-what-to-test.txt`.
3. For Apple's reviewer: `betaAppReviewDetails` gets `docs/app-store/review-notes.txt` without the point on the demo video, and
   `demoAccountRequired` false. The contact's name and phone are the owner's to enter, in App Store Connect under TestFlight,
   Test Information. They are never in a file.
4. The group "Public" (`betaGroups`, `isInternalGroup` false) gets the build, and `betaAppReviewSubmissions` sends it to Apple.
5. Once it is approved, `publicLinkEnabled` on the group makes the link. It goes into the README and onto the website.
6. Each later store build goes into the group with its own `whatsNew`, and to Apple again.

## What you need

- An `iPhone Distribution` identity in the keychain.
- The App Store Connect API key env file: the file `RIPCORD_ASC_ENV` names (see `scripts/lib/asc.sh`):
  `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_FILE`
  (a path to the `.p8`). The scripts read the values into shell variables and hand them
  only to `asc.mjs` and `xcodebuild -exportArchive`; the key is only ever a path.
- `RIPCORD_WORKERS_SUBDOMAIN`: the account's workers.dev subdomain, as for
  `scripts/deploy-dev.sh`. The relay URL is `https://ripcord-relay-dev.<subdomain>.workers.dev`,
  passed to the build as `RIPCORD_RELAY_URL` and never written into the repository.
- Xcode, `xcodegen`, Node. `RIPCORD_NODE` names the node binary the scripts use (the tests set it to a fake that records the probe call); unset, they use Homebrew's node@26, else `node` on the PATH.

## The flow

1. `scripts/ios-profiles.sh --dry-run`: read-only. Finds the two bundle IDs and the
   distribution certificate that matches the local identity, and says what it would
   create. Changes nothing.
2. `scripts/ios-profiles.sh`: creates (or reuses) the profiles "Ripcord App Store
   2026-12" and "Ripcord Notification Service App Store 2026-12" and installs them in
   `~/Library/MobileDevice/Provisioning Profiles` and Xcode's `UserData/Provisioning
   Profiles`. **Needs the owner's yes** the first time: it creates objects in the
   developer account. Both App IDs need the Time Sensitive Notifications capability first.
   Only the developer website can turn it on: the App Store Connect API refuses that
   capability type. Turning it on ends the profiles made before it.
3. `scripts/ios-release.sh --archive-only`: preflight against App Store Connect, the
   next build number (highest + 1), `xcodegen generate`, `xcodebuild archive`, then the
   archive checks (below). Nothing is uploaded.
4. `scripts/ios-release.sh`: the same, then export and upload, then waits (up to about
   45 minutes) until the build is `VALID`, makes sure "Owner testing" exists as an
   internal group and holds the build, reads back that every group holding it is
   internal, and tags the commit `testflight-<n>` locally. **The first upload needs the
   owner's yes**: it puts a build on Apple's servers.

Options: `--no-wait` (upload, skip the group step and tag), `--allow-dirty` (build
uncommitted work; `source.txt` and the tag message say so; with `--store` only together with
`--archive-only`, because an uploaded store build must come from a commit). Output is under
`ios/build/release/<n>/`: `source.txt`, `archive.log`, `upload.log`,
`ExportOptions.plist`, the archive and the export.

### The archive checks

Before anything leaves the Mac: the app's and the extension's `RipcordRelayURL` equals
the relay URL and `RipcordApnsEnvironment` is `production`; the app's
`NSFaceIDUsageDescription` is set; the signed entitlements show `aps-environment`
`production` on the app and `group.com.northglass.ripcord` on both; and the app binary
holds no fixture code (the Debug-only marker `ripcord-fixture-build` is absent); and the
app and every extension under `PlugIns/` hold a `PrivacyInfo.xcprivacy` that `plutil -lint`
accepts and whose `NSPrivacyTracking` is false (so an extension added later cannot ship
without one). Before the archive is built, `node scripts/privacy-manifests.mjs` checks the
manifests against the code: each required-reason API in use is declared, each declared one is
in use, tracking is off, and the collected data types equal the App Privacy answers. A Release build
with an empty `RIPCORD_RELAY_URL` refuses to run by design, so a missing relay shows
here, not on the phone. The check compares the relay URL in both Info.plists with the one
the run chose (development for an internal build, production for `--store`).

## What the owner does

- **Export compliance** is answered in the app: `ios/project.yml` declares
  `ITSAppUsesNonExemptEncryption` = `NO` (exempt: all of the app's encryption is Apple's
  CryptoKit and HTTPS), so App Store Connect does not ask for each build. If the app ever
  adds other encryption, the question has to be answered again. The scripts never change it.
- **The group's members.** Add the owner's Apple ID to "Owner testing" in App Store
  Connect, under TestFlight, Internal Testing. The script creates the group when it is
  missing, but never adds people.
- **Install** Ripcord from the TestFlight app on the iPhone.
- Pushing the `testflight-<n>` tag stays the owner's call.

## When something fails

- **The script stops at once with "set RIPCORD_ASC_ENV", "missing App Store Connect env file" or "not usable":**
  nothing was built or sent. Check `RIPCORD_ASC_ENV` and that the three values are set
  and the key file exists.
- **It stops before the archive with `code — detail` lines:** that is Apple's reason (an
  agreement, a revoked or expired key, a key file that cannot be read). Nothing was built;
  fix the cause and run it again. A Program License Agreement that is waiting
  (`FORBIDDEN.REQUIRED_AGREEMENTS_MISSING_OR_EXPIRED`) is the Account Holder's to accept at
  developer.apple.com/account.
- **"The provisioning profile ... is not installed":** run `scripts/ios-profiles.sh`.
- **`ios-profiles.sh` says a profile is INVALID:** its App ID gained a capability or its
  certificate changed. Deleting it and creating it again under the same name is the
  owner's step; the script changes nothing. (`GET /v1/profiles?filter[name]=...` shows
  `profileState`.)
- **`ios-profiles.sh` finds no matching distribution certificate:** the certificate in
  the keychain is not one App Store Connect lists (revoked, expired, or another
  team's). The script does not create certificates.
- **Archive fails on signing:** `security find-identity -v -p codesigning`, and that the
  profiles are in `~/Library/MobileDevice/Provisioning Profiles`. A message about
  entitlements means the profile predates the App ID's capabilities: see INVALID above.
  The tail of `archive.log` is printed.
- **An archive check fails:** the script prints which one and uploads nothing. A wrong
  relay URL or APNs environment is a build-setting problem in `ios/project.yml`; a missing
  signed entitlement means the profile does not carry the capability.
- **"no signed yes for ... on ...":** the phone denied the step, did not answer within ten minutes, or Ripcord could
  not ask (the line before it says which). Nothing left this computer. Run the step again when the owner is ready.
- **"the checkout changed while the owner was asked":** a commit landed or a file changed while the phone was asked,
  so the yes no longer covers what would ship. Nothing left this computer. See what changed, then run the step again.
- **The script refuses the working tree:** commit the changes, or pass `--allow-dirty`. A
  store build that is uploaded refuses `--allow-dirty` ("an uploaded store build must come
  from a commit"); commit first.
- **"the production relay cannot push":** the push probe's line above it says which step
  failed and how. 503 `apns_unavailable` means the relay could not push through Apple: no
  usable APNs key (the secret `APNS_PRIVATE_KEY` on `ripcord-relay`), a key Apple refuses, or
  Apple out of reach; the relay's log line names the reason. Fix it, then run the release
  again. Nothing was sent to App Store Connect.
- **Upload fails:** the tail of `upload.log` is printed. An ITMS error there is Apple's
  message about the binary (for example a missing privacy declaration).
- **Build stuck in PROCESSING for 45+ minutes:** the script exits 3 and names the last
  state it saw (`UNKNOWN` means the polls themselves failed, and each printed why). Check
  App Store Connect, TestFlight. The upload itself succeeded; the group step and the tag
  did not run, so run the group step by hand or upload the next build.
- **"not an internal group" or a WARNING that a group holding the build is not internal:**
  nothing was made visible by the script; remove the build from that group in App Store
  Connect before anyone installs it.
- **A 409 adding the build to the group:** the build is already in the group or cannot be
  added; the read-back that follows decides.
- **"tag testflight-<n> was not created":** the tag exists already, or git refused;
  `ios/build/release/<n>/source.txt` has the commit.

# Releasing the command-line tool

Pushing the tag and publishing the release are each the owner's yes.

1. Set the version in `cli/Cargo.toml` and merge it to `main`.
2. After a change to the Release workflow, start it by hand on GitHub first (Actions, Release, Run workflow). That is a
   trial: it builds all four files and makes no release.
3. Once that commit's checks are green, push the tag `v<version>`. `.github/workflows/release.yml` builds the tool for
   Macs and for Linux, each for Intel and ARM processors, and attaches the files to a draft release with their checksums.
   GitHub also signs a statement of the commit and the workflow that made each file;
   `gh attestation verify <file> --repo Northglass-Labs/ripcord` checks it. Each file also holds the licences of the code
   by others in the tool, which the build collects (`scripts/third-party-licences.mjs`); a crate that brings none stops
   the release. When GitHub has no Mac free, it cancels that build after 15 minutes; `gh run rerun <run> --failed` tries
   again.
4. Publish the draft.
5. Run `scripts/homebrew-formula.sh <version>`. The script downloads the four files, checks with `gh attestation verify`
   that the Release workflow built each one from the tag, and writes their addresses and checksums into the formula.
   Commit it here, then push it to the tap `Northglass-Labs/homebrew-tap` with whatever else has changed in
   `packaging/homebrew`: the tap holds a copy of that folder. The tap's workflow installs and tests the formula. People
   then get it with `brew upgrade`.

`scripts/release-binary.sh <target> <folder>` builds and packs one of the files on this computer.
`scripts/homebrew-formula.sh --local` installs that file with the formula through a temporary tap, tests it and removes it
again. Homebrew may first download the tools of its own checks.
