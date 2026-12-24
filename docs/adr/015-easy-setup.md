# ADR-015: Setup in one command, and ready-made programs

## Status

Accepted. Replaces the formula of ADR-010's decision 10, which built from source.

## Decision

1. **`ripcord setup` is where a person starts.** It pairs the iPhone, sends a test request, and offers to tell Claude Code,
   Codex and OpenClaw to ask on the phone before they do something that matters.
2. **Agents are told with files of Ripcord's own:** a skill, and for Codex a rule that lets `ripcord ask` and
   `ripcord wait` out of its sandbox. `setup` names every file first and adds none without a typed yes. It never edits a
   person's own instructions or settings; the README gives the lines for people who want to add them.
3. **The Homebrew formula installs a ready-made program.** The Release workflow builds it from the version's tag, for Macs
   and Linux, Intel and ARM. A checksum goes into the formula only after `gh attestation verify` has shown that this
   workflow built the file from that tag.
4. **Whatever guards `ripcord pair` on a computer guards `ripcord setup` too** (`protocol/SPEC.md` 7.6), because both change
   which phones answer.

## Why

- Somebody who wants Ripcord should get to "my agent asks me on my phone" in a few minutes. Building from source needs a
  compiler and takes minutes, and after pairing nothing told the agents that Ripcord exists.
- Ready-made programs had been turned down because of macOS quarantine and notarisation. That holds for casks and for
  downloads with a browser, not for what a formula downloads.
- A skill is one file that all three agents read, and only when it matters. In trial sessions larger models followed it
  with only its name in view. A small one went ahead without asking, and asked every time once a line in the project's
  instructions named the skill.
- The skill's name says when to use it, because Codex lists skills by their names alone.

## What it costs

- A skill is advice. The texts say so, and say that the question belongs into the script itself where nothing may happen
  without a yes. A hook that can't be skipped may follow (ADR-014).
- People trust a build on GitHub instead of their own. The signed statement says which commit and which workflow made each
  file, and `cargo install` from the source stays possible.
- The programs are not notarised, so macOS refuses or warns about one that was downloaded with a browser. Homebrew is the
  documented way.
