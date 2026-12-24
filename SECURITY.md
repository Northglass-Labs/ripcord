# Ripcord Security Policy

## Reporting a vulnerability

Email hello@northglass.io with "Security" in the subject, or use [GitHub's private vulnerability reporting](https://github.com/Northglass-Labs/ripcord/security/advisories/new).

Do not open a public issue for a vulnerability.

## What to include

- What the problem is and where it is: the component, the file or the address.
- The steps to reproduce it, or a proof of concept.
- What an attacker gains from it.
- The version you tested: the CLI release, the app version, or the commit.

Please do not include real request contents or other people's data.

## What happens next

- We acknowledge your report within 3 business days.
- We give a first assessment within 10 business days.
- We update you at least every 14 days.
- For critical and high findings, we ship a fix or give a mitigation plan within 30 days.
- We practise coordinated disclosure: 90 days from your report by default, sooner when a fix ships, or later by agreement.

## Scope

- The `ripcord` command-line tool.
- The hub and relay code.
- Northglass's deployments at `hub.getripcord.app`, `relay.getripcord.app` and `getripcord.app`.
- The iPhone app.
- The protocol, in `protocol/SPEC.md`.

## Out of scope

- Volume-based denial of service.
- Social engineering.
- Physical access to an unlocked device. A way around Face ID or Touch ID, for a request that needs it, is still in scope.
- Attacks that need a compromised sender machine.
- Third-party services, such as Cloudflare and Apple.
- Deployments run by others. A protocol or code bug you find there is still in scope.

## Safe harbour

Research done in good faith within this policy will not meet legal action from Northglass. Good faith means no privacy violations, no degrading the service, and no access to other people's data.

## Supported versions

- The latest `ripcord` CLI release.
- The current version of the app.
- The deployed hub and relay.

## Recognition

With your consent, we credit you in the fix's release notes. There is no paid bounty.
