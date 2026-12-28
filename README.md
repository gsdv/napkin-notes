# Napkin Notes

A tiny macOS menu bar app for writing quick notes somewhere safe.

Write your message in a rich-text note, format it, add links, then copy with all formatting and line breaks intact. When you've sent it, delete the note with one click!

![Notes in the Napkin, Sticky Note and Glass themes](docs/screenshots.webp)

## Why

Useful for writing down quick notes and drafting long messages in Slack without accidentally hitting send.

## Features

- **Menu bar app** — click the ✎ icon; **New Note** is always the first item (⌃⌥⌘N from any app). All drafts are listed below it, most recently edited first.
- **Rich text with Slack-compatible formatting** — bold, italic, strikethrough and links. Anything Slack can't show (fonts, colors, sizes) is stripped, including from pasted text.
- **Copy** — the button at the bottom right (or ⇧⌘C) copies the whole draft. ⌘C copies just a selection in the same format. Line breaks and blank lines are preserved.
- **Easy links** — ⌘K to add or edit a link, or just paste a URL over selected text.
- **Find and replace** — ⌘F finds in the note, ⌥⌘F also replaces; ⌘G / ⇧⌘G jump between matches. Esc closes the bar.
- **Dictation** — macOS dictation (its own keyboard shortcut) and third-party dictation tools type right into a note.
- **Instant delete** — 🗑 at the top right deletes the draft. Empty notes are removed automatically when closed. "Delete All Notes…" is in the menu. Deleted notes stay in **Recently Deleted** for 24 hours.
- **Auto-save** — drafts save as you type and survive quitting.
- **Settings…** (in the menu) opens a settings note in your theme: Theme, Handwriting, Animations, Sounds, Keep Notes on Top, Open at Login (off by default).
- **Themes** — pick one in **Settings**; open notes switch live.
  - **Napkin** (default) — a plain white paper napkin with light creases, a ribbed border along two edges, written in a handwriting font with pencil-drawn icons (copying still gives Slack the normal formatting). Every note gets its own napkin (creases and edges differ), and keeps it. Turn on **Animations** (in Settings) and new notes slide out from the screen corner (the one set for the corner napkin, bottom left if that's off) to the middle of the screen with a soft paper swoosh, and deleted ones get scrunched up and tossed away, with the sound of crumpling paper (never the same twice; turn it off with **Sounds**, right below). The same switch makes the sheet bend around your grip as you drag or resize it. Folds grow from the grip and change shape as you pull in different directions. The sheet stays lifted until you release it, then eases flat as the original paper creases return. Both effects are optional and respect Reduce Motion.
  - **Sticky Note** — smooth paper with a slight curl along the bottom. Pick one of six paper colors in Settings for all notes. With **Animations** enabled, the note peels off the screen and floats closer to you while you drag it, then sticks back down on release. The note keeps its color as it crumples on deletion, with the same crumpling sound. Animations start enabled for Sticky Note and respect Reduce Motion.
  - **Glass** — the whole note is a sheet of Liquid Glass with your desktop showing through. In Settings: clear or frosted, an optional tint and its strength, and dark or light text (or following light/dark mode).
- **Private** — drafts never leave your Mac. The app is sandboxed with no network access, so macOS itself keeps it offline. No accounts, no dependencies.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌃⌥⌘N | New note (from any app) |
| ⌘B | Bold |
| ⌘I | Italic |
| ⇧⌘X | Strikethrough |
| ⌘K | Add / edit / remove link |
| ⌘F | Find in note |
| ⌥⌘F | Find and replace |
| ⌘G / ⇧⌘G | Next / previous match |
| ⌘E | Search for the selected text |
| ⇧⌘C | Copy whole draft for Slack |
| ⇧⌘V | Paste without formatting |
| ⌘-click | Open a link (a plain click just places the cursor) |
| ⌘W | Close the note (it's kept) |

## Requirements

- macOS 26 or later
- Xcode (Swift 6.2 toolchain) to build

## Build and install

```sh
git clone https://github.com/gsdv/napkin-notes.git
cd napkin-notes
./build.sh --install
```

`./build.sh` builds `build/Napkin Notes.app`. With `--install` it also copies the app to `~/Applications` and launches it. The app is ad-hoc signed for local use.

## Where data lives

Drafts are stored at `~/Library/Containers/me.gsdv.napkinnotes/Data/Library/Application Support/NapkinNotes/notes.json`. Nothing leaves the device. See the [privacy policy](PRIVACY.md).

## License

[MIT](LICENSE). The bundled fonts are under the SIL Open Font License (see `Resources/Fonts`).
