#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/零一畅联.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$tmp/Link.iconset" dist
cp tools/clash/openai.pac "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>CFBundleName</key><string>零一畅联</string>
<key>CFBundleDisplayName</key><string>零一畅联</string>
<key>CFBundleIdentifier</key><string>io.github.xiaosike.01-link</string>
<key>CFBundleVersion</key><string>130</string>
<key>CFBundleShortVersionString</key><string>1.3.0</string>
<key>CFBundleExecutable</key><string>Link</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Link.icns</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
swiftc -parse-as-library app/Icon.swift -o "$tmp/icon"
"$tmp/icon" "$tmp/Link.iconset"
iconutil -c icns "$tmp/Link.iconset" -o "$app/Contents/Resources/Link.icns"
for arch in arm64 x86_64; do
    swiftc -swift-version 6 -O -whole-module-optimization -target "$arch-apple-macos13.0" \
        app/{App,Settings,Check,Voice,Flows,Floating}.swift -o "$tmp/$arch"
done
lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$app/Contents/MacOS/Link"
strip -x "$app/Contents/MacOS/Link"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --all-architectures "$app"
ditto -c -k --norsrc --keepParent "$app" "$tmp/01-Link-macOS.zip"
mv "$tmp/01-Link-macOS.zip" dist/
shasum -a 256 dist/01-Link-macOS.zip
