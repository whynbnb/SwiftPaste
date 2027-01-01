<p align="center">
  <img src="Support/Assets.xcassets/AppIcon.appiconset/appicon-mac-256@2x.png" width="128" alt="SwiftPaste icon">
</p>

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
  <img src="docs/preview-en.png" width="720" alt="SwiftPaste panel with hover preview">
</p>

## Highlights

- **Clipboard history** for text, images, and files, with only metadata in
  memory. Rich HTML/RTF is preserved alongside plain text when the source offers it.
- **Menu bar app** with a recordable global hotkey (default `⌘⇧C`), keyboard
  navigation, favorites, a live current-clipboard strip, and a recent-items
  status menu.
- **Panel workflow** — click to copy, multi-select batch favorite/delete/export,
  edit text before copying, per-item expiration, custom panel size, and lazy
  grouping for large histories.
- **Previews and actions** — system Quick Look on `Space`, hover previews, color
  swatches, invisible-character markers, three row styles, text transforms,
  JSON/Base64/URL tools, and on-device Vision OCR.
- **Search** — full-text search while typing, type/date/source filters, recent
  searches, quoted phrases, exclusions, field syntax (`type:`, `app:`, `after:`,
  `before:`, `is:favorite`), regex, and matching snippets in the result strip.
- **Snippets** — reusable replies and templates with groups, tags, search,
  reordering, per-snippet global shortcuts, and `{date}` / `{time}` /
  `{datetime}` / `{clipboard}` / `{year}` / `{month}` / `{day}` / `{weekday}` /
  `{timestamp}` placeholders.
- **Privacy controls** — optional transient/concealed filtering, app blacklists,
  local sensitive-content detection, ignored-content regexes, timed recording
  pauses, clipboard auto-clear, and sleep/lock/quit clearing. All off or empty
  by default.
- **Cleanup and storage** — optional rolling month/year age cleanup, total-size
  cap, per-type history cleanup, manual cleanup, safety backups before
  destructive operations, orphan payload cleanup, and SQLite compaction (FTS5
  optimize + VACUUM + WAL truncate).
- **Backup and restore** — ranged zip export/import with merge or replace modes,
  optional AES-256-GCM password encryption, scheduled automatic backups with
  configurable interval and retention, and JSON settings export/import.
- **Automation and languages** — Shortcuts App Intents, menu bar recent items,
  CLI (`--list`, `--search`, `--copy-latest`), and English / 简体中文 / 繁體中文 /
  日本語 interfaces.

## Quick start

Click the menu bar icon or press `⌘⇧C` to open the panel. Click an entry to copy
it and close the panel; hover an entry for details, press `Space` to open Quick
Look, or star it to save it to favorites. Right-click the menu bar icon for
recent items, recording controls, Settings, About, Restart, and Quit.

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

The Xcode project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
from `project.yml`; run `xcodegen generate` after adding or moving source files.

## Documentation

- [Full guide](docs/guide.md) — complete features, shortcuts, CLI, data layout,
  memory design, and build details
- [完整指南](docs/guide.zh-CN.md) — 完整功能说明、快捷键、命令行、数据位置、内存设计与构建细节

## License

[MIT](LICENSE) © 2026 0x574859
