<h1 align="center"><img src="Assets/Dustoff.png" alt="" width="56">&nbsp; Dustoff</h1>

<p align="center"><strong>Find what is taking up space on your Mac or SD card, then decide what to move to the Trash.</strong></p>

<p align="center">
  <img src="https://img.shields.io/badge/Status-early%20v0.1-orange?style=for-the-badge" alt="Early v0.1">
  <img src="https://img.shields.io/badge/macOS-15%2B-14B8A6?style=for-the-badge" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=for-the-badge" alt="Swift 6">
</p>

<p align="center"><strong>English</strong> | <a href="README.ko.md">한국어</a></p>

<p align="center"><img src="docs/images/review-en.png" alt="Dustoff's review list and the Cleaning Maid chat, shown with sample data" width="860"></p>

## Help make Dustoff more reliable

Dustoff is an early macOS app. We could use help reproducing crashes and slowdowns when the scan fills the list, when items are checked, or when a file disappears from a scanned folder while Dustoff is open.

Try it with disposable files. If something breaks, tell us your macOS version, Dustoff commit or build, which tab was open, and what you did just before the problem. A crash stack with personal paths removed or a screen recording made with sample data helps us reproduce it. [Report a bug](https://github.com/Corados/dustoff/issues/new?template=bug_report.md)

## Core features

- **Find unused apps and leftovers.** Review each app's last recorded use alongside the space taken by the app and its related files. A separate list shows Library files whose app Dustoff could not find.
- **Find large files and old folders.** Scan your Mac, SD cards and connected drives. Search by name or narrow the list to videos in a particular folder.
- **See what grew.** Usage Changes compares your home folders with the most recent scan from an earlier day.
- **See what AI tools store.** Check the disk space used by five Claude and Codex cache folders, Ollama models, Hugging Face Hub storage and Claude's virtual machine. In this build, all eight locations are size only. [Cache verification procedure](docs/ai-storage-verification.md)
- **Review, keep or undo.** Mark items to keep across scans, confirm the paths you want to move to the macOS Trash, or undo the last move. Space becomes available when you empty the Trash.
- **Ask in Korean or English.** Connect Claude Code or Codex to search the local scan results in your own words. You confirm the final move in the app.

## Why Dustoff?

<p align="center"><img src="docs/images/comic-why.png" alt="Four-panel comic: a white cat sees a full storage bar, distrusts a one-button cleaner, finds dusty unused things around the desk, and moves only what it checked to the Trash" width="860"></p>

<table>
<tr>
<td width="50%"><strong>①</strong> The disk is almost full.</td>
<td width="50%"><strong>②</strong> A one-button cleaner will not say what it is about to remove.</td>
</tr>
<tr>
<td><strong>③</strong> The space is taken by apps nobody opens and folders nobody touched in a long time.</td>
<td><strong>④</strong> Dustoff shows each path, leaves uncertain items unchecked, and moves only what you confirm to the Trash.</td>
</tr>
</table>

Finder can tell you how big a folder is. It takes longer to work out which apps are still in use, which files belong to a project, and what will actually move when you clean up. Dustoff puts the scan, the items you want to review, and the final list of paths on one screen.

| What you do | What happens |
|---|---|
| Open Dustoff | Dustoff starts scanning apps, leftovers and AI tool storage. On the first launch, choose folder access to start the file, folder and disk usage scans. All six lists populate automatically on later launches. |
| Browse the list, or ask for something specific in chat | The left list shows the matching items. **Show Full List** returns to the full scan without starting over. |
| Check the items, then review and confirm | The confirmation shows the exact paths and their sizes. Dustoff moves only the confirmed items to the macOS Trash. |

## How to use it

<p align="center"><img src="docs/images/comic-how.png" alt="Four-panel comic: the cat starts a scan, points at the largest item, answers the Cleaning Maid in the chat, and confirms the move to the Trash" width="860"></p>

<table>
<tr>
<td width="50%"><strong>①</strong> Open Dustoff and it scans your Mac.</td>
<td width="50%"><strong>②</strong> Check items by last-used date and size.</td>
</tr>
<tr>
<td><strong>③</strong> Ask the Cleaning Maid in the chat. It checks only what you agree to.</td>
<td><strong>④</strong> Review every path and confirm. Everything goes to the Trash, so you can put it back.</td>
</tr>
</table>

## Design choices

- **Scan locally.** Searching uses a local catalog of paths, file sizes, and dates. It can match Korean and romanized names, and distinguish video files from subtitles and metadata.
- **Bring your own assistant.** The native cleanup tools work without an account. Optional chat uses your installed Claude Code or Codex CLI. The selected provider receives your messages and the file metadata the assistant requests. File contents stay outside the chat tools.
- **Keep the final decision in the app.** Preview items, mark them for review, and confirm the exact paths. External storage items require your check in the app. Actual space is reclaimed when you empty the Trash.

## Quick start

**Requirements** macOS 15 or later and the Xcode Command Line Tools with Swift 6.

```sh
git clone https://github.com/Corados/dustoff.git
cd dustoff
./build.sh
open build/Dustoff.app
```

- **Language.** Dustoff shows Korean when Korean is in your preferred languages and English otherwise. To pick one for Dustoff only, use System Settings › General › Language & Region › Applications.
- **Folder access.** Choose **Allow Folders Together…** and Command-click Documents, Downloads and Desktop together in the macOS picker. Dustoff remembers access to the chosen locations on this Mac. **Use Current Permissions** lets macOS prompt for individual locations as needed. Additional folders and drives can be authorized under **Storage → Allow Folders Together…**.
- **SD card or external drive.** The launch scan includes folders and files on connected drives alongside the Mac. For drives connected later, press **Scan** on the Folders or Files tab. macOS permissions and the device's write access determine whether its files can be moved to the Trash.
- **Optional chat.** Open **Clean Up with AI**, choose Claude or Codex and follow the installation and sign-in prompts. Try “Show only the videos from this project” or “Check only the cache for this app.”
- **Refresh.** Press **Scan** again in the relevant tab after adding or changing files or connecting a drive. Ejecting a drive removes its results and selections from the list.

## Development

macOS remembers folder access by the app's signature. `./build.sh` signs with an Apple Development certificate from your keychain when one exists (any free Apple ID set up in Xcode provides one), so access you allow once survives rebuilds. To use a different certificate, set `DUSTOFF_SIGN_IDENTITY`. Without a certificate the app is signed ad hoc, and macOS asks again after every build.

```sh
swift test
```

The default suite uses temporary fixtures. Provider tests are opt-in and use synthetic file names. Set `DUSTOFF_LIVE_FILE_CHAT=1` for Claude or `DUSTOFF_LIVE_CODEX=1` for Codex. Set `DUSTOFF_TEST_IMAGE` to the mount point of a disposable disk image to check the native Trash and restore flow.

Dustoff uses SwiftUI and AppKit. The macOS scan and Trash checks are in `Model.swift`, `FolderScan.swift` and `Trash.swift`. The optional chat tools are in `ChatTools.swift`.
