#!/bin/bash
# Builds Curfew.app into ./dist
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
APP_NAME="Curfew"
BUNDLE_ID="com.curfew.app"
VERSION="1.3"
# The app is built straight into /Applications so there is only ever one copy of
# it on the machine. Assembly happens in a staging folder first, so a failed build
# cannot leave a half-written app behind.
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
STAGE="$(mktemp -d)"
APP="$STAGE/$APP_NAME.app"
INSTALLED="$INSTALL_DIR/$APP_NAME.app"
trap 'rm -rf "$STAGE"' EXIT

echo "→ compiling"
swift build -c release

echo "→ assembling bundle"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/Curfew" "$APP/Contents/MacOS/Curfew"

echo "→ drawing icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
xcrun swiftc -O -o "$ICONSET/../makeicon" Tools/makeicon.swift >/dev/null 2>&1
"$ICONSET/../makeicon" "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>Curfew</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Curfew asks other apps to quit when a scheduled close time arrives.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Needed only if you pick a calendar file stored on your Desktop.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Needed only if you pick a calendar file stored in your Documents folder.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Needed only if you pick a calendar file from your Downloads folder.</string>
</dict>
</plist>
PLIST

echo "→ signing locally"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "  (ad-hoc signing skipped)"

echo "→ installing to $INSTALL_DIR"
if [ -e "$INSTALLED" ]; then
  # Leave a running copy alone rather than swapping the bundle out underneath it.
  if pgrep -f "$INSTALLED/Contents/MacOS/" >/dev/null 2>&1; then
    echo "   $APP_NAME is running — quitting it first"
    osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || true
    sleep 2
  fi
  rm -rf "$INSTALLED"
fi
ditto "$APP" "$INSTALLED"

echo
echo "Installed: $INSTALLED"
