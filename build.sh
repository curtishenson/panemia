#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=build/Panemia.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
"${BLOOD:-$HOME/.blood/bin/blood}" build -o "$app/Contents/MacOS/panemia"
# A fixed requirement lets the Accessibility grant survive ad-hoc signed rebuilds.
codesign --force --sign - -r='designated => identifier "local.panemia"' "$app"
