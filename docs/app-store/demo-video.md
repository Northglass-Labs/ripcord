# Demo video shot list

The owner records this; App Review sees it as an attachment to the submission.

## Setup

- The build under review, on a physical iPhone, filmed or screen-recorded beside the
  computer's terminal in one frame.
- Do Not Disturb on, and no other notifications on either screen.
- No personal names on either screen. Name the computer something like `studio mac`, use a
  neutral terminal prompt, and keep personal apps off the home screen if it shows.
- Face ID is set up on the iPhone.
- The tool is installed (`brew install northglass-labs/tap/ripcord`) and no pairing exists yet.

## Format

H.264 `.mov`, 60 to 120 seconds, portrait or landscape, with no audio needed. The owner
attaches the file to the submission in App Store Connect.

## Shots

| Time | Shot | On screen |
|---|---|---|
| 0:00 | Title | The terminal and the phone side by side; the app on its empty inbox |
| 0:05 to 0:30 | Pair | `ripcord pair --hub https://hub.getripcord.app --name "studio mac"` prints a QR code; the phone scans it; both show the same code; type `y` on the computer; the phone says it is paired |
| 0:30 to 0:55 | Approve from the lock screen | `ripcord ask "Deploy the site?"` (the default unlock level); the notification arrives on the lock screen; answer with Face ID; the terminal prints the answer and exits 0 |
| 0:55 to 1:10 | Deny in the app | A second request; open Ripcord, tap Deny; the terminal exits 1 |
| 1:10 to 1:30 | Critical request | `ripcord ask --severity critical "Delete branch fix/x?"`; its notification opens Ripcord, which asks for Face ID before Approve; approve; exit 0 |
| 1:30 to 1:50 | Expiry | `ripcord ask --timeout 20 "Restart the build server?"` left alone until it expires; the app shows it expired; the terminal exits 2 |
| 1:50 to 2:00 | Close | The inbox listing the four requests: two approved, one denied and one expired |

Trim to fit 60 to 120 seconds; the pairing, an approval and a denial are the minimum.
Re-record rather than edit if a personal name or a stray notification shows.
