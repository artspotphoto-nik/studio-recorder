#!/bin/bash
# Studio Recorder. Created by Nikolas Smirnov.
# Copyright © 2026 Nikolas Smirnov.
# License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.
# Builds "Studio Recorder.app" and a DMG next to this folder. Needs Xcode only.
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
OUT="${OUT:-$(mktemp -d)}"; APP="$OUT/Studio Recorder.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "../Logo/logo.icns" "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null || cp "../לוגו/logo.icns" "$APP/Contents/Resources/AppIcon.icns"
cp ../LICENSE ../NOTICE.md "$APP/Contents/Resources/"
# The About window shows this file by itself.
cat > "$APP/Contents/Resources/Credits.html" <<'C'
<meta charset="utf-8"><div style="font: 11px -apple-system; text-align: center">
<p><b>Created by Nikolas Smirnov</b></p>
<p>Free software: you may share and change it under the <a href="https://www.gnu.org/licenses/gpl-3.0.html">GNU GPL, version 3</a>, with additional terms that require keeping this credit. It comes with absolutely no warranty.</p>
<p>The full license (LICENSE) and terms (NOTICE.md) are inside the app and the installer.</p></div>
C
xcrun --sdk macosx swiftc -swift-version 5 -enable-bare-slash-regex -O -target arm64-apple-macos15.0 -parse-as-library \
  *.swift -o "$APP/Contents/MacOS/StudioRecorder"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.studio-recorder</string>
<key>CFBundleName</key><string>Studio Recorder</string>
<key>CFBundleExecutable</key><string>StudioRecorder</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.8.1</string>
<key>CFBundleVersion</key><string>22</string>
<key>NSHumanReadableCopyright</key><string>Created by Nikolas Smirnov. Copyright © 2026 Nikolas Smirnov.</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSCameraUsageDescription</key><string>To add your camera to the recording. להוספת המצלמה להקלטה.</string>
<key>NSMicrophoneUsageDescription</key><string>To record your voice. להקלטת הקול שלך.</string>
</dict></plist>
P
codesign --force --sign "${SIGN_ID:--}" "$APP"
echo "$APP"
if [ "${DMG:-1}" = 1 ]; then
  STAGE="$OUT/dmg"; rm -rf "$STAGE"; mkdir "$STAGE"
  cp -R "$APP" ../LICENSE ../NOTICE.md "$STAGE/"; ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -ov -volname "Studio Recorder" -srcfolder "$STAGE" -format UDZO "../Studio Recorder 0.8.1.dmg"
fi
