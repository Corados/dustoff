<h1 align="center"><img src="Assets/Dustoff.png" alt="" width="56">&nbsp; Dustoff</h1>

<p align="center"><strong>Find what is taking up space on your Mac or SD card, then decide what to move to the Trash.</strong></p>

<p align="center">
  <img src="https://img.shields.io/badge/Status-early%20v0.1-orange?style=for-the-badge" alt="Early v0.1">
  <img src="https://img.shields.io/badge/macOS-15%2B-14B8A6?style=for-the-badge" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=for-the-badge" alt="Swift 6">
</p>

<p align="center"><strong>English</strong> | <a href="README.ko.md">한국어</a></p>

<p align="center"><img src="docs/images/review.png" alt="Dustoff's Mac review list and optional assistant, shown with sample data" width="860"></p>

## Why Dustoff?

Finder can tell you how big a folder is. It takes longer to work out which apps are still in use, which files belong to a project, and what will actually move when you clean up. Dustoff puts the scan, the items you want to review, and the final list of paths on one screen.

| What you do | What happens |
|---|---|
| Open Dustoff | Apps and leftovers start immediately. On the first launch, choose how to authorize folders to start the file, folder and disk usage scans. All five lists start automatically on later launches. |
| Browse the list, or ask for something specific in chat | The left list shows the matching items. **전체 목록 보기** returns to the full scan without starting over. |
| Check the items, then review and confirm | The confirmation shows the exact paths and their sizes. Dustoff moves only the confirmed items to the macOS Trash. |

## Design choices

- **Scan locally.** Searching uses a local catalog of paths, file sizes, and dates. It can match Korean and romanized names, and distinguish video files from subtitles and metadata.
- **Bring your own assistant.** The native cleanup tools work without an account. Optional chat uses your installed Claude Code or Codex CLI. The selected provider receives your messages and the file metadata the assistant requests. File contents stay outside the chat tools.
- **Keep the final decision in the app.** Preview items, mark them for review, and confirm the exact paths. External storage items require your check in the app. Actual space is reclaimed when you empty the Trash.

## Quick start

**Requirements** macOS 15 or later and the Xcode Command Line Tools with Swift 6. The repository is private and requires GitHub access.

```sh
git clone https://github.com/Corados/dustoff.git
cd dustoff
./build.sh
open build/Dustoff.app
```

- **Folder access.** Choose **폴더 함께 허용…** and Command-click Documents, Downloads and Desktop together in the macOS picker. Dustoff remembers access to the chosen locations on this Mac. **기존 권한 사용** lets macOS prompt for individual locations as needed. Additional folders and drives can be authorized under **저장 장치 → 폴더 함께 허용…**.
- **SD card or external drive.** The launch scan includes folders and files on connected drives alongside the Mac. For drives connected later, press **조사** on the folder or file tab. macOS permissions and the device's write access determine whether its files can be moved to the Trash.
- **Optional chat.** Open **AI와 정리**, choose Claude or Codex and follow the installation and sign-in prompts. Try “Show only the videos from this project” or “Check only the cache for this app.”
- **Refresh.** Press **조사** again in the relevant tab after adding or changing files or connecting a drive. Ejecting a drive removes its results and selections from the list.

## Development

macOS remembers folder access by the app's signature. `./build.sh` signs with an Apple Development certificate from your keychain when one exists (any free Apple ID set up in Xcode provides one), so access you allow once survives rebuilds. To use a different certificate, set `DUSTOFF_SIGN_IDENTITY`. Without a certificate the app is signed ad hoc, and macOS asks again after every build.

```sh
swift test
```

The default suite uses temporary fixtures. Provider tests are opt-in and use synthetic file names. Set `DUSTOFF_LIVE_FILE_CHAT=1` for Claude or `DUSTOFF_LIVE_CODEX=1` for Codex. Set `DUSTOFF_TEST_IMAGE` to the mount point of a disposable disk image to check the native Trash and restore flow.

Dustoff uses SwiftUI and AppKit. The macOS scan and Trash checks are in `Model.swift`, `FolderScan.swift` and `Trash.swift`. The optional chat tools are in `ChatTools.swift`.
