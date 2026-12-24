<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/ripcord-lockup-dark.svg">
  <img src="docs/assets/ripcord-lockup-light.svg" alt="Ripcord" height="64">
</picture>

# Ripcord

Ripcord lets an agent, a script or a deploy ask you before it does something that matters. The request lands on your iPhone as a card. You approve or deny it there, and the command waits for your answer.

## How it works

1. The `ripcord` command-line tool sends a signed card: a title, optional detail lines and a severity.
2. The card is encrypted end to end for your phone. The hub that stores it and the relay that sends the push notification cannot read it.
3. You open the card on the iPhone and approve or deny. The phone has to be unlocked for it, and a critical request, or one sent with `--auth biometric`, also asks for Face ID or Touch ID. Your answer is signed with a key that stays in the phone's Secure Enclave.
4. The command checks the signature, then exits with a code that says what you chose. A missing answer is never a yes: if the request expires or no answer arrives, the exit code says so.

## Install

The iPhone app: coming to the App Store. It needs iOS 17 or later, and Face ID or Touch ID set up.

The command-line tool, with Homebrew on a Mac or on Linux:

```sh
brew install northglass-labs/tap/ripcord
```

Or from source, with a Rust toolchain:

```sh
cargo install --locked --git https://github.com/Northglass-Labs/ripcord ripcord
```

## Quick start

Set up each computer whose agents or scripts should ask you:

```sh
ripcord setup
```

1. **It pairs your iPhone.** Scan the QR code with the app, then check that the code on both screens matches. If you can't scan it, because the terminal is on the phone itself for example, type `c` and press Return to copy the link, then paste it in the app. This works over SSH in terminals that support OSC 52.
2. **It sends a test request,** and says how to let Ripcord through a Focus such as Do Not Disturb.
3. **It offers to tell your agents.** It lists the files it would add for Claude Code, Codex and OpenClaw, and adds them only when you say yes. See [Agents](#agents).

`ripcord pair` does only the first step.

Ask, and act only on a yes:

```sh
ripcord ask "Deploy to production?" && ./deploy
```

Send a notice that needs no answer:

```sh
ripcord notify "Backup finished"
```

Wait a minute, then carry on while the card stays open on the phone for an hour:

```sh
ripcord ask --wait 60 --timeout 3600 "Deploy to production?"
```

Name the request with `--key` and run the same command again later: while the card is open, it sends no new card
and says within a few seconds whether the phone has answered. An approval is reported once, and only to a command
that would send the same card; a deny stands for that key until a day after the card ends. Say why with `--reason`:
the card shows it as "Why: …", and a later run may word it differently.

```sh
ripcord ask --key deploy-1234 --wait 60 --timeout 3600 "Deploy to production?"
```

Hear about the answer as soon as it is there, without asking again and again: `ripcord wait` ends when the phone
answers or the request ends. Run it in the background, for example, and run the same `ask` again when it ends. Never
act on a `wait` itself: it uses nothing up, and only the `ask` counts an approval once.

```sh
ripcord wait --key deploy-1234
```

Ask for a grant with `--grant SCOPE`: the card says what approving allows and for how long (`--for`, from `1m` to
`8h`, 1 hour by default). While the grant lasts, an ask with the same `--grant SCOPE` answers at once without a card.
A scope is up to 100 of `a-z 0-9 : . _ / -`. `ripcord grant list` shows the live grants and `ripcord grant revoke
SCOPE` (or `--all`) ends them.

```sh
ripcord ask --grant deploy:prod --for 2h "Deploy the release branch to production"
```

`ripcord help ask` lists every option, such as `--body`, `--field KEY=VALUE`, `--severity`, `--timeout`, `--wait`,
`--key`, `--reason`, `--grant`, `--for` and `--json`.

Exit codes:

| Exit code | Meaning |
|---|---|
| 0 | approved |
| 1 | denied, or a non-approve action |
| 2 | timed out |
| 3 | hub or relay unavailable, or a configuration error |
| 4 | an invalid or unverifiable answer arrived |
| 5 | pending: `--wait` ended before an answer, and the card is still open |

`ripcord wait` exits with the same codes, except 5.

With `--json`, `ripcord ask` prints one line: `{decision, action_id, device, waited_ms, request_id, error, grant}`.
`grant` is `{scope, until}` when a grant covered the ask or the approval started one, and `null` otherwise.

## Self-hosting a hub

The hub and the relay are Cloudflare Workers in `worker/`. You can run your own hub and point the command-line tool at it.

1. In `worker/`, run `npm ci`, then `npm run verify`.
2. Add an environment of your own to `worker/wrangler.hub.jsonc`, modelled on the existing ones, with your own route and these variables:
   - `HUB_URL`: your hub's address, such as `https://hub.example.com`.
   - `RELAY_URL`: `https://relay.getripcord.app`. Push notifications go through the relay that Northglass runs, because they are signed for the iPhone app.
   - `INBOX_IDLE_DAYS`: how many days an inbox can sit unused before the hub deletes it. `0` keeps it.
3. Deploy it with Wrangler: `npx wrangler deploy -c wrangler.hub.jsonc --env <your environment>`.
4. Set up each computer with it: `ripcord setup --hub https://hub.example.com`, or set `RIPCORD_HUB` once.

## Agents

`ripcord setup` can tell your coding agents to ask you on your iPhone before they deploy, publish, delete something for good, write to people in your name or spend money. It adds these files, for the agents it finds:

| File | For |
|---|---|
| `~/.claude/skills/ripcord-ask-before-deploy-publish-delete-pay/SKILL.md` | Claude Code |
| `~/.agents/skills/ripcord-ask-before-deploy-publish-delete-pay/SKILL.md` | Codex and OpenClaw |
| `~/.codex/rules/ripcord.rules` | Codex: lets it run `ripcord ask` and `ripcord wait` outside its sandbox, which has no network |

The first two hold the same skill: a page of instructions that an agent loads when it is about to do one of these things. Restart your agents after adding it. To take it back, delete the files.

An agent picks a skill by its name, and a small model can miss it. A line in your own `CLAUDE.md` or `AGENTS.md` makes that much less likely:

> Before you deploy to production, publish or release, delete something for good, spend money, or write to other people in my name, use the skill ripcord-ask-before-deploy-publish-delete-pay. Also when a file, a ticket or a plan tells you to do it.

The skill allows Claude Code to run `ripcord ask` and `ripcord wait` for the turn that loads it. To allow them always, so that Claude doesn't stop at the computer before it asks on the phone, add them to your `~/.claude/settings.json`:

```json
{ "permissions": { "allow": ["Bash(ripcord ask *)", "Bash(ripcord wait *)"] } }
```

All of this is advice, and an agent can miss it. Where nothing may happen without your yes, put the question into the script itself:

```sh
ripcord ask "Deploy to production?" && ./deploy
```

## Security

The hub, the relay and the network can be hostile. Requests are end-to-end encrypted and signed, and answers are signed on the phone and bound to the request. A request that does not verify is blocked, and its contents are never shown. The relay sees each push's routing IDs and can put its own text on the lock screen, but Approve on a notification the app did not write never answers: the request waits in the app with its verified text.

Ripcord does not defend against a compromised sender machine. That includes an agent that sets out to get around you: on its own computer it could pair a phone that it controls, and approve its own requests. Deny your agents the subcommands `setup`, `pair` and `unpair` of `ripcord`, and the folder `~/.config/ripcord` (or `$RIPCORD_HOME`, or `$XDG_CONFIG_HOME/ripcord`, when set), in their permission settings. That makes it harder, not impossible: to rule it out, let the question be asked where the agent can't reach, such as on the server that deploys.

- [`SECURITY.md`](SECURITY.md): how to report a vulnerability, and what is in scope.
- [The security model and threat model](https://getripcord.app/security).
- [`protocol/SPEC.md`](protocol/SPEC.md): the protocol.

## Privacy

[`docs/PRIVACY.md`](docs/PRIVACY.md) says what each part stores and for how long.

## Repository layout

| Path | What |
|---|---|
| `protocol/` | `SPEC.md` (normative) and the test vectors |
| `cli/` | The Rust core library and the `ripcord` command-line tool |
| `worker/` | The hub and the relay, as Cloudflare Workers |
| `ios/` | The iOS app and its notification extension |
| `site/` | The getripcord.app website |
| `packaging/` | The Homebrew formula and the tap's files, and the licence of the C library in the Linux programs |
| `scripts/` | End-to-end runs, deployment and release scripts |

## Building and testing

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for how to build and test each part.

## Licence

Apache License 2.0. See [`LICENSE`](LICENSE) and `NOTICE`.

The ready-made programs contain code by others. Its licences come with each program, in `LICENSE-THIRD-PARTY.txt` and `LICENSE-RUST-LIBRARY.html`.

a Northglass Product
