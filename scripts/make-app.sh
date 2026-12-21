#!/bin/sh
# Build Leaf and wrap it in a double-clickable Leaf.app (signed locally, for your own use).
set -e
cd "$(dirname "$0")/.."
# Extra flags, e.g. SWIFT_BUILD_FLAGS="--build-system native" with Command Line Tools only.
swift build -c release ${SWIFT_BUILD_FLAGS:-}
APP=build/Leaf.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Leaf "$APP/Contents/MacOS/Leaf"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Leaf</string>
  <key>CFBundleIdentifier</key><string>local.leaf.editor</string>
  <key>CFBundleExecutable</key><string>Leaf</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>$(git rev-parse --short HEAD 2>/dev/null || echo dev)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Sign with the stable local identity if you made one (scripts/make-signing-identity.sh), so
# the folder permissions you gave Leaf survive rebuilds; otherwise ad hoc, which macOS sees as a new app each time.
IDENTITY="Leaf Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1 \
   && codesign --force --sign "$IDENTITY" "$APP"; then
    echo "Built $APP (signed with \"$IDENTITY\")"
else
    codesign --force --sign - "$APP" >/dev/null 2>&1 || true
    echo "Built $APP (ad hoc; run scripts/make-signing-identity.sh once to keep its folder permissions across rebuilds)"
fi
