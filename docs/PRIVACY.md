# Ripcord Privacy Policy

Effective: 2026-12-24

## Who we are

Northglass LLC operates the Ripcord hub, the Ripcord relay and the Ripcord website. Ripcord is a Northglass Product. Write to us at hello@northglass.io.

## Summary

- Ripcord has no accounts, no analytics, no ads, no tracking and no third-party SDKs.
- Requests are end-to-end encrypted. Northglass cannot read them and cannot answer for you.
- Northglass can see metadata: which inbox talks to which computer, when, how large, whether you approved or denied, and the names you gave your iPhone and your computers.
- Northglass uses the data only to deliver requests and answers between your paired computers and your iPhone, to send push notifications (the relay keeps your Apple push token so it can wake your iPhone when a request arrives), and to enforce the rate limits that keep the service available.
- We never use the data for analytics, advertising or profiling, and we never sell it.
- Most data expires on its own within hours or days. Ripcord's servers keep nothing longer than 90 days after its last use.

## The parts of Ripcord

- **The iPhone app** shows requests and signs your answers.
- **The `ripcord` command-line tool** runs on your computer and sends requests.
- **The hub** holds encrypted requests and answers so that the iPhone and the computer can each collect theirs. How long is under "How long we keep data".
- **The relay** sends the push notification through Apple.
- **The website** at getripcord.app.

## What stays on your iPhone

- Keys, in the Secure Enclave.
- Tokens and secrets, in the keychain.
- Paired hubs and computers, received requests and your answers, in the app's storage.
- Whether you have seen the first-run screen, and whether you chose the light or the dark appearance.

Received requests stay until 7 days after they expire, or until you choose Clear history in Settings. The rest stays until you leave the hub or delete Ripcord. iOS can keep keychain items after an app is deleted; they never leave your iPhone.

## What stays on your computer

The `ripcord` tool keeps its sender key in a file only you can read, and its links to the hub: the hub, inbox and sender IDs, tokens, and your phone's public keys and names. `ripcord unpair <number or name>` or `ripcord unpair --all` removes the links. The sender key stays in `~/.config/ripcord` (or `$RIPCORD_HOME`, or `$XDG_CONFIG_HOME/ripcord`, when set) until you delete that folder.

## What Northglass's hub stores

- **A pairing slot:** the slot token's hash, and the computer's public key and name. After your phone claims it: the phone's three public keys, the iPhone's name, the pairing MAC, the inbox ID, the device token's hash and, for a new inbox, its push capability.
- **An inbox's device row:** the device token's hash, the phone's three public keys, the push capability, the iPhone's name, and when the row was created and last used.
- **An inbox's computers:** for each paired computer, its sender ID, the sender token's hash, its public key, its name (by default its short host name) and when it was added.
- **Requests:** request ID, sender ID, kind, created time, expiry (at most 7 days after it is sent), state, cancel reason, and the encrypted envelope, which the hub cannot read.
- **Answers:** request ID, approve or deny, when, which key, and the signature.
- **Rate counters:** a count of pairing slots opened, per IP address, until the end of that UTC day.

## What Northglass's relay stores

- **A device:** the Apple push (APNs) device token; whether it is sandbox or production; when it was created, updated and last used; and the IDs (hashes) of its capabilities. The device secret is never stored. Its hash names the record.
- **A capability:** its ID (a hash), the name (a hash) of its device record, when it was made, and push counters.
- **Rate counters:** a count of device registrations, per IP address, until the end of that UTC day.

## What we cannot see

We cannot read the content of a request: it is encrypted between your computer and your iPhone. We cannot answer for you: an answer must be signed by a key held in your iPhone's Secure Enclave, and we do not have it.

## Service providers

- **Cloudflare** hosts the hub, the relay and the website, and carries their network traffic. It may process IP addresses and connection data.
- **Apple** delivers push notifications. Each push carries the device token, the fixed alert "Ripcord: new request", the hub's address, the random IDs of the inbox, the computer and the request, the request's expiry, the encrypted request when it fits (otherwise the iPhone fetches it from the hub), and a collapse ID if the sender set one. Northglass's relay keeps the device token, as described above, and passes the push to Apple without storing or logging the rest of it: the hub's address, the IDs, the expiry and the encrypted request. Apple's handling is governed by Apple's own terms.
- **Our email provider** handles messages you send to hello@northglass.io.

Each of these providers processes the data only to provide its service to Northglass, and gives it the same or equal protection as this policy.

## Logs

Cloudflare Workers Logs records one line per call to the hub and the relay: the service, the route pattern, the status, the bytes received, the request's random ID, and error and reason codes. Ripcord's own line never holds a token, key, envelope, name, IP address or APNs token. Cloudflare attaches its own metadata to each log event. We checked on 30 November 2026: it includes the request's method, its URL and path, the time, the Worker's name and version, and Cloudflare's own request and trace IDs. The path carries the random IDs of pairings, inboxes, requests, senders and push capabilities. It never carries a name, a key or what a request says. No IP address, request header or body is logged. Logs are kept for 7 days.

## The website

The website at getripcord.app stores nothing about you. It sets no cookies and runs no analytics and no scripts.

## Hubs run by others

You can point Ripcord at a hub run by someone else. That hub's operator holds that hub's data under their own terms, not this policy. Pushes still pass through Northglass's relay, which stores what is described above. Northglass's relay sees the hub's address on each push, with the push's other contents (see "Service providers"), and passes them to Apple without storing or logging the hub's address or the rest of the push (it keeps only the device token, as described above).

## How long we keep data

- Pairing slots: 10 minutes after they open, used or not.
- Requests: 24 hours after they expire. A request expires at most 7 days after it is sent. A request is deleted at once when its computer is removed or the inbox is deleted.
- Answers: with their request.
- Inboxes and relay registrations: until you delete them, or 90 days after their last use.
- Rate counters: the end of that UTC day.
- Logs: 7 days.
- Email you send to hello@northglass.io: it stays in that mailbox until Northglass deletes it. The 90-day limit, which is about Ripcord's servers, does not cover it.
- On your iPhone: as described in "What stays on your iPhone". On your computer: as described in "What stays on your computer".

## Deleting your data

You can delete your data yourself, at once:

- **Remove a computer** (Settings, or `ripcord unpair <number or name>` on that computer) deletes that computer's link on the hub, with its requests and answers. Its unanswered requests show as withdrawn on your iPhone.
- **Leave this hub** (Settings) deletes your iPhone's inbox on that hub: its name, keys, computers, requests and answers. The hub's push capability at the relay is revoked. Leaving the last hub also deletes the relay registration, including the push token.
- **Clear history** (Settings) deletes settled requests stored on your iPhone. Waiting requests and answers not yet sent stay.
- **Deleting Ripcord** removes what it stores in the app's storage on your iPhone. iOS can keep its keychain items, which never leave your iPhone. Server data then expires on its own.

If you do nothing, requests are deleted 24 hours after they expire, and inboxes and relay registrations 90 days after their last use.

If you write to hello@northglass.io, we can answer questions and explain what we hold. Ripcord has no accounts, so nothing Northglass holds can tell us which inbox is yours, and we cannot look up your data by name or email. We therefore cannot delete one person's data on request. Leaving the hub in the app does that at once, and anything left expires on the schedule above.

## Your choices and rights

Notifications and the camera are optional. To pair, your iPhone needs Face ID or Touch ID set up. Ripcord asks for it only when you answer a critical request, or one sent with `--auth biometric`. You can turn off notifications, the camera and Face ID for Ripcord in iOS Settings at any time. Without Face ID or Touch ID you can't answer those requests.

Depending on where you live, you may have the right to access your data, have it deleted, or object to how it is used, and to complain to a data protection regulator. To use these rights, write to hello@northglass.io. See "Deleting your data" for what we can and cannot do.

## Children

Ripcord is not directed to children. We do not knowingly collect data from children.

## Security

How to report a vulnerability, and what we cover, is in the [security policy](../SECURITY.md), also at https://getripcord.app/security.

## Changes to this policy

We post changes here with a new effective date. Material changes are also noted in the repository and in the app's release notes.

## Contact

Northglass LLC, hello@northglass.io.
