# Keeping Ripcord patched

Every part of Ripcord that holds outside code is checked for known vulnerabilities every day, and fixes merge by
themselves where that is safe.

| Part | Outside code it ships | How a fix reaches people |
|---|---|---|
| Hub and relay | None. Cloudflare patches the runtime they run on. | Only Ripcord's own fixes: `scripts/deploy-prod.sh` |
| Website | None. | Only Ripcord's own fixes: `scripts/deploy-site.sh` |
| iPhone app | None. iOS updates patch Apple's frameworks. | Only Ripcord's own fixes: a new build |
| Command-line tool | The Rust crates in `cli/Cargo.lock` | A release, then `brew upgrade`; where it was built from source, building it again |
| The tools that build and test them | The npm packages in `worker/`, and GitHub's actions | A merge; nothing to release. The Homebrew tap's own workflow is a copy of the one in `packaging/homebrew`, so an update there also has to be pushed to the tap |

## What happens by itself

1. **Dependabot proposes updates every day** (`.github/dependabot.yml`). A new version waits three days first, so a bad
   one has time to be withdrawn. A security update comes at once.
2. **CI tests each one** (`.github/workflows/ci.yml`): the tool's tests, the servers' tests, and `scripts/audit.mjs`, which
   asks osv.dev about every package in both lock files. An update fails for any known vulnerability that `main` does not
   have. One that `main` has too holds up no update: the checks on `main` and the daily run fail until it is fixed. Now
   and then GitHub has no computer free for a test, mostly no Mac, and cancels it after 15 minutes.
   `.github/workflows/retry.yml` starts such a test again the next day.
3. **An update that passes merges by itself** when `scripts/update-policy.mjs` allows it: a compatible update of one of
   Ripcord's own dependencies, with what only that dependency brings.
4. **Every day** (`.github/workflows/audit.yml`) `main` and the newest release of the command-line tool are checked again.
   Production is compared with `main`: the hub and the relay name the commit they were deployed from, and the website is
   compared file by file. The maintainers hear of a failure, so a fix that nobody merged, or that was merged and never
   released or deployed, is noticed.

## What waits for a person

- **Updates labelled `daily-run`**: the crates the cryptography is made of, the tools that deploy the servers and anything
  those run, updates that may break Ripcord, a package whose maintainers changed, and GitHub's actions. They need a
  review because they reach signing keys or the deploy token.
- **A vulnerable package that another one holds at one exact version**, as Cloudflare's tools do. Dependabot can't move it
  before they do, so a maintainer sets the fixed version under `overrides` in `worker/package.json`. A test says when that
  can go again.
- **A release of the command-line tool.** People have a fix only once it is released and the Homebrew formula names that
  release (`docs/release.md`). A tool built from source has to be built again.
- **Any deploy or app build.** A maintainer starts it and confirms it on the phone. That holds back no fix for a
  vulnerable package in the servers, the website or the app, because they ship no outside code.

## Checking by hand

```sh
node scripts/audit.mjs                 # what this checkout ships and builds with
node scripts/audit.mjs some/Cargo.lock # one lock file
node scripts/audit.mjs --since main    # only what main does not have
node scripts/production.mjs            # whether production runs what this checkout holds
```

They exit 1 when they find something, and 2 when they could not check.

## Setting it up on GitHub

In the repository's settings, turn on Dependabot alerts and Dependabot security updates. The workflows need no secret.

A public repository has these on as well:

- secret scanning with push protection, and private vulnerability reporting, which `SECURITY.md` names;
- immutable releases: once a release is published, nobody can swap its files or move its tag;
- for Actions: read-only permissions unless a job asks for more, actions pinned to a full commit, and a maintainer's
  approval before a workflow runs for somebody from outside;
- a rule that `main` can't be deleted or rewritten.

GitHub mails a failed daily run to one account only: the one that created the workflow, last changed its schedule or last
switched it on. To make that yours, switch `audit.yml` and `retry.yml` off and on again (`gh workflow disable audit.yml`,
then `gh workflow enable audit.yml`). In a public repository GitHub also stops the daily runs after 60 days without any
activity there; switching them on starts them again.

Daily runs start late, often by many hours, and now and then GitHub skips a day. So a run that is missing in the morning is no
fault yet; one that is missing the next day is.

In a private repository the jobs on a Mac are left out: GitHub counts each of their minutes ten times there.

A new part with outside packages, such as an Android app, needs three additions: its folder in `.github/dependabot.yml`,
its lock file in `scripts/audit.mjs`, and its rule in `scripts/update-policy.mjs`.
