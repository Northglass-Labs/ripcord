# ADR-010: Production hosting and distribution

## Status

Accepted. ADR-015 replaces the formula of decision 10: it installs the ready-made programs of a release instead of
building from source.

## Context

- The App Store build needs a relay and a hub that stay up through review and after.
  The development deployment is on workers.dev, which is not meant for that.
- A privacy policy has to state how long each piece of data is kept. The hub deletes
  idle inboxes when `INBOX_IDLE_DAYS` is set; the relay kept device records forever,
  and the app never deleted its own.
- The app is useless without the CLI, so strangers must be able to install it.
  Ripcord is open source and can be self-hosted. Homebrew's own collection already has
  a program named `ripcord` (ADR-005).

## Decision

1. **The zone.** `getripcord.app` on Cloudflare, with Always Use HTTPS, minimum TLS 1.2
   and SSL Full (strict), and without a challenge for browsers, which a command-line
   tool could not answer.
2. **The service.** Two production Workers from a Wrangler `production` environment in
   the existing configs, on custom domains, never on workers.dev:

   | Worker | Domain | Committed vars |
   |---|---|---|
   | `ripcord-hub` | `hub.getripcord.app` | `HUB_URL`, `RELAY_URL` (the two production URLs), `INBOX_IDLE_DAYS` `90`; flag `global_fetch_strictly_public` |
   | `ripcord-relay` | `relay.getripcord.app` | `APNS_TOPIC`, `APNS_TEAM_ID`, `APNS_KEY_ID`, `DEVICE_IDLE_DAYS` `90` |

   Each environment restates its Durable Object bindings, the `v1` migration and
   observability with invocation logs off, and sets `workers_dev` and `preview_urls`
   false. The relay's `APNS_PRIVATE_KEY` is a secret the owner sets in the dashboard;
   it is never in the repository, a log or a prompt.
3. **Retention in configuration.** The relay gains `DEVICE_IDLE_DAYS`, which works like
   the hub's `INBOX_IDLE_DAYS`: `90` in production, `0` (never) in development and
   locally, and a missing or malformed value makes the Worker answer `misconfigured`.
   The app confirms its relay registration every 7 days and deletes it when it leaves
   its last hub, so active phones stay registered and abandoned ones expire.
4. **Deploys.** `scripts/deploy-prod.sh` deploys the relay, then the hub, and checks
   both health endpoints. `--rollback` runs `wrangler rollback --env production`. It
   uses the same token flow as `scripts/deploy-dev.sh`. Every run is owner-approved.
   The development deployment stays.
5. **The website.** `ripcord-site` serves `site/public/` as static assets with no
   Worker script, on `getripcord.app` and `www.getripcord.app`. Security headers come
   from `_headers`. `www` redirects to the apex through a zone Single Redirect rule
   kept in `site/redirect-rule.json` and applied by `scripts/deploy-site.sh`, which is
   owner-approved.
6. **Monitoring** is not part of the app or the servers' code.
7. **The app.** Store builds use `https://relay.getripcord.app`, set for Release in
   `ios/project.yml`, through an explicit `scripts/ios-release.sh --store` mode.
   Development builds keep the development relay and stay internal-only.
8. **The CLI's default hub** is `https://hub.getripcord.app`.
9. **Open source.** `Northglass-Labs/ripcord` under Apache-2.0.
10. **Distribution.** Product tags `v<version>`, and a formula `ripcord` in the Homebrew
    tap `Northglass-Labs/homebrew-tap`. ADR-015 says what it installs.

## Trade-offs

- **One hosted service for everybody.** When it can't answer, the CLI fails closed: no
  answer is never a yes. Whoever wants to depend on nobody hosts a hub of their own.
- **Forgetting idle phones** costs a phone that is neither opened nor pushed to for 90
  days one automatic re-registration when Ripcord next opens.
- **Custom domains bind the service to one zone.** Moving domains later means a new app
  build, because the relay URL is a build setting, and pairing again with the new hub.
- **A redirect rule lives in the zone, not in a Worker.** It is kept in source and
  applied by the deploy script, but a change made in the dashboard would drift from it.
  The live check after each deploy catches that.

## Consequences

- `worker/wrangler.hub.jsonc` and `worker/wrangler.relay.jsonc` gain a `production`
  environment; the relay gains `DEVICE_IDLE_DAYS` in every environment, an idle-expiry
  alarm and tests.
- New scripts: `scripts/deploy-prod.sh` and `scripts/deploy-site.sh` (both
  owner-approved), and `scripts/site-check.sh`.
- `site/` holds the website; `packaging/homebrew/` holds the tap's files.
- The privacy policy can state a retention period for every piece of server data.
- The App Store build cannot ship until the production deployment exists and answers
  its health checks; `ios-release.sh --store` checks them before it archives.
- After installing the store build, a phone pairs again with the production hub. The
  development hub pushes only through the development relay.

## Alternatives considered

- **workers.dev for production:** Cloudflare means it for hobby projects, and its address
  would be in every copy of the app and the CLI.
- **A service binding from the hub to the relay:** faster, but a self-hosted hub on
  another account cannot bind to Northglass's relay, so the hub keeps one code path:
  the relay's URL.
- **Cloudflare Pages for the site:** Workers static assets is Cloudflare's current path
  and matches the rest of the repository's tooling.
- **A Worker that runs first for every site request** (to redirect `www` and add
  headers in code): code to run and to patch where static files do.
- **A formula in Homebrew's own collection:** the name is taken there, and it asks for
  projects that are widely known.
