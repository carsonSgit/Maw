#!/bin/bash
# Builds Maw.app next to this script.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
blood build maw.main -o maw
mkdir -p Maw.app/Contents/MacOS Maw.app/Contents/Resources
cp maw Maw.app/Contents/MacOS/maw
cp mac/Info.plist Maw.app/Contents/Info.plist
cp mac/Maw.icns Maw.app/Contents/Resources/Maw.icns
codesign --force --sign - Maw.app
