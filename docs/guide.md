# SwiftPaste Guide

**English** · [简体中文](guide.zh-CN.md)

[Back to README](../README.md)

This guide covers the full feature set, usage, storage layout, memory design,
automation, and build details. For a quick overview, see the
[README](../README.md).

## Features

### History and clipboard

- **Clipboard history** records text, images, and files.
- **Memory-first design** — the list holds only lightweight metadata; full text
  and images live on disk and are read on demand.
- **Rich text preservation** — when a copied text offers HTML or RTF alongside
  plain text, those formats are saved in a small sidecar and written back with
  the plain text when pasted. Older tools that don't understand rich formats
  still receive plain text.
- **Menu bar app** (`LSUIElement`) — no Dock icon.
- **Current clipboard** — a live strip shows what is on the clipboard right now,
  marked when it is already in history.
- **Favorites** — star entries and browse them in a separate tab. Favorites have
  their own disk copies, including rich text sidecars.
- **Source app** — each entry shows a small icon of the app it was copied from
  (can be turned off).
- **History limit** — presets 20 / 50 / 100 / 150 / 200 / 500 / 1000 / 2000 / 5000 /
  10000 entries, a custom value from 1 to 1,000,000, or Unlimited (default 1000).
  Older items beyond a finite limit are removed and their payloads deleted; lowering
  the limit enough to delete many items asks for confirmation. Settings shows the
  current item count and on-disk usage.
- **Edit before copy** — right-click a text entry and choose **Edit text**; the
  edited result becomes the newest history entry and is copied immediately.
- **Per-item expiration** — right-click a history entry to set an expiration in
  5 minutes, 1 hour, or 24 hours (or remove an existing deadline). Deadlines are
  persisted, shown with an hourglass badge, and expired history items are removed
  automatically. Favorites are not removed by per-item expiration.
- **Multi-select batch actions** — the header checkmark enters selection mode:
  select all/deselect all, favorite/unfavorite, delete with confirmation, or
  export selected history items as a zip. On the Favorites tab, selected items
  can be removed from favorites or exported. Selection mode exits on tab or
  route changes and panel reopen.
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
- **Per-type cleanup** — Settings can clean all text history or all image
  history separately with a confirmation showing the count and estimated bytes;
  favorites are kept, and **Compact after cleanup** can compact the database
  when enabled.
- **Safety backups** — automatically created before destructive operations:
  clearing history/favorites, purging invalid entries, trimming or bulk
  cleanup, per-type/storage-limit cleanup, and replacing data from a backup.
  They use the normal backup zip format, keep the newest three under `Safety/`,
  and can be restored through **Import Backup…** or revealed from Settings.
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

### Panel, previews, and layout

- **Global hotkey** to toggle the panel; record your own, defaults to `⌘⇧C`
  (can be disabled).
- **Panel size** — few / normal / many rows by preset height, or enable **Custom
  panel size** for a width and height in the range 320–900 × 360–1200 pt.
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
  merely selecting an item does not change the order. Rich text clips write
  HTML/RTF plus plain text.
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
  and source app, with a one-click clear; active filters appear as removable
  chips below the field. Search can be turned off in Settings.
- **Advanced search syntax** — unquoted words are ANDed; `"quoted phrase"` keeps
  spaces; `-word` excludes a term; fields include `type:text|image|file`,
  `app:` / `source:`, `after:YYYY-MM-DD`, `before:YYYY-MM-DD`, and
  `is:favorite`. Regex is available with `re:pattern` or `/pattern/flags`
  (`i`/`m`/`s`/`c`, case-insensitive by default). Matches in snippets appear in
  a compact strip above the list and can be copied directly.
- **Recent searches** — the clock menu beside the search field keeps the latest
  eight non-empty queries, deduplicated case-insensitively, and can clear them.
- **Search in browser** — search a text entry from its preview or entry menu;
  the engine is configurable (Google, Bing, DuckDuckGo, Baidu, Yandex, or a
  custom URL template with `%@`).

### Snippets, backup, and privacy

- **Snippets** — save common replies, addresses, and templates on their own
  page, reached from the header bookmark and the status menu. Create, edit,
  reorder, delete, search, and click to copy. Bodies may use `{date}`, `{time}`,
  `{datetime}`, `{clipboard}`, `{year}`, `{month}`, `{day}`, `{weekday}`, and
  `{timestamp}`, expanded at copy time. Snippets can have an optional **group**,
  comma-separated **tags**, and an optional **global shortcut**; groups can be
  used to filter the snippet list. Copying a snippet uses the normal clipboard
  path, so it is recorded and follows auto-clear.
- **Backup and restore** — export history, favorites, and snippets as a zip from
  Settings (history/favorites optionally limited to a rolling last 30/90 days,
  rolling last year, or a custom date range), then merge or replace on another
  Mac. **Merge** preserves existing data and skips duplicates by content hash;
  **Replace** deletes current data after confirmation and restores the archive
  contents, creating a safety backup first. Import shows a preview of what will
  be added, replaced, or skipped before proceeding. Backups include history,
  favorites, snippets (including groups, tags, and shortcut metadata), rich text
  sidecars, and payloads; settings are not included. A backup password can be
  set in Settings to encrypt manual exports with AES-256-GCM (PBKDF2-HMAC-SHA256
  key derivation, `.spbackup` extension); encrypted imports require the same
  password. Optional **automatic backup** writes a full unencrypted backup at
  launch and then every 6 / 12 / 24 / 72 / 168 hours to a chosen folder, keeping
  the newest 3 / 5 / 10 / 20 / 30 copies.
- **Settings export/import** — export portable preferences (appearance, row and
  panel layout including custom size, shortcut, search, privacy, content
  patterns, cleanup, storage limit, and app blacklist) to a versioned JSON file,
  then import them after confirmation. Machine-specific state such as login
  item, automatic-backup settings, and recording pauses is not included.
- **Pause / resume recording** at any time; pause for 5 / 15 / 60 minutes and it
  resumes automatically. Timed pauses persist across relaunch. The menu bar icon
  shows a slash while paused.
- **Panel lock** (optional) — require Touch ID or the Mac password before the
  panel opens; if system authentication is unavailable the panel still opens so
  you are never locked out. Off by default.
- **Privacy filters** — optional ignore pasteboard content marked
  transient/concealed (off by default), never record copies from excluded apps
  (empty by default; SwiftPaste itself is always excluded), optional **Ignore
  likely secrets** (conservative local detection for passwords, API keys,
  tokens, private keys, and card numbers; off by default), and optional
  **Ignored content patterns** (case-insensitive regex list, empty by default;
  matches are skipped without logging). Also optionally clear the system
  clipboard a few minutes after a copy, or on sleep/screen lock or quit.
  Auto-clear applies to every clipboard change and copied history items, never
  deletes history or favorites, and its timers live in memory and stop on quit.
- **Drag out** — drag an entry into another app; images and files export the
  stored file, text exports as a string, and multi-file clips export as one
  folder (hard-linked where possible).

### Automation and customization

- **Menu bar recent items** — right-clicking the status icon shows a recent-items
  submenu with up to eight entries; selecting one copies it back to the clipboard.
- **Shortcuts App Intents** — `Copy Latest Clip` copies the newest history item
  and returns its preview; `Search Clip History` searches recent previews and
  returns matching lines. Both run without opening the panel.
- **Command-line interface** — when launched from a terminal:
  - `SwiftPaste --help` / `-h` shows usage
  - `SwiftPaste --version` / `-v` prints version and build
  - `SwiftPaste --list [count]` lists recent history previews (default 20)
  - `SwiftPaste --search <query>` searches history using the panel search syntax
  - `SwiftPaste --copy-latest` copies the newest item (including rich text)
  - With no recognized options, the menu bar app launches normally.
- **Selectable menu bar icons** — eight presets.
- **Launch at login** (bundled build only).
- **Appearance** — system / light / dark; languages English, 简体中文, 繁體中文,
  and 日本語 (or follow the system language).
- **Optional diagnostic logging** — off by default; copy, open, or clear the log
  from Settings. Diagnostics also includes a SQLite + FTS5 integrity check.
- **Progressive settings** — Settings opens in Simple mode with everyday options
  and a compact data overview; the Advanced toggle in the header reveals custom
  layout, regex rules, cleanup tools, detailed backup options, diagnostics, and
  other power-user controls, marked with a subtle small icon, and remembers the
  choice.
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
- Use the header checkmark button for multi-select batch actions.
- Right-click an entry to edit text, set expiration, transform, export, favorite,
  Quick Look, or delete.
- Right-click the menu bar icon for quick actions:
  - Recent items (submenu)
  - Record clipboard (checked when on)
  - Pause for a while
  - Launch at login (checked when on; disabled in the SPM build)
  - Clear history
  - Snippets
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
- `rich/` — optional HTML/RTF sidecars for rich text clips (`<item-id>.json`)
- `favorites/` — standalone copies of favorited image/oversized payloads
- `Safety/` — automatic safety backup zips created before destructive operations (newest three kept)
- `DragExport/` — temporary folders for dragging multi-file clips out (cleared at launch)
- `Logs/SwiftPaste.log` — diagnostic log (only when logging is enabled)

The data root can be overridden with the `SWIFTPASTE_DATA_DIR` environment
variable for isolated testing.

On first launch after upgrading from an older build, existing `index.json`,
`favorites.json`, and `snippets.json` files are imported into `data.sqlite3` and
moved to `Legacy/`. Text payload files up to 256 KB are moved into SQLite and
indexed with FTS5; larger text and image payloads remain in `payloads/`.

Backup export can be limited to a time range: all time, rolling last 30/90 days,
rolling last year, or a custom start/end date (inclusive by day). The filter is
applied to both history and favorites by their recorded creation timestamps;
import still merges or replaces by content hash.

Age cleanup and compaction are separate: cleanup removes rows and payload files,
while **Compact database** runs FTS5 `optimize`, SQLite `VACUUM`, and a WAL
checkpoint truncate so the database file itself shrinks. Settings backups store
history, favorites, snippets, rich sidecars, and payloads in a zip; settings are
not included. Safety backups use the same zip format and can be imported with
the normal import flow.

## Memory strategy

| Type  | In memory                                              | On disk                                      |
|-------|--------------------------------------------------------|----------------------------------------------|
| Text  | preview (≤ 80 chars) + length                          | SQLite body + FTS5 index (≤ 256 KB), otherwise `.txt`; optional rich sidecar |
| Image | label + optional 64 px thumbnail (released with row)   | original file                                |
| File  | path strings                                           | none (references)                            |

History defaults to 1000 entries; older items beyond a finite limit are removed
and their payloads deleted. Optional age cleanup uses a rolling cutoff from today
and never touches favorites. Unlimited history never trims by count. The
panel lazily renders large lists so memory stays bounded while scrolling, and
can group them by day/month if configured. Images for hover previews are downsampled on demand
(640 px at 2× display scale, down to 360 px at 1×). Rich sidecars are only read
when pasting a text item. Expiration deadlines and snippet metadata are stored
in the metadata table rather than adding schema migrations. The panel stays initialized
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
backup round-trips and encryption, storage maintenance, snippets, search syntax,
rich text sidecars, privacy filters, expiration metadata, and text transforms.

### Swift Package Manager

```bash
swift run -c release
```

SPM builds a bare executable with no app bundle, so a few bundled-only features
are unavailable (app icon, launch at login). CLI options work with the built
binary as well. To locate the built binary:

```bash
swift build -c release --show-bin-path
```

`Sources/` and `Package.swift` are the single source of truth; both toolchains
compile the same code.

## License

[MIT](../LICENSE) © 2026 0x574859
