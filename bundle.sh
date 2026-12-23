#!/bin/bash
# Builds Maw.app next to this script.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
blood build maw.main -o maw
mkdir -p Maw.app/Contents/MacOS Maw.app/Contents/Resources
cp maw Maw.app/Contents/MacOS/maw
cp mac/Info.plist Maw.app/Contents/Info.plist

# On a Mac, rebuild the icns with iconutil so Dock and Finder get the
# types they actually load from an app bundle. Elsewhere, copy the
# checked-in file.
if [ "$(uname -s)" = Darwin ] && command -v iconutil >/dev/null && command -v sips >/dev/null; then
    iconset="$(mktemp -d)/Maw.iconset"
    mkdir -p "$iconset"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" mac/Maw.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
        retina=$((size * 2))
        sips -z "$retina" "$retina" mac/Maw.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$iconset" -o Maw.app/Contents/Resources/Maw.icns
    rm -rf "$(dirname "$iconset")"
else
    cp mac/Maw.icns Maw.app/Contents/Resources/Maw.icns
fi

test -f Maw.app/Contents/Resources/Maw.icns
touch Maw.app
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$lsregister" ]; then
    "$lsregister" -f Maw.app
fi
codesign --force --sign - Maw.app
