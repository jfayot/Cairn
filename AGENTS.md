# AGENTS.md

This Git repository contains a SwiftUI/AppKit file manager for macOS 14 and later. The SwiftPM package has one executable target, `Cairn`, and one test target, `CairnTests`. Run `git status --short` before editing to identify local changes and new files.

## Commands

- Run `./build.command` to build, bundle and sign `dist/Cairn.app`. The GitHub release workflow uses the same zsh script on `v*` tags. Keep bundle assembly and resource checks in this script.
- Use `./swift-local build [-c release]` for compilation only. Never call `swift` or `xcrun` directly for builds. The wrapper uses the selected Xcode’s macOS SDK and a local module cache. It honors `DEVELOPER_DIR` and prefers `/Applications/Xcode.app` when standalone Command Line Tools are selected.
- Run `./swift-local test` for the standard suite. See the README for the optional window snapshot and click tests. Keep Swift style consistent with the existing files.
- VS Code debugging uses "Debug Cairn" / "Release Cairn" launch configs.

## Gotchas

- Signing is ad hoc (`codesign -s -`) without notarization. Keep the MIT `LICENSE` in the bundle, release ZIP and installed project.
- `Installer-Cairn.command` needs a built app. It verifies the signature before and after copying. An explicit path names the new destination. The dialog chooses a parent for a new `Cairn` directory. Preserve the refusal to overwrite existing destinations. Use `--no-open` for tests.
- Icon pipeline: `build.command` runs `Resources/Icon.swift` via interpreted Swift with exactly three args (source PNG, iconset dir, output `.icns`); the script shells out to `/usr/bin/iconutil`. `Info.plist` expects `CFBundleIconFile = Cairn`.
- Localization: languages are discovered from `Sources/Cairn/Localization/*.lproj` at build time — adding one needs no code changes, only the copied directory. Tests compare every catalog against English (missing/extra/empty keys, changed `{placeholders}`), so a bad `.strings` file fails `./swift-local test`. Use `plutil -lint` for quick syntax checks.
- Adding a macOS permission key: update the English fallback in `Resources/Info.plist` AND every `InfoPlist.strings` (see CONTRIBUTING.md).
- `.build/` and `dist/` are build artifacts and gitignored; don't commit or hand-edit them.

## Where things live

- `Sources/Cairn/` contains the app entry point in `CairnApp.swift`, the browser model in `Browser.swift`, file operations in `Storage.swift` and comparison and search in `Sync.swift`.
- `PaneView.swift`, `Inspection.swift`, `Dialogs.swift`, `Accessories.swift` and `HelpGuide.swift` define the views. Keep the help guide, shortcut bindings and README in sync. `Localization.swift` loads the catalogs.
- `Resources/` — `Info.plist`, `Icon.swift`, `Cairn.png` (1254px square icon source; must stay ≥1024px and square for `Icon.swift`).
- User-facing docs: `README.md` (features/shortcuts), `CONTRIBUTING.md` (translation workflow).
