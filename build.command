#!/bin/zsh
set -eu
cd "${0:A:h}"
./swift-local build --arch "${CAIRN_ARCH:-$(uname -m)}" -c release -debug-info-format none
app="$PWD/dist/Cairn.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Cairn "$app/Contents/MacOS/Cairn"
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/LICENSE"
/usr/bin/install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm-LICENSE"
test -s "$app/Contents/Resources/SwiftTerm-LICENSE"
for localization in Sources/Cairn/Localization/*.lproj; do
    target="$app/Contents/Resources/${localization:t}"
    /usr/bin/ditto "$localization" "$target"
    cmp "$localization/Localizable.strings" "$target/Localizable.strings"
    cmp "$localization/InfoPlist.strings" "$target/InfoPlist.strings"
done
test -s "$app/Contents/Resources/en.lproj/Localizable.strings"
/usr/bin/swift -module-cache-path "$PWD/.build/modules" Resources/Icon.swift "$PWD/Resources/Cairn.png" "$PWD/.build/Cairn.iconset" "$app/Contents/Resources/Cairn.icns"
/usr/bin/codesign --force -s - "$app"
/usr/bin/codesign --verify --strict "$app"
echo "$app"
