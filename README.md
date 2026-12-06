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
| Open Dustoff, or choose a connected SD card from the storage menu | Dustoff scans the selected storage and shows the files and folders it found. The Mac also shows app candidates and related files. |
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

- **SD card or external drive.** Mount it in Finder, then select it in Dustoff's **저장 장치** menu. The listing starts when you select the device. macOS permissions and the device's write access determine whether its files can be moved to the Trash.
- **Optional chat.** Open **AI와 정리**, choose Claude or Codex and follow the installation and sign-in prompts. Try “Show only the videos from this project” or “Check only the cache for this app.”
- **Refresh.** Use the refresh button after adding or changing files. An external drive has its own scan and review list.

## Development

```sh
swift test
```

The default suite uses temporary fixtures. Provider tests are opt-in and use synthetic file names. Set `DUSTOFF_LIVE_FILE_CHAT=1` for Claude or `DUSTOFF_LIVE_CODEX=1` for Codex. Set `DUSTOFF_TEST_IMAGE` to the mount point of a disposable disk image to check the native Trash and restore flow.

Dustoff uses SwiftUI and AppKit. The macOS scan and Trash checks are in `Model.swift`, `FolderScan.swift` and `Trash.swift`. The optional chat tools are in `ChatTools.swift`.
