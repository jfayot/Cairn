# AGENTS.md

SwiftUI/AppKit macOS file manager. Single SwiftPM executable target `Cairn` plus test target `CairnTests`. This directory is not a git repository; it ships as source plus a prebuilt `dist/Cairn.app` bundle.

## Commands

- Build + bundle + sign: `./build.command` (release build, assembles `dist/Cairn.app`, generates the icon, ad-hoc codesigns).
- Build only: `./swift-local build [-c release]` — never call `swift`/`xcrun` directly for builds; `swift-local` wraps the system toolchain with a pinned SDK (`MacOSX26.5.sdk` when present) and a local module cache. Calling `swift` directly can pick a different default SDK (multiple are installed on the dev machine).
- Tests: `./swift-local test`. There is no linter or formatter config; keep style consistent with existing files (compact, semicolon-light Swift).
- VS Code debugging uses "Debug Cairn" / "Release Cairn" launch configs.

## Gotchas

- App signing is ad-hoc (`codesign -s -`); no notarization. `Installer-Cairn.command` re-verifies the signature before copying to a user-chosen destination (argument, or folder-selection dialog) and refuses to overwrite an existing destination.
- Icon pipeline: `build.command` runs `Resources/Icon.swift` via interpreted Swift with exactly three args (source PNG, iconset dir, output `.icns`); the script shells out to `/usr/bin/iconutil`. `Info.plist` expects `CFBundleIconFile = Cairn`.
- Localization: languages are discovered from `Sources/Cairn/Localization/*.lproj` at build time — adding one needs no code changes, only the copied directory. Tests compare every catalog against English (missing/extra/empty keys, changed `{placeholders}`), so a bad `.strings` file fails `./swift-local test`. Use `plutil -lint` for quick syntax checks.
- Adding a macOS permission key: update the English fallback in `Resources/Info.plist` AND every `InfoPlist.strings` (see CONTRIBUTING.md).
- `.build/` and `dist/` are build artifacts and gitignored; don't commit or hand-edit them.

## Where things live

- `Sources/Cairn/` — app code: `CairnApp.swift` (entry), `Browser.swift`, `PaneView.swift`, `Sync.swift`, `Storage.swift`, `Inspection.swift`, `Dialogs.swift`, `Accessories.swift`, `Localization.swift`.
- `Resources/` — `Info.plist`, `Icon.swift`, `Cairn.png` (1254px square icon source; must stay ≥1024px and square for `Icon.swift`).
- User-facing docs: `README.md` (features/shortcuts), `CONTRIBUTING.md` (translation workflow).