# App Privacy answers

These are the answers for App Store Connect's App Privacy section. Only the account holder
can enter them, in the web UI, and then Publish. `scripts/asc-listing.sh` does not touch
them (the App Store Connect API has no endpoint for them).

Data collection: **Yes, we collect data.**

Every type below is linked to the person, used for App Functionality only, and never used
for tracking. The two `PrivacyInfo.xcprivacy` manifests declare the same types
(`scripts/privacy-manifests.mjs` checks them, and `scripts/asc-listing.test.mjs` checks this
file against it).

| Apple's type | What it is |
|---|---|
| Identifiers: Device ID | The APNs device token the relay holds |
| Identifiers: User ID | The inbox and computer IDs on Northglass's hub |
| Usage Data: Other Usage Data | Request timing and the approve or deny answers |
| Other Data: Other Data Types | The iPhone's name on the hub; the per-IP pairing and registration counters, kept until the end of the UTC day |

Tracking: **No.** The app does not track, and declares no tracking domains.

Not collected: everything else. That includes User Content, because requests are
end-to-end encrypted and Northglass cannot read them. Contact Info, Location, Diagnostics,
Purchases, Financial Info, Health and Fitness, Contacts, Search History and Browsing History
are not collected either.

The answers match the privacy policy at <https://getripcord.app/privacy>.
