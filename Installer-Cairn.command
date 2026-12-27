#!/bin/zsh
# Copy the project and the prebuilt app locally without running Git.
set -eu
script="${0:t}"
app="dist/Cairn.app"

usage() {
    echo "Usage: $script [destination] [--no-open]" >&2
    echo "  Copy the project and prebuilt app to destination." >&2
    echo "  destination: path for the new Cairn folder. Its parent is created if" >&2
    echo "               needed. With no path, choose a parent for a new Cairn folder." >&2
    echo "  --no-open:   skip launching the app after installation." >&2
}

destination=""
open_app=1
for arg in "$@"; do
    case "$arg" in
        --no-open) open_app=0 ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "Unknown option: $arg" >&2; usage; exit 1 ;;
        *) destination="$arg" ;;
    esac
done

if [[ -z "$destination" ]]; then
    if ! parent=$(/usr/bin/osascript -e 'POSIX path of (choose folder with prompt "Choose where to install Cairn:")' 2>/dev/null); then
        echo "Installation canceled because no folder was chosen." >&2
        exit 1
    fi
    destination="${parent%/}/Cairn"
fi
destination="${destination:a}"
cd "${0:A:h}"

/usr/bin/codesign --verify --strict "$app"
if [[ -e "$destination" || -L "$destination" ]]; then
    echo "Installation canceled because $destination already exists." >&2
    exit 1
fi
/bin/mkdir -p "${destination:h}"
/bin/mkdir "$destination"
for item in .gitignore Package.swift Package.resolved Sources Resources Tests swift-local build.command README.md screenshot.png CONTRIBUTING.md LICENSE dist; do
    /usr/bin/ditto "$item" "$destination/$item"
done
/usr/bin/codesign --verify --strict "$destination/$app"
echo "Installed Cairn in $destination"
if (( open_app )); then
    /usr/bin/open "$destination/$app"
fi
