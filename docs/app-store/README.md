# The App Store listing

The listing is kept as files so a change to it is a reviewed change, and one script pushes
it. Nothing here is pushed until the owner runs the script with `--apply`.

| File | What it is |
|---|---|
| `en-US/name.txt`, `subtitle.txt` | The app's name (30 characters at most) and subtitle (30) |
| `en-US/keywords.txt` | Search keywords, 100 bytes at most |
| `en-US/promotional_text.txt` | Promotional text, 170 characters at most |
| `en-US/description.txt` | The description, 4,000 characters at most; its last line is the endorsement |
| `en-US/support_url.txt`, `marketing_url.txt`, `privacy_url.txt` | The three URLs, all on getripcord.app |
| `review-notes.txt` | Notes for App Review, 4,000 bytes at most |
| `en-US/testflight-description.txt`, `testflight-what-to-test.txt` | The public TestFlight page and what testers are asked to try; `docs/release.md` says how they get there |
| `app-info.json` | Categories, copyright, release type, content rights, price |
| `age-rating.json` | The age rating answers: every one None or No (4+) |
| `app-privacy.md` | The App Privacy answers, which only the owner can enter |

The name, subtitle, keywords, promotional text and description name no third-party product.
The review contact's name and phone are never in these files; the script reads them from the
environment.

## Pushing it

`scripts/asc-listing.sh` loads the App Store Connect key as `scripts/ios-release.sh` does,
from the file `RIPCORD_ASC_ENV` names; see `scripts/lib/asc.sh`.

- `scripts/asc-listing.sh` reads App Store Connect and prints what would change. It
  writes nothing.
- `scripts/asc-listing.sh --apply` first waits for the owner's signed yes on the phone
  (`scripts/owner-yes.sh`; a deny or no answer stops it), then writes the localizations, categories, age rating,
  content rights, the platform's editable version (renamed to 1.0.0 if it has another name, created only if none can be edited), copyright, release type, review
  details and price, in that order. It stops before any write if the files break a limit or
  the contact variables are missing: `RIPCORD_REVIEW_FIRST_NAME`, `RIPCORD_REVIEW_LAST_NAME`
  and `RIPCORD_REVIEW_PHONE` (with a `+` country code).
- `--screenshots DIR` also replaces the two screenshot sets. `DIR` holds JPEG or PNG files
  (no alpha) at 1320x2868 (`APP_IPHONE_67`) and 1206x2622 (`APP_IPHONE_61`), directly or in
  subfolders; each set is uploaded in file-name order. The screenshots are
  `ios/build/store-screenshots` (not committed).

Run it only after the site, the public repository and the Homebrew tap are live: the listing
links to them and the review notes tell the reviewer to install the tool.

## What the owner does in the web UI

The script does not cover these:

- the App Privacy answers (`app-privacy.md`), then Publish;
- availability, the EU trader status and the agreements;
- attaching the build and the demo video to the submission;
- Submit for review.
