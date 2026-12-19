# SwiftPaste

**English** · [简体中文](README.zh-CN.md)

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue?logo=apple&logoColor=white" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?logo=apple&logoColor=white" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

> **Note:** This project is vibe-coded with **DeepSeek V4.1 Flash** via **OpenCode**.

A low-memory clipboard history for the macOS menu bar. Text, images, and files
are captured as you copy; heavy payloads stay on disk and only lightweight
metadata is kept in RAM. Built with Swift 6 + SwiftUI, Apple silicon only,
macOS 15+.

<p align="center">
  <img src="Support/Assets.xcassets/AppIcon.appiconset/appicon-mac-256@2x.png" width="128" alt="SwiftPaste icon">
</p>

<p align="center">
  <img src="docs/preview-en.png" width="720" alt="SwiftPaste panel with hover preview">
</p>

## Features

- **Clipboard history** for text, images, and files.
- **Memory-first design** — the list holds only metadata; full text and images
  live on disk and are read on demand.
- **Menu bar app** (`LSUIElement`) — no Dock icon.
- **Global hotkey** to toggle the panel; record your own, defaults to `⌘⇧C`
  (can be disabled).
- **Keyboard navigation** — `↑`/`↓` to move, `Enter` to paste, `Space` to
  preview the selected entry with system Quick Look, and `⌘1`–`⌘9` to paste
  one of the first nine entries.
- **Pause / resume recording** at any time; pause for 5/15/60 minutes and it
  resumes automatically. The menu bar icon shows a slash while paused.
- **Click to copy** — clicking an entry writes it back to the system
  clipboard and closes the panel, ready to paste.
- **Quick actions** — open files or links, reveal in Finder, copy a file's
  path or name, open images in Preview, and export text or images.
- **Text transforms** — strip HTML/Markdown, trim or join lines, change case,
  pretty-print/minify JSON, Base64 and URL encode/decode, and sort or dedupe
  lines.
- **Snippets** — save common replies, addresses, and templates on their own
  page, then click one to copy it.
- **Backup and restore** — export history and favorites as a zip, then merge
  that backup on another Mac.
- **Current clipboard** — a live strip shows what is on the clipboard right
  now, marked when it is already in history.
- **Favorites** — star entries and browse them in a separate tab.
- **Hover preview** — a detail popover after a brief hover, with a quick
  toggle in the header.
- **Row styles** — detailed, compact, or dense.
- **Panel height** — few, normal, or many rows visible.
- **Color previews** — hex / `rgb()` / `hsl()` text shows a swatch.
- **Invisible characters** — zero-width and other glyphless formatting
  characters are shown as a `◌` placeholder, so a clip that is only invisible
  characters no longer looks blank.
- **Image OCR** — right-click an image to extract its text on-device with
  Vision; the result becomes a new text entry and is copied automatically.
- **Search history** — filter the list as you type; previews match instantly and
  longer text bodies are searched in the background. A funnel menu beside the
  field narrows results to text, images, or files. Can be turned off in Settings.
- **Search in browser** — search a text entry from its preview or entry menu;
  the engine is configurable (Google, Bing, DuckDuckGo, Baidu, Yandex, or a
  custom URL template with `%@`).
- **Privacy filters** (optional) — ignore pasteboard content marked
  transient/concealed, never record copies from excluded apps, and optionally
  clear the system clipboard a few minutes after a copy (history is kept).
- **Source app** — each entry shows a small icon of the app it was copied
  from (can be turned off).
- **Drag out** — drag an entry into another app; images and files export the
  stored file, text exports as a string, and multi-file clips export as one
  folder (hard-linked where possible).
- **Quick actions** — open a link, open a file, reveal files in Finder, export a
  text clip as a `.txt`, or export an image, from an entry's menu or the hover
  preview. Re-copying an existing item bumps it back to the top.
- **Clear current clipboard** without touching history.
- **Clean up invalid entries** — one click removes clips whose stored payload
  or original files are gone.
- **Transform text** — right-click a text entry to strip HTML or Markdown,
  trim, join lines, collapse whitespace, drop blank lines, or change case; the
  result is added as the newest entry and copied.
- **Selectable menu bar icons** — eight presets.
- **Launch at login** (bundled build only).
- **Appearance** — system / light / dark, and system / 简体中文 / English.
- **History limit** — 20 / 50 / 100 / 150 / 200 entries.
- **Optional diagnostic logging** — off by default; copy, open, or clear the
  log from Settings.
- **About** — reachable from the header, the status-bar menu, and Settings.

## Requirements

- macOS 15 or later
- Apple silicon (arm64)
- Xcode 16+ / Swift 6 (for building)

## Install

Download `SwiftPaste-x.y.dmg`, open it, and drag **SwiftPaste** into
**Applications**.

The released builds are ad-hoc signed, so macOS may warn on first launch.
Right-click the app and choose **Open**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/SwiftPaste.app
```

## Build

### Xcode (recommended)

Open `SwiftPaste.xcodeproj`, select the **SwiftPaste** scheme, and run. The
product is a standard `SwiftPaste.app` (`LSUIElement`, no Dock icon).

The project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
from `project.yml`. Regenerate it after adding or moving source files:

```bash
xcodegen generate
```

### Swift Package Manager

```bash
swift run -c release
```

SPM builds a bare executable with no app bundle, so a few bundled-only
features are unavailable (app icon, launch at login). To locate the built
binary:

```bash
swift build -c release --show-bin-path
```

`Sources/` and `Package.swift` are the single source of truth; both toolchains
compile the same code.

## Usage

- Click the menu bar icon to open the panel, or press `⌘⇧C`.
- Click an entry to copy it and close the panel.
- Hover an entry to preview details.
- Press `Space` to open the selected entry in system Quick Look; press `Space`
  or `Esc` again to close it.
- Star an entry to add it to favorites.
- Right-click the menu bar icon for quick actions:
  - Record clipboard (checked when on)
  - Launch at login (checked when on; disabled in the SPM build)
  - Clear history
  - Settings
  - About
  - Restart
  - Quit

## Data location

```
~/Library/Application Support/SwiftPaste/
```

- `index.json` — history metadata only
- `favorites.json` — favorites metadata only
- `snippets.json` — saved snippets
- `payloads/` — text and image bodies
- `favorites/` — standalone copies of favorited payloads
- `DragExport/` — temporary folders for dragging multi-file clips out (cleared at launch)
- `Logs/SwiftPaste.log` — diagnostic log (only when logging is enabled)

Backups created from Settings store history, favorites, and their payloads in a
zip; snippets and settings are not included.

## Memory strategy

| Type  | In memory                                   | On disk              |
|-------|---------------------------------------------|----------------------|
| Text  | preview (≤ 80 chars) + length               | full `.txt`          |
| Image | label + optional 64 px thumbnail (released with the row) | original |
| File  | path strings                                | none (references)    |

History defaults to 50 entries; older items beyond the limit are removed and
their payloads deleted.

## License

[MIT](LICENSE) © 2026 0x574859
