#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# Releases pass X.Y.Z (scripts/release.sh); local builds say "dev" and never offer in-app updates.
VERSION="${VERSION:-dev}"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/UIBoard"
APP="$ROOT/build/UIBoard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/UIBoard"
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.loopq.uiboard</string>
  <key>CFBundleName</key><string>UIBoard</string>
  <key>CFBundleExecutable</key><string>UIBoard</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Open With ▸ UIBoard for images; Alternate never takes over the default image viewer. -->
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.image</string></array>
    </dict>
  </array>
  <!-- Handled by AppDelegate.annotateImages / annotateClipboard. Y = ⇧⌘Y: the one ⇧⌘ letter no common app's menu uses. -->
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Annotate in UIBoard</string></dict>
      <key>NSMessage</key><string>annotateImages</string>
      <key>NSSendFileTypes</key><array><string>public.image</string></array>
      <key>NSRequiredContext</key><dict/>
    </dict>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Annotate Image Path in UIBoard</string></dict>
      <key>NSMessage</key><string>annotateImages</string>
      <key>NSSendTypes</key><array><string>public.utf8-plain-text</string></array>
      <key>NSRequiredContext</key><dict><key>NSTextContent</key><string>FilePath</string></dict>
    </dict>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Annotate Clipboard Image in UIBoard</string></dict>
      <key>NSMessage</key><string>annotateClipboard</string>
      <key>NSKeyEquivalent</key><dict><key>default</key><string>Y</string></dict>
      <key>NSRequiredContext</key><dict/>
    </dict>
  </array>
</dict>
</plist>
PLIST
codesign --force -s - "$APP"
echo "$APP"
