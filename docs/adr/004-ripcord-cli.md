# ADR-004: The ripcord command-line tool

## Status

Accepted.

ADR-010 changed decision 5: `pair` defaults to `https://hub.getripcord.app`.

## Context

The sender half of Ripcord is the `ripcord` command, built on the protocol core
and tested end to end against the real hub's code running locally.
`protocol/SPEC.md` leaves some choices open. The sender code lives in the `cli/`
crate as `ripcord::sender`, behind a default `cli` feature, so the protocol core
still builds with no network dependencies. I/O is blocking, with one thread per
phone while waiting.

## Decision

1. **Where the sender keeps its state.** `$RIPCORD_HOME`, else
   `$XDG_CONFIG_HOME/ripcord`, else `~/.config/ripcord`: a 0700 directory with
   0600 files. It is refused when others can change the directory or read a file,
   as ssh refuses an exposed key. An empty variable counts as unset.
2. **How the sender key is stored, for now.** On a Mac the Keychain would be the
   natural place. But the login keychain grants an item to the binary's code
   signature, which changes with every unsigned build, so each rebuild would
   prompt, and a prompt would block a script running without a terminal. The
   data-protection keychain needs entitlements a plain command-line binary lacks.
   So the key is in a 0600 file on every platform. The Keychain can come with
   release programs that are signed with a Developer ID.
3. **One sender key per installation**, shared by all its links: a sender is one
   installation of the tool.
4. **Who confirms a pairing.** A person, at the controlling terminal. `pair`
   checks for one before it makes a slot, because the code comparison is the step
   that catches a photographed QR code.
5. **Defaults for `pair`.** `--name` defaults to the short host name; `--hub`
   falls back to `RIPCORD_HUB`, then to the hosted hub (ADR-010).
6. **Pairing a phone already linked** on the same hub replaces the link and
   removes the old sender from the hub, so the phone never gets each card twice.
7. **Which phones `ask` and `notify` reach:** every linked phone; v1 has no
   per-phone choice.
8. **Card defaults.** `ask` uses severity `warning`; `notify` uses `info` and
   takes `--severity`, because server alerts need it; a notice lives 24 hours.
9. **Exit codes beyond SPEC 7.6.** Usage errors exit 3, not clap's 2, which would
   read as a timeout. stdout carries only `--json` output, except for `devices`
   and `doctor`, whose report is their output.
10. **The `--json` values**, made normative in SPEC 7.6: five decisions and six
    error values.
11. **Invalid answers.** Each is warned about as it arrives and counts as no
    answer; exit 4 only when no valid answer came and at least one invalid one
    did. A phone's first decision is final at the hub, so one bad answer cannot
    be followed by a good one from the same phone.
12. **An outage after the hub accepted the request** ends as a timeout (2). Exit 3
    means the question could not be asked at all.
13. **When the CLI stops waiting:** at its own `start + timeout + 5 s`; it relies
    on the hub only for the `expired` message, not for its clock.
14. **The WebSocket's TLS** is the CLI's own rustls configuration (ring,
    Mozilla's roots from webpki-roots), the same stack ureq uses, instead of
    tungstenite's TLS features, so one configuration serves both. The text
    `ping` every 30 s keeps an idle connection from being dropped along the way;
    the hub answers it without waking the inbox object.
15. **How `unpair` names a phone:** its number in `ripcord devices` or its exact
    name. The link is removed locally even when the hub cannot be told, because
    the sender's trust lives in its own links.
16. **Names from the hub are untrusted display text.** Control and
    bidirectional-formatting characters are replaced before they reach a
    terminal or the links file.
17. **Subcommands have no help flag.** clap reads any free-standing argument that
    starts with `-h` as the help flag, so `ripcord ask "-hard reset of main"`
    printed help and exited 0, and exit 0 from `ask` must mean a verified
    approval and nothing else (SPEC 7.6). Every subcommand sets
    `disable_help_flag`; only `ripcord -h`, `--help`, `-V` and `--version`
    exit 0, and `ripcord help <command>` still shows a subcommand's help.
    Callers put `--` before untrusted titles.
18. **Proxies and the host name.** ureq reads the standard proxy variables
    (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`); the WebSocket
    ignores proxies, so on a proxy-only network the wait falls back to long
    polls. `default_sender_name` runs `hostname -s` through `PATH`.

**Dependencies** are optional exact pins behind the `cli` feature: clap, qrcode,
ureq, rustls, tungstenite and webpki-roots. `docs/patching.md` says how they
are updated. The binary reads `RIPCORD_HOME`, `RIPCORD_HUB`, `HOME` and `XDG_CONFIG_HOME` itself, ureq
reads the proxy variables above, and `default_sender_name` runs `hostname -s`
through `PATH`; it has no hidden switches or test hooks.

**A requirement for whatever guards an agent.** The phones a sender trusts are whatever its
state directory lists. An agent that can write that directory, or that drives
`ripcord pair` through a pseudo-terminal and plays the phone itself, can approve
its own requests. The threat model leaves the sender machine out, so whatever
guards the agents on a computer must treat `ripcord pair`, `ripcord unpair`,
`ripcord setup` (ADR-015) and the state directory as guarded.

## Consequences

- The sender key sits in a file, not the Keychain, until signed release builds
  exist; the 0600 mode and the refusal of exposed state are the protection.
- Withdrawing a request on Ctrl-C is not built (it needs a signal-handling
  dependency); an abandoned request expires on its own.
- `doctor` does not check the relay: the sender never talks to it, and a failed
  push is reported per request.
- Damaged or exposed local state stops the tool with a message naming the fix; it
  is never silently repaired.
- The WebSocket path over `wss://` has no automated test, because the local hub
  speaks plain `ws://`. It was checked by hand against public TLS hosts: a valid
  certificate reaches the server; expired, self-signed and wrong-host
  certificates are rejected.

## Alternatives considered

- **The platform's application-support directory** for state: needs a dependency
  and differs between macOS and Linux.
- **The macOS Keychain now** for the sender key: prompts on every unsigned
  rebuild (see decision 2).
- **A sender key per link:** multiplies keys for no gain.
- **Clap's default exit code 2 for usage errors:** reads as "no answer in time".
- **tungstenite's own TLS features** for the WebSocket: a second TLS
  configuration beside ureq's.
