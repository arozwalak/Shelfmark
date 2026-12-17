#!/bin/bash
# Builds build/Shelfmark.app and signs it with the sandbox entitlements.
# Options:
#   --appstore  Sign with the Apple Distribution identity for the store upload.
set -euo pipefail
cd "$(dirname "$0")/.."

entitlements="Resources/appstore.entitlements"
icon="Resources/Shelfmark.icns"
appstore=0
for arg in "$@"; do
  case "$arg" in
    --appstore) appstore=1 ;;
    *) echo "Unknown flag: $arg. Use --appstore or nothing." >&2; exit 1 ;;
  esac
done

# Build the icon set when it is not there yet.
if [[ ! -f "$icon" ]]; then
  Scripts/make-icon.sh
fi

swift build -c release
products="$(swift build -c release --show-bin-path)"
app="build/Shelfmark.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/Shelfmark" "$app/Contents/MacOS/Shelfmark"
# Copy the resource bundles of the packages.
find "$products" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$app/Contents/Resources/" \;
# Embed the app icon.
cp "$icon" "$app/Contents/Resources/Shelfmark.icns"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.shelfmark.app</string>
  <key>CFBundleName</key><string>Shelfmark</string>
  <key>CFBundleExecutable</key><string>Shelfmark</string>
  <key>CFBundleIconFile</key><string>Shelfmark</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Pick the signing identity. An ad hoc signature changes with each build, and
# macOS then removes the stored Full Disk Access permission from the app.
if [[ "$appstore" == 1 ]]; then
  # The store upload needs the Apple Distribution identity.
  identity="$(security find-identity -v -p codesigning | awk '/"Apple Distribution/ { print $2; exit }')"
else
  identity="$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')"
fi

# Sign with the entitlements on every path: the sandbox is the one build (Route A).
if [[ -n "$identity" ]] && codesign --force --entitlements "$entitlements" --sign "$identity" "$app"; then
  echo "Signed with the identity $identity and the sandbox entitlements."
else
  codesign --force --entitlements "$entitlements" --sign - "$app"
  echo "Signed ad hoc with the sandbox entitlements."
fi

if [[ "$appstore" == 1 && -z "$(security find-identity -v -p codesigning 2>/dev/null | grep 'Apple Distribution')" ]]; then
  echo "Warning: no Apple Distribution identity on this Mac. Create one in Xcode before the store upload." >&2
fi

echo "Built $app"
