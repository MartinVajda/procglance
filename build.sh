#!/bin/zsh
# Zostaví „Správca úloh.app“ (stačia Command Line Tools, Xcode netreba).
set -e
cd "${0:a:h}"
APP="build/Správca úloh.app"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# SDK 27 má @State ako makro, ktorého plugin je len v plnom Xcode; SDK 26 ho nepotrebuje.
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
[[ -d $SDK ]] || SDK=$(xcrun --show-sdk-path)
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$TMP/i.iconset"
swiftc -O -wmo -num-threads 8 -swift-version 5 -parse-as-library -sdk "$SDK" -target "$(uname -m)-apple-macos14" \
  Sources/*.swift -o "$TMP/SpravcaUloh" &
B=$!
swiftc icon.swift -o "$TMP/icon" && "$TMP/icon" "$TMP/i.iconset" && iconutil -c icns "$TMP/i.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
wait $B
mv -f "$TMP/SpravcaUloh" "$APP/Contents/MacOS/SpravcaUloh"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.spravca-uloh</string>
<key>CFBundleName</key><string>Správca úloh</string>
<key>CFBundleDisplayName</key><string>Správca úloh</string>
<key>CFBundleExecutable</key><string>SpravcaUloh</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>sk</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --options runtime --sign - "$APP"
echo "Hotovo: $PWD/$APP"
