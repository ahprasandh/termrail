#!/bin/bash
# Builds TermRail.app and installs it to ~/Applications so Spotlight can find it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build.noindex/TermRail.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TermRail "$APP/Contents/MacOS/TermRail"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# App icon: build AppIcon.icns from the 1024px PNG.
ICONSET=build.noindex/AppIcon.iconset
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"

pkill -x TermRail 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/TermRail.app"
cp -R "$APP" "$HOME/Applications/"
touch "$HOME/Applications/TermRail.app"   # refresh Finder/Dock icon cache

# Nudge Spotlight to index it right away.
mdimport "$HOME/Applications/TermRail.app" 2>/dev/null || true

echo "Installed ~/Applications/TermRail.app"
echo "Open it with Spotlight (⌘Space → TermRail), or: open ~/Applications/TermRail.app"
