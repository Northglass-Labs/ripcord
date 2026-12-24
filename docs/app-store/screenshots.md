# App Store screenshots

Five screenshots at two sizes, made from the app's own fixtures, so they never show a real
request, repository, path or person.

| # | File | Screen | Why it is in the set |
|---|---|---|---|
| 1 | `1-inbox-mixed.jpg` | The inbox (`inbox-mixed`): two waiting requests, then answered, denied, expired and blocked ones | The whole product at a glance |
| 2 | `2-request-critical.jpg` | A critical request (`request-critical`): the command, where it runs, Approve and Deny | The decision the app exists for |
| 3 | `3-request-approved.jpg` | An approved request (`request-approved`) | What the answer looks like afterwards |
| 4 | `4-pair-code.jpg` | Pairing (`pair-code`): the code to compare with the computer's | Setup takes a minute, with a check against a mistaken pairing |
| 5 | `5-security-explainer.jpg` | How Ripcord protects a request (`security-explainer`, from `empty`) | The end-to-end encryption claim, in plain words |

All five are light mode, with the status bar set to 9:41, full battery and full signal. The app's
own clock reads 9:41 too (`-RipcordFixtureClock 09:41` moves the time zone, not the clock), so the
inbox's times agree with the status bar, and the critical request says "Either answer needs Face
ID", as on an iPhone with Face ID (`-RipcordFixtureBiometry faceID`; the simulator has none enrolled).
`StoreScreenshotUITests` checks both. The sample senders are `studio mac` and
`CI runner`, and the sample hub is `hub.example.net`. No fixture names a third-party product, a
real repository or a real path; `FixtureTests` checks that.

## Sizes

| Folder | Device | Store slot |
|---|---|---|
| `1320x2868` | iPhone 17 Pro Max (`Ripcord QA Max`) | `APP_IPHONE_67` |
| `1206x2622` | iPhone 17 Pro (`Ripcord QA`) | `APP_IPHONE_61` |

## Making them

```sh
scripts/ios-store-screenshots.sh
```

It runs `StoreScreenshotUITests` on both simulators (creating `Ripcord QA Max` if it is
missing), exports the `store-*` attachments from each run's newest `.xcresult`, converts each
with `sips` to a JPEG, and writes `ios/build/store-screenshots/<width>x<height>/<n>-<name>.jpg`.
It fails unless each folder holds five files of exactly its size with no alpha channel, and
otherwise prints `store screenshots: 5 at 1206x2622, 5 at 1320x2868`.

Look at all ten before uploading. The folder is not committed. The owner uploads it with
`scripts/asc-listing.sh --apply --screenshots ios/build/store-screenshots`.

To change a screen, change its fixture in `ios/App/Fixtures/Fixtures.swift` (and keep
`FixtureTests` passing), or the scenario list in `ios/UITests/StoreScreenshotUITests.swift`.
