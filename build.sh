#!/bin/sh
# Builds build/Claude Buddy.app (and copies it to /Applications)
set -e
cd "$(dirname "$0")"
APP="build/Claude Buddy.app"
rm -rf "build/Touchbar Claude.app"   # the old name
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
swiftc -O -o "$APP/Contents/MacOS/ClaudeBuddy" Sources/*.swift -framework Cocoa
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Claude Buddy</string>
  <key>CFBundleDisplayName</key><string>Claude Buddy</string>
  <key>CFBundleIdentifier</key><string>com.touchbarclaude.app</string>
  <key>CFBundleExecutable</key><string>ClaudeBuddy</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Claude Buddy asks your terminal to bring a Claude session's tab to the front when you tap it.</string>
  <key>ClaudeBuddySource</key><string>$(pwd | sed "s/&/\&amp;/g; s/</\&lt;/g")</string>
  <key>ClaudeBuddyCommit</key><string>$(git rev-parse --short HEAD 2>/dev/null)</string>
  <key>LSMinimumSystemVersion</key><string>10.15</string>
</dict></plist>
PLIST
# Sign with a real identity when there is one (TOUCHBAR_SIGN_ID, else the first "Apple Development"
# certificate), so macOS keeps the Accessibility permission (used to type slash commands) across
# rebuilds. Ad-hoc signing changes identity every build, and the permission would need granting again.
SIGN_ID="${TOUCHBAR_SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)}"
# No Apple certificate: use the local self-signed "Touchbar Claude Local" one if it exists
# (./make-signing-cert.sh creates it). Its signature stays the same across rebuilds too.
if [ -z "$SIGN_ID" ] && security find-identity -p codesigning 2>/dev/null | grep -q '"Touchbar Claude Local"'; then
  SIGN_ID="Touchbar Claude Local"
fi
if [ -n "$SIGN_ID" ] && codesign --force --sign "$SIGN_ID" "$APP" >/dev/null 2>&1; then
  echo "Signed with $SIGN_ID"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
fi
echo "Built $APP"
# Copy it to /Applications (or ~/Applications) so it shows up in Launchpad, Spotlight and the
# Accessibility list, and can be reopened after quitting. TOUCHBAR_INSTALL_DIR picks another folder.
DIR="${TOUCHBAR_INSTALL_DIR:-/Applications}"
[ -w "$DIR" ] || { DIR="$HOME/Applications"; mkdir -p "$DIR"; }
DEST="$DIR/Claude Buddy.app"
rm -rf "$DIR/Touchbar Claude.app"   # installed under its old name before
rm -rf "$DEST" && ditto "$APP" "$DEST" && echo "Installed $DEST"
printf '%s\n' "$DEST" > build/installed-path
