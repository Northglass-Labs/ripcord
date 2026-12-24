# Support

## Contact

Write to [hello@northglass.io](mailto:hello@northglass.io). Please do not send real request contents or other people's data.

## Try a sample request

On the empty inbox, tap "Try a sample request". It makes no network call and signs nothing, so you can see what a request looks like before you pair a computer.

## Notifications are not arriving

1. Open Settings in the app. The Notifications row reads Allowed, Off or Not asked. When it reads Off, "Open Settings" takes you to iOS Settings to turn notifications on. When it reads Not asked, "Allow" asks iOS for permission.
2. Look at the top of the inbox. When notifications are off, a notice there says "Notifications are off, so requests won't reach your lock screen." and has a Turn on button.
3. Pull down on the inbox to refresh. A request whose push was late shows up then.
4. Is a Focus such as Do Not Disturb on? Let Ripcord through it, on the iPhone: Settings > Focus > the Focus > Apps > Allow Notifications From > add Ripcord.

## "Ripcord blocked an unverified request"

Ripcord shows this when a request does not verify. It shows only that line: no content from the request is displayed, and nothing is signed. The line under it says why in plain words, and Details shows the reason code. If you did not expect the request, leave it. If it keeps happening with your own computer, [write to us](mailto:hello@northglass.io) with the reason shown, not the request's contents.

## Pairing again after a new iPhone

Ripcord's keys stay on the iPhone that made them, so a new iPhone must pair again. On your computer, run `ripcord devices` to list the paired phones, then `ripcord unpair 1` to remove the old one (use its number from that list, or its exact name in quotes), then `ripcord setup` and scan the new code.

## Critical requests can't be answered

Critical requests, and ones sent with `--auth biometric`, need Face ID or Touch ID for each answer. When every one of them fails:

- **Ripcord isn't allowed to use Face ID.** iOS asks you once. If you said no, turn on Face ID for Ripcord in the iPhone's Settings.
- **Face ID was set up again since you paired, or a fingerprint was added or removed.** The key for these answers is bound to the face or the fingerprints of that time, so iOS discards it, and pairing again on its own does not replace it. Open Settings in the app and choose "Leave this hub". Then, on each of your computers, run `ripcord devices` to find this iPhone, `ripcord unpair 1` to remove it (use its number from that list, or its exact name in quotes), and `ripcord setup` to pair it again.

## Deleting your data

You can delete your data yourself, at once, from the app, or on your computer with `ripcord unpair --all`, which removes every paired phone. What each step removes, and what expires on its own, is in the [privacy policy](/privacy#deleting-your-data).

## Reporting a vulnerability

Please do not open a public report. How to reach us and what we cover is in the [security policy](/security#reporting-a-vulnerability).
