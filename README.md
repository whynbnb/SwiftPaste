# SwiftPaste

**English** · [简体中文](README.zh-CN.md)

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue?logo=apple&logoColor=white" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?logo=apple&logoColor=white" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

> **Note:** This project was built with Vibe Coding (DeepSeek V4.1 Flash 1214 / OpenCode / HITL).

A low-memory clipboard history for the macOS menu bar. Text, images, and files
are captured as you copy; heavy payloads stay on disk while only lightweight
metadata is kept in RAM. Built with Swift 6 + SwiftUI, Apple silicon only,
macOS 15+.

<p align="center">
  <img src="Support/Assets.xcassets/AppIcon.appiconset/appicon-mac-256@2x.png" width="128" alt="SwiftPaste icon">
</p>

<p align="center">
  <img src="docs/preview-en.png" width="720" alt="SwiftPaste panel with hover preview">
</p>

## Highlights

- **Clipboard history** for text, images, and files, with only metadata in memory.
- **Menu bar app** with a recordable global hotkey (default `⌘⇧C`), keyboard
  navigation, favorites, and a live current-clipboard strip.
- **System Quick Look previews** on `Space`, plus hover previews, color swatches,
  invisible-character markers, and three row styles.
- **Quick actions and text transforms** — open or reveal files, copy paths,
  clean up text, convert JSON/Base64/URLs, and run on-device Vision OCR on images.
- **Search anything** as you type, filter by text/image/file, or search selected
  text in your browser of choice.
- **Snippets** for reusable replies and templates.
- **Privacy controls** — optional transient/concealed filtering, an app
  blacklist, timed recording pauses, and optional clipboard auto-clear.
- **Cleanup and storage** — optional rolling month/year age cleanup, total-size
  cap, manual cleanup, orphan payload cleanup, and SQLite compaction (FTS5
  optimize + VACUUM + WAL truncate).
- **Backup and restore** history, favorites, and snippets as a zip, with an
  export time range, optional daily automatic backup, and merge import on
  another Mac. Preferences can be exported/imported as JSON.

## Quick start

Click the menu bar icon or press `⌘⇧C` to open the panel. Click an entry to copy
it and close the panel; hover an entry for details, press `Space` to open Quick
Look, or star it to save it to favorites. Right-click the menu bar icon for
recording controls, Settings, About, Restart, and Quit.

## Requirements and install

- macOS 15 or later
- Apple silicon (arm64)
- Xcode 16+ / Swift 6 for building

Download `SwiftPaste-x.y.dmg`, open it, and drag **SwiftPaste** into
**Applications**. Released builds are ad-hoc signed; if macOS blocks the first
launch, right-click the app and choose **Open**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/SwiftPaste.app
```

## Build

Open `SwiftPaste.xcodeproj` in Xcode and run the **SwiftPaste** scheme, or build
from the command line:

```bash
swift run -c release
```

The Xcode project is generated with
[XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`; run
`xcodegen generate` after adding or moving source files.

## Documentation

- [Full guide](docs/guide.md) — complete features, shortcuts, data layout,
  memory design, and build details
- [完整指南](docs/guide.zh-CN.md) — 完整功能说明、快捷键、数据位置、内存设计与构建细节

## License

[MIT](LICENSE) © 2026 0x574859
