#!/bin/zsh
# Builds ProcGlance.app. Command Line Tools are enough, Xcode is not needed.
#   ./build.sh         for this Mac
#   ./build.sh --dmg   universal app (Apple silicon + Intel) in a disk image
#   ./build.sh --release   the same, signed with the update key (see update-key.swift);
#                          upload both the .dmg and the .dmg.sig to the release, without the .sig the app can't update itself
# Set SIGN_ID="Developer ID Application: …" to sign with your own certificate,
# and NOTARY_PROFILE (see: xcrun notarytool store-credentials) to notarize the disk image.
set -e
cd "${0:a:h}"
VERSION=1.1.0
APP=build/ProcGlance.app
SIGN_ID=${SIGN_ID:--}
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# In SDK 27 @State is a macro whose plugin ships only with full Xcode; SDK 26 does not need it.
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
[[ -d $SDK ]] || SDK=$(xcrun --show-sdk-path)
[[ $1 == --dmg || $1 == --release ]] && ARCHS=(arm64 x86_64) || ARCHS=($(uname -m))

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$TMP/i.iconset"
PIDS=()
for A in $ARCHS; do
  swiftc -O -wmo -num-threads 4 -swift-version 5 -parse-as-library -sdk "$SDK" -target "$A-apple-macos14" Sources/*.swift -o "$TMP/$A" &
  PIDS+=($!)
done
swiftc icon.swift -o "$TMP/icon" && "$TMP/icon" "$TMP/i.iconset" && iconutil -c icns "$TMP/i.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
for P in $PIDS; do wait $P; done
lipo -create ${ARCHS/#/$TMP/} -output "$APP/Contents/MacOS/ProcGlance"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.martinvajda.ProcGlance</string>
<key>CFBundleName</key><string>ProcGlance</string>
<key>CFBundleDisplayName</key><string>ProcGlance</string>
<key>CFBundleExecutable</key><string>ProcGlance</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>© 2026 MartinVajda, MIT License</string>
</dict></plist>
P
SIGN=(codesign --force --options runtime --sign "$SIGN_ID")
[[ $SIGN_ID == - ]] || SIGN+=(--timestamp)
$SIGN "$APP"
echo "Built $PWD/$APP ($(lipo -archs "$APP/Contents/MacOS/ProcGlance"))"

if [[ $1 == --dmg || $1 == --release ]]; then
  DMG="build/ProcGlance-$VERSION.dmg"
  mkdir "$TMP/dmg"
  cp -R "$APP" "$TMP/dmg/"
  ln -s /Applications "$TMP/dmg/Applications"
  hdiutil create -quiet -ov -volname ProcGlance -srcfolder "$TMP/dmg" -format UDZO "$DMG"
  [[ $SIGN_ID == - ]] || codesign --sign "$SIGN_ID" --timestamp "$DMG"
  if [[ -n $NOTARY_PROFILE ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
  echo "Built $PWD/$DMG"
  shasum -a 256 "$DMG"
  if [[ $1 == --release ]]; then
    swiftc -sdk "$SDK" update-key.swift -o "$TMP/key"
    "$TMP/key" sign "$DMG"
  fi
fi
