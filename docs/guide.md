# SwiftPaste Guide

**English** · [简体中文](guide.zh-CN.md)

[Back to README](../README.md)

This guide covers the full feature set, usage, storage layout, memory design,
and build details. For a quick overview, see the [README](../README.md).

## Features

### History and clipboard

- **Clipboard history** records text, images, and files.
- **Memory-first design** — the list holds only lightweight metadata; full text
  and images live on disk and are read on demand.
- **Menu bar app** (`LSUIElement`) — no Dock icon.
- **Current clipboard** — a live strip shows what is on the clipboard right now,
  marked when it is already in history.
- **Favorites** — star entries and browse them in a separate tab.
- **Source app** — each entry shows a small icon of the app it was copied from
  (can be turned off).
- **History limit** — presets 20 / 50 / 100 / 150 / 200 / 500 / 1000 / 2000 / 5000 /
  10000 entries, a custom value from 1 to 1,000,000, or Unlimited (default 1000).
  Older items beyond a finite limit are removed and their payloads deleted; lowering
  the limit enough to delete many items asks for confirmation. Settings shows the
  current item count and on-disk usage.
- **Age-based cleanup** — optional automatic cleanup by rolling months or years
  (checked at launch and hourly), plus a manual **Clean now** action with
  confirmation. The cutoff is calculated back from today, so reaching a new
  calendar year never deletes the previous year's items in one sweep. Favorites
  are never removed by age cleanup.
- **Storage limit** — an optional total-size cap (presets or custom MB) removes
  the oldest history entries at launch, hourly, or when the limit changes;
  **Clean now** previews and confirms a manual cleanup. **Don't auto-clean when
  over limit** (off by default) keeps history and shows only a warning banner in
  the panel instead; the banner refreshes when the panel opens and links to
  Settings. Favorites are never removed, and the database is compacted to
  reclaim inline text space after the cap removes items.
- **Database compaction** — **Compact** rebuilds SQLite (after merging the FTS5
  index) and truncates the WAL, reclaiming space left by deletions. Settings shows
  the current database footprint, reclaimable pages, and a text/image/favorites
  storage breakdown. Runs off the main thread; **Compact after cleanup** can run
  it automatically when a cleanup actually removes items (off by default).
- **Orphaned files** — Settings detects payload files older than 10 minutes that
  are no longer referenced by history, favorites, or the current clipboard and
  offers a confirmed cleanup, so interrupted writes or crashes don't leak disk
  space.
- **Large history layout** — the list is lazily rendered by SwiftUI, so only visible
  rows exist in memory while search and keyboard navigation cover all matches.
  Settings can switch to day or month grouping.
- **Clear current clipboard** without touching history.
- **Clean up invalid entries** — one click removes clips whose stored payload or
  original files are gone.
- **Clear confirmations** — clearing history or favorites asks for confirmation
  in both the panel and the status bar menu.

### Panel and previews

- **Global hotkey** to toggle the panel; record your own, defaults to `⌘⇧C`
  (can be disabled).
- **Keyboard navigation** — `↑`/`↓` to move, `Enter` to paste, `Space` to
  preview the selected entry with system Quick Look, and `⌘1`–`⌘9` to paste one
  of the first nine entries.
- **Quick Look** — press `Space` to open the selected entry in the system
  `QLPreviewPanel`, and `Space` or `Esc` to close it. Text clips, image clips, and
  existing file paths are supported; multi-file clips show every existing file
  and `↑`/`↓` navigate between them. Quick Look is also available from the entry
  menu. When the search field is focused and empty, `Space` opens Quick Look;
  while typing, `Space` acts as a normal space, and `↑`/`↓`/`Return` exit search
  editing.
- **Hover preview** — a detail popover after a brief hover (100 ms), with a quick
  toggle in the header. Preview actions show up to two primary buttons plus an
  ellipsis menu; all row actions remain available from the entry context menu.
- **Row styles** — detailed, compact, or dense.
- **Image thumbnails** — adaptive (whole image for wide/tall clips, crop for near-square), whole, or center crop; thumbnail resolution is unchanged.
- **Panel height** — few, normal, or many rows visible.
- **Color previews** — hex / `rgb()` / `hsl()` text shows a swatch.
- **Invisible characters** — zero-width and other glyphless formatting characters
  are shown as a `◌` placeholder, so a clip that is only invisible characters no
  longer looks blank.
- **Routes** — reopening the panel returns to history; Settings and Snippets
  stay open only when explicitly selected.

### Actions, transforms, and search

- **Click to copy** — clicking an entry writes it back to the system clipboard
  and closes the panel, ready to paste. Re-copying an existing item or pasting
  it from the panel bumps it back to the top (can be turned off in Settings);
  merely selecting an item does not change the order.
- **Quick actions** — from an entry's menu or the hover preview: open links or
  files, reveal files in Finder, copy a file's path or name, open images in
  Preview, export text as `.txt`, and export images.
- **Text transforms** — right-click a text entry to strip HTML or Markdown, trim
  or join lines, collapse whitespace, drop blank lines, or change case; also
  pretty-print/minify JSON, Base64 and URL encode/decode, and sort or dedupe
  lines. The result is added as the newest entry and copied automatically.
- **Image OCR** — right-click an image to extract its text on-device with Vision;
  the result becomes a new text entry and is copied automatically. OCR runs on
  demand (images are scaled to at most 4096 px) without prewarming or caching.
- **Search history** — filter the list as you type; previews match instantly and
  longer text bodies are searched in the background, with matched snippets
  highlighted. The funnel menu beside the field filters by content type
  (text/image/file), rolling date range (today / last 7 days / last 30 days),
  and source app, with a one-click clear. Search can be turned off in Settings.
- **Search in browser** — search a text entry from its preview or entry menu;
  the engine is configurable (Google, Bing, DuckDuckGo, Baidu, Yandex, or a
  custom URL template with `%@`).

### Snippets, backup, and privacy

- **Snippets** — save common replies, addresses, and templates on their own
  page, reached from the header bookmark and the status menu. Create, edit,
  reorder, delete, search, and click to copy. Bodies may use `{date}`, `{time}`,
  `{datetime}`, and `{clipboard}`, expanded at copy time. Copying a snippet uses
  the normal clipboard path, so it is recorded and follows auto-clear.
- **Backup and restore** — export history, favorites, and snippets as a zip from
  Settings (history/favorites optionally limited to a rolling last 30/90 days,
  rolling last year, or a custom date range), then merge that backup on another
  Mac. Import shows a preview of what will be added and skipped before merging
  by content hash. Backups include history, favorites, snippets, and their
  payloads; settings are not included. Optional **automatic backup** writes a
  full backup at launch and then once a day to a chosen folder, keeping the
  newest 3, 5, or 10 copies.
- **Settings export/import** — export portable preferences (appearance, row and
  panel layout, shortcut, search, privacy, cleanup, storage limit, and app
  blacklist) to a versioned JSON file, then import them after confirmation.
  Machine-specific state such as login item, automatic-backup settings, and
  recording pauses is not included.
- **Pause / resume recording** at any time; pause for 5 / 15 / 60 minutes and it
  resumes automatically. Timed pauses persist across relaunch. The menu bar icon
  shows a slash while paused.
- **Panel lock** (optional) — require Touch ID or the Mac password before the
  panel opens; if system authentication is unavailable the panel still opens so
  you are never locked out. Off by default.
- **Privacy filters** (optional) — ignore pasteboard content marked
  transient/concealed (off by default), never record copies from excluded apps
  (empty by default; SwiftPaste itself is always excluded), and optionally clear
  the system clipboard a few minutes after a copy. Optional switches also clear
  the system clipboard when the Mac sleeps/screen locks or when SwiftPaste
  quits. Auto-clear applies to every clipboard change and copied history items,
  never deletes history or favorites, and its timers live in memory and stop on
  quit.
- **Drag out** — drag an entry into another app; images and files export the
  stored file, text exports as a string, and multi-file clips export as one
  folder (hard-linked where possible).

### Customization

- **Selectable menu bar icons** — eight presets.
- **Launch at login** (bundled build only).
- **Appearance** — system / light / dark, and system / 简体中文 / English.
- **Optional diagnostic logging** — off by default; copy, open, or clear the log
  from Settings. Diagnostics also includes a SQLite + FTS5 integrity check.
- **About** — reachable from the header, the status-bar menu, and Settings.

SwiftPaste only writes copied content back to the system clipboard; it never
auto-pastes by synthesizing `⌘V` or modifies other system state.

## Usage

- Click the menu bar icon to open the panel, or press `⌘⇧C`.
- Click an entry to copy it and close the panel.
- Hover an entry to preview details.
- Press `Space` to open the selected entry in system Quick Look; press `Space` or
  `Esc` again to close it. Use `↑`/`↓` to move between files in a multi-file clip.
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

- `data.sqlite3` — SQLite database storing history, favorites, and snippets metadata, short/medium text bodies, and the FTS5 full-text index
- `Legacy/` — old JSON metadata files moved here after the automatic migration
- `payloads/` — image files and oversized text bodies (small/medium text lives in SQLite)
- `favorites/` — standalone copies of favorited image/oversized payloads
- `DragExport/` — temporary folders for dragging multi-file clips out (cleared at
  launch)
- `Logs/SwiftPaste.log` — diagnostic log (only when logging is enabled)

On first launch after upgrading from an older build, existing `index.json`,
`favorites.json`, and `snippets.json` files are imported into `data.sqlite3` and
moved to `Legacy/`. Text payload files up to 256 KB are moved into SQLite and
indexed with FTS5; larger text and image payloads remain in `payloads/`.

Backup export can be limited to a time range: all time, rolling last 30/90 days,
rolling last year, or a custom start/end date (inclusive by day). The filter is
applied to both history and favorites by their recorded creation timestamps;
import still merges the whole archive by content hash.

Age cleanup and compaction are separate: cleanup removes rows and payload files,
while **Compact database** runs FTS5 `optimize`, SQLite `VACUUM`, and a WAL
checkpoint truncate so the database file itself shrinks. Settings backups store
history, favorites, snippets, and their payloads in a zip; settings are not
included.

## Memory strategy

| Type  | In memory                                              | On disk                                      |
|-------|--------------------------------------------------------|----------------------------------------------|
| Text  | preview (≤ 80 chars) + length                          | SQLite body + FTS5 index (≤ 256 KB), otherwise `.txt` |
| Image | label + optional 64 px thumbnail (released with row)   | original file                                |
| File  | path strings                                           | none (references)                            |

History defaults to 1000 entries; older items beyond a finite limit are removed
and their payloads deleted. Optional age cleanup uses a rolling cutoff from today
and never touches favorites. Unlimited history never trims by count. The
panel lazily renders large lists so memory stays bounded while scrolling, and
can group them by day/month if configured. Images for hover previews are downsampled on demand
(640 px at 2× display scale, down to 360 px at 1×). The panel stays initialized
after its first open for instant reopening, so the process footprint after use
is higher than a freshly launched one.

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

### Tests

```bash
swift test
# or: xcodebuild test -project SwiftPaste.xcodeproj -scheme SwiftPaste -destination 'platform=macOS'
```

Tests use isolated temporary storage directories and cover cleanup cutoffs,
backup round-trips, storage maintenance, snippets, and text transforms.

### Swift Package Manager

```bash
swift run -c release
```

SPM builds a bare executable with no app bundle, so a few bundled-only features
are unavailable (app icon, launch at login). To locate the built binary:

```bash
swift build -c release --show-bin-path
```

`Sources/` and `Package.swift` are the single source of truth; both toolchains
compile the same code.

## License

[MIT](../LICENSE) © 2026 0x574859
