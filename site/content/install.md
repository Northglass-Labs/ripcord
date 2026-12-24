# Install the command-line tool

Ripcord has two parts: the app on your iPhone, and the `ripcord` command on each computer or server whose agents or scripts should ask you. This page is for the computer. The app is not out yet: it is coming to the App Store. It needs iOS 17 or later, and Face ID or Touch ID set up.

## 1. Install it

With [Homebrew](https://brew.sh/), on a Mac or on Linux:

```sh
brew install northglass-labs/tap/ripcord
```

Homebrew downloads the ready-made program for your computer. It compiles nothing.

Without Homebrew, with a [Rust toolchain](https://rustup.rs/):

```sh
cargo install --locked --git https://github.com/Northglass-Labs/ripcord ripcord
```

## 2. Set it up

```sh
ripcord setup
```

1. **It pairs your iPhone.** Scan the QR code with the app, then check that both screens show the same six-digit code. Are you connected to the computer from this same iPhone? Then type `c` and press Return to copy the link, and paste it in the app.
2. **It sends a test request.** Your iPhone shows it, and the command says what you answered.
3. **It offers to tell your agents.** For Claude Code, Codex and OpenClaw it can add instructions to ask you before they deploy, publish, delete something for good, write to people in your name or spend money. It lists the files first, and adds them only when you say yes.

## 3. Ask from a script

```sh
ripcord ask "Deploy to production?" && ./deploy
```

The deploy runs only when you approve. Without an answer it does not run.

## Keep it up to date

```sh
brew upgrade northglass-labs/tap/ripcord
```

Something not working? The [support page](/support) has fixes for the common problems.
