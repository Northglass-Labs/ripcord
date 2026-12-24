# Decision records

Why Ripcord is built the way it is. Each record says what was decided, why, and what it replaced. The rules themselves
are in `protocol/SPEC.md`, `AGENTS.md` and the guides in `docs/`.

| Record | Decides |
|---|---|
| [001](001-hpke-recipient-key-storage.md) | Where the phone keeps the key that opens requests |
| [002](002-protocol-v1-encodings.md) | How version 1 of the protocol encodes things |
| [003](003-hub-and-relay-workers.md) | How the hub and the relay are built |
| [004](004-ripcord-cli.md) | How the command-line tool is built |
| [005](005-names.md) | The name, and where it appears |
| [006](006-ios-app.md) | How the iPhone app is built |
| [008](008-ios-ux.md) | How the app looks and behaves |
| [009](009-sample-request.md) | A sample request, for trying the app without a computer |
| [010](010-production-hosting-and-distribution.md) | Where the servers run, and how people get Ripcord |
| [012](012-lock-screen-answers-need-the-apps-text.md) | Answers from the lock screen only to text that the app wrote |
| [013](013-store-builds-need-a-relay-that-can-push.md) | No app build for the store before its relay has shown that it can push |
| [014](014-the-owners-yes-not-a-policy-engine.md) | Ripcord asks a person for a yes; it does not judge commands |
| [015](015-easy-setup.md) | Setup in one command, and ready-made programs |
