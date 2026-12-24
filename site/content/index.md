# Approvals you sign on your iPhone

Ripcord is an end-to-end encrypted approvals app. An agent or a script asks, your iPhone shows the request, and you approve or deny it there. Your answer is signed on the phone, so nothing in between can answer for you.

## How it works

1. **Set up.** Run `ripcord setup` on your computer. It shows a QR code. Scan it with the app, then check that both screens show the same six-digit code.
2. **Ask.** An agent or a script runs `ripcord ask "Deploy to production?"`. The request is encrypted on your computer and your iPhone gets a notification.
3. **Answer.** You approve or deny on the iPhone. Your answer is signed with a key that never leaves the phone, and the command exits 0 when you approve and 1 when you deny.

```sh
ripcord ask "Deploy to production?" && ./deploy
```

## Install

- **The iPhone app** is coming to the App Store. It needs iOS 17 or later, and Face ID or Touch ID set up.
- **The `ripcord` command-line tool** installs with Homebrew, on a Mac or on Linux: `brew install northglass-labs/tap/ripcord`. The [install page](/install) has the rest.

## The security model in brief

- Requests are end-to-end encrypted from your computer to your iPhone.
- Your answer is signed on the iPhone with a key that never leaves it.
- The hub and the push relay carry ciphertext. They see metadata, such as routing IDs, timing and sizes, and the hub sees whether you approved or denied. They cannot answer for you. The relay can put its own text on the lock screen, but Approve on a notification the app did not write never answers: the request waits in the app.
- A request that does not verify is blocked, and its contents are never shown.
- Failure is closed: a missing answer is never a yes.

The details are on the [security page](/security), with the [privacy policy](/privacy) beside it.

## Source and self-hosting

Ripcord is open source, under the Apache License 2.0: [Northglass-Labs/ripcord on GitHub](https://github.com/Northglass-Labs/ripcord). You can run your own hub, a Cloudflare Worker, and point the command-line tool at it with `ripcord setup --hub https://hub.example.com`. Push notifications still pass through Northglass's relay.

## More

- [Privacy](/privacy): what Ripcord stores, for how long, and how to delete it.
- [Security](/security): how to report a vulnerability, and the threat model.
- [Support](/support): contact, and fixes for the common problems.
