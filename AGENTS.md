# Ripcord

End-to-end encrypted approvals and notifications for agents. Agents send a
signed card; the owner approves or denies on the iPhone, where the answer is
signed.

## Layout

| Path | What |
|---|---|
| `protocol/` | `SPEC.md` (normative) and the test vectors |
| `cli/` | Rust core library and the `ripcord` command-line tool, with the skill for agents in `cli/skills/` |
| `worker/` | Cloudflare Workers: the hub and the relay |
| `ios/` | The iOS app and its notification extension |
| `site/` | The getripcord.app website: Markdown sources, the generator and the generated pages (`public/`) |
| `packaging/` | The Homebrew formula and the tap's other files (`packaging/homebrew/`), and the licence of the C library in the Linux programs (`packaging/licences/`) |
| `scripts/` | End-to-end runs, checks, deploys and releases |
| `docs/` | Decisions (`adr/`), releasing, patching, the privacy policy and the App Store listing |

"The owner" is the maintainer who runs the hosted service and makes the releases.

## Commands

- `cli/` (with Homebrew's rustup, after `export PATH="$(brew --prefix rustup)/bin:$PATH"`): `cargo test`,
  `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`.
- To try `ripcord setup` or `ripcord pair` from `cli/target`, give `--hub` of a local hub, and a temporary `HOME` and
  `RIPCORD_HOME`. Without them they pair with the production hub, and `setup` offers to write into your agents' real folders.
- `cargo install --locked --path cli`: builds this checkout's tool and installs it. An agent asks before it does that where
  agents already use `ripcord`, because it can replace the program that asks.
- `worker/`: `npm run verify`. It generates the runtime's types (`worker-configuration.d.ts`) first; before that an editor
  knows none of them.
- `scripts/cli-e2e.sh`: the real hub under `wrangler dev` with the CLI's
  end-to-end tests.
- `spikes/s2-hpke/crosscheck-vectors.sh`: CryptoKit against the vectors.
- `ios/RipcordPackage`: `swift test` (the unit tests; the end-to-end ones run
  against the real CLI and hub).
- `scripts/phone-e2e.sh`: the package's phone-side end-to-end tests against the
  real CLI, hub and relay code.
- `xcodegen generate`, in `ios/`: regenerates the Xcode project from
  `ios/project.yml`.
- `scripts/ios-test.sh unit|ui|e2e`: the app's tests on the `Ripcord QA`
  simulator (`e2e` drives the real app against the real CLI, hub and relay). `build` builds the app and its tests once, for
  runs with `RIPCORD_PREBUILT=1` on `Ripcord QA` and `Ripcord QA 2` side by side; `boot` only starts a simulator.
- `scripts/ios-gallery.sh`: renders every screen and state in light, dark and the largest text on two simulators at a time,
  audits each, and exports the screenshots to `ios/build/gallery/`; then checks the largest text on the smallest iPhone,
  `Ripcord QA SE` (about fifteen minutes in all).
- `scripts/ios-store-screenshots.sh`: the five App Store screenshots from the fixtures, on `Ripcord QA` (1206x2622)
  and `Ripcord QA Max` (1320x2868, made on first use), to `ios/build/store-screenshots/<width>x<height>/`; see
  `docs/app-store/screenshots.md` and the demo video's `docs/app-store/demo-video.md`. `ios-test.sh` also reads
  `RIPCORD_SIMULATOR`, `RIPCORD_SIMULATOR_TYPE` and `RIPCORD_STATUS_BAR=clean`.
- `node --test 'scripts/*.test.mjs'`: the scripts' offline tests.
- `node scripts/audit.mjs`: checks every package in both lock files for known vulnerabilities at osv.dev. How updates
  merge by themselves, and what waits for a review: `docs/patching.md`.
- `node scripts/production.mjs`: whether the live hub, relay and website are what this checkout holds. It only reads: the
  hub and the relay name the commit they were deployed from.
- `node scripts/privacy-manifests.mjs`: checks the two `PrivacyInfo.xcprivacy` manifests against
  the code and the App Privacy answers; `ios-release.sh` runs it before archiving.
- `node --test 'site/test/*.test.mjs'`: the website's tests. `node site/build.mjs [--check]`
  regenerates `site/public/*.html` from `docs/PRIVACY.md`, `SECURITY.md` and
  `site/content/`; `--check` writes nothing and fails when a page is stale.
- `scripts/site-check.sh [--live]`: serves `site/` under `wrangler dev` and checks each
  path's status and headers; `--live` checks the deployed site and the `www` redirect.
- `scripts/release-binary.sh <target> <folder>`: builds and packs the command-line tool for one kind of computer, as the
  Release workflow does for a tag; it uploads nothing. See `docs/release.md`.
- `scripts/homebrew-formula.sh --local`: packs this computer's program, installs it with the formula through a
  temporary tap, tests it, then uninstalls `ripcord`, nothing else, and untaps. It refuses to start on an empty or failing
  `brew list` and where a ripcord is installed already. Homebrew may first download the tools of its own checks.

## Maintainers' commands

These work on live accounts (Cloudflare, App Store Connect, the releases), so each run needs the owner's yes. Tokens and
keys come from the environment or from a file it names, never from the repository.

- `scripts/deploy-dev.sh`: the development hub and relay.
- `scripts/deploy-prod.sh [--rollback] [--override-at-terminal]`: the production hub and relay on `getripcord.app`.
  A deploy refuses a working tree
  with uncommitted or untracked changes and prints the commit it deploys. Before its first Cloudflare call it waits
  for the owner's signed yes on the phone; `--override-at-terminal` replaces that with the owner typing
  `getripcord.app` at a terminal, for when the hub is down. A deploy whose checkout moves or changes while the owner
  is asked deploys nothing.
- `scripts/deploy-site.sh [--rollback]`: the website on `getripcord.app`, then a check of the live site. While `www`
  redirects, it leaves the zone's redirect rules alone. Otherwise it reads them first, stops if one is not its own, and
  applies `site/redirect-rule.json` after the deploy.
- `scripts/homebrew-formula.sh <version>`: downloads the four programs of that published
  release, checks with `gh attestation verify` that the Release workflow built them from its tag, and writes their
  addresses and checksums into the formula. It only reads; pushing the formula to the tap is the step that needs a yes.
- `scripts/ios-profiles.sh [--dry-run]`: makes and installs the two App Store
  provisioning profiles, which changes the Apple developer account; `--dry-run` only reads.
- `scripts/ios-release.sh [--store] [--archive-only] [--no-wait] [--allow-dirty]`: archives,
  checks, uploads to internal TestFlight and waits. Without `--store` the build is
  internal-only and points at the development relay. `--store` builds against the production
  relay (`https://relay.getripcord.app`, the Release `RIPCORD_RELAY_URL`), requires the
  production relay and hub health checks and the push probe to pass first, and leaves out
  `testFlightInternalTestingOnly`. `--archive-only` uploads nothing, but still reads App Store Connect. A `--store` run
  first waits for the owner's signed yes on the phone (`scripts/owner-yes.sh`). See `docs/release.md`.
- `node scripts/relay-probe.mjs <relay URL>`: proves a relay can push (R2 with a made-up token,
  R5, R7 expecting 502 `apns_rejected`, then R4 whenever R2 made a device);
  `ios-release.sh --store` runs it against production. It talks to that relay and to Apple, so
  it runs against production only as that release step; its offline tests are in
  `scripts/relay-probe.test.mjs`. See `docs/release.md`.
- `scripts/asc-listing.sh [--apply] [--screenshots DIR]`: the App Store listing in `docs/app-store/`.
  Without `--apply` it reads App Store Connect and prints what would change, and writes nothing.
  `--apply` waits for the owner's signed yes on the phone first, and needs
  `RIPCORD_REVIEW_FIRST_NAME`, `RIPCORD_REVIEW_LAST_NAME` and `RIPCORD_REVIEW_PHONE` in the environment (never in a file).
- `scripts/owner-yes.sh ACTION TARGET COMMIT`: the signed yes that `deploy-prod.sh`, `ios-release.sh --store` and
  `asc-listing.sh --apply` wait for (a critical card that needs Face ID); exits 0 only for an approve. The scripts' tests
  run it with a stub `ripcord`.

## Rules

- A protocol change goes into `protocol/SPEC.md` first; the vectors come from
  `cargo run --example gen_vectors` and are never edited by hand.
- Secrets (the APNs key, Cloudflare tokens) never enter the repository, a log or
  a chat.
- A test never reaches the production servers, a real phone or a real agent's folder.
