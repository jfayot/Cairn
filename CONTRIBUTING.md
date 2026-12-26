# Contributing to Cairn

## Adding a translation

A translation pull request only needs two UTF-8 files. Cairn discovers languages in [Sources/Cairn/Localization](Sources/Cairn/Localization) at build time and lists them by their native names in Settings.

1. Copy the entire `en.lproj` directory. Name the copy with the language code and the `.lproj` suffix. For example, to add Italian from the project root, run `cp -R Sources/Cairn/Localization/en.lproj Sources/Cairn/Localization/it.lproj`.
2. Translate the values on the right in `Localizable.strings`. Set `language.name` to the language’s own name, such as `Italiano`. Keep every key on the left unchanged.
3. Translate the seven permission explanations in `InfoPlist.strings`. macOS chooses the language for those prompts independently of the in-app picker.
4. Run `./swift-local test` on macOS, then `./build.command`. Open `dist/Cairn.app` and select your language under **Cairn → Settings… → Language**. Check the sidebar, menus, both panes, file counts and confirmation dialogs. Switch back to English to verify that the current folder and selection stay in place.
5. Open a pull request containing the new language directory. Mention the language code and what you tested. If you cannot run macOS locally, say so in the PR so a reviewer can check the interface. Leave generated files in `.build` and `dist` out of the PR.

Use [English](Sources/Cairn/Localization/en.lproj/Localizable.strings) as the reference and [French](Sources/Cairn/Localization/fr.lproj/Localizable.strings) as a complete example. No Swift code, language registry or build script changes are needed.

### Translation rules

- Keep the double quotes and trailing semicolon on each line. Escape a literal double quote as `\"`.
- Keep placeholders such as `{name}`, `{count}` and `{destination}` exactly as written. Move them as needed for natural word order. The `{n}` in the batch rename hint is a literal token users can type.
- Keep command names, file paths, keyboard shortcuts and product names intact. Translate the surrounding explanation.
- Use concise wording for menus and toolbar labels. Check both singular and multiple-item messages.
- Translate every key. Missing entries fall back to English at runtime. Tests compare all catalogs with English and check for missing, extra or empty entries and changed placeholders.

For a quick syntax check on macOS, run `plutil -lint Sources/Cairn/Localization/it.lproj/*.strings` with your own language code.

## Adding interface text in Swift

Use a stable key in `tr("section.key")` and add it to each language’s `Localizable.strings`. Pass dynamic values separately, as in `tr("log.open", ["name": file.name])`. Keep identifiers, filesystem paths, command arguments and stored preferences independent of translated labels. If you add a macOS permission, update the English fallback in `Resources/Info.plist` and the matching entry in each `InfoPlist.strings`.
