# CLAUDE.md

Guidance for Claude Code when working in this repo.

## What this is

Napkin Notes is a small macOS menu bar app for drafting chat messages (mainly Slack) somewhere with no send button. Notes are rich text; copying out of a note must keep bold, italic, strikethrough, links **and every line break** when pasted into Slack. That clipboard behavior is the core feature — protect it.

## Build & run

```sh
./build.sh            # swift build -c release → build/Napkin Notes.app (ad-hoc signed)
./build.sh --install  # also replaces ~/Applications/Napkin Notes.app and relaunches it
TEAM_ID=… ./build.sh --app-store  # universal, App Store-signed .pkg in build/app-store (DESTINATION=upload sends it to Apple)
```

- Swift package, no Xcode project. Requires macOS 26+ (Liquid Glass APIs) and swift-tools 6.2.
- Language mode is Swift 5 (`swiftLanguageMode(.v5)`) to keep AppKit interop simple; UI types are still `@MainActor`.
- The executable is `NapkinNotes`; the bundle is assembled by `build.sh` from `Resources/Info.plist` (`LSUIElement` = menu bar only, no Dock icon).
- Sandboxed: `build.sh` signs with `Resources/NapkinNotes.entitlements`, which allows nothing extra (no network). `swift run` isn't sandboxed, so test in the built app. Notes are in `~/Library/Containers/me.gsdv.napkinnotes/Data/Library/Application Support/NapkinNotes/`.
- There is no test target. To check clipboard logic, compile `RichText.swift` with a throwaway `main.swift` via `swiftc` (outside the repo) and print `RichText.html(from:)`.
