# ADR-014: Ripcord is the owner's yes, not a policy engine

## Status

Accepted.

## Context

- An earlier design, never released, made Ripcord a policy engine: a hook that read every tool call of an agent, judged it
  by rules of its own and asked about anything risky.
- Current agents judge routine risk themselves. Claude Code's auto mode refuses destructive or irreversible actions
  unless the user's intent clears them. Codex runs in a sandbox, and a reviewer agent decides its escalation requests.
  A second classifier that asks a person duplicates that work.
- Asking often costs twice. Every question stops an autonomous run until somebody looks at the phone, and a person who is
  asked all day stops reading the questions.
- What is left is what only a person can decide: what can't be undone, costs money or reaches other people. Each request
  comes with the agent's reason, and never at the cost of stalling a run.

## Decision

Ripcord's job is the owner's yes on a short list of consequential decisions, such as production deploys, publishing,
deletes that can't be undone, messages to people and money. Each card carries the agent's reason. So:

1. Approval cards arrive Time Sensitive.
2. The CLI can stop waiting after a while without withdrawing the card (`--wait`, `--key`, exit 5 `pending`), and it has
   one-tap grants that cover a task for up to a few hours (`--grant`, `--for`).
3. Scripts that act check for the yes themselves.
4. If Ripcord gets a hook of its own again, it is a small one: a few rules that always deny, a bridge to the agents' own
   permission prompts and refusals, and the user's own rules.

## Trade-offs

- Ripcord gives up deciding what is risky. For somebody whose agents run without auto mode, a sandbox or a guard, only
  the questions in their own scripts protect against a mistake. That is the price of asking rarely.
- Waiting without blocking means a yes can arrive after the agent has moved on, and then it counts only if the agent
  retries. The agents' instructions have to say so, and a run that never retries leaves the yes unused.
- A grant trades one card per action for one card per task. While it lasts, the owner does not see the individual
  actions it covers.

## Consequences

- The wire protocol and the test vectors stay at v1. SPEC 7.6 (the CLI's exit codes and `--json`) has exit 5,
  `pending` and a `grant` key.
- The app needs the Time Sensitive Notifications capability.

## Alternatives considered

- **Keep the policy engine and tune its rules down.** Rules that read every command still produce false refusals and asks the
  agents' own classifiers already cover, and every rule needs upkeep as the shell, the agents and their tools change.
- **No Ripcord, only the agents' auto modes.** Nothing would reach the owner's phone. Auto mode's refusals stop the
  agent with no way to say yes from away, and there would be no answer signed on the owner's phone.
