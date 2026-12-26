#!/bin/zsh
set -eu
cd "${0:A:h}"
./swift-local build -c release -debug-info-format none
app="$PWD/dist/Cairn.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Cairn "$app/Contents/MacOS/Cairn"
cp Resources/Info.plist "$app/Contents/"
for localization in Sources/Cairn/Localization/*.lproj; do
    /usr/bin/ditto "$localization" "$app/Contents/Resources/${localization:t}"
done
/usr/bin/swift -module-cache-path "$PWD/.build/modules" Resources/Icon.swift "$PWD/Resources/Cairn.png" "$PWD/.build/Cairn.iconset" "$app/Contents/Resources/Cairn.icns"
/usr/bin/codesign --force -s - "$app"
/usr/bin/codesign --verify --strict "$app"
echo "$app"
