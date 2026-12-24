# ADR-005: The product is named Ripcord

## Status

Accepted.

## Context

The product's name is in the command, its environment variables and state
directory, the crate, the protocol's domain-separation labels and pairing URI
scheme, the notification categories, the Worker names, the bundle IDs and the
documents. Most of these can't change once somebody depends on them.

## Decision

1. **Names.** The product is Ripcord. The command and crate are `ripcord`; the
   environment variables are `RIPCORD_HOME` and `RIPCORD_HUB`; the state directory
   is `~/.config/ripcord` (or `$XDG_CONFIG_HOME/ripcord`). The Workers are
   `ripcord-hub` and `ripcord-relay`; their development deployments are
   `ripcord-hub-dev` and `ripcord-relay-dev`.
2. **The wire protocol carries the name too.** The labels are
   `ripcord-pair-v1`, `ripcord-pair-code-v1`, `ripcord-card-v1` and
   `ripcord-decision-v1`; the pairing URI scheme is `ripcord://pair`; the test-key
   prefix is `ripcord-test-key-v1:`; the notification categories are `RIPCORD_*`;
   the push alert reads `Ripcord: new request`; the hub's internal header is
   `X-Ripcord-Token-Hash`. They belong to version 1 of the protocol: another name
   for the product would leave them as they are.
3. **Apple identifiers**, in team `5AZAN5JTXR`: the app
   `com.northglass.ripcord` (Push Notifications, App Groups), the notification
   service extension `com.northglass.ripcord.notification-service` (App Groups),
   and the App Group `group.com.northglass.ripcord`, assigned to both.
4. **The App Store listing is "Ripcord: Agent Approvals"** (App Store Connect app
   `6839906129`, SKU `ripcord-ios`), because App Store Connect reports the plain
   name "Ripcord" as already in use. The name under the icon is "Ripcord". The
   listing name can change at any time before submission.

## Consequences

- The App Store listing name and the home-screen name differ.
- In Homebrew the short name `ripcord` belongs to another program. So the tool
  has a tap of its own, and every document names it in full.
