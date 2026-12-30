<div align="center">

<img src="Support/Gust.png" alt="Gust icon" width="128">

# Gust

**Free disk space in your menu bar, and a safe way to get more of it back.**

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

[Install](#install) • [What it clears](#what-it-clears) • [Safety](#safety) • [Command line](#command-line) • [Development](#development)

English | [Türkçe](README.tr.md)

</div>

Gust is a macOS menu bar app for developers. It shows how much disk space is left, finds what Xcode, npm, Docker, Ollama and other tools leave behind, and deletes the items you tick. The interface is in English or Turkish, depending on your system language.

## Features

- Free space in the menu bar, with a notification when it drops below a limit you set
- Caches, simulators, Docker images, AI models, agent worktrees and old build folders in one list
- Items in use are skipped, and Gust tells you which app or process is using them
- Daily folder sizes, so you can see what grew over the last week and move big folders to the Trash
- A check after each clean of how much space the disk really gained
- Optional weekly cleaning of plain caches
- Native SwiftUI with no third-party dependencies

## Install

You need macOS 15 or later and a Swift 6 toolchain (Xcode 16 or later). There is no prebuilt download yet, so build it from source:

```bash
git clone https://github.com/egsec/mac-disk-cleaner.git
cd mac-disk-cleaner
./build.sh
open dist/Gust.app
```

To keep it, move `dist/Gust.app` to `/Applications`.

> [!NOTE]
> `build.sh` signs the app with your Apple Development certificate if you have one. macOS ties notification permission to the signature, so notifications may not work without it. Set `SIGN_IDENTITY` to use another certificate.

## What it clears

| Group | Items |
| --- | --- |
| Xcode | DerivedData, device support, documentation cache, preview data, Swift Package Manager, simulators and their runtimes |
| JavaScript | npm, npx, pnpm, Yarn, Bun, Deno, node-gyp |
| Python | pip, uv |
| Mobile | CocoaPods, Carthage, Gradle |
| Test browsers | Playwright, Puppeteer, Cypress |
| Editors and AI tools | Web caches of installed Electron apps, JetBrains caches, old Claude scratch files |
| Docker | Unused images and build cache, while Docker is running |
| AI models | Hugging Face, LM Studio and Ollama models, one by one |
| AI agent worktrees | Git worktrees left by Claude Code, Codex and Cursor |
| Dormant projects | Build folders such as `node_modules` in projects you have not touched for 30 days (adjustable) |
| Other tools | Homebrew, Go, Cargo, Composer, Electron |

Caches that tools download or build again are ticked by default. Runtimes, simulators, Docker, models, worktrees and projects are not; you choose those yourself. For dormant projects, add the folder that holds your code from the menu.

## Safety

> [!WARNING]
> Gust deletes files permanently. They do not go to the Trash, except for folders you tick in the big folders window.

- Nothing is deleted until you confirm. The one exception is weekly cleaning, which is off by default and covers only ticked caches.
- Before Gust deletes a folder, [`PathGuard`](Sources/Gust/Core/PathGuard.swift) checks its path. It refuses your keychain, `.ssh`, mail, iCloud files and the settings of AI tools, and it does not follow symlinks.
- Apart from its own Claude scratch folder in `/private/tmp`, Gust deletes files only in your home folder. Projects on external drives are listed but kept.
- If an app or process is using an item, Gust skips it. It checks again right before deleting.
- A worktree stays if it has uncommitted changes, unpushed commits, files that exist nowhere else (such as `.env`), a lock, a process working in it, or activity in the last 3 days. The rest go through `git worktree remove`, without `--force`.
- In projects, only known build folders are deleted. The matching project file, such as `package.json`, must be next to them, and git must not track them.
- Folders in the big folders window may hold app data, so they go to the Trash and the space comes back when you empty it. Folders in use are skipped. You cannot tick project folders, folders another tool manages, or the credential and AI tool folders Gust knows about. Most other hidden folders in your home folder are off limits too, apart from a short list and what is inside `.cache`. Gust does not recognise every app in `Library/Application Support`, so check what a folder holds before you tick it.
- Docker is cleaned with its own commands over a local socket. Volumes and `Docker.raw` are left alone.

### When free space grows less than expected

After a clean, Gust compares what it deleted with what the disk gained. If there is a gap and the disk has local APFS snapshots, it says so. It does not delete snapshots.

## Command line

List what Gust would find, without deleting anything:

```bash
dist/Gust.app/Contents/MacOS/Gust --scan --projects ~/Code
```

Check notification permission and send a test notification:

```bash
dist/Gust.app/Contents/MacOS/Gust --test-notification
```

Leave the command running while the permission dialog is open. macOS treats an interrupted request as a refusal.

## Privacy

Gust has no analytics and makes no internet requests of its own. The package managers it asks for cache paths run in your own shell. Folder sizes are kept for 15 days in `~/Library/Application Support/Gust/sizes.json`.

The big folders window skips `Library/Containers` and `Library/Group Containers`, because macOS would ask for permission for each app.

## Development

```bash
swift build
swift test
```

The tests use temporary home folders, so they do not touch your files.

| Path | Contents |
| --- | --- |
| `Sources/Gust/App` | Menu bar app, windows, notifications |
| `Sources/Gust/Core` | Scanning, safety checks and deletion |
| `Support` | Icon and `Info.plist` |

To support another cache, add a `CleanupItem` to [`Catalog.swift`](Sources/Gust/Core/Catalog.swift).
