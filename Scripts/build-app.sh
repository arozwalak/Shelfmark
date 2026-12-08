#!/bin/bash
# Builds build/Shelfmark.app and signs it.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
products="$(swift build -c release --show-bin-path)"
app="build/Shelfmark.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/Shelfmark" "$app/Contents/MacOS/Shelfmark"
# Copy the resource bundles of the packages.
find "$products" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$app/Contents/Resources/" \;

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.shelfmark.app</string>
  <key>CFBundleName</key><string>Shelfmark</string>
  <key>CFBundleExecutable</key><string>Shelfmark</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# An ad hoc signature changes with each build. Then macOS removes the Full Disk Access permission.
identity="$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')"
if [[ -n "$identity" ]] && codesign --force --sign "$identity" "$app"; then
  echo "Signed with the Apple Development identity $identity."
else
  codesign --force --sign - "$app"
  echo "Signed ad hoc. macOS removes Full Disk Access from the app after each build."
fi
echo "Built $app"
