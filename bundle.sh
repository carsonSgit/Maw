#!/bin/bash
# Builds Maw.app next to this script.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
blood build maw.main -o maw
mkdir -p Maw.app/Contents/MacOS
cp maw Maw.app/Contents/MacOS/maw
cp mac/Info.plist Maw.app/Contents/Info.plist
codesign --force --sign - Maw.app
