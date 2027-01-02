#!/bin/sh
# Build Leaf and wrap it in a double-clickable Leaf.app (signed locally, for your own use).
# DIST=1 makes the download instead: one app for Apple silicon and Intel, ad hoc signed,
# with no paths of the building Mac inside, zipped as build/Leaf.zip.
# EXPERIMENTAL=1 makes "Leaf Experimental" instead: a second app with its own id, icon, settings
# and Overleaf sign-in, to keep beside Leaf.
set -e
cd "$(dirname "$0")/.."
VERSION=0.5.2
if [ -n "${EXPERIMENTAL:-}" ]; then
    NAME="Leaf Experimental" ID=local.leaf.experimental ICON=AppIcon-Experimental RANK=Alternate
else
    NAME=Leaf ID=local.leaf.editor ICON=AppIcon RANK=Default
fi
APP="build/$NAME.app"
# Extra flags, e.g. SWIFT_BUILD_FLAGS="--build-system native" with Command Line Tools only.
if [ -n "${DIST:-}" ]; then
    BINS=""
    for ARCH in arm64 x86_64; do
        swift build -c release --arch $ARCH --scratch-path .build/dist-$ARCH ${SWIFT_BUILD_FLAGS:-} \
            -Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcc "-ffile-prefix-map=$PWD=."
        BINS="$BINS .build/dist-$ARCH/release/Leaf"        # SwiftPM links release/ to the build's folder
    done
else
    swift build -c release ${SWIFT_BUILD_FLAGS:-}
    BINS=.build/release/Leaf
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create $BINS -output "$APP/Contents/MacOS/Leaf"
[ -z "${DIST:-}" ] || strip -S -x "$APP/Contents/MacOS/Leaf"
cp "Resources/$ICON.icns" "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>Leaf</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(git rev-parse --short HEAD 2>/dev/null || echo dev)</string>
  <key>NSHumanReadableCopyright</key><string>Built by subhophy with Claude</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key><array>
    <dict>
      <key>CFBundleTypeName</key><string>LaTeX Document</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>$RANK</string>
      <key>CFBundleTypeExtensions</key><array><string>tex</string><string>ltx</string><string>latex</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>LaTeX Project File</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>CFBundleTypeExtensions</key><array><string>bib</string><string>sty</string><string>cls</string><string>bst</string></array>
    </dict>
  </array>
</dict></plist>
PLIST
if [ -n "${DIST:-}" ]; then
    codesign --force --sign - "$APP"
    # Without extended attributes, which any unzip but the Finder's turns into files that break the signature.
    ditto -c -k --norsrc --noextattr --keepParent "$APP" build/Leaf.zip
    echo "Built build/Leaf.zip, version $VERSION (Apple silicon and Intel, ad hoc signed)"
    exit
fi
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
