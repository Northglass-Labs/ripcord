# Contributing to Ripcord

Thank you for helping. This page says how to build and test each part, and what a change needs.

## Build and test

- `cli/`, the Rust command-line tool and core library (needs Rust 1.89 or later):
  `cargo test`, `cargo fmt --check` and `cargo clippy --all-targets -- -D warnings`.
- `worker/`, the hub and the relay (needs Node.js 26): `npm ci`, then `npm run verify`.
- `scripts/`, the tooling's offline tests: `node --test 'scripts/*.test.mjs'`.
- `site/`, the website: `node --test 'site/test/*.test.mjs'`, and `node site/build.mjs --check`
  confirms the generated pages are current.
- `ios/`, the iPhone app: `swift test` in `ios/RipcordPackage`. The app's own tests run
  with `scripts/ios-test.sh unit|ui|e2e` and need Xcode and a simulator.
- `scripts/cli-e2e.sh` runs the command-line tool against the real hub code under `wrangler dev`.
- `node scripts/audit.mjs` checks every outside package for known vulnerabilities.

## Changes

- A protocol change goes into `protocol/SPEC.md` first. The test vectors are generated with
  `cargo run --example gen_vectors`, never edited by hand.
- Do not add a dependency without discussing it first. Open an issue that says what it is for
  and what it costs. The Rust dependencies are pinned to exact versions.
- Use conventional commit prefixes: `feat:`, `fix:`, `docs:`, `test:`, `refactor:`, `chore:`.
- Add or update a test with every behaviour change. For a bug fix, write the failing test first.
- Keep documentation in step with behaviour.

## Licence

By contributing, you agree that your contribution is licensed under the Apache License 2.0,
the same as the rest of the project.

## Security

Do not report a vulnerability in a public issue. Follow [`SECURITY.md`](SECURITY.md).
